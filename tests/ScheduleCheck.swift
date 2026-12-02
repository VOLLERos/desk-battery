import AppKit

@main
enum ScheduleCheck {
    static func main() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        func date(_ time: String) -> Date {
            ISO8601DateFormatter().date(from: "2026-11-30T\(time)+09:00")! // Monday
        }
        let previous = date("07:59:56"), now = date("08:00:03")
        var plan = ChargePlan(hour: 8, minute: 0, weekdays: [2], percent: 85, enabledSince: date("07:00:00"))
        precondition(plan.isDue(from: previous, to: now, calendar: calendar))
        precondition(!plan.isDue(from: date("07:50:00"), to: now, calendar: calendar)) // Sleep or delayed timer
        precondition(!plan.isDue(from: now, to: date("08:00:10"), calendar: calendar)) // Resume in same minute
        precondition(!plan.isDue(from: now, to: previous, calendar: calendar)) // Clock went backwards
        var other = ChargePlan(hour: 8, minute: 0, weekdays: [1,2,3,4,5,6,7], percent: 95, enabledSince: previous)
        precondition(plan.overlaps(other))
        precondition(other.isDue(from: previous, to: now, calendar: calendar))
        other = ChargePlan(hour: 8, minute: 0, weekdays: [1,3], percent: 90, enabledSince: previous)
        precondition(!plan.overlaps(other))
        precondition(!other.isDue(from: previous, to: now, calendar: calendar))
        plan.lastRun = now
        precondition(!plan.isDue(from: previous, to: now, calendar: calendar)) // Duplicate same day
        plan.lastRun = nil
        plan.enabledSince = now
        precondition(!plan.isDue(from: previous, to: now, calendar: calendar)) // Enabled after time
        plan.enabledSince = nil
        precondition(!plan.isDue(from: previous, to: now, calendar: calendar))

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("plans.json")
        let empty = ChargeSchedule(store: store)
        empty.start()
        empty.stop()
        precondition(!FileManager.default.fileExists(atPath: store.path))
        // Simulate a prior process exiting between recording its reservation and obtaining a result.
        plan.lastRun = now
        plan.result = "执行中"
        try JSONEncoder().encode([plan]).write(to: store)
        let restored = ChargeSchedule(store: store)
        restored.start()
        restored.suspend()
        restored.resume()
        restored.stop()
        let saved = try JSONDecoder().decode([ChargePlan].self, from: Data(contentsOf: store))
        precondition(saved.count == 1 && saved[0].id == plan.id && saved[0].enabledSince == nil)
        precondition(saved[0].percent == 85 && saved[0].weekdays == [2] && saved[0].result?.contains("中断") == true)
        // The injected actuator only returns text. No Apple events or power settings are involved.
        plan.enabledSince = date("07:00:00")
        plan.lastRun = nil
        plan.result = nil
        try JSONEncoder().encode([plan]).write(to: store)
        // An installed helper loads only its private plan data, even when the ordinary file contains a due plan.
        let protected = ChargeSchedule(store: store) { _ in preconditionFailure("本地计划不能触发助手执行") }
        protected.protectedStore = (load: { Data("[]".utf8) }, save: { _ in preconditionFailure() })
        protected.start()
        protected.evaluate(from: previous, to: now, calendar: calendar)
        protected.stop()
        let simulated = ChargeSchedule(store: store) { percent in "测试执行结果：目标 \(percent)%，控制器忙" }
        simulated.start()
        simulated.stop()
        simulated.evaluate(from: previous, to: now, calendar: calendar)
        simulated.evaluate(from: previous, to: now, calendar: calendar)
        let deadline = Date().addingTimeInterval(2)
        var result: ChargePlan?
        repeat {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
            result = try JSONDecoder().decode([ChargePlan].self, from: Data(contentsOf: store)).first
        } while result?.result == "执行中" && Date() < deadline
        precondition(result?.lastRun == now && result?.result == "测试执行结果：目标 85%，控制器忙")
        for op: ScheduledOperation in [.full, .calibration] {
            plan.operation = op
            try JSONEncoder().encode([plan]).write(to: store)
            let scheduled = ChargeSchedule(store:store) { _ in preconditionFailure("助手计划误入了系统上限执行器") }
            scheduled.hardwareTask = { scheduledPlan in "模拟助手：" + (scheduledPlan.operation?.rawValue ?? "") }
            scheduled.start()
            scheduled.stop()
            scheduled.evaluate(from: previous, to: now, calendar:calendar)
            let until = Date().addingTimeInterval(2)
            repeat {
                RunLoop.current.run(until:Date().addingTimeInterval(0.02))
                result = try JSONDecoder().decode([ChargePlan].self, from:Data(contentsOf:store)).first
            } while result?.result == "执行中" && Date() < until
            precondition(result?.lastRun == now && result?.result == "模拟助手：" + op.rawValue)
        }
        print("通过：临时充满与校准计划分类、隔离定时执行与失败结果保存、日期与星期匹配、每天、重复/过期/休眠跳过、计划冲突、暂停/刚启用、无计划不写盘、独立目录恢复执行记录。")
    }
}
