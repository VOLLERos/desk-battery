import Darwin
import Foundation
import IOKit.pwr_mgt

private func sessionError(_ message: String) -> NSError {
    NSError(domain: "ChargeHold", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

final class SessionHeatBackend: HeatBackend {
    private var owned = Set<IOPMAssertionID>()
    private var renewAt: ContinuousClock.Instant?
    let unavailableReason: String? = nil
    var active: Bool { !owned.isEmpty }

    func hold() throws {
        guard owned.isEmpty else { return }
        guard assertionStatus()?.intValue == 0 else { throw sessionError("无法确认独占停充请求。") }
        try acquire()
    }

    private func acquire() throws {
        var id: IOPMAssertionID = 0
        let rc = IOPMAssertionCreateWithDescription(inhibit as CFString, "电池管家 · 前台温控会话" as CFString,
            nil, nil, nil, 25, kIOPMAssertionTimeoutActionRelease as CFString, &id)
        guard rc == kIOReturnSuccess else { throw sessionError(String(format: "停充请求被拒绝：0x%08x", rc)) }
        owned.insert(id)
        renewAt = .now + .seconds(10)
        emit(["event": "lease", "assertionID": id, "leaseSeconds": 25, "hardwareVerified": false])
    }

    func renewIfDue() throws {
        guard let renewAt, .now >= renewAt else { return }
        let previous = owned
        // Acquire before releasing so renewal does not temporarily re-enable charging.
        try acquire()
        try release(previous)
    }

    private func release(_ ids: Set<IOPMAssertionID>) throws {
        var errorCode: IOReturn?
        for id in ids {
            let rc = IOPMAssertionRelease(id)
            if rc == kIOReturnSuccess || rc == kIOReturnNotFound {
                owned.remove(id)
            } else {
                errorCode = rc
            }
            emit(["event": "lease-release", "assertionID": id, "releaseIOReturn": String(format: "0x%08x", rc)])
        }
        if let errorCode { throw sessionError(String(format: "解除停充请求失败：0x%08x", errorCode)) }
    }

    func releaseOwnedHold() throws {
        renewAt = nil
        try release(owned)
    }
}

func originalControllerIsAbsent() -> Bool {
    ControllerConflict.absent()
}

/// The parent owns the write end of stdin. Only complete heartbeat lines refresh the deadline.
private struct SessionInput {
    private var buffer = Data()
    var hasHeartbeat = false
    var requestedNormal = false
    var expires = ContinuousClock.now + .seconds(10)

    mutating func pollOwner(_ owner: pid_t, testMode: Bool) -> String? {
        if getppid() != owner { return "parent-exit" }
        if .now >= expires { return "heartbeat-timeout" }
        var fd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        let rc = poll(&fd, 1, 150)
        if rc < 0 { return errno == EINTR ? nil : "stdin-error" }
        if rc == 0 { return nil }
        if fd.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 { return "stdin-closed" }
        if fd.revents & Int16(POLLIN) != 0 {
            var bytes = [UInt8](repeating: 0, count: 64)
            let count = read(STDIN_FILENO, &bytes, bytes.count)
            if count <= 0 { return count < 0 && errno == EINTR ? nil : "stdin-closed" }
            buffer.append(contentsOf: bytes.prefix(count))
            guard buffer.count <= 128 else { return "invalid-input" }
            while let newline = buffer.firstIndex(of: 10) {
                let command = String(decoding: buffer[..<newline], as: UTF8.self)
                buffer.removeSubrange(...newline)
                switch command {
                case "ping": hasHeartbeat = true; expires = .now + .seconds(10)
                case "normal" where testMode: requestedNormal = true
                case "disable", "stop": return "disabled"
                default: return "invalid-input"
                }
            }
        }
        return nil
    }
}

func runThermalSession(args: [String]) -> Int32 {
    guard let durationText = args.first, let seconds = Int(durationText), (1...3600).contains(seconds) else {
        fail("thermal-session <1–3600秒> [--test-threshold <20–45°C>]", code: 64)
    }
    var threshold: Double
    if args.count == 1 { threshold = 36 }
    else if args.count == 3, args[1] == "--test-threshold", let value = Double(args[2]),
            value.isFinite, (20...45).contains(value) { threshold = value }
    else { fail("验证模式必须显式给出 --test-threshold 20–45；常规模式使用 36°C。", code: 64) }
    guard getuid() == 0 && geteuid() == 0 else { fail("需要调用者事先取得管理员授权。", code: 77) }
    let owner = getppid()
    var info = stat()
    guard owner > 1, fstat(STDIN_FILENO, &info) == 0,
          info.st_mode & S_IFMT == S_IFIFO || info.st_mode & S_IFMT == S_IFSOCK else {
        fail("需要由调用者持有输入管道或套接字。", code: 1)
    }
    guard originalControllerIsAbsent() else { fail("检测到 AlDente，或无法核实竞争控制器状态。", code: 1) }

    let stopSignal = DispatchSemaphore(value: 0)
    let signalQueue = DispatchQueue(label: "local.battery.thermal.signals")
    let signals = [SIGTERM, SIGINT, SIGHUP].map { number -> DispatchSourceSignal in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: signalQueue)
        source.setEventHandler { stopSignal.signal() }
        source.resume()
        return source
    }
    defer { for source in signals { source.cancel() } }
    let backend = SessionHeatBackend()
    let control = HeatControl(backend: backend)
    let deadline = ContinuousClock.now + .seconds(seconds)
    var nextSample = ContinuousClock.now
    var heartbeat = SessionInput()
    let testMode = args.count == 3
    var reason = "deadline"
    var failed = false
    emit(["event": "session-ready", "thresholdCelsius": threshold, "effectiveThreshold": threshold,
          "holdRequested": false, "testMode": testMode,
          "maxSeconds": seconds, "heartbeatTimeoutSeconds": 10, "hardwareVerified": false])

    session: while .now < deadline {
        if stopSignal.wait(timeout: .now()) == .success { reason = "signal"; break }
        if let end = heartbeat.pollOwner(owner, testMode: testMode) { reason = end; break }
        if heartbeat.requestedNormal {
            threshold = 36
            heartbeat.requestedNormal = false
            emit(["event": "normal", "effectiveThreshold": threshold, "holdRequested": backend.active])
        }
        guard .now < deadline, .now < heartbeat.expires, heartbeat.hasHeartbeat, .now >= nextSample else { continue }
        nextSample = .now + .seconds(2)
        guard originalControllerIsAbsent() else { reason = "competing-controller"; break }
        let battery = Battery.read()
        let state = control.update(enable: true, threshold: threshold, temperature: battery?.celsius,
            pluggedIn: battery?.pluggedIn, charging: battery?.charging, now: ProcessInfo.processInfo.systemUptime)
        var sample: [String: Any] = ["event": "sample", "state": state.text, "ownsRequest": backend.active,
                                     "holdRequested": backend.active, "effectiveThreshold": threshold, "hardwareVerified": false]
        if let battery, let data = try? JSONEncoder().encode(battery),
           var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let raw = Battery.devices("AppleSmartBattery").first {
                for (key, field) in [("Amperage", "amperageMA"), ("InstantAmperage", "instantAmperageMA")] {
                    // The kernel may expose a two's-complement value as an unsigned NSNumber.
                    if let number = raw[key] as? NSNumber {
                        let milliamp = Int32(truncatingIfNeeded: number.int64Value)
                        if (-30000...30000).contains(milliamp) { object[field] = milliamp }
                    }
                }
            }
            sample["battery"] = object
        }
        emit(sample)
        switch state {
        case .requestFailed, .recoveryFailed, .unavailable: reason = "controller-error"; failed = true; break session
        case .waitingForPower: reason = "power-lost"; break session
        case .waitingForTemperature: reason = "temperature-lost"; break session
        default: break
        }
        do { try backend.renewIfDue() }
        catch { reason = error.localizedDescription; failed = true; break }
    }
    let final = control.stop()
    emit(["event": "session-finished", "reason": reason, "state": final.text, "ownsRequest": backend.active,
          "holdRequested": backend.active, "effectiveThreshold": threshold])
    return failed || backend.active ? 1 : 0
}
