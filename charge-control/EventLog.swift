import Foundation

func emit(_ object: [String: Any], error: Bool = false) {
    var fields = object
    fields["timestamp"] = ISO8601DateFormatter().string(from: Date())
    fields["monotonicSeconds"] = ProcessInfo.processInfo.systemUptime
    guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) else { return }
    let handle = error ? FileHandle.standardError : FileHandle.standardOutput
    handle.write(data + Data([10]))
}
