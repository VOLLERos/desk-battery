import Foundation
import Darwin

struct AssistantFailure: LocalizedError {
    let detail: String
    var errorDescription: String? { detail }
}

struct ControlRequest: Codable {
    let method: String
    let route: String
    let body: String?
}
struct ControlReply: Codable {
    var payload: Data?
    var error: String?
}

// One bounded JSON message in each direction. The writer half-closes to delimit it.
enum ControlSocket {
    static let helperLabel: String = {
        if let env = ProcessInfo.processInfo.environment["DESK_BATTERY_HELPER_LABEL"], !env.isEmpty {
            return env
        }
        if let configured = Bundle.main.object(forInfoDictionaryKey: "DeskBatteryHelperLabel") as? String, !configured.isEmpty {
            return configured
        }
        let parent = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent()
        if parent.deletingLastPathComponent().path == "/Library/PrivilegedHelperTools", !parent.lastPathComponent.isEmpty {
            return parent.lastPathComponent
        }
        return "app.deskbattery.battery-control"
    }()
    static let base = "/Library/PrivilegedHelperTools/" + helperLabel
    static let endpoint = base + "/client/control.sock"

    static func address<T>(_ path: String, _ call: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
        var addr = sockaddr_un()
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            throw AssistantFailure(detail: "助手 socket 路径过长")
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes.map { UInt8(bitPattern: $0) }) }
        return withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { call($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
    static func configure(_ fd: Int32) throws {
        var yes: Int32 = 1
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes))) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0
        else { throw POSIXError(.EIO) }
    }
    static func write(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: sent), bytes.count - sent)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw POSIXError(.EPIPE) }
                sent += n
            }
        }
        guard shutdown(fd, SHUT_WR) == 0 else { throw POSIXError(.EPIPE) }
    }
    static func read(from fd: Int32, limit: Int) throws -> Data {
        var result = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = ContinuousClock.now + .seconds(6)
        while ContinuousClock.now < deadline {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n == 0 { return result }
            if n < 0 && errno == EINTR { continue }
            guard n > 0, n <= limit - result.count else { throw POSIXError(.EBADMSG) }
            result.append(contentsOf: buffer.prefix(n))
        }
        throw POSIXError(.ETIMEDOUT)
    }
    static func request(_ request: ControlRequest, path: String, serverUID: uid_t) throws -> Data {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EMFILE) }
        defer { close(fd) }
        try configure(fd)
        guard try address(path, { connect(fd, $0, $1) }) == 0 else {
            throw AssistantFailure(detail: "助手通信失败，请检查是否已启动")
        }
        var uid = uid_t.max, gid = gid_t.max
        guard getpeereid(fd, &uid, &gid) == 0, uid == serverUID else { throw POSIXError(.EACCES) }
        var decision: UInt8 = 0
        guard Darwin.read(fd, &decision, 1) == 1 else { throw AssistantFailure(detail: "助手通信失败：身份校验中断") }
        guard decision == 1 else { throw AssistantFailure(detail: "客户端身份验证失败") }
        try write(JSONEncoder().encode(request), to: fd)
        let reply = try JSONDecoder().decode(ControlReply.self, from: read(from: fd, limit: 256 * 1024))
        if let payload = reply.payload, reply.error == nil { return payload }
        throw AssistantFailure(detail: reply.error ?? "助手没有返回有效结果")
    }
}
