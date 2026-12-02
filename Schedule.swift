import AppKit
import ApplicationServices
import CoreServices

final class ChargeSchedule: NSObject, NSMenuDelegate {
    let item = NSMenuItem(title: "定时充电上限", action: nil, keyEquivalent: "")
    private let menu = NSMenu()
    private let store: URL
    var hardwareTask: ((ChargePlan) -> String?)?
    var protectedStore: (load: () throws -> Data, save: (Data) throws -> Void)?
    private let adjust: (Int) -> String
    private var plans: [ChargePlan] = []
    private var timer: Timer?
    private var previous: Date?
    private var storageError: String?
    private let calendar = Calendar.autoupdatingCurrent
    private let days = [(2, "一"), (3, "二"), (4, "三"), (5, "四"), (6, "五"), (7, "六"), (1, "日")]

    init(store: URL? = nil, adjust: @escaping (Int) -> String = ChargeSchedule.apply) {
        self.adjust = adjust
        let bundleID = Bundle.main.bundleIdentifier ?? "app.deskbattery.batterymonitor"
        self.store = store ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("\(bundleID)/charge-schedules.json")
        super.init()
        item.submenu = menu
        menu.delegate = self
        menu.autoenablesItems = false
    }

    func start() {
        storageError = nil
        do {
            let data: Data?
            if let protectedStore { data = try protectedStore.load() }
            else { data = FileManager.default.fileExists(atPath: store.path) ? try Data(contentsOf: store) : nil }
            if let data {
                plans = try JSONDecoder().decode([ChargePlan].self, from: data)
                let interrupted = plans.indices.filter { plans[$0].result == "执行中" }
                for index in interrupted { plans[index].result = "上次执行中断；请手动核对上限。" }
                if !interrupted.isEmpty { try save() }
            }
        } catch { storageError = "无法读取计划：\(error.localizedDescription)" }
        resume()
    }

    func reloadProtectedStoreIfNeeded() {
        if protectedStore != nil, storageError != nil { start() }
    }

    func suspend() { stop() }
    func stop() { timer?.invalidate(); timer = nil; previous = nil }

    func resume() {
        stop()
        guard storageError == nil, plans.contains(where: { $0.enabledSince != nil }) else { return }
        previous = Date()
        let clock = Timer(timeInterval: 10, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(clock, forMode: .common)
        timer = clock
    }

    private func save() throws {
        let data = try JSONEncoder().encode(plans)
        if let protectedStore { try protectedStore.save(data); return }
        try FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: store, options: .atomic)
    }

    private func tick() {
        let now = Date()
        defer { previous = now }
        guard let previous else { return }
        evaluate(from: previous, to: now, calendar: calendar)
    }

    func evaluate(from previous: Date, to now: Date, calendar: Calendar) {
        guard storageError == nil else { return }
        for index in plans.indices where plans[index].isDue(from: previous, to: now, calendar: calendar) {
            let id = plans[index].id
            let plan = plans[index]
            plans[index].lastRun = now
            plans[index].result = "执行中"
            do { try save() }
            catch { storageError = "保存执行记录失败：\(error.localizedDescription)"; return }
            DispatchQueue.global(qos: .utility).async {
                let message = self.hardwareTask?(plan) ?? (plan.operation == nil ? self.adjust(plan.percent) : "跳过：助手未就绪")
                DispatchQueue.main.async {
                    guard let i = self.plans.firstIndex(where: { $0.id == id }) else { return }
                    self.plans[i].result = message
                    do { try self.save() }
                    catch { self.storageError = "保存执行结果失败：\(error.localizedDescription)" }
                }
            }
        }
    }

