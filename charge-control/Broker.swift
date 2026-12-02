import Foundation
import Security
import Darwin

// Pin the exact reviewed build as well as its signer. A local development key can sign other code.
struct ClientIdentity {
    let uid: uid_t
    let requirement: SecRequirement

    init(uid: uid_t, cdhash: String, identifier: String, teamID: String) throws {
        guard cdhash.utf8.count == 40, cdhash.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              !identifier.isEmpty,
              identifier.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }),
              teamID.utf8.count == 10,
              teamID.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) else {
            throw AssistantFailure(detail: "无效的客户端签名记录")
        }
        let rule = #"anchor apple generic and identifier ""# + identifier +
            #"" and certificate leaf[subject.OU] = ""# + teamID +
            #"" and cdhash H""# + cdhash + "\""
        var parsed: SecRequirement?
        guard SecRequirementCreateWithString(rule as CFString, [], &parsed) == errSecSuccess, let parsed else {
            throw AssistantFailure(detail: "客户端签名规则无效")
        }
        self.uid = uid
        self.requirement = parsed
    }

    func accepts(_ fd: Int32) -> Bool {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout.size(ofValue: token))
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0,
              size == MemoryLayout<audit_token_t>.size, token.val.1 == uid else { return false }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &code) == errSecSuccess,
              let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}

final class ControlBroker {
    let base: String
    let conflictFree: () -> Bool
    private var issuedQuitLease = false
    private var dischargeUntil: ContinuousClock.Instant?
    init(base: String, conflictFree: @escaping () -> Bool) {
        self.base = base
        self.conflictFree = conflictFree
    }
    private var policyPath: String { base + "/ipc/guard-policy" }

