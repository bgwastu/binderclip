import AppKit
import Foundation

/// Launches the user's installed `scrcpy` binary without invoking a shell or bundling adb.
final class ScrcpyLauncher {
    struct LaunchResult: Equatable {
        let launched: Bool
        let reason: String?
    }

    private let queue = DispatchQueue(label: "net.wastu.binderclip.scrcpy", qos: .userInitiated)
    private let fileManager: FileManager
    private let defaults: UserDefaults
    private var activeProcess: Process?

    init(fileManager: FileManager = .default, defaults: UserDefaults = AppProfile.current.defaults) {
        self.fileManager = fileManager
        self.defaults = defaults
    }

    var isAvailable: Bool {
        resolveBinary(named: "scrcpy", overrideKey: "scrcpy-path") != nil &&
            resolveBinary(named: "adb", overrideKey: "adb-path") != nil
    }

    func open(
        peerHost: String?,
        appName: String,
        packageName: String?,
        completion: @escaping (LaunchResult) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let result = self.launchSync(peerHost: peerHost, appName: appName, packageName: packageName)
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Pure argument builder tested without spawning external binaries.
    static func buildArguments(
        serial: String?,
        fallbackHost: String?,
        appName: String,
        packageName: String?
    ) -> [String] {
        var args: [String] = []
        if let serial, !serial.isEmpty {
            args.append("--serial=\(serial)")
        } else if let fallbackHost, !fallbackHost.isEmpty, fallbackHost != "unknown", fallbackHost != "bluetooth" {
            args.append("--tcpip=\(fallbackHost):5555")
        }
        let cleanTitle = String(appName.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(64))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty {
            args.append("--window-title=\(cleanTitle)")
        }
        args.append("--no-terminal-title")
        if let packageName, NotificationLimits.isValidPackageName(packageName) {
            args.append("--start-app=\(packageName)")
        }
        return args
    }

    private func launchSync(peerHost: String?, appName: String, packageName: String?) -> LaunchResult {
        if let existing = activeProcess, existing.isRunning {
            activate(pid: existing.processIdentifier)
            return LaunchResult(launched: true, reason: nil)
        }
        guard let scrcpyPath = resolveBinary(named: "scrcpy", overrideKey: "scrcpy-path") else {
            return LaunchResult(launched: false, reason: "scrcpy_missing")
        }
        guard let adbPath = resolveBinary(named: "adb", overrideKey: "adb-path") else {
            return LaunchResult(launched: false, reason: "adb_missing")
        }

        let cleanHost = peerHost?.trimmingCharacters(in: .whitespacesAndNewlines)
            .takeIfValidHost()
        let connectedSerial = findConnectedSerial(adbPath: adbPath, preferredHost: cleanHost)
        let args = Self.buildArguments(
            serial: connectedSerial,
            fallbackHost: cleanHost,
            appName: appName,
            packageName: packageName
        )

        let process = Process()
        process.executableURL = URL(fileURLWithPath: scrcpyPath)
        process.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["ADB"] = adbPath
        let extraPath = searchDirectories().joined(separator: ":")
        env["PATH"] = [extraPath, env["PATH"]].compactMap { $0 }.joined(separator: ":")
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            activeProcess = process
            process.terminationHandler = { [weak self, weak process] _ in
                self?.queue.async {
                    if self?.activeProcess === process { self?.activeProcess = nil }
                }
            }
            focusWhenWindowAppears(process: process)
            DiagnosticLog.shared.info("Launched scrcpy")
            return LaunchResult(launched: true, reason: nil)
        } catch {
            DiagnosticLog.shared.warning("Failed to launch scrcpy")
            return LaunchResult(launched: false, reason: "launch_failed")
        }
    }

    private func focusWhenWindowAppears(process: Process) {
        let pid = process.processIdentifier
        let deadline = Date().addingTimeInterval(10)
        func poll() {
            guard process.isRunning, Date() < deadline else { return }
            if hasOnScreenWindow(pid: pid) {
                activate(pid: pid)
                return
            }
            queue.asyncAfter(deadline: .now() + 0.15) { poll() }
        }
        queue.asyncAfter(deadline: .now() + 0.25) { poll() }
    }

    private func hasOnScreenWindow(pid: pid_t) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        return list.contains { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid }
    }

    private func activate(pid: pid_t) {
        DispatchQueue.main.async {
            guard let app = NSRunningApplication(processIdentifier: pid) else { return }
            if #available(macOS 14.0, *) {
                NSApp.yieldActivation(to: app)
            }
            app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        }
    }

    private func findConnectedSerial(adbPath: String, preferredHost: String?) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: adbPath)
        process.arguments = ["devices"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(decoding: data, as: UTF8.self)
            let serials = output.split(separator: "\n").compactMap { line -> String? in
                let parts = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
                guard parts.count >= 2, parts[1] == "device" else { return nil }
                return String(parts[0])
            }
            if let preferredHost, let match = serials.first(where: { $0.hasPrefix(preferredHost + ":") }) {
                return match
            }
            if serials.count == 1 { return serials.first }
            return nil
        } catch {
            return nil
        }
    }

    private func resolveBinary(named name: String, overrideKey: String) -> String? {
        if let custom = defaults.string(forKey: overrideKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty, fileManager.isExecutableFile(atPath: custom) {
            return custom
        }
        let pathDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        for dir in pathDirs + searchDirectories() {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(name).path
            if fileManager.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private func searchDirectories() -> [String] {
        let home = fileManager.homeDirectoryForCurrentUser.path
        return [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.local/share/mise/shims",
            "\(home)/.local/share/mise/installs/android-sdk/latest/platform-tools",
        ]
    }
}

private extension String {
    func takeIfValidHost() -> String? {
        guard !isEmpty, self != "unknown", self != "bluetooth" else { return nil }
        let allowed = CharacterSet(charactersIn: "0123456789abcdefABCDEF.:")
        guard unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return self
    }
}
