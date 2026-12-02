import AppKit

struct AssistantCapabilities: Decodable {
    let chargingControl, adapterControl, magSafeLED, calibration, sleepHooks: Bool
    let chargeControlMode: String
    let supportedLimits: [Int]?
}
struct AssistantConfig: Decodable {
    let limit: Int
    let lowerLimitDelta: Int?
    let controlMagSafeLED: String?
    let disableChargingPreSleep: Bool?
    let calibrationDischargeThreshold, calibrationHoldDurationMinutes: Int?
    let chargeOnceTarget: Int?
    let adapterDisableUntil: String?
}

struct CalibrationReading: Decodable {
    let phase: String
    let canCancel: Bool
    var label: String {
        ["Idle":"待命","DischargeToThreshold":"正在放电至校准电量","ChargeToFull":"正在充满",
         "HoldAfterFull":"正在保持满电","DischargeAfterHold":"正在放电至原上限",
         "RestoreAndFinish":"正在恢复设置","Error":"校准遇到错误"][phase] ?? phase
    }
}

enum AssistantAction {
    case limit(Int), full, cancelFull, discharge, restoreAdapter, calibrate, cancelCalibration
    case led(Bool), sleep(Bool), delta(Int)

    var request: (String, String, String?) {
        switch self {
        case .limit(let n): return ("PUT", "/limit", String(n))
        case .full: return ("POST", "/charge-once/full", nil)
        case .cancelFull: return ("POST", "/charge-once/cancel", nil)
        case .discharge: return ("PUT", "/adapter/disable", "\"20m\"")
        case .restoreAdapter: return ("PUT", "/adapter", "true")
        case .calibrate: return ("POST", "/calibration/start", nil)
        case .cancelCalibration: return ("POST", "/calibration/cancel", nil)
        case .led(let on): return ("PUT", "/magsafe-led", on ? "\"enabled\"" : "\"disabled\"")
        case .sleep(let on): return ("PUT", "/disable-charging-pre-sleep", String(on))
        case .delta(let n): return ("PUT", "/lower-limit-delta", String(n))
        }
    }
    func supported(_ caps: AssistantCapabilities, config: AssistantConfig) -> Bool {
        switch self {
        case .limit(let n): return caps.chargingControl && (50...100).contains(n) &&
            (n == 100 || (caps.supportedLimits ?? []).isEmpty || caps.supportedLimits?.contains(n) == true)
        case .full, .cancelFull: return caps.chargingControl
        case .discharge, .restoreAdapter: return caps.adapterControl
        case .calibrate, .cancelCalibration: return caps.calibration
        case .led: return caps.magSafeLED
        case .sleep: return caps.sleepHooks
        case .delta(let n): return caps.chargingControl && ["legacy","adapter","firmware"].contains(caps.chargeControlMode) &&
            (0...20).contains(n) && config.limit - n >= 10
        }
    }
}

// The root daemon owns every hardware write. This unprivileged client talks only over its local socket.
struct AssistantClient {
    static let live = AssistantClient(socket: ControlSocket.endpoint, competing: { !ControllerConflict.absent() })
    let socket: String
    let competing: () -> Bool
    var serverUID: uid_t = 0
    private static let writeLock = NSLock()
    static var installed: Bool { FileManager.default.fileExists(atPath: ControlSocket.base + "/batt") }

    func send(_ method: String, _ route: String, _ body: String? = nil) throws -> Data {
        try ControlSocket.request(ControlRequest(method: method, route: route, body: body), path: socket, serverUID: serverUID)
    }
    func policy() throws -> GuardPolicy {
        try JSONDecoder().decode(GuardPolicy.self, from: send("GET", "/policy"))
    }
    func savePolicy(_ update: (inout GuardPolicy) -> Void) throws -> GuardPolicy {
        var value = try policy()
        update(&value)
        // Deadlines are issued only by the server. Settings carry no lease fields.
        let settings = GuardSettings(thermal: value.thermal, threshold: value.threshold, afterQuit: value.afterQuit, automaticDischarge: value.automaticDischarge)
        let body = String(decoding: try JSONEncoder().encode(settings), as: UTF8.self)
        return try JSONDecoder().decode(GuardPolicy.self, from: send("PUT", "/policy", body))
    }
    func state() throws -> (AssistantCapabilities, AssistantConfig) {
        let decoder = JSONDecoder()
        return (try decoder.decode(AssistantCapabilities.self, from: send("GET","/compatibility")),
                try decoder.decode(AssistantConfig.self, from: send("GET","/config")))
    }
    func calibrationReading() throws -> CalibrationReading? {
        struct Response: Decodable { let calibration: CalibrationReading? }
        return try JSONDecoder().decode(Response.self, from: send("GET","/telemetry?power=0")).calibration
    }
    func apply(_ action: AssistantAction) throws -> AssistantConfig {
        guard Self.writeLock.try() else { throw AssistantFailure(detail: "另一项充电操作正在执行") }
        defer { Self.writeLock.unlock() }
        guard !competing() else { throw AssistantFailure(detail: "AlDente 正在控制电池") }
        let (caps, config) = try state()
        guard action.supported(caps, config: config) else { throw AssistantFailure(detail: "当前助手或固件不支持这项动作") }
        guard !competing() else { throw AssistantFailure(detail: "AlDente 已启动") }
        let (method, path, body) = action.request
        _ = try send(method, path, body)
        let after = try JSONDecoder().decode(AssistantConfig.self, from: send("GET","/config"))
        let matches: Bool
        switch action {
        case .limit(let n): matches = n == after.limit
        case .led(let on): matches = after.controlMagSafeLED == (on ? "enabled" : "disabled")
        case .sleep(let on): matches = after.disableChargingPreSleep == on
        case .delta(let n): matches = after.lowerLimitDelta == n
        case .discharge: matches = after.adapterDisableUntil != nil
        case .restoreAdapter: matches = after.adapterDisableUntil == nil
        case .cancelFull: matches = (after.chargeOnceTarget ?? 0) == 0
        case .full, .calibrate, .cancelCalibration: matches = true // The hardware phase can already have advanced.
        }
        guard matches else { throw AssistantFailure(detail: "助手读回的设置不一致，请核对当前状态") }
        return after
    }
}

