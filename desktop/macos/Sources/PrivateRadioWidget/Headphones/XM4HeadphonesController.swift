import Combine
import Foundation
import PrivateRadioWidgetCore

enum XM4SpeakToChatTimeout: Int, CaseIterable, Sendable {
    case short = 0
    case standard = 1
    case long = 2
    case never = 3

    var title: String {
        switch self {
        case .short: return "短（15 秒）"
        case .standard: return "标准（30 秒）"
        case .long: return "长（60 秒）"
        case .never: return "不自动结束"
        }
    }
}

@MainActor
final class XM4HeadphonesController: ObservableObject {
    enum ConnectionState: Equatable {
        case disconnected
        case connecting(String)
        case connected(String)
        case failed(String)
    }

    @Published private(set) var connectionState: ConnectionState = .disconnected
    @Published private(set) var batteryLevel: Int?
    @Published private(set) var noiseCancelling: Bool?
    @Published private(set) var ambientSoundEnabled: Bool?
    @Published private(set) var ambientLevel: Int?
    @Published private(set) var focusOnVoice: Bool?
    @Published private(set) var speakToChatEnabled: Bool?
    @Published private(set) var speakToChatTimeout: XM4SpeakToChatTimeout?
    @Published private(set) var pauseWhenTakenOff: Bool?
    @Published private(set) var automaticPowerOffEnabled: Bool
    @Published private(set) var touchSensorEnabled: Bool?
    @Published private(set) var touchSensorChangePending = false

    var onStateChange: (() -> Void)?

    var isConnected: Bool {
        if case .connected = connectionState {
            return true
        }
        return false
    }

    var connectionTitle: String {
        switch connectionState {
        case .disconnected:
            return "蓝牙：未连接"
        case .connecting(let name):
            return "蓝牙：正在连接 \(name)…"
        case .connected(let name):
            return "蓝牙：已连接 \(name)"
        case .failed(let reason):
            return "蓝牙：\(reason)"
        }
    }

    var batteryTitle: String {
        batteryLevel.map { "电量：\($0)%" } ?? (isConnected ? "电量：读取中…" : "电量：--")
    }

    var statusBarBatteryTitle: String {
        batteryLevel.map { " \($0)%" } ?? " --%"
    }

    private enum Opcode {
        static let initRequest: UInt8 = 0x00
        static let initReply: UInt8 = 0x01
        static let batteryGet: UInt8 = 0x10
        static let batteryReturn: UInt8 = 0x11
        static let batteryNotify: UInt8 = 0x13
        static let ambientGet: UInt8 = 0x66
        static let ambientReturn: UInt8 = 0x67
        static let ambientSet: UInt8 = 0x68
        static let ambientNotify: UInt8 = 0x69
        static let generalSettingGetCapability: UInt8 = 0xD0
        static let generalSettingReturnCapability: UInt8 = 0xD1
        static let generalSettingGet: UInt8 = 0xD6
        static let generalSettingReturn: UInt8 = 0xD7
        static let generalSettingSet: UInt8 = 0xD8
        static let generalSettingNotify: UInt8 = 0xD9
        static let systemGet: UInt8 = 0xF6
        static let systemReturn: UInt8 = 0xF7
        static let systemSet: UInt8 = 0xF8
        static let systemNotify: UInt8 = 0xF9
        static let speakConfigGet: UInt8 = 0xFA
        static let speakConfigReturn: UInt8 = 0xFB
        static let speakConfigSet: UInt8 = 0xFC
        static let speakConfigNotify: UInt8 = 0xFD
    }

    private enum SystemSetting {
        static let pauseWhenTakenOff: UInt8 = 0x03
        static let automaticPowerOff: UInt8 = 0x04
        static let speakToChat: UInt8 = 0x05
    }

    private enum PreferenceKey {
        static let automaticPowerOffEnabled = "headphones.applicationAutomaticPowerOffEnabled"
    }

