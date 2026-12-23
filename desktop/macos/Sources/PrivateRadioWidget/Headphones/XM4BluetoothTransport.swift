import Foundation
@preconcurrency import IOBluetooth

private final class BluetoothCallbackValue<Value>: @unchecked Sendable {
    // IOBluetooth invokes delegates on its coordinator queue; after this handoff,
    // the wrapped object is accessed only by the MainActor.
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}

@MainActor
final class XM4BluetoothTransport: NSObject {
    enum Status: Equatable {
        case disconnected
        case connecting(String)
        case connected(String)
        case failed(String)
    }

    var onStatusChange: ((Status) -> Void)?
    var onData: ((Data) -> Void)?

    private static let sonyServiceUUID: [UInt8] = [
        0x96, 0xCC, 0x20, 0x3E, 0x50, 0x68, 0x46, 0xAD,
        0xB3, 0x2D, 0xE3, 0x16, 0xF5, 0xE0, 0x69, 0xBA,
    ]

    private var channel: IOBluetoothRFCOMMChannel?
    private var device: IOBluetoothDevice?
    private var connectNotification: IOBluetoothUserNotification?
    private var disconnectNotification: IOBluetoothUserNotification?
    private var isRegisteringForConnectionNotifications = false
    private(set) var status: Status = .disconnected {
        didSet {
            HeadphoneLog.shared.event("bluetooth status=\(status)")
            onStatusChange?(status)
        }
    }

    func connect() {
        startConnectionMonitoring()
        switch status {
        case .connecting, .connected:
            return
        case .disconnected, .failed:
            break
        }

        guard let target = pairedXM4() else {
            status = .failed("没有找到已配对的 WH-1000XM4")
            return
        }
        device = target
        let name = target.name ?? target.addressString ?? "WH-1000XM4"
        guard target.isConnected() else {
            status = .failed("WH-1000XM4 未连接，请先开机")
            return
        }
        registerDisconnectNotification(for: target)
        status = .connecting(name)

        if openCachedService(on: target) {
            return
        }
        let result = target.performSDPQuery(self)
        if result != kIOReturnSuccess {
            status = .failed("无法查询 Sony 蓝牙服务（\(result)）")
        }
    }

    func disconnect() {
        connectNotification?.unregister()
        connectNotification = nil
        disconnectNotification?.unregister()
        disconnectNotification = nil
        channel?.close()
        channel = nil
        device = nil
        status = .disconnected
    }

    func send(_ data: Data) {
        guard let channel, channel.isOpen() else {
            HeadphoneLog.shared.event("send skipped: RFCOMM channel unavailable")
            return
        }
        var bytes = [UInt8](data)
        let result = bytes.withUnsafeMutableBufferPointer { buffer -> IOReturn in
            guard let address = buffer.baseAddress else {
                return kIOReturnNoMemory
            }
            return channel.writeSync(address, length: UInt16(buffer.count))
        }
        if result != kIOReturnSuccess {
            status = .failed("Sony 蓝牙写入失败（\(result)）")
        }
    }

    private func pairedXM4() -> IOBluetoothDevice? {
        guard let paired = IOBluetoothDevice.pairedDevices() else {
            return nil
        }
        return paired
            .compactMap { $0 as? IOBluetoothDevice }
            .first { ($0.name ?? "").localizedCaseInsensitiveContains("WH-1000XM4") }
    }

