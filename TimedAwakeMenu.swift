import AppKit
import IOKit.ps
import IOKit.pwr_mgt

final class TimedAwakeMenu: NSObject {
    static let shared = TimedAwakeMenu()
    private let clock = ContinuousClock()
    private let choices = [20, 30, 60, 120]
    private var deadline: ContinuousClock.Instant?
    private var assertion: IOPMAssertionID?
    private var expiryTimer: Timer?
    private var powerSource: CFRunLoopSource?
    private var lastError: String?

    private override init() {
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(checkSession),
            name: NSWorkspace.didWakeNotification, object: nil)
        let context = Unmanaged.passUnretained(self).toOpaque()
        powerSource = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<TimedAwakeMenu>.fromOpaque(context).takeUnretainedValue().checkSession()
        }, context)?.takeRetainedValue()
        if let powerSource { CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .commonModes) }
    }

    private var onAC: Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPSACPowerValue
    }

    @objc private func checkSession() {
        guard let deadline else { return }
        let defaults = UserDefaults.standard
        let battery = Battery.read()
        let low = battery?.percent.map { $0 <= defaults.integer(forKey:"manualSleepFloor") } ?? false
        if clock.now >= deadline || (!onAC && defaults.bool(forKey:"allowSleepOnUnplug")) || (low && (battery?.netBatteryWatts ?? 0) < 0) { stop() }
    }

    @discardableResult
    func start(minutes: Int) -> Bool {
        guard choices.contains(minutes), onAC else {
            stop()
            lastError = "请接入电源后开启"
            return false
        }
        var next: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithDescription(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            "Battery Monitor - timed idle sleep prevention" as CFString, nil, nil, nil,
            Double(minutes * 60), kIOPMAssertionTimeoutActionRelease as CFString, &next)
        guard result == kIOReturnSuccess else {
            lastError = "系统未能启用限时防自动睡眠"
            return false
        }
        stop()
        assertion = next
        deadline = clock.now.advanced(by: .seconds(minutes * 60))
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.checkSession() }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        expiryTimer = timer
        return true
    }

    @objc func stop() {
        expiryTimer?.invalidate()
        expiryTimer = nil
        if let assertion { IOPMAssertionRelease(assertion) }
        assertion = nil
        deadline = nil
        lastError = nil
    }

    func makeMenuItem() -> NSMenuItem {
        checkSession()
        var title = "限时防自动睡眠"
        if let deadline {
            let seconds = clock.now.duration(to: deadline).components.seconds
            title += " · 剩余 \(max(1, (seconds + 59) / 60)) 分钟"
        }
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        let connected = onAC
        if let message = lastError ?? (!connected ? "接入电源后可用" : nil) {
            let hint = NSMenuItem(title: message, action: nil, keyEquivalent: "")
            hint.isEnabled = false
            submenu.addItem(hint)
        }
        for minutes in choices {
            let item = NSMenuItem(title: "\(minutes) 分钟", action: #selector(selectTime(_:)), keyEquivalent: "")
            item.target = self
            item.tag = minutes
            item.isEnabled = connected
            submenu.addItem(item)
        }
        submenu.addItem(.separator())
        let cancel = NSMenuItem(title: "结束限时防睡眠", action: #selector(stop), keyEquivalent: "")
        cancel.target = self
        cancel.isEnabled = assertion != nil
        submenu.addItem(cancel)
        parent.submenu = submenu
        return parent
    }

    @objc private func selectTime(_ sender: NSMenuItem) { start(minutes: sender.tag) }
}
