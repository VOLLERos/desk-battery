import Foundation

// A registered Mach service can activate its helper even with the AlDente UI closed.
enum ControllerConflict {
    static let helper = "com.apphousekitchen.aldente-pro-setapp.helper"
    private static func status(_ path: String, _ arguments: [String]) -> Int32? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        return p.terminationReason == .exit ? p.terminationStatus : nil
    }
    static func absent() -> Bool {
        guard !FileManager.default.fileExists(atPath: "/var/run/batt.sock"),
              status("/bin/launchctl", ["print", "system/" + helper]) == 113,
              status("/usr/bin/pgrep", ["-x", "AlDente"]) == 1 else { return false }
        return status("/usr/bin/pgrep", ["-f", "^/Library/PrivilegedHelperTools/com[.]apphousekitchen[.]aldente-pro-setapp[.]helper( |$)"]) == 1
    }
}