enum DischargeDecision {
    case start, restore, wait
    static func next(automatic: Bool, percent: Int?, external: Bool?, limit: Int, owned: String?,
                     current: String?, topping: Bool) -> Self {
        guard let percent, !topping else { return .wait }
        if let owned, owned == current, percent <= limit { return .restore }
        if automatic, current == nil, external == true, percent > limit { return .start }
        return .wait
    }
}

final class ChargeAssistant: ObservableObject {
    static let shared = ChargeAssistant()
    @Published private(set) var caps: AssistantCapabilities?
    @Published private(set) var config: AssistantConfig?
    @Published private(set) var calibration: CalibrationReading?
    @Published private(set) var policy: GuardPolicy?
    func editPolicy(_ update: @escaping (inout GuardPolicy) -> Void) {
        guard !AssistantClient.live.competing(), caps != nil else { return }
        if let saved = try? AssistantClient.live.savePolicy(update) { policy = saved; message = "已保存试验设置，硬件效果待验证" }
        else { message = "保存失败，请核对助手安装与当前账号" }
    }
    @Published private(set) var busy = false
    @Published private(set) var message = "硬件控制需安装并启动助手"
    private var last = Date.distantPast
    private var reading = false
    private(set) var ownedDischargeDeadline: String?
    private var retryDischarge = Date.distantPast
    func maintain(_ battery: Battery?) {
        guard !reading, !busy, Date() >= retryDischarge, let config, allows(.discharge) else { return }
        switch DischargeDecision.next(automatic:policy?.automaticDischarge == true,
                                      percent:battery?.percent, external:battery?.pluggedIn, limit:config.limit,
                                      owned:ownedDischargeDeadline, current:config.adapterDisableUntil,
                                      topping:(config.chargeOnceTarget ?? 0) > 0) {
        case .start: perform(.discharge)
        case .restore: perform(.restoreAdapter)
        case .wait: break
        }
    }
    func allows(_ action: AssistantAction) -> Bool {
        guard !reading, !busy, let caps, let config else { return false }
        return action.supported(caps, config: config)
    }
    func refresh() {
        guard !busy, !reading, Date().timeIntervalSince(last) >= 12 else { return }
        last = Date()
        guard AssistantClient.installed else {
            if caps != nil { caps = nil; config = nil; policy = nil; calibration = nil }
            return
        }
        reading = true
        DispatchQueue.global(qos: .utility).async {
            let reply = Result { try AssistantClient.live.state() }
            let reading = (try? reply.get().0.calibration) == true ? try? AssistantClient.live.calibrationReading() : nil
            let policy = (try? reply.get()) == nil ? nil : try? AssistantClient.live.policy()
            DispatchQueue.main.async {
                self.reading = false
                switch reply {
                case .success(let state):
                    self.caps = state.0; self.config = state.1; self.policy = policy; self.calibration = reading
                    if self.message == "硬件控制需安装并启动助手" || self.message.hasPrefix("助手通信失败") { self.message = "助手已连接 · " + state.0.chargeControlMode }
                case .failure(let error): self.caps = nil; self.config = nil; self.message = error.localizedDescription
                }
            }
        }
    }
    func perform(_ action: AssistantAction) {
        guard !reading, allows(action) else { return }
        busy = true
        switch action {
        case .discharge, .restoreAdapter: retryDischarge = Date().addingTimeInterval(30)
        default: break
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let reply = Result { try AssistantClient.live.apply(action) }
            DispatchQueue.main.async {
                self.busy = false
                switch reply {
                case .success(let config):
                    self.config = config
                    if case .discharge = action {
                        self.ownedDischargeDeadline = config.adapterDisableUntil
                        self.retryDischarge = .distantPast
                    }
                    if case .restoreAdapter = action { self.ownedDischargeDeadline = nil }
                    self.message = "助手已接受请求 · 当前上限 \(config.limit)%"
                case .failure(let error): self.message = error.localizedDescription
                }
            }
        }
    }
}