    private static func apply(_ percent: Int) -> String {
        guard ControllerConflict.absent() else { return "跳过：检测到竞争控制器或原版后台助手。" }
        let competitors = ["com.apphousekitchen.aldente-pro-setapp", "com.apphousekitchen.aldente-pro", "com.apphousekitchen.aldente"]
        if NSWorkspace.shared.runningApplications.contains(where: { competitors.contains($0.bundleIdentifier ?? "") }) {
            return "跳过：AlDente 正在运行。"
        }
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences" {
            return "跳过：系统设置正在前台使用。"
        }
        let descriptor = NSAppleEventDescriptor(bundleIdentifier: "com.apple.systemevents")
        let permitted = withExtendedLifetime(descriptor) {
            guard let target = descriptor.aeDesc else { return false }
            return AEDeterminePermissionToAutomateTarget(target, typeWildCard, typeWildCard, false) == noErr
        }
        guard AXIsProcessTrusted(), permitted else {
            return "跳过：自动化或辅助功能未就绪。请先手动读取一次上限。"
        }
        guard let tool = Bundle.main.url(forResource: "charge-limit", withExtension: nil) else {
            return "失败：应用包缺少充电设置工具。"
        }
        switch ChargeMenu.request(tool, target: percent, scheduled: true) {
        case .success(let reply):
            UserDefaults.standard.set(reply.limitPercent, forKey:"sessionChargeLimit")
            return reply.changed == true ? "已保存并核对 \(reply.limitPercent)%" : "已核对，原设置就是 \(reply.limitPercent)%"
        case .failure(let error):
            return "失败：\(error.localizedDescription)"
        }
    }

    func menuNeedsUpdate(_ sender: NSMenu) {
        guard sender === menu else { return }
        menu.removeAllItems()
        reloadProtectedStoreIfNeeded()
        if let error = storageError {
            let row = menu.addItem(withTitle: error, action: nil, keyEquivalent: "")
            row.isEnabled = false
            return
        }
        let add = menu.addItem(withTitle: "添加计划…", action: #selector(addPlan), keyEquivalent: "")
        add.target = self
        if plans.isEmpty {
            menu.addItem(withTitle: "暂无计划", action: nil, keyEquivalent: "").isEnabled = false
        }
        for plan in plans {
            let repeats = plan.weekdays.count == 7 ? "每天" : "周" + days.filter { plan.weekdays.contains($0.0) }.map(\.1).joined(separator: "、")
            let time = String(format: "%02d:%02d", plan.hour, plan.minute)
            let actionTitle = plan.operation?.rawValue ?? "\(plan.percent)%"
            let parent = menu.addItem(withTitle: "\(time)  \(repeats)  ·  \(actionTitle)", action: nil, keyEquivalent: "")
            parent.state = plan.enabledSince != nil ? .on : .off
            let options = NSMenu()
            options.autoenablesItems = false
            parent.submenu = options
            if let last = plan.lastRun, let result = plan.result {
                let when = DateFormatter.localizedString(from: last, dateStyle: .short, timeStyle: .short)
                let detail = options.addItem(withTitle: "\(when)　\(result)", action: nil, keyEquivalent: "")
                detail.isEnabled = false
                detail.toolTip = result
            }
            for (title, action) in [(plan.enabledSince == nil ? "启用" : "暂停", #selector(toggle(_:))), ("删除计划", #selector(remove(_:)))] {
                let button = options.addItem(withTitle: title, action: action, keyEquivalent: "")
                button.target = self
                button.representedObject = plan.id.uuidString
                button.isEnabled = plan.result != "执行中"
            }
        }
    }

    private func edit(_ changed: [ChargePlan]) {
        let original = plans
        plans = changed
        do {
            try save()
            if !plans.contains(where: { $0.enabledSince != nil }) { stop() }
            else if timer == nil { resume() }
        } catch {
            plans = original
            explain("计划未保存", error.localizedDescription)
        }
    }

    @objc private func toggle(_ sender: NSMenuItem) {
        var changed = plans
        guard let index = changed.firstIndex(where: { $0.id.uuidString == sender.representedObject as? String }) else { return }
        changed[index].enabledSince = changed[index].enabledSince == nil ? Date() : nil
        if changed[index].enabledSince != nil && plans.contains(where: { $0.id != changed[index].id && $0.enabledSince != nil && $0.overlaps(changed[index]) }) {
            explain("该时间已有计划", "请先暂停或删除同一天同一分钟的另一项计划。")
            return
        }
        edit(changed)
    }

    @objc private func remove(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        edit(plans.filter { $0.id.uuidString != id })
    }

    private func explain(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }

    @objc private func addPlan() {
        let time = NSDatePicker()
        time.datePickerStyle = .textFieldAndStepper
        time.datePickerElements = [.hourMinute]
        time.dateValue = Date()
        let target = NSPopUpButton()
        target.addItems(withTitles: ["80%", "85%", "90%", "95%", "100%", "临时充满（助手）", "开始校准（助手）"])
        let buttons = days.map { day, title in
            let button = NSButton(checkboxWithTitle: title, target: nil, action: nil)
            button.tag = day
            button.state = .on
            return button
        }
        let fields = NSStackView(views: [NSTextField(labelWithString: "时间"), time,
                                         NSTextField(labelWithString: "操作"), target])
        let checks = NSStackView(views: buttons)
        let form = NSStackView(views: [fields, checks])
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 12
        form.frame.size = NSSize(width: max(330, form.fittingSize.width), height: 66)
        let alert = NSAlert()
        alert.messageText = "定时调整充电上限"
        alert.informativeText = "按本机时间执行。仅在电池管家运行且 Mac 醒着时调整；睡眠期间错过的计划自动跳过。"
        alert.accessoryView = form
        alert.addButton(withTitle: "添加并启用")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let weekdays = Set(buttons.filter { $0.state == .on }.map(\.tag))
        guard !weekdays.isEmpty else { explain("请选择执行日期", "至少选择一周中的一天。"); return }
        let index = target.indexOfSelectedItem
        let plan = ChargePlan(hour: calendar.component(.hour, from: time.dateValue),
                              minute: calendar.component(.minute, from: time.dateValue),
                              weekdays: weekdays, percent: 80 + 5 * min(4, index), enabledSince: Date(),
                              operation: index == 5 ? .full : (index == 6 ? .calibration : nil))
        if plans.contains(where: { $0.enabledSince != nil && $0.overlaps(plan) }) {
            explain("该时间已有计划", "请先暂停或删除同一天同一分钟的另一项计划。")
            return
        }
        edit(plans + [plan])
    }
}
