import Foundation
import Darwin

public struct WidgetConfiguration: Equatable {
    public let projectRoot: URL
    public let logDirectory: URL

    public static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        currentDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        bundleURL: URL? = Bundle.main.bundleURL,
        fileManager: FileManager = .default
    ) -> WidgetConfiguration {
        let home = environment["HOME"].flatMap { value -> URL? in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : URL(fileURLWithPath: trimmed)
        } ?? fileManager.homeDirectoryForCurrentUser

        let rootValue = environment["PRIVATE_RADIO_ROOT"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let projectRoot: URL
        if let rootValue, !rootValue.isEmpty {
            projectRoot = URL(fileURLWithPath: rootValue)
        } else if let bundleURL, WidgetService.hasBundledExecutables(in: bundleURL, fileManager: fileManager) {
            projectRoot = applicationSupportRoot(home: home)
        } else if let bundleURL, let inferredRoot = inferredDevelopmentRoot(from: bundleURL, fileManager: fileManager) {
            projectRoot = inferredRoot
        } else {
            projectRoot = currentDirectory
        }

        return WidgetConfiguration(
            projectRoot: projectRoot.standardizedFileURL,
            logDirectory: home
                .appendingPathComponent("Library")
                .appendingPathComponent("Logs")
                .appendingPathComponent("PrivateRadioWidget")
                .standardizedFileURL
        )
    }

    public static func applicationSupportRoot(home: URL) -> URL {
        home
            .appendingPathComponent("Library")
            .appendingPathComponent("Application Support")
            .appendingPathComponent("PrivateRadioWidget")
            .standardizedFileURL
    }

    public func prepareBundledDataIfNeeded(
        bundleURL: URL? = Bundle.main.bundleURL,
        fileManager: FileManager = .default
    ) {
        guard let bundleURL, WidgetService.hasBundledExecutables(in: bundleURL, fileManager: fileManager) else {
            return
        }
        let bundledRoot = WidgetService.bundledResourceRoot(bundleURL: bundleURL)
        try? fileManager.createDirectory(at: projectRoot, withIntermediateDirectories: true)

        for folder in ["input", "snapshot", "lyrics-cache"] {
            let source = bundledRoot.appendingPathComponent(folder)
            let target = projectRoot.appendingPathComponent(folder)
            try? fileManager.createDirectory(at: target, withIntermediateDirectories: true)

            guard fileManager.fileExists(atPath: source.path) else { continue }
            let existing = (try? fileManager.contentsOfDirectory(atPath: target.path)) ?? []
            guard existing.isEmpty else { continue }

            let items = (try? fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)) ?? []
            for item in items {
                let destination = target.appendingPathComponent(item.lastPathComponent)
                try? fileManager.copyItem(at: item, to: destination)
            }
        }
    }

    private static func inferredDevelopmentRoot(from bundleURL: URL, fileManager: FileManager) -> URL? {
        guard bundleURL.pathExtension == "app" else {
            return nil
        }
        let candidate = bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .standardizedFileURL
        guard fileManager.fileExists(atPath: candidate.appendingPathComponent("go.mod").path) else {
            return nil
        }
        return candidate
    }
}

public enum WidgetServiceLifecycle: Equatable {
    case sharedWhenHealthy
    case ownedProcess
}

public struct WidgetService: Equatable {
    public let name: String
    public let workingDirectory: URL
    public let healthURL: URL
    public let executableURL: URL
    public let launchArguments: [String]
    public let lifecycle: WidgetServiceLifecycle

    public init(
        name: String,
        workingDirectory: URL,
        healthURL: URL,
        executableURL: URL,
        launchArguments: [String],
        lifecycle: WidgetServiceLifecycle
    ) {
        self.name = name
        self.workingDirectory = workingDirectory
        self.healthURL = healthURL
        self.executableURL = executableURL
        self.launchArguments = launchArguments
        self.lifecycle = lifecycle
    }