    private func startConnectionMonitoring() {
        guard connectNotification == nil, !isRegisteringForConnectionNotifications else { return }
        isRegisteringForConnectionNotifications = true
        defer { isRegisteringForConnectionNotifications = false }
        let notification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(targetDeviceConnected(_:device:))
        )
        connectNotification = notification
    }

    private func registerDisconnectNotification(for device: IOBluetoothDevice) {
        disconnectNotification?.unregister()
        disconnectNotification = device.register(
            forDisconnectNotification: self,
            selector: #selector(targetDeviceDisconnected(_:device:))
        )
    }

    @objc nonisolated private func targetDeviceConnected(
        _ notification: IOBluetoothUserNotification,
        device: IOBluetoothDevice
    ) {
        let isTargetDevice = (device.name ?? "").localizedCaseInsensitiveContains("WH-1000XM4")
        Task { @MainActor [weak self] in
            self?.handleTargetDeviceConnected(isTargetDevice: isTargetDevice)
        }
    }

    private func handleTargetDeviceConnected(isTargetDevice: Bool) {
        guard isTargetDevice else { return }
        switch status {
        case .connecting, .connected:
            return
        case .disconnected, .failed:
            break
        }
        HeadphoneLog.shared.event("WH-1000XM4 baseband connected; opening control channel")
        connect()
    }

    @objc nonisolated private func targetDeviceDisconnected(
        _ notification: IOBluetoothUserNotification,
        device: IOBluetoothDevice
    ) {
        let isTargetDevice = (device.name ?? "").localizedCaseInsensitiveContains("WH-1000XM4")
        Task { @MainActor [weak self] in
            self?.handleTargetDeviceDisconnected(isTargetDevice: isTargetDevice)
        }
    }

    private func handleTargetDeviceDisconnected(isTargetDevice: Bool) {
        guard isTargetDevice else { return }
        channel = nil
        self.device = nil
        status = .failed("WH-1000XM4 未连接，请先开机")
    }

    @discardableResult
    private func openCachedService(on device: IOBluetoothDevice) -> Bool {
        let uuid = IOBluetoothSDPUUID(
            bytes: Self.sonyServiceUUID,
            length: Self.sonyServiceUUID.count
        )
        guard let record = device.getServiceRecord(for: uuid) else {
            return false
        }

        var channelID: BluetoothRFCOMMChannelID = 0
        guard record.getRFCOMMChannelID(&channelID) == kIOReturnSuccess else {
            status = .failed("Sony 蓝牙服务没有 RFCOMM 通道")
            return false
        }

        var openedChannel: IOBluetoothRFCOMMChannel?
        let result = device.openRFCOMMChannelAsync(
            &openedChannel,
            withChannelID: channelID,
            delegate: self
        )
        guard result == kIOReturnSuccess else {
            status = .failed("无法打开 Sony RFCOMM 通道（\(result)）")
            return false
        }
        channel = openedChannel
        return true
    }
}

extension XM4BluetoothTransport {
    @objc nonisolated func sdpQueryComplete(_ device: IOBluetoothDevice!, status result: IOReturn) {
        Task { @MainActor [weak self] in
            self?.handleSDPQueryComplete(status: result)
        }
    }

    private func handleSDPQueryComplete(status result: IOReturn) {
        guard result == kIOReturnSuccess, let device else {
            status = .failed("Sony SDP 查询失败（\(result)）")
            return
        }
        if !openCachedService(on: device) {
            status = .failed("WH-1000XM4 未提供控制服务")
        }
    }
}

extension XM4BluetoothTransport: IOBluetoothRFCOMMChannelDelegate {
    nonisolated func rfcommChannelOpenComplete(
        _ rfcommChannel: IOBluetoothRFCOMMChannel!,
        status error: IOReturn
    ) {
        let channel = BluetoothCallbackValue(rfcommChannel)
        Task { @MainActor [weak self] in
            self?.handleRFCOMMChannelOpenComplete(channel.value, status: error)
        }
    }

    private func handleRFCOMMChannelOpenComplete(
        _ rfcommChannel: IOBluetoothRFCOMMChannel?,
        status error: IOReturn
    ) {
        guard error == kIOReturnSuccess else {
            channel = nil
            status = .failed("WH-1000XM4 连接失败（\(error)）")
            return
        }
        guard let rfcommChannel else {
            channel = nil
            status = .failed("WH-1000XM4 连接失败（未返回 RFCOMM 通道）")
            return
        }
        channel = rfcommChannel
        status = .connected(rfcommChannel.getDevice()?.name ?? "WH-1000XM4")
    }

    nonisolated func rfcommChannelData(
        _ rfcommChannel: IOBluetoothRFCOMMChannel!,
        data dataPointer: UnsafeMutableRawPointer!,
        length dataLength: Int
    ) {
        guard let dataPointer, dataLength > 0 else {
            return
        }
        let data = Data(bytes: dataPointer, count: dataLength)
        Task { @MainActor [weak self] in
            self?.handleRFCOMMChannelData(data)
        }
    }

    private func handleRFCOMMChannelData(_ data: Data) {
        onData?(data)
    }

    nonisolated func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        Task { @MainActor [weak self] in
            self?.handleRFCOMMChannelClosed()
        }
    }

    private func handleRFCOMMChannelClosed() {
        channel = nil
        status = .disconnected
    }
}
