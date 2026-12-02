import AppKit
import SwiftUI
import UserNotifications
import IOKit.pwr_mgt

private enum DisplayMetric: String, CaseIterable {
    case percent = "电量"
    case temperature = "温度"
    case watts = "电池净功率"
    case cycles = "循环次数"
    case load = "系统负载"
    case input = "适配器输入"
    case volts = "电压", amps = "电流"
    case capacity = "最大容量"

    func text(for battery: Battery?) -> String {
        switch self {
        case .percent: return battery?.percent.map { "\($0)%" } ?? "—"
        case .temperature: return battery?.celsius.map { String(format: "%.1f °C", $0) } ?? "—"
        case .cycles: return battery?.cycles.map { "\($0) 次" } ?? "—"
        case .load: return battery?.systemWatts.map { String(format: "%.1f W", $0) } ?? "—"
        case .input: return battery?.inputWatts.map { String(format: "%.1f W", $0) } ?? "—"
        case .volts: return battery?.voltage.map { String(format: "%.2f V", $0) } ?? "—"
        case .amps: return battery?.currentAmps.map { String(format: "%+.2f A", $0) } ?? "—"
        case .capacity: return battery?.maximumMAh.map { "\($0) mAh" } ?? "—"
        case .watts: return battery?.netBatteryWatts.map { String(format: "%+.1f W", $0) } ?? "—"
        }
    }
}

private final class CompactBatteryPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "w" {
            orderOut(nil)
            return true
        }
        return super.performKeyEquivalent(with:event)
    }
}