    public static func defaults(projectRoot: URL, bundleURL: URL? = Bundle.main.bundleURL) -> [WidgetService] {
        if let bundleURL, hasBundledExecutables(in: bundleURL) {
            return bundled(projectRoot: projectRoot, bundleURL: bundleURL)
        }
        return development(projectRoot: projectRoot)
    }

    public static func bundledResourceRoot(bundleURL: URL) -> URL {
        bundleURL
            .appendingPathComponent("Contents")
            .appendingPathComponent("Resources")
            .appendingPathComponent("PrivateRadioRoot")
    }

    public static func hasBundledExecutables(in bundleURL: URL, fileManager: FileManager = .default) -> Bool {
        let macOSURL = bundleURL
            .appendingPathComponent("Contents")
            .appendingPathComponent("MacOS")
        return fileManager.isExecutableFile(atPath: macOSURL.appendingPathComponent("private-radio-core").path)
            && fileManager.isExecutableFile(atPath: macOSURL.appendingPathComponent("private-radio-agent").path)
    }

    private static func development(projectRoot: URL) -> [WidgetService] {
        [
            WidgetService(
                name: "core",
                workingDirectory: projectRoot,
                healthURL: URL(string: "http://127.0.0.1:8080/v1/health")!,
                executableURL: URL(fileURLWithPath: "/usr/bin/env"),
                launchArguments: ["go", "run", "-ldflags=-linkmode=external", "./cmd/core"],
                lifecycle: .sharedWhenHealthy
            ),
            WidgetService(
                name: "agent",
                workingDirectory: projectRoot,
                healthURL: URL(string: "http://127.0.0.1:8787/v1/local/health")!,
                executableURL: URL(fileURLWithPath: "/usr/bin/env"),
                launchArguments: ["go", "run", "-ldflags=-linkmode=external", "./cmd/agent"],
                lifecycle: .sharedWhenHealthy
            )
        ]
    }

    private static func bundled(projectRoot: URL, bundleURL: URL) -> [WidgetService] {
        let macOSURL = bundleURL
            .appendingPathComponent("Contents")
            .appendingPathComponent("MacOS")
        return [
            WidgetService(
                name: "core",
                workingDirectory: projectRoot,
                healthURL: URL(string: "http://127.0.0.1:8080/v1/health")!,
                executableURL: macOSURL.appendingPathComponent("private-radio-core"),
                launchArguments: [],
                lifecycle: .ownedProcess
            ),
            WidgetService(
                name: "agent",
                workingDirectory: projectRoot,
                healthURL: URL(string: "http://127.0.0.1:8787/v1/local/health")!,
                executableURL: macOSURL.appendingPathComponent("private-radio-agent"),
                launchArguments: [],
                lifecycle: .ownedProcess
            )
        ]
    }
}

public enum WidgetWindowMetrics {
    public static let defaultWidth = 384
    public static let defaultHeight = 620
    public static let minWidth = 320
    public static let minHeight = 420
    public static let maxWidth = 720
    public static let maxHeight = 1_000
    public static let lyricsOnlyHeight = 128
    public static let lyricsOnlyMinHeight = 112
    public static let cornerRadius = 24
    public static let resizeCornerSize = 24
    public static let dragEverywhereEnabled = true
}

public struct WidgetWindowSize: Equatable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

public struct WidgetWindowOrigin: Equatable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public enum WidgetWindowSizePreference {
    public static let fullWidthKey = "PrivateRadioWidget.fullWindowWidth"
    public static let fullHeightKey = "PrivateRadioWidget.fullWindowHeight"

    public static func loadFullSize(defaults: UserDefaults = .standard) -> WidgetWindowSize {
        normalized(
            width: number(forKey: fullWidthKey, defaults: defaults)?.doubleValue,
            height: number(forKey: fullHeightKey, defaults: defaults)?.doubleValue
        )
    }

    public static func saveFullSize(width: Double, height: Double, defaults: UserDefaults = .standard) {
        let size = normalized(width: width, height: height)
        defaults.set(size.width, forKey: fullWidthKey)
        defaults.set(size.height, forKey: fullHeightKey)
    }