    private let transport = XM4BluetoothTransport()
    private let parser = SonyFrameParser()
    private let defaults: UserDefaults
    private var outgoingSequence: UInt8 = 0
    private var pendingPayloads: [[UInt8]] = []
    private var waitingForAcknowledgement = false
    private var expectedAcknowledgementSequence: UInt8?
    private var acknowledgementGeneration = 0
    private var awaitingInitialization = false
    private var initialQueriesSent = false
    private var refreshTimer: Timer?

    private var touchPanelSlot: UInt8?
    private var touchPanelSettingType: UInt8?
    private var desiredTouchSensorState: Bool?
    private var noiseSettingType: UInt8 = 0x02
    private var ambientSettingType: UInt8 = 0x01
    private var speakSensitivity: UInt8 = 0x00
    private var speakFocusOnVoice = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        automaticPowerOffEnabled = defaults.object(
            forKey: PreferenceKey.automaticPowerOffEnabled
        ) as? Bool ?? true
        transport.onStatusChange = { [weak self] status in
            self?.handleTransportStatus(status)
        }
        transport.onData = { [weak self] data in
            self?.handleIncomingData(data)
        }
    }

    func start() {
        transport.connect()
    }

    func stop() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        transport.disconnect()
    }

    func toggleConnection() {
        if isConnected {
            transport.disconnect()
        } else {
            transport.connect()
        }
    }

    func refreshState() {
        guard isConnected else {
            return
        }
        enqueue([Opcode.batteryGet, 0x00])
        enqueue([Opcode.ambientGet, 0x02])
        enqueue([Opcode.systemGet, SystemSetting.speakToChat])
        enqueue([Opcode.speakConfigGet, SystemSetting.speakToChat])
        enqueue([Opcode.systemGet, SystemSetting.pauseWhenTakenOff])
        enqueue([Opcode.systemGet, SystemSetting.automaticPowerOff])
        queryTouchSensor()
    }

    func setNoiseCancelling(_ enabled: Bool) {
        guard isConnected else { return }
        ambientSoundEnabled = enabled
        noiseCancelling = enabled
        if enabled {
            ambientLevel = 0
            focusOnVoice = false
        }
        sendAmbientSetting()
        publishStateChange()
    }

    func setAmbientSoundEnabled(_ enabled: Bool) {
        guard isConnected else { return }
        ambientSoundEnabled = enabled
        noiseCancelling = enabled && (ambientLevel ?? 0) == 0
        sendAmbientSetting()
        publishStateChange()
    }

    func setAmbientLevel(_ value: Int) {
        guard isConnected else { return }
        let level = min(max(value, 0), 20)
        ambientLevel = level
        ambientSoundEnabled = true
        noiseCancelling = level == 0
        if level <= 1 {
            focusOnVoice = false
        }
        sendAmbientSetting()
        publishStateChange()
    }

    func setFocusOnVoice(_ enabled: Bool) {
        guard isConnected, (ambientLevel ?? 0) > 1 else { return }
        focusOnVoice = enabled
        sendAmbientSetting()
        publishStateChange()
    }

    func setSpeakToChat(_ enabled: Bool) {
        guard isConnected else { return }
        speakToChatEnabled = enabled
        enqueue([Opcode.systemSet, SystemSetting.speakToChat, 0x01, enabled ? 0x01 : 0x00])
        publishStateChange()
    }

    func setSpeakToChatTimeout(_ timeout: XM4SpeakToChatTimeout) {
        guard isConnected else { return }
        speakToChatTimeout = timeout
        enqueue([
            Opcode.speakConfigSet,
            SystemSetting.speakToChat,
            0x00,
            speakSensitivity,
            speakFocusOnVoice ? 0x01 : 0x00,
            UInt8(timeout.rawValue),
        ])
        publishStateChange()
    }

    func setPauseWhenTakenOff(_ enabled: Bool) {
        guard isConnected else { return }
        pauseWhenTakenOff = enabled
        enqueue([Opcode.systemSet, SystemSetting.pauseWhenTakenOff, 0x00, enabled ? 0x01 : 0x00])
        publishStateChange()
    }

    func setAutomaticPowerOff(_ enabled: Bool) {
        automaticPowerOffEnabled = enabled
        defaults.set(enabled, forKey: PreferenceKey.automaticPowerOffEnabled)
        applyHeadphoneAutomaticPowerOff()
        publishStateChange()
    }

    func setTouchSensor(_ enabled: Bool) {
        guard isConnected, let touchPanelSlot, let touchPanelSettingType else { return }
        desiredTouchSensorState = enabled
        touchSensorEnabled = enabled
        touchSensorChangePending = true
        enqueue([
            Opcode.generalSettingSet,
            touchPanelSlot,
            touchPanelSettingType,
            enabled ? 0x01 : 0x00,
        ])
        publishStateChange()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.queryTouchSensor()
        }
    }

    private func handleTransportStatus(_ status: XM4BluetoothTransport.Status) {
        switch status {
        case .disconnected:
            resetProtocolState()
            clearHeadphoneState()
            connectionState = .disconnected
        case .connecting(let name):
            connectionState = .connecting(name)
        case .connected(let name):
            resetProtocolState()
            clearHeadphoneState()
            connectionState = .connected(name)
            awaitingInitialization = true
            enqueue([Opcode.initRequest, 0x00])
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self, self.awaitingInitialization else { return }
                HeadphoneLog.shared.event("init reply timeout; continuing with paced command queue")
                self.finishInitialization()
            }
        case .failed(let reason):
            resetProtocolState()
            clearHeadphoneState()
            connectionState = .failed(reason)
        }
        publishStateChange()
    }

    private func resetProtocolState() {
        parser.reset()
        outgoingSequence = 0
        pendingPayloads.removeAll()
        waitingForAcknowledgement = false
        expectedAcknowledgementSequence = nil
        acknowledgementGeneration &+= 1
        awaitingInitialization = false
        initialQueriesSent = false
        touchPanelSlot = nil
        touchPanelSettingType = nil
        desiredTouchSensorState = nil
        noiseSettingType = 0x02
        ambientSettingType = 0x01
        speakSensitivity = 0x00
        speakFocusOnVoice = false
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func clearHeadphoneState() {
        batteryLevel = nil
        noiseCancelling = nil
        ambientSoundEnabled = nil
        ambientLevel = nil
        focusOnVoice = nil
        speakToChatEnabled = nil
        speakToChatTimeout = nil
        pauseWhenTakenOff = nil
        touchSensorEnabled = nil
        touchSensorChangePending = false
    }

    private func finishInitialization() {
        guard !initialQueriesSent else { return }
        awaitingInitialization = false
        initialQueriesSent = true

        for slot in [UInt8(0xD1), UInt8(0xD2), UInt8(0xD3)] {
            enqueue([Opcode.generalSettingGetCapability, slot, 0x00])
        }
        applyHeadphoneAutomaticPowerOff()
        refreshState()

        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshState()
            }
        }
    }

    private func enqueue(_ payload: [UInt8]) {
        guard isConnected else { return }
        pendingPayloads.append(payload)
        sendNextPayloadIfPossible()
    }

    private func sendNextPayloadIfPossible() {
        guard isConnected, !waitingForAcknowledgement, !pendingPayloads.isEmpty else {
            return
        }
        let payload = pendingPayloads.removeFirst()
        let sequence = outgoingSequence
        let expectedAcknowledgementSequence = sequence ^ 1
        waitingForAcknowledgement = true
        self.expectedAcknowledgementSequence = expectedAcknowledgementSequence
        acknowledgementGeneration &+= 1
        let generation = acknowledgementGeneration
        HeadphoneLog.shared.payload("TX", payload)
        transport.send(SonyFraming.encode(SonyPacket(
            dataType: SonyDataType.command,
            sequence: sequence,
            payload: payload
        )))

        // XM4 firmware does not consistently emit a standalone ACK for every
        // command. Continue with the next sequence after a short pacing delay
        // so one missing ACK cannot block every later read and write.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self,
                  self.isConnected,
                  self.waitingForAcknowledgement,
                  self.acknowledgementGeneration == generation,
                  self.expectedAcknowledgementSequence == expectedAcknowledgementSequence else {
                return
            }
            HeadphoneLog.shared.event(
                "ACK timeout; advancing sequence to \(expectedAcknowledgementSequence)"
            )
            self.outgoingSequence = expectedAcknowledgementSequence
            self.waitingForAcknowledgement = false
            self.expectedAcknowledgementSequence = nil
            self.sendNextPayloadIfPossible()
        }
    }

    private func handleIncomingData(_ data: Data) {
        for packet in parser.feed(data) {
            if packet.dataType == SonyDataType.acknowledgement {
                guard !waitingForAcknowledgement || packet.sequence == expectedAcknowledgementSequence else {
                    HeadphoneLog.shared.event(
                        "ignored late ACK seq=\(packet.sequence) expected=\(expectedAcknowledgementSequence.map { String($0) } ?? "none")"
                    )
                    continue
                }
                HeadphoneLog.shared.event("RX ACK seq=\(packet.sequence)")
                outgoingSequence = packet.sequence
                waitingForAcknowledgement = false
                expectedAcknowledgementSequence = nil
                acknowledgementGeneration &+= 1
                sendNextPayloadIfPossible()
                continue
            }

            if packet.dataType == SonyDataType.command || packet.dataType == SonyDataType.commandNo2 {
                let acknowledgementSequence = UInt8(1) - (packet.sequence & 1)
                transport.send(SonyFraming.encode(SonyPacket(
                    dataType: SonyDataType.acknowledgement,
                    sequence: acknowledgementSequence,
                    payload: []
                )))
                HeadphoneLog.shared.payload("RX", packet.payload)
                interpret(packet.payload)
            }
        }
    }

    private func interpret(_ payload: [UInt8]) {
        guard let opcode = payload.first else { return }
        if awaitingInitialization {
            if opcode == Opcode.initReply {
                HeadphoneLog.shared.event("protocol init reply confirmed")
            }
            finishInitialization()
        }

        switch opcode {
        case Opcode.generalSettingReturnCapability:
            parseGeneralSettingCapability(payload)
        case Opcode.batteryReturn, Opcode.batteryNotify:
            if payload.count >= 4, payload[1] == 0x00, payload[2] <= 100 {
                batteryLevel = Int(payload[2])
            }
        case Opcode.ambientReturn, Opcode.ambientNotify:
            parseAmbientSound(payload)
        case Opcode.generalSettingReturn, Opcode.generalSettingNotify:
            parseGeneralSettingState(payload, isReturn: opcode == Opcode.generalSettingReturn)
        case Opcode.systemReturn, Opcode.systemNotify:
            parseSystemState(payload)
        case Opcode.speakConfigReturn, Opcode.speakConfigNotify:
            parseSpeakToChatConfig(payload)
        default:
            break
        }
        publishStateChange()
    }

    private func parseGeneralSettingCapability(_ payload: [UInt8]) {
        guard payload.count >= 6 else { return }
        let slot = payload[1]
        let nameFormat = payload[2]
        let nameLength = Int(payload[3])
        let nameEnd = 4 + nameLength
        guard payload.count > nameEnd else { return }
        let name = String(bytes: payload[4..<nameEnd], encoding: .ascii) ?? ""
        let descriptionLength = Int(payload[nameEnd])
        let settingTypeIndex = nameEnd + 1 + descriptionLength
        guard payload.count > settingTypeIndex else { return }
        let settingType = payload[settingTypeIndex]
        HeadphoneLog.shared.event(
            "general setting slot=0x\(String(format: "%02X", slot)) name=\(name) type=\(settingType)"
        )

        guard nameFormat == 0x02,
              name == "TOUCH_PANEL_SETTING",
              settingType == 0x01 || settingType == 0x02 else {
            return
        }
        touchPanelSlot = slot
        touchPanelSettingType = settingType
        queryTouchSensor()
    }

    private func parseGeneralSettingState(_ payload: [UInt8], isReturn: Bool) {
        guard payload.count == 4,
              payload[1] == touchPanelSlot,
              payload[3] == 0x00 || payload[3] == 0x01 else {
            return
        }
        let enabled = payload[3] == 0x01
        if touchSensorChangePending, let desiredTouchSensorState {
            if enabled == desiredTouchSensorState {
                touchSensorEnabled = enabled
                touchSensorChangePending = false
                self.desiredTouchSensorState = nil
            } else if isReturn {
                touchSensorEnabled = enabled
                touchSensorChangePending = false
                self.desiredTouchSensorState = nil
            }
            return
        }
        touchSensorEnabled = enabled
    }

    private func parseAmbientSound(_ payload: [UInt8]) {
        guard payload.count == 8, payload[1] == 0x02 else { return }
        let effect = payload[2]
        noiseSettingType = payload[3]
        let mode = payload[4]
        ambientSettingType = payload[5]
        let voiceFocus = payload[6] == 0x01
        let reportedLevel = Int(payload[7])

        guard effect == 0x00 || effect == 0x01 || effect == 0x11 else { return }
        let enabled = effect != 0x00
        ambientSoundEnabled = enabled
        focusOnVoice = enabled ? voiceFocus : false
        if mode == 0x02 {
            ambientLevel = 0
        } else if mode == 0x01 {
            ambientLevel = 1
        } else {
            ambientLevel = min(max(reportedLevel, 2), 20)
        }
        noiseCancelling = enabled && mode == 0x02
    }

    private func parseSystemState(_ payload: [UInt8]) {
        guard payload.count >= 4 else { return }
        switch payload[1] {
        case SystemSetting.automaticPowerOff:
            guard payload.count == 5,
                  payload[2] == 0x01,
                  payload[4] == 0x00,
                  payload[3] == 0x10 || payload[3] == 0x11 else { return }
            automaticPowerOffEnabled = payload[3] == 0x10
            defaults.set(
                automaticPowerOffEnabled,
                forKey: PreferenceKey.automaticPowerOffEnabled
            )
        case SystemSetting.speakToChat:
            guard payload[3] == 0x00 || payload[3] == 0x01 else { return }
            speakToChatEnabled = payload[3] == 0x01
        case SystemSetting.pauseWhenTakenOff:
            guard payload[3] == 0x00 || payload[3] == 0x01 else { return }
            pauseWhenTakenOff = payload[3] == 0x01
        default:
            break
        }
    }

    private func applyHeadphoneAutomaticPowerOff() {
        guard isConnected else { return }
        enqueue([
            Opcode.systemSet,
            SystemSetting.automaticPowerOff,
            0x01,
            automaticPowerOffEnabled ? 0x10 : 0x11,
            0x00,
        ])
        HeadphoneLog.shared.event(
            "headphone auto power off when removed: \(automaticPowerOffEnabled ? "enabled" : "disabled")"
        )
    }

    private func parseSpeakToChatConfig(_ payload: [UInt8]) {
        guard payload.count == 6,
              payload[1] == SystemSetting.speakToChat,
              let timeout = XM4SpeakToChatTimeout(rawValue: Int(payload[5])) else {
            return
        }
        speakSensitivity = payload[3]
        speakFocusOnVoice = payload[4] == 0x01
        speakToChatTimeout = timeout
    }

    private func sendAmbientSetting() {
        guard isConnected else { return }
        let enabled = ambientSoundEnabled ?? false
        let level = min(max(ambientLevel ?? 0, 0), 20)
        let mode: UInt8
        let transmittedLevel: UInt8
        if level == 0 {
            mode = 0x02
            transmittedLevel = 0x00
        } else if level == 1 {
            mode = 0x01
            transmittedLevel = 0x00
        } else {
            mode = 0x00
            transmittedLevel = UInt8(level)
        }
        enqueue([
            Opcode.ambientSet,
            0x02,
            enabled ? 0x11 : 0x00,
            noiseSettingType,
            mode,
            ambientSettingType,
            focusOnVoice == true ? 0x01 : 0x00,
            transmittedLevel,
        ])
    }

    private func queryTouchSensor() {
        guard let touchPanelSlot else { return }
        enqueue([Opcode.generalSettingGet, touchPanelSlot])
    }

    private func publishStateChange() {
        onStateChange?()
    }
}
