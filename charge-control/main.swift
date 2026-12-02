import Darwin
import Foundation
import IOKit.pwr_mgt

// Apple's open-source IOPMLibPrivate.h identifies this assertion and states
// that starting it requires root. Never request privileges on our caller's behalf.
let inhibit = "ChargeInhibit"

extension SessionHeatBackend: RenewableHeatLease {}

func runPolicySession() -> Int32 {
    guard getuid() == 0, geteuid() == 0 else { return 77 }
    return policyLoop(parent: getppid(), path: GuardPolicy.path, exclusive: ControllerConflict.absent,
                      sample: { let b = Battery.read(); return (b?.celsius, b?.pluggedIn, b?.charging) },
                      thermal: SessionHeatBackend(), exitLease: SessionHeatBackend())
}

func fail(_ message: String, code: Int32) -> Never {
    emit(["error": message], error: true)
    exit(code)
}

func assertionStatus() -> NSNumber? {
    var properties: Unmanaged<CFDictionary>?
    guard IOPMCopyAssertionsStatus(&properties) == kIOReturnSuccess,
          let dict = properties?.takeRetainedValue() as? [String: Any] else { return nil }
    return dict[inhibit] as? NSNumber
}

func emitStatus() {
    let status = assertionStatus()
    var result: [String: Any] = ["listed": status != nil, "effectiveUID": geteuid(), "requiresRoot": true,
                                 "mode": "readOnly", "maximumHoldSeconds": 90, "maximumSessionSeconds": 3600,
                                 "sessionThresholdCelsius": 36, "leaseSeconds": 25, "heartbeatTimeoutSeconds": 10]
    if let status { result["systemAssertionLevel"] = status }
    if let battery = Battery.read(), let encoded = try? JSONEncoder().encode(battery),
       let fields = try? JSONSerialization.jsonObject(with: encoded) { result["battery"] = fields }
    emit(result)
}

func hold(seconds: Int) -> Int32 {
    guard getuid() == 0, geteuid() == 0 else { fail("此操作要求显式管理员运行。未申请授权。", code: 77) }
    let owner = getppid()
    guard owner > 1 else { fail("需要存活的前台所有者。", code: 1) }
    var info = stat()
    guard fstat(STDIN_FILENO, &info) == 0,
          (info.st_mode & S_IFMT == S_IFIFO || info.st_mode & S_IFMT == S_IFSOCK || isatty(STDIN_FILENO) != 0)
    else { fail("需要由调用方持有的输入管道、套接字或终端。", code: 1) }
    var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
    guard poll(&input, 1, 0) == 0 else { fail("调用方输入已关闭或存在待处理输入。", code: 1) }
    guard Battery.read()?.pluggedIn == true else { fail("当前没有确认外接电源，已停止。", code: 1) }
    guard let level = assertionStatus(), level.intValue == 0 else {
        fail("读取不到系统停充请求，或已存在其他所有者的请求。", code: 1)
    }

    // Register before acquiring. A process crash also drops its own IOPM assertions.
    let finished = DispatchSemaphore(value: 0)
    let signalQueue = DispatchQueue(label: "local.battery-hold.signals")
    let signals = [SIGTERM, SIGINT, SIGHUP].map { sig -> DispatchSourceSignal in
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: signalQueue)
        source.setEventHandler { finished.signal() }
        source.resume()
        return source
    }
    defer { for source in signals { source.cancel() } }

    let deadline = DispatchTime.now() + .seconds(seconds)
    var id: IOPMAssertionID = 0
    let result = IOPMAssertionCreateWithDescription(inhibit as CFString, "电池管家 · 限时停充验证" as CFString,
        nil, nil, nil, TimeInterval(seconds), kIOPMAssertionTimeoutActionRelease as CFString, &id)
    guard result == kIOReturnSuccess else {
        fail(String(format: "系统拒绝停充请求（0x%08x）。", result), code: 1)
    }
    emit(["event": "acquired", "id": id, "seconds": seconds, "hardwareVerified": false])
    var reason = "deadline"
    while DispatchTime.now() < deadline {
        if finished.wait(timeout: .now()) == .success { reason = "signal"; break }
        if getppid() != owner { reason = "parent-exit"; break }
        input.revents = 0
        let state = poll(&input, 1, 200)
        if state < 0 && errno == EINTR { continue }
        if state < 0 || input.revents != 0 { reason = "input-closed-or-released"; break }
    }
    let released = IOPMAssertionRelease(id)
    // Kernel timeout may have released this ID before the final check; report rather than conceal it.
    emit(["event": "finished", "reason": reason, "releaseIOReturn": String(format: "0x%08x", released)])
    return released == kIOReturnSuccess || reason == "deadline" ? 0 : 1
}

let args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty || args == ["status"] || args == ["--status"] {
    emitStatus()
} else if args == ["check-exclusive"] {
    exit(ControllerConflict.absent() ? 0 : 75)
} else if args == ["broker"] {
    guard getuid() == 0, geteuid() == 0 else { exit(77) }
    do { try ControlBroker(base: ControlSocket.base, conflictFree: ControllerConflict.absent).serve(owner: getppid()) }
    catch { fail(error.localizedDescription, code: 1) }
} else if args == ["policy-session"] {
    exit(runPolicySession())
} else if args.first == "thermal-session" {
    exit(runThermalSession(args: Array(args.dropFirst())))
} else if args.first == "hold", args.count == 2, let duration = Int(args[1]), (1...90).contains(duration) {
    exit(hold(seconds: duration))
} else {
    fail("用法：charge-hold status 、charge-hold hold <1–90秒> 或 charge-hold thermal-session <1–3600秒>。", code: 64)
}