    private func allowed(_ request: ControlRequest) -> Bool {
        switch (request.method, request.route) {
        case ("GET", "/config"), ("GET", "/compatibility"), ("GET", "/telemetry?power=0"),
             ("POST", "/charge-once/full"), ("POST", "/charge-once/cancel"),
             ("POST", "/calibration/start"), ("POST", "/calibration/cancel"):
            return request.body == nil
        case ("PUT", "/limit"), ("PUT", "/lower-limit-delta"):
            guard let body = request.body, let n = Int(body), body == String(n) else { return false }
            return (request.route == "/limit" ? 50...100 : 0...20).contains(n)
        case ("PUT", "/adapter/disable"): return request.body == #""20m""#
        case ("PUT", "/adapter"): return request.body == "true"
        case ("PUT", "/magsafe-led"): return [#""enabled""#, #""disabled""#].contains(request.body)
        case ("PUT", "/disable-charging-pre-sleep"): return ["true", "false"].contains(request.body)
        default: return false
        }
    }

    func handle(_ r: ControlRequest) throws -> Data {
        let invalid = AssistantFailure(detail: "助手拒绝此操作或参数")
        if r.method != "GET", !conflictFree() { throw AssistantFailure(detail: "检测到竞争控制器，助手已停止写入") }
        let record: GuardPolicy?
        switch (r.method, r.route) {
        case ("GET", "/plans") where r.body == nil:
            return try storedPlans()
        case ("PUT", "/plans"):
            guard let body = r.body, body.utf8.count <= 32768 else { throw invalid }
            let update = try JSONDecoder().decode(PlanUpdate.self, from: Data(body.utf8))
            guard update.previousDigest == PlanUpdate.digest(try storedPlans()) else {
                throw AssistantFailure(detail: "计划已由另一实例更新，请重新读取")
            }
            let plans = update.plans
            guard plans.count <= 128, Set(plans.map(\.id)).count == plans.count,
                  plans.allSatisfy({ (0...23).contains($0.hour) && (0...59).contains($0.minute) &&
                      !$0.weekdays.isEmpty && $0.weekdays.isSubset(of: Set(1...7)) && [80,85,90,95,100].contains($0.percent) })
            else { throw invalid }
            let data = try JSONEncoder().encode(plans)
            try data.write(to: URL(fileURLWithPath: base + "/state/plans.json"), options: .atomic)
            return try JSONEncoder().encode(PlanUpdate.digest(data))
        case ("GET", "/policy") where r.body == nil:
            record = GuardPolicy.access(path: policyPath)
        case ("PUT", "/policy"):
            guard let body = r.body, let settings = try? JSONDecoder().decode(GuardSettings.self, from: Data(body.utf8)),
                  let fields = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
                  Set(fields.keys) == ["thermal", "threshold", "afterQuit", "automaticDischarge"],
                  (25...45).contains(settings.threshold) else { throw invalid }
            record = GuardPolicy.access(path: policyPath) {
                $0.thermal = settings.thermal
                $0.threshold = settings.threshold
                $0.afterQuit = settings.afterQuit
                $0.automaticDischarge = settings.automaticDischarge
                if !settings.afterQuit { $0.holdUntil = 0 }
            }
        case ("POST", "/policy/reopen") where r.body == nil:
            record = GuardPolicy.access(path: policyPath) { $0.holdUntil = 0 }
        case ("POST", "/policy/quit") where r.body == nil:
            guard !issuedQuitLease else { throw AssistantFailure(detail: "本次助手会话已使用退出停充期限") }
            record = GuardPolicy.access(path: policyPath) {
                if $0.afterQuit { $0.holdUntil = Int64(Date().timeIntervalSince1970) + 3600 }
            }
            if record?.afterQuit == true { issuedQuitLease = true }
        default:
            guard allowed(r) else { throw invalid }
            if r.route == "/adapter/disable" {
                guard dischargeUntil.map({ .now >= $0 }) ?? true else {
                    throw AssistantFailure(detail: "当前放电期限不可延长，请先恢复供电")
                }
                // Reserve before forwarding. Even a lost backend reply cannot extend this interval.
                dischargeUntil = .now + .seconds(1200)
            }
            // All routes, methods and body values were matched above. No caller-supplied URL or curl options.
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            var args = ["-q", "--noproxy", "*", "--silent", "--show-error", "--fail-with-body",
                        "--max-time", "3", "--max-filesize", "131072", "--unix-socket", base + "/ipc/control.sock", "-X", r.method]
            if let body = r.body { args += ["--data-binary", body] }
            p.arguments = args + ["http://localhost" + r.route]
            p.standardOutput = pipe
            p.standardError = pipe
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else {
                throw AssistantFailure(detail: "充电后端拒绝请求：" + String(decoding: data.prefix(256), as: UTF8.self))
            }
            if r.route == "/adapter" { dischargeUntil = nil }
            return data
        }
        guard let record else { throw AssistantFailure(detail: "助手无法读取或保存停充策略") }
        return try JSONEncoder().encode(record)
    }

    private func storedPlans() throws -> Data {
        let url = URL(fileURLWithPath: base + "/state/plans.json")
        do { return try Data(contentsOf: url) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return Data("[]".utf8)
        }
    }

    // The supervisor guarantees one broker in this root-owned directory.
    func serve(owner: pid_t) throws {
        guard let uid = uid_t(try setting("owner-uid")) else { throw POSIXError(.EINVAL) }
        let identity = try ClientIdentity(uid: uid,
                                          cdhash: setting("client-cdhash"),
                                          identifier: setting("client-identifier"),
                                          teamID: setting("client-team"))
        guard GuardPolicy.access(path: policyPath, change: { $0.holdUntil = 0 }) != nil else { throw POSIXError(.EIO) }
        let path = base + "/client/control.sock"
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EMFILE) }
        defer { close(fd) }
        try ControlSocket.configure(fd)
        _ = unlink(path)
        guard try ControlSocket.address(path, { bind(fd, $0, $1) }) == 0 else { throw POSIXError(.EADDRINUSE) }
        defer { unlink(path) }
        guard chmod(path, 0o666) == 0, listen(fd, 8) == 0 else { throw POSIXError(.EACCES) }
        let stopping = DispatchSemaphore(value: 0)
        let signals = [SIGTERM, SIGINT, SIGHUP].map { sig -> DispatchSourceSignal in
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            source.setEventHandler { stopping.signal() }
            source.resume()
            return source
        }
        defer { for source in signals { source.cancel() } }
        var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        while owner > 1 && getppid() == owner && stopping.wait(timeout: .now()) == .timedOut {
            let rc = poll(&ready, 1, 250)
            if rc == 0 || (rc < 0 && errno == EINTR) { continue }
            guard rc > 0 else { throw POSIXError(.EIO) }
            let peer = accept(fd, nil, nil)
            guard peer >= 0 else { continue }
            defer { close(peer) }
            try ControlSocket.configure(peer)
            var decision: UInt8 = identity.accepts(peer) ? 1 : 0
            guard Darwin.write(peer, &decision, 1) == 1, decision == 1 else { continue }
            let reply: ControlReply
            do {
                let bytes = try ControlSocket.read(from: peer, limit: 65536)
                let request = try JSONDecoder().decode(ControlRequest.self, from: bytes)
                guard getppid() == owner, stopping.wait(timeout: .now()) == .timedOut else { return }
                reply = ControlReply(payload: try handle(request))
            } catch { reply = ControlReply(error: error.localizedDescription) }
            try? ControlSocket.write(JSONEncoder().encode(reply), to: peer)
        }
    }
    private func setting(_ name: String) throws -> String {
        try String(contentsOfFile: base + "/state/" + name, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
