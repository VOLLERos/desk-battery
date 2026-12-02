import Foundation

private enum Fault: Error { case injected }
private final class FakeBackend: HeatBackend {
    var unavailableReason: String?
    var holds = 0
    var releases = 0
    var ownedHold = false
    var failRelease = false
    var failHoldAfterWrite = false
    func hold() throws {
        holds += 1
        ownedHold = true
        if failHoldAfterWrite { throw Fault.injected }
    }
    func releaseOwnedHold() throws {
        releases += 1
        if failRelease { throw Fault.injected }
        ownedHold = false
    }
}
@main struct HeatCheck {
    static func main() {
        let b = FakeBackend()
        let c = HeatControl(backend: b)
        func tick(_ t: Double, _ temp: Double? = 36, _ ac: Bool? = true, _ charging: Bool? = true,
                  enable: Bool = true) -> HeatStatus {
            c.update(enable: enable, threshold: 36, temperature: temp, pluggedIn: ac, charging: charging, now: t)
        }
        b.ownedHold = true
        precondition(tick(0, 35) == .ready && !b.ownedHold && b.releases == 1)
        precondition(tick(1) == .requested(charging: nil) && b.holds == 1)
        precondition(tick(2) == .requested(charging: true))
        precondition(tick(3, 35, true, false) == .requested(charging: false))
        precondition(tick(301, 36) == .requested(charging: true))
        precondition(tick(600, 34) == .requested(charging: true))
        precondition(tick(601, 34) == .cooling && !b.ownedHold)
        precondition(tick(900, 37) == .cooling && b.holds == 1)
        precondition(tick(901, 37) == .requested(charging: nil) && b.holds == 2)
        precondition(tick(903, nil) == .waitingForTemperature && !b.ownedHold)
        precondition(tick(904) == .requested(charging: nil))
        precondition(tick(905, 37, false) == .waitingForPower && !b.ownedHold)
        precondition(tick(906) == .requested(charging: nil))
        precondition(tick(907, enable: false) == .off && !b.ownedHold)
        _ = tick(907.5)
        b.unavailableReason = "断开"
        precondition(tick(908) == .unavailable("断开") && !b.ownedHold)
        b.unavailableReason = nil
        b.failHoldAfterWrite = true
        guard case .requestFailed = tick(909) else { fatalError("missing request failure") }
        precondition(!b.ownedHold)
        let count = b.holds
        _ = tick(920)
        precondition(b.holds == count)
        b.failHoldAfterWrite = false
        precondition(tick(940) == .requested(charging: nil))
        b.failRelease = true
        guard case .recoveryFailed = tick(941, nil) else { fatalError("missing release failure") }
        b.failRelease = false
        precondition(tick(972, nil) == .waitingForTemperature && !b.ownedHold)
        _ = tick(974)
        precondition(c.stop(now: 975) == .off && !b.ownedHold)
        let absent = HeatControl(backend: nil)
        guard case .unavailable = absent.update(enable: true, threshold: 36, temperature: 38,
            pluggedIn: true, charging: true, now: 0) else { fatalError("missing unavailable status") }
        print("通过：启动清理、36°C 达温、硬件反馈、两段五分钟计时、断电、丢温、禁用、接口失联、失败恢复、退出")
    }
}