    public static func normalized(width: Double?, height: Double?) -> WidgetWindowSize {
        WidgetWindowSize(
            width: clampedInt(
                width,
                fallback: WidgetWindowMetrics.defaultWidth,
                minValue: WidgetWindowMetrics.minWidth,
                maxValue: WidgetWindowMetrics.maxWidth
            ),
            height: clampedInt(
                height,
                fallback: WidgetWindowMetrics.defaultHeight,
                minValue: WidgetWindowMetrics.minHeight,
                maxValue: WidgetWindowMetrics.maxHeight
            )
        )
    }

    public static func defaultTopRightOrigin(
        windowWidth: Double,
        windowHeight: Double,
        visibleMinX: Double,
        visibleMinY: Double,
        visibleWidth: Double,
        visibleHeight: Double
    ) -> WidgetWindowOrigin {
        WidgetWindowOrigin(
            x: visibleMinX + visibleWidth - windowWidth,
            y: visibleMinY + visibleHeight - windowHeight
        )
    }

    private static func clampedInt(_ value: Double?, fallback: Int, minValue: Int, maxValue: Int) -> Int {
        guard let value, value.isFinite else {
            return fallback
        }
        return min(max(Int(value.rounded()), minValue), maxValue)
    }

    private static func number(forKey key: String, defaults: UserDefaults) -> NSNumber? {
        defaults.object(forKey: key) as? NSNumber
    }
}

public enum WidgetWindowBehavior {
    public static let staysAboveNormalApps = true
    public static let joinsAllSpaces = true
    public static let supportsFullScreenAuxiliary = true
    public static let acceptsTextInputFocus = true
}

public enum WidgetWindowBridge {
    public static let fullModeName = "full"
    public static let lyricsOnlyModeName = "lyricsOnly"
}

public enum WidgetLyricsControl {
    public static let nudgeStepMilliseconds = 1_000
}

public enum WidgetStatusMenu {
    public static let systemSymbolName = "headphones"
    public static let toggleTitle = "show/hide"
}

public final class ServiceSupervisor: @unchecked Sendable {
    private let services: [WidgetService]
    private let logDirectory: URL
    private let fileManager: FileManager
    private let healthCheckTimeout: TimeInterval
    private let startupTimeout: TimeInterval
    private let prelaunchOwnedProcessCleanup: Bool
    private let stateLock = NSLock()
    private var launchedProcesses: [Process] = []
    private var logHandles: [FileHandle] = []

    public init(
        services: [WidgetService],
        logDirectory: URL,
        fileManager: FileManager = .default,
        healthCheckTimeout: TimeInterval = 0.8,
        startupTimeout: TimeInterval = 8,
        prelaunchOwnedProcessCleanup: Bool = true
    ) {
        self.services = services
        self.logDirectory = logDirectory
        self.fileManager = fileManager
        self.healthCheckTimeout = healthCheckTimeout
        self.startupTimeout = startupTimeout
        self.prelaunchOwnedProcessCleanup = prelaunchOwnedProcessCleanup
    }

    public func ensureServicesRunning() {
        for service in services {
            if service.lifecycle == .ownedProcess {
                cleanupExistingOwnedProcess(for: service)
            } else if isHealthy(service, timeout: healthCheckTimeout) {
                continue
            }
            do {
                try launch(service)
                _ = waitForHealthy(service, timeout: startupTimeout)
            } catch {
                writeLaunchFailure(error, for: service)
            }
        }
    }

    public func terminateLaunchedProcesses() {
        stateLock.lock()
        let processes = launchedProcesses
        let handles = logHandles
        launchedProcesses.removeAll()
        logHandles.removeAll()
        stateLock.unlock()

        for process in processes where process.isRunning {
            terminateProcess(process)
        }

        for handle in handles {
            try? handle.close()
        }
    }

