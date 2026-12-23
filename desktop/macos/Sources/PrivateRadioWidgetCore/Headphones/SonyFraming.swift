import Foundation

public enum SonyDataType {
    public static let acknowledgement: UInt8 = 0x01
    public static let command: UInt8 = 0x0C
    public static let commandNo2: UInt8 = 0x0E
}

public struct SonyPacket: Equatable, Sendable {
    public let dataType: UInt8
    public let sequence: UInt8
    public let payload: [UInt8]

    public init(dataType: UInt8, sequence: UInt8, payload: [UInt8]) {
        self.dataType = dataType
        self.sequence = sequence
        self.payload = payload
    }
}

public enum SonyFraming {
    public static let startMarker: UInt8 = 0x3E
    public static let endMarker: UInt8 = 0x3C
    public static let escapeByte: UInt8 = 0x3D
    public static let escapeMask: UInt8 = 0xEF

    public static func encode(_ packet: SonyPacket) -> Data {
        var body: [UInt8] = [packet.dataType, packet.sequence]
        let length = UInt32(packet.payload.count)
        body.append(UInt8((length >> 24) & 0xFF))
        body.append(UInt8((length >> 16) & 0xFF))
        body.append(UInt8((length >> 8) & 0xFF))
        body.append(UInt8(length & 0xFF))
        body.append(contentsOf: packet.payload)
        body.append(body.reduce(UInt8(0)) { $0 &+ $1 })

        var result: [UInt8] = [startMarker]
        for byte in body {
            if byte == startMarker || byte == endMarker || byte == escapeByte {
                result.append(escapeByte)
                result.append(byte & escapeMask)
            } else {
                result.append(byte)
            }
        }
        result.append(endMarker)
        return Data(result)
    }
}

public final class SonyFrameParser: @unchecked Sendable {
    private enum State {
        case waitingForStart
        case readingBody
    }

    private var state: State = .waitingForStart
    private var buffer: [UInt8] = []
    private var escapeNext = false

    public init() {}

    public func reset() {
        state = .waitingForStart
        buffer.removeAll(keepingCapacity: true)
        escapeNext = false
    }

    public func feed(_ data: Data) -> [SonyPacket] {
        var packets: [SonyPacket] = []
        for byte in data {
            switch state {
            case .waitingForStart:
                if byte == SonyFraming.startMarker {
                    state = .readingBody
                    buffer.removeAll(keepingCapacity: true)
                    escapeNext = false
                }
            case .readingBody:
                if byte == SonyFraming.endMarker {
                    if let packet = decodeBody(buffer) {
                        packets.append(packet)
                    }
                    state = .waitingForStart
                } else if escapeNext {
                    buffer.append(byte | ~SonyFraming.escapeMask)
                    escapeNext = false
                } else if byte == SonyFraming.escapeByte {
                    escapeNext = true
                } else if byte == SonyFraming.startMarker {
                    buffer.removeAll(keepingCapacity: true)
                    escapeNext = false
                } else {
                    buffer.append(byte)
                }
            }
        }
        return packets
    }

    private func decodeBody(_ body: [UInt8]) -> SonyPacket? {
        guard body.count >= 7 else {
            return nil
        }
        let length = (UInt32(body[2]) << 24)
            | (UInt32(body[3]) << 16)
            | (UInt32(body[4]) << 8)
            | UInt32(body[5])
        guard body.count == 7 + Int(length) else {
            return nil
        }
        let payload = Array(body[6..<(6 + Int(length))])
        let checksum = body[6 + Int(length)]
        let expectedChecksum = body.prefix(6 + Int(length)).reduce(UInt8(0)) { $0 &+ $1 }
        guard checksum == expectedChecksum else {
            return nil
        }
        return SonyPacket(dataType: body[0], sequence: body[1], payload: payload)
    }
}
