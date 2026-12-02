import Foundation

/// Calls must affect only this app's temporary heat hold, preserving the user's charge limit.
/// releaseOwnedHold is safe at startup, after a partially failed hold and when acquiring new holds is unavailable.
/// It never prompts for new permissions; an absent owned hold is a successful no-op.
protocol HeatBackend: AnyObject {
    var unavailableReason: String? { get }
    func hold() throws
    func releaseOwnedHold() throws
}

enum HeatStatus: Equatable {
    case unavailable(String), off, waitingForPower, waitingForTemperature, ready
    case requested(charging: Bool?), cooling, recoveryFailed(String), requestFailed(String)

    var text: String {
        switch self {
        case .unavailable(let why): return "自动温控不可用 · " + why
        case .off: return "自动温控已关闭"
        case .waitingForPower: return "自动温控等待接电"
        case .waitingForTemperature: return "缺少有效温度读数，温控暂停"
        case .ready: return "自动温控待命"
        case .requested(charging: true): return "已请求停充 · 硬件仍在充电"
        case .requested(charging: false): return "已请求停充 · 硬件当前未充电"
        case .requested(charging: nil): return "已请求停充 · 等待硬件读数"
        case .cooling: return "已解除温控暂停 · 五分钟观察中"
        case .recoveryFailed(let why): return "清理温控暂停失败 · " + why
        case .requestFailed(let why): return "请求停充失败 · " + why
        }
    }
}

final class HeatControl {
    private enum Phase { case recover, ready, held(nextCheck: TimeInterval), cooling(until: TimeInterval) }
    private let backend: HeatBackend?
    private var phase = Phase.recover
    private var retryAt: TimeInterval = 0
    private var failure: HeatStatus?
    static let interval: TimeInterval = 300
    var unavailableReason: String? {
        guard let backend else { return "底层停充接口尚待实机验证" }
        return backend.unavailableReason
    }
    init(backend: HeatBackend?) { self.backend = backend }

    func update(enable: Bool, threshold: Double, temperature: Double?, pluggedIn: Bool?,
                charging: Bool?, now: TimeInterval) -> HeatStatus {
        guard let backend else { return .unavailable("底层停充接口尚待实机验证") }
        if let failure, now < retryAt { return failure }
        if case .recover = phase, let error = release(now: now) { return error }
        self.failure = nil
        if let why = backend.unavailableReason {
            if case .held = phase, let error = release(now: now) { return error }
            phase = .ready
            return .unavailable(why)
        }

        let idle: HeatStatus?
        if !enable { idle = .off }
        else if pluggedIn != true { idle = .waitingForPower }
        else if temperature?.isFinite != true || !threshold.isFinite { idle = .waitingForTemperature }
        else { idle = nil }
        if let idle {
            if case .held = phase, let error = release(now: now) { return error }
            phase = .ready
            return idle
        }
        guard let temperature else { return .waitingForTemperature }

        switch phase {
        case .held(let nextCheck):
            if now >= nextCheck {
                if temperature < threshold {
                    if let error = release(now: now) { return error }
                    phase = .cooling(until: now + Self.interval)
                    return .cooling
                }
                phase = .held(nextCheck: now + Self.interval)
            }
            return .requested(charging: charging)
        case .cooling(let until) where now < until:
            return .cooling
        default:
            phase = .ready
            guard temperature >= threshold else { return .ready }
            do {
                try backend.hold()
                phase = .held(nextCheck: now + Self.interval)
                // The existing hardware sample precedes this request.
                return .requested(charging: nil)
            } catch {
                let detail = error.localizedDescription
                // A failed response may follow a partially applied write.
                if let cleanupError = release(now: now) { return cleanupError }
                let issue = HeatStatus.requestFailed(detail)
                failure = issue
                retryAt = now + 30
                return issue
            }
        }
    }

    @discardableResult
    func stop(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> HeatStatus {
        guard backend != nil else { return .off }
        if let error = release(now: now) { return error }
        return .off
    }

    private func release(now: TimeInterval) -> HeatStatus? {
        do {
            try backend?.releaseOwnedHold()
            phase = .ready
            failure = nil
            retryAt = 0
            return nil
        } catch {
            phase = .recover
            let problem = HeatStatus.recoveryFailed(error.localizedDescription)
            failure = problem
            retryAt = now + 30
            return problem
        }
    }
}
