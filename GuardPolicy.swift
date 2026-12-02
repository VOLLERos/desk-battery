import Foundation
import Darwin

struct GuardSettings: Codable {
    let thermal: Bool
    let threshold: Int
    let afterQuit: Bool
    let automaticDischarge: Bool
}

// Private fixed-size record shared only by the broker and policy worker.
struct GuardPolicy: Codable, Equatable {
    static var path: String { ControlSocket.base + "/ipc/guard-policy" }
    var thermal = false
    var threshold = 36
    var afterQuit = false
    var holdUntil: Int64 = 0
    var automaticDischarge = false

    func holdAfterQuit(at seconds: Int64) -> Bool {
        afterQuit && holdUntil > seconds && holdUntil <= seconds + 3600
    }

    private static func lock(_ fd: Int32, _ mode: Int32) -> Bool {
        for _ in 0..<30 {
            if flock(fd, mode | LOCK_NB) == 0 { return true }
            guard errno == EWOULDBLOCK || errno == EINTR else { return false }
            usleep(10_000)
        }
        return false
    }

    static func access(path: String = path, change: ((inout GuardPolicy) -> Void)? = nil) -> GuardPolicy? {
        let fd = open(path, (change == nil ? O_RDONLY : O_RDWR) | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == 16,
              lock(fd, change == nil ? LOCK_SH : LOCK_EX) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 16)
        guard pread(fd, &bytes, 16, 0) == 16, bytes[0] == 1, bytes[1] <= 1, bytes[2] <= 1, bytes[4] <= 1,
              (25...45).contains(bytes[3]) else { return nil }
        let timestamp = bytes[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        var policy = GuardPolicy(thermal: bytes[1] == 1, threshold: Int(bytes[3]), afterQuit: bytes[2] == 1,
                                 holdUntil: Int64(bitPattern: timestamp), automaticDischarge: bytes[4] == 1)
        if let change {
            change(&policy)
            guard (25...45).contains(policy.threshold) else { return nil }
            bytes[1] = policy.thermal ? 1 : 0
            bytes[2] = policy.afterQuit ? 1 : 0
            bytes[3] = UInt8(policy.threshold)
            bytes[4] = policy.automaticDischarge ? 1 : 0
            for index in 0..<8 { bytes[15-index] = UInt8(truncatingIfNeeded: policy.holdUntil >> (8 * index)) }
            guard pwrite(fd, bytes, 16, 0) == 16 else { return nil }
        }
        return policy
    }
}