final class Monitor: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let defaults = UserDefaults.standard
    private let sleepGuard = SleepGuard()
    private let menu = NSMenu()
    private let panel = NSPopover()
    private var compactWindow: NSPanel?
    private var panelVisible: Bool { panel.isShown || compactWindow?.isVisible == true }
    private let panelReadings = PanelReadings()
    var displayedLimit: Int? { panelReadings.originalLimit ?? panelReadings.verifiedLimit }
    private var status: NSStatusItem!
    private var timer: Timer?
    private let workspace = NSWorkspace.shared.notificationCenter
    private var latest: Battery?
    private var hot = false
    // The privileged laboratory probe is not a verified production heat backend.
    private let heat = HeatControl(backend: nil)
    private var heatStatus: HeatStatus = .off
    private var systemSleeping = false
    private let chargeMenu = ChargeMenu()
    private let schedules = ChargeSchedule()
    private var threshold: Int { defaults.integer(forKey: "temperature") }
    private var metric: DisplayMetric {
        defaults.string(forKey: "menuMetric").flatMap(DisplayMetric.init(rawValue:)) ?? .percent
    }
    private var target: Int {
        if defaults.bool(forKey:"sleepFollowsLimit") {
            if let managed = panelReadings.originalLimit ?? ChargeAssistant.shared.config?.limit { return managed }
            if let verified = defaults.object(forKey:"sessionChargeLimit") as? Int { return verified }
        }
        return defaults.integer(forKey:"sleepTarget")
    }

    static func setAppearance(_ value: String?) {
        switch value {
        case "浅色": NSApp.appearance = NSAppearance(named:.aqua)
        case "深色": NSApp.appearance = NSAppearance(named:.darkAqua)
        default: NSApp.appearance = nil
        }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        if AssistantClient.installed { _ = try? AssistantClient.live.send("POST", "/policy/reopen") }
        Self.setAppearance(defaults.string(forKey:"appearance"))
        NSApp.setActivationPolicy(defaults.bool(forKey:"showDock") ? .regular : .accessory)
        defaults.register(defaults: ["temperature": 36, "sleepTarget": 80, "sleepFollowsLimit":true, "refreshSeconds":5, "metricSpacing":6, "lowThreshold": 20, "manualSleepFloor":20, "allowSleepOnUnplug":true])
        UNUserNotificationCenter.current().delegate = LevelAlerts.shared
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        if let button = status.button {
            button.target = self
            button.action = #selector(statusClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        panel.behavior = .transient
        panel.animates = false
        let content = BatteryPopover(data: panelReadings,
            request: { [weak self] target in self?.chargeMenu.performRequest(target) },
            dashboard: { [weak self] in
                guard let self else { return }
                self.closePanel()
                BatteryDashboard.shared.show(monitor: self)
            }, details: { [weak self] in self?.closePanel(); PowerDetails.shared.show() },
            history: { [weak self] in self?.closePanel(); BatteryHistory.shared.show() })
        panel.contentViewController = NSHostingController(rootView: content)
        defaults.removeObject(forKey:"sessionChargeLimit")
        chargeMenu.stateChanged = { [weak self] percent, message, busy in
            if let percent { self?.defaults.set(percent, forKey:"sessionChargeLimit") }
            self?.panelReadings.chargeUpdate(percent, message: message, busy: busy)
        }
        chargeMenu.assistantRequest = { target in
            guard AssistantClient.installed else { return nil }
            return Result {
                let config = try target.map { try AssistantClient.live.apply(.limit($0)) } ?? AssistantClient.live.state().1
                return ChargeMenu.Reply(limitPercent: config.limit, changed: target == nil ? nil : true, source: "assistant")
            }
        }
        let protectedPlans = AssistantClient.installed
        if protectedPlans {
            var digest = ""
            schedules.protectedStore = (load: {
                let data = try AssistantClient.live.send("GET", "/plans")
                digest = PlanUpdate.digest(data)
                return data
            }, save: { data in
                let plans = try JSONDecoder().decode([ChargePlan].self, from: data)
                let update = PlanUpdate(previousDigest: digest, plans: plans)
                let body = String(decoding: try JSONEncoder().encode(update), as: UTF8.self)
                let result = try AssistantClient.live.send("PUT", "/plans", body)
                digest = try JSONDecoder().decode(String.self, from: result)
            })
        }
        schedules.hardwareTask = { plan in
            guard protectedPlans else { return AssistantClient.installed ? "跳过：重开电池管家以载入助手计划" : nil }
            guard AssistantClient.installed else { return "跳过：助手未安装" }
            let action: AssistantAction
            switch plan.operation {
            case .full: action = .full
            case .calibration: action = .calibrate
            case nil: action = .limit(plan.percent)
            }
            do {
                let config = try AssistantClient.live.apply(action)
                return "助手已接受 · 当前上限 \(config.limit)%"
            } catch { return "跳过：\(error.localizedDescription)" }
        }
        schedules.start()
        workspace.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        refresh()
        updateRefreshInterval()
        if defaults.bool(forKey: "showPopupOnLaunch") {
            DispatchQueue.main.async { [weak self] in self?.presentPanel(editing: false) }
        }
    }
    func updateRefreshInterval() {
        timer?.invalidate()
        let interval = max(2, min(20, defaults.integer(forKey:"refreshSeconds")))
        let updated = Timer(timeInterval:Double(interval), repeats:true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(updated,forMode:.common)
        timer = updated
    }

    func dashboardMenu() -> NSMenu {
        menuNeedsUpdate(menu)
        return menu
    }

    @objc private func statusClicked(_ sender: NSStatusBarButton) {
        if (NSApp.currentEvent?.type == .rightMouseUp && !defaults.bool(forKey:"menuRightClickPanel")) || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            closePanel()
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
            return
        }
        if panelVisible { closePanel(); return }
        presentPanel(editing: false)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        presentPanel(editing:false)
        return false
    }
    private func closePanel() {
        panel.performClose(nil)
        compactWindow?.orderOut(nil)
    }
    func showPanelEditor() { presentPanel(editing: true) }

    private func presentPanel(editing: Bool) {
        guard let sender = status.button else { return }
        panelReadings.editing = editing
        refresh()
        panelReadings.refresh(latest, heat: hot, visible: true)
        let available = sender.window?.screen?.visibleFrame.height ?? 819
        panel.contentSize = NSSize(width: 402, height: max(320, min(779, available - 28)))
        // Hidden status items can have a window below the screen. Anchor a normal compact
        // window to the top-right of the screen when Finder reopens the app in that state.
        let rect = sender.window?.convertToScreen(sender.convert(sender.bounds,to:nil)) ?? .zero
        let hasAnchor = NSScreen.screens.contains { screen in
            rect.midX >= screen.frame.minX && rect.midX < screen.frame.maxX &&
            rect.midY > screen.visibleFrame.maxY - 2 && rect.midY <= screen.frame.maxY
        }
        if !hasAnchor {
            let screen = NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:800,height:800)
            let size = panel.contentSize
            let win = compactWindow ?? CompactBatteryPanel(contentRect:.zero, styleMask:[.borderless],
                                                backing:.buffered, defer:false)
            if compactWindow == nil {
                win.title = "电池面板"
                win.hidesOnDeactivate = true
                win.backgroundColor = .clear
                win.isOpaque = false
                win.hasShadow = true
                win.isReleasedWhenClosed = false
                win.isMovableByWindowBackground = true
                compactWindow = win
            }
            win.contentViewController = panel.contentViewController
            win.contentView?.wantsLayer = true
            win.contentView?.layer?.cornerRadius = 15
            win.contentView?.layer?.masksToBounds = true
            win.setFrame(NSRect(x:screen.maxX-size.width-12,y:screen.maxY-size.height-6,
                                width:size.width,height:size.height),display:true)
            NSApp.activate(ignoringOtherApps:true)
            win.makeKeyAndOrderFront(nil)
            return
        }
        if let win = compactWindow {
            win.orderOut(nil)
            win.contentViewController = nil
        }
        if !panel.isShown { panel.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY) }
        panel.contentViewController?.view.window?.makeKey()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if AssistantClient.installed, !AssistantClient.live.competing() {
            _ = try? AssistantClient.live.send("POST", "/policy/quit")
        }
        timer?.invalidate()
        heat.stop()
        schedules.stop()
        TimedAwakeMenu.shared.stop()
        workspace.removeObserver(self)
        sleepGuard.update(false)
    }
    @objc private func willSleep() {
        systemSleeping = true
        heat.stop()
        schedules.suspend()
        sleepGuard.update(false)
    }
    @objc private func didWake() {
        systemSleeping = false
        schedules.resume()
        refresh()
    }
    @objc private func refresh() {
        ChargeAssistant.shared.refresh()
        if ChargeAssistant.shared.caps != nil { schedules.reloadProtectedStoreIfNeeded() }
        latest = Battery.read()
        if !systemSleeping { ChargeAssistant.shared.maintain(latest) }
        if let reading = latest, let value = reading.percent, let pluggedIn = reading.pluggedIn, let charging = reading.charging {
            BatteryHistory.shared.sample(percent: value, temperature: reading.celsius, pluggedIn: pluggedIn, charging: charging,
                                         netWatts: reading.netBatteryWatts, loadWatts: reading.systemWatts,
                                         inputWatts: reading.inputWatts, health: reading.capacityRatio)
        }
        if !systemSleeping {
            heatStatus = heat.update(enable: defaults.bool(forKey: "automaticHeatHold"),
                threshold: Double(threshold), temperature: latest?.celsius, pluggedIn: latest?.pluggedIn,
                charging: latest?.charging, now: ProcessInfo.processInfo.systemUptime)
        }
        hot = temperatureAlert(latest?.celsius)
        panelReadings.refresh(latest, heat: hot, visible: panelVisible)
        LevelAlerts.shared.observe(latest, low: defaults.integer(forKey: "lowThreshold"), target: target)
        if let button = status.button {
            let level = latest?.percent.map { Int((Double($0) / 25).rounded()) * 25 }
            let symbol: String
            if hot { symbol = "thermometer.high" }
            else if latest?.charging == true { symbol = "battery.100.bolt" }
            else if let level { symbol = "battery.\(level)" }
            else { symbol = "questionmark.circle" }
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: hot ? "温度提醒" : "电池管家")
            button.image?.isTemplate = true
            button.imagePosition = .imageLeading
            var metrics = [metric]
            for name in (defaults.string(forKey: "additionalMenuMetrics") ?? "").split(separator: "|") {
                if let value = DisplayMetric(rawValue: String(name)), !metrics.contains(value) { metrics.append(value) }
            }
            let text = NSMutableAttributedString(string:" ")
            let gap = CGFloat(max(0, min(20, defaults.integer(forKey:"metricSpacing"))))
            for (index, entry) in metrics.enumerated() {
                if index > 0, gap > 0 {
                    text.append(NSAttributedString(string:" ",attributes:[.kern:gap - 3]))
                }
                text.append(NSAttributedString(string:entry.text(for:latest)))
            }
            button.attributedTitle = text
            button.toolTip = hot ? "电池管家：电池温度达到提醒值" : "电池管家"
        }
        sleepGuard.reconcile(enabled: defaults.bool(forKey:"sleep"), sleeping: systemSleeping,
                             plugged: latest?.pluggedIn, percent: latest?.percent, target: target)
    }
    private func temperatureAlert(_ value: Double?) -> Bool {
        guard let value else { return false }
        if value >= Double(threshold) { return true }
        return hot && value > Double(threshold - 1)
    }
    private func item(_ title: String, action: Selector? = nil, in parent: NSMenu? = nil) -> NSMenuItem {
        let row = NSMenuItem(title: title, action: action, keyEquivalent: "")
        row.target = self
        (parent ?? menu).addItem(row)
        return row
    }
    private func options(_ title: String, values: [Int], selected: Int, unit: String, action: Selector) {
        let list = NSMenu()
        for value in values {
            let row = item("\(value)\(unit)", action: action, in: list)
            row.tag = value
            row.state = value == selected ? .on : .off
        }
        item(title).submenu = list
    }
    func menuNeedsUpdate(_ requested: NSMenu) {
        guard requested === menu else { return }
        refresh()
        menu.removeAllItems()
        let source: String
        switch latest?.pluggedIn {
        case true: source = "外接电源"
        case false: source = "电池供电"
        default: source = "供电来源未知"
        }
        let charge = latest?.charging.map { $0 ? "正在充电" : "未充电" } ?? "充电状态未知"
        _ = item("\(source) · \(charge)")
        let temp = latest?.celsius.map { String(format: "%.1f °C", $0) } ?? "无读数"
        _ = item("电池温度　\(temp)\(hot ? " · 已达提醒值" : "")")
        if let watts = latest?.netBatteryWatts { _ = item(String(format: "电池净功率　%+.1f W", watts)) }
        if let cycles = latest?.cycles { _ = item("循环次数　\(cycles)") }
        menu.addItem(.separator())
        let displayMenu = NSMenu()
        for mode in DisplayMetric.allCases {
            let entry = item(mode.rawValue, action: #selector(changeMetric(_:)), in: displayMenu)
            entry.representedObject = mode.rawValue
            entry.state = mode == metric ? .on : .off
        }
        item("菜单栏显示").submenu = displayMenu
        menu.addItem(chargeMenu.item)
        menu.addItem(schedules.item)
        options("菜单栏温度提醒　\(threshold) °C", values: Array(25...45), selected: threshold, unit: " °C", action: #selector(setThreshold(_:)))
        _ = item(ChargeAssistant.shared.policy?.thermal == true ? "已启用助手温控试验 · 硬件效果待核对" : heatStatus.text)
        if heat.unavailableReason == nil {
            let heatToggle = item("达到提醒温度时暂停充电", action: #selector(toggleHeat))
            heatToggle.state = defaults.bool(forKey: "automaticHeatHold") ? .on : .off
        }
        let toggle = item("接电且低于目标时防止自动睡眠", action: #selector(toggleSleep))
        toggle.state = defaults.bool(forKey: "sleep") ? .on : .off
        options("防睡眠目标　\(target)%", values: Array(stride(from: 50, through: 100, by: 5)), selected: target, unit: "%", action: #selector(setTarget(_:)))
        menu.addItem(TimedAwakeMenu.shared.makeMenuItem())
        if defaults.bool(forKey: "sleep") { _ = item(sleepGuard.active ? "正在防止自动睡眠" : "防睡眠待命") }
        menu.addItem(.separator())
        _ = item("供电与进程详情…", action: #selector(showPower))
        _ = item("电池历史…", action: #selector(showHistory))
        _ = item("打开系统电池设置…", action: #selector(openSettings))
        _ = item("退出电池管家", action: #selector(quit))
    }
    @objc private func changeMetric(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String, DisplayMetric(rawValue: rawValue) != nil else { return }
        defaults.set(rawValue, forKey: "menuMetric")
        defaults.removeObject(forKey: "additionalMenuMetrics")
        refresh()
    }
    @objc private func setThreshold(_ sender: NSMenuItem) {
        defaults.set(sender.tag, forKey:"temperature")
        if ChargeAssistant.shared.policy?.thermal == true {
            ChargeAssistant.shared.editPolicy { $0.threshold = sender.tag }
        }
        hot = false
        refresh()
    }
    @objc private func setTarget(_ sender: NSMenuItem) { defaults.set(false, forKey:"sleepFollowsLimit"); defaults.set(sender.tag, forKey: "sleepTarget"); refresh() }
    @objc private func toggleHeat() {
        guard heat.unavailableReason == nil else { return }
        defaults.set(!defaults.bool(forKey: "automaticHeatHold"), forKey: "automaticHeatHold")
        refresh()
    }
    @objc private func toggleSleep() { defaults.set(!defaults.bool(forKey: "sleep"), forKey: "sleep"); refresh() }
    @objc private func showPower() { PowerDetails.shared.show() }
    @objc private func showHistory() { BatteryHistory.shared.show() }
    @objc private func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!)
    }
    @objc private func quit() { NSApp.terminate(nil) }
}

if CommandLine.arguments.dropFirst().contains("--status") {
    guard let battery = Battery.read(includeHealth: true) else {
        FileHandle.standardError.write(Data("无法读取内建电池\n".utf8))
        exit(1)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(decoding: try encoder.encode(battery), as: UTF8.self))
} else {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let monitor = Monitor()
    app.delegate = monitor
    withExtendedLifetime(monitor) { app.run() }
}