    public func isHealthy(_ service: WidgetService, timeout: TimeInterval = 0.8) -> Bool {
        var request = URLRequest(url: service.healthURL)
        request.timeoutInterval = timeout

        let semaphore = DispatchSemaphore(value: 0)
        let result = LockedBool()
        URLSession.shared.dataTask(with: request) { _, response, _ in
            if let httpResponse = response as? HTTPURLResponse,
               (200..<300).contains(httpResponse.statusCode) {
                result.set(true)
            }
            semaphore.signal()
        }.resume()

        _ = semaphore.wait(timeout: .now() + timeout + 0.2)
        return result.value
    }

    private func waitForHealthy(_ service: WidgetService, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isHealthy(service) {
                return true
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return false
    }

    private func launch(_ service: WidgetService) throws {
        try fileManager.createDirectory(at: logDirectory, withIntermediateDirectories: true)

        let logURL = logDirectory.appendingPathComponent("\(service.name).log")
        if !fileManager.fileExists(atPath: logURL.path) {
            _ = fileManager.createFile(atPath: logURL.path, contents: nil)
        }
        let logHandle = try FileHandle(forWritingTo: logURL)
        try logHandle.seekToEnd()

        let process = Process()
        process.executableURL = service.executableURL
        process.arguments = service.launchArguments
        process.currentDirectoryURL = service.workingDirectory
        process.environment = launchEnvironment(for: service)
        process.standardOutput = logHandle
        process.standardError = logHandle

        try process.run()
        stateLock.lock()
        launchedProcesses.append(process)
        logHandles.append(logHandle)
        stateLock.unlock()
    }

    private func launchEnvironment(for service: WidgetService) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        guard service.lifecycle == .sharedWhenHealthy,
              service.launchArguments.first == "go" else {
            return environment
        }

        let defaultPaths = ["/usr/local/go/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        let currentPath = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        var pathParts = currentPath.split(separator: ":").map(String.init)
        for dir in defaultPaths where !pathParts.contains(dir) && fileManager.fileExists(atPath: dir) {
            pathParts.append(dir)
        }
        environment["PATH"] = pathParts.joined(separator: ":")

        if environment["DEVELOPER_DIR"] == nil,
           environment["SDKROOT"] == nil,
           fileManager.isExecutableFile(atPath: "/Library/Developer/CommandLineTools/usr/bin/clang"),
           fileManager.fileExists(atPath: "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk") {
            environment["DEVELOPER_DIR"] = "/Library/Developer/CommandLineTools"
        }
        return environment
    }

    private func cleanupExistingOwnedProcess(for service: WidgetService) {
        guard prelaunchOwnedProcessCleanup, service.lifecycle == .ownedProcess else {
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        process.arguments = ["-f", service.executableURL.path]
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
        }
        if let port = service.healthURL.port {
            killListeningProcesses(on: port)
        }
    }

    private func killListeningProcesses(on port: Int) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-tiTCP:\(port)", "-sTCP:LISTEN"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let output = String(data: data, encoding: .utf8) else {
            return
        }
        for line in output.split(whereSeparator: \.isNewline) {
            guard let pid = Int32(line.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                continue
            }
            kill(pid, SIGTERM)
        }
    }

    private func terminateProcess(_ process: Process) {
        process.terminate()
        waitForExit(process, timeout: 2)
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            waitForExit(process, timeout: 1)
        }
    }

    private func waitForExit(_ process: Process, timeout: TimeInterval) {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    private func writeLaunchFailure(_ error: Error, for service: WidgetService) {
        try? fileManager.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        let logURL = logDirectory.appendingPathComponent("\(service.name).log")
        let message = "[PrivateRadioWidget] failed to launch \(service.name): \(error)\n"
        if let data = message.data(using: .utf8) {
            if fileManager.fileExists(atPath: logURL.path),
               let handle = try? FileHandle(forWritingTo: logURL) {
                do {
                    _ = try handle.seekToEnd()
                    try handle.write(contentsOf: data)
                    try handle.close()
                } catch {
                    try? data.write(to: logURL)
                }
            } else {
                try? data.write(to: logURL)
            }
        }
    }
}

private final class LockedBool: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue = false

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func set(_ value: Bool) {
        lock.lock()
        storedValue = value
        lock.unlock()
    }
}
