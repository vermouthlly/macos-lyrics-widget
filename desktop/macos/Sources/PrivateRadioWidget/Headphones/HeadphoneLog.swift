import Foundation

@MainActor
final class HeadphoneLog {
    static let shared = HeadphoneLog()

    private let fileURL: URL
    private let formatter: DateFormatter

    private init() {
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/PrivateRadioWidget", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("headphones.log")
        formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        write("session started")
    }

    func event(_ message: String) {
        write(message)
    }

    func payload(_ direction: String, _ payload: [UInt8]) {
        let value = payload.map { String(format: "%02X", $0) }.joined(separator: " ")
        write("\(direction) payload=[\(value)]")
    }

    private func write(_ message: String) {
        let line = "\(formatter.string(from: Date())) \(message)\n"
        guard let data = line.data(using: .utf8) else {
            return
        }
        if FileManager.default.fileExists(atPath: fileURL.path),
           let handle = try? FileHandle(forWritingTo: fileURL) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: fileURL)
        }
    }
}
