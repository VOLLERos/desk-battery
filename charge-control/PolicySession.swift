import Foundation
import Darwin

protocol RenewableHeatLease: HeatBackend {
    func renewIfDue() throws
}
func policyLoop(parent: pid_t, path: String, exclusive: () -> Bool,
                sample: () -> (Double?, Bool?, Bool?), thermal: RenewableHeatLease,
                exitLease: RenewableHeatLease, interval: DispatchTimeInterval = .seconds(2)) -> Int32 {
    guard parent > 1, var policy = GuardPolicy.access(path: path) else { return 1 }
    let stopped = DispatchSemaphore(value: 0)
    let signals = [SIGTERM, SIGINT, SIGHUP].map { sig -> DispatchSourceSignal in
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
        source.setEventHandler { stopped.signal() }
        source.resume()
        return source
    }
    defer { for source in signals { source.cancel() } }
    let heat = HeatControl(backend: thermal)
    var rc: Int32 = 0
    var misses = 0, failures = 0
    var leaseDeadline: ContinuousClock.Instant?
    while getppid() == parent && exclusive() {
        if let current = GuardPolicy.access(path: path) {
            policy = current
            misses = 0
        } else {
            misses += 1
            emit(["event": "policy-read-failed", "consecutive": misses], error: true)
            if misses >= 3 { rc = 1; break }
        }
        let (temperature, plugged, charging) = sample()
        let now = Int64(Date().timeIntervalSince1970)
        if leaseDeadline == nil, policy.holdAfterQuit(at: now) {
            leaseDeadline = .now + .seconds(policy.holdUntil - now)
        }
        do {
            if policy.holdAfterQuit(at: now), let deadline = leaseDeadline, .now < deadline, plugged == true {
                if case .recoveryFailed(let why) = heat.stop() { throw AssistantFailure(detail: why) }
                try exitLease.hold()
                try exitLease.renewIfDue()
            } else {
                try exitLease.releaseOwnedHold()
                let state = heat.update(enable: policy.thermal, threshold: Double(policy.threshold),
                    temperature: temperature, pluggedIn: plugged, charging: charging,
                    now: ProcessInfo.processInfo.systemUptime)
                switch state {
                case .requestFailed(let why), .recoveryFailed(let why): throw AssistantFailure(detail: why)
                default: try thermal.renewIfDue()
                }
            }
            failures = 0
        } catch {
            failures += 1
            emit(["event": "policy-lease-error", "reason": error.localizedDescription, "consecutive": failures], error: true)
            if failures >= 3 { rc = 1; break }
        }
        if stopped.wait(timeout: .now() + interval) == .success { break }
    }
    if case .recoveryFailed = heat.stop() { rc = 1 }
    do { try exitLease.releaseOwnedHold() } catch { rc = 1 }
    emit(["event": "policy-finished", "code": rc])
    return rc
}
