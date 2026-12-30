import Foundation

enum AppRelaunchError: Error, Equatable {
    case notAppBundle
    case launchFailed
}

enum AppRelauncher {
    static func resolvedAppBundleURL(from bundleURL: URL = Bundle.main.bundleURL) -> URL? {
        let standardized = bundleURL.standardizedFileURL
        guard standardized.pathExtension.lowercased() == "app" else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { return nil }
        return standardized
    }

    static func relaunchArguments(waitingForPID pid: Int32, bundleURL: URL) -> [String] {
        // Wait for the current PID to finish shutting down before opening a fresh app instance.
        let script = """
        pid="$1"
        app="$2"
        i=0
        while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 200 ]; do
          sleep 0.05
          i=$((i + 1))
        done
        /usr/bin/open -n "$app"
        """
        return ["-c", script, "miholens-relaunch", String(pid), bundleURL.path]
    }

    static func scheduleRelaunch(
        of bundleURL: URL,
        waitingForPID pid: Int32 = ProcessInfo.processInfo.processIdentifier) throws
    {
        guard let validURL = self.resolvedAppBundleURL(from: bundleURL) else {
            throw AppRelaunchError.notAppBundle
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = self.relaunchArguments(waitingForPID: pid, bundleURL: validURL)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw AppRelaunchError.launchFailed
        }
    }
}
