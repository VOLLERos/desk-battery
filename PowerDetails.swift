import AppKit
import IOKit.ps

struct PowerDetailsSample {
    let reportedPercent: Int?
    let hardwarePercent: Double?
    let adapterWatts: Int?
    let activeChargePolicy: String
    let netWatts: Double?
    let processes: [(name: String, percent: Double)]
    let sampledAt: Date

    static func read() -> Self {
        let battery = Battery.read()
        let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any]
        let rating = (adapter?["Watts"] as? NSNumber)?.intValue
        let minimumRating = rating.flatMap { $0 > 0 ? $0 : nil }
        return Self(reportedPercent: battery?.percent,
                    hardwarePercent: rawChargePercentage(),
                    adapterWatts: battery?.pluggedIn == true ? minimumRating : nil,
                    activeChargePolicy: readChargePolicy(),
                    netWatts: battery?.netBatteryWatts,
                    processes: busiestProcesses(), sampledAt: Date())
    }

    // Read the live policy separately from the value saved by System Settings.
    // macOS can withdraw this policy after an unplug or a controller restart.
    private static func readChargePolicy() -> String {
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        command.arguments = ["-g", "battlimit"]
        let pipe = Pipe()
        command.standardOutput = pipe
        command.standardError = FileHandle.nullDevice
        do { try command.run() } catch { return "未报告" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        command.waitUntilExit()
        guard command.terminationStatus == 0 else { return "未报告" }
        let output = String(decoding: data, as: UTF8.self)
        if output.localizedCaseInsensitiveContains("No battery level limits set") { return "当前无活动策略" }
        guard let start = output.firstIndex(of: "("),
              let rows = try? PropertyListSerialization.propertyList(from: Data(output[start...].utf8), format: nil) as? [[String: Any]] else { return "未报告" }
        let limits = rows.compactMap { row -> Int? in
            guard String(describing: row["Terminated"] ?? "") == "0",
                  let value = Int(String(describing: row["chargeSocLimitSoc"] ?? "")),
                  (0...100).contains(value) else { return nil }
            return value
        }
        if limits.isEmpty { return "未发现活动上限" }
        return Set(limits).sorted().map { "\($0)%" }.joined(separator: "、")
    }

    private static func rawChargePercentage() -> Double? {
        let packs = Battery.devices("AppleSmartBatteryPack")
        let sources = packs.isEmpty ? Battery.devices("AppleSmartBattery") : packs
        var remaining = 0.0
        var capacity = 0.0
        for source in sources {
            let nested = source["BatteryData"] as? [String: Any] ?? [:]
            let data = source["AppleRawMaxCapacity"] == nil ? nested : source
            guard let current = data["AppleRawCurrentCapacity"] as? NSNumber,
                  let full = data["AppleRawMaxCapacity"] as? NSNumber,
                  full.doubleValue > 0, current.doubleValue >= 0,
                  current.doubleValue <= full.doubleValue else { return nil }
            remaining += current.doubleValue
            capacity += full.doubleValue
        }
        return capacity > 0 ? 100 * remaining / capacity : nil
    }

    static func busiestProcesses(appsOnly: Bool = false) -> [(name: String, percent: Double)] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-A", "-o", "pcpu=,comm="]
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        do { try process.run() } catch { return [] }
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }
        var sums: [String: Double] = [:]
        for line in String(decoding: bytes, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
            guard fields.count == 2, let usage = Double(fields[0]) else { continue }
            let path = String(fields[1]).trimmingCharacters(in: .whitespaces)
            let components = path.split(separator: "/")
            let app = components.first { $0.hasSuffix(".app") }
            if appsOnly && app == nil { continue }
            let name = app.map { String($0.dropLast(4)) } ?? String(components.last ?? "?")
            sums[name, default: 0] += usage
        }
        return sums.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(5).map { (name: $0.key, percent: $0.value) }
    }

    var measurements: [(String, String)] {
        let missing = "未报告"
        let power = netWatts.map { watts in
            if abs(watts) < 0.05 { return "约 0 W" }
            return String(format: "%@ %.1f W", watts > 0 ? "充入" : "放出", abs(watts))
        } ?? missing
        return [("适配器报告功率", adapterWatts.map { "\($0) W" } ?? missing),
                ("系统显示电量", reportedPercent.map { "\($0)%" } ?? missing),
                ("电池原始电量", hardwarePercent.map { String(format: "%.1f%%", $0) } ?? missing),
                ("电池净功率", power),
                ("系统当前报告的限充策略", activeChargePolicy)]
    }
}

final class PowerDetails {
    static let shared = PowerDetails()
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 445, height: 450),
                                  styleMask: [.titled, .closable, .miniaturizable],
                                  backing: .buffered, defer: false)
    private let stack = NSStackView()

    private init() {
        window.title = "供电与进程详情"
        window.isReleasedWhenClosed = false
        window.center()
        guard let content = window.contentView else { return }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 7
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -16)
        ])
    }

    func show() {
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func refresh() {
        let sample = PowerDetailsSample.read()
        for item in stack.arrangedSubviews { stack.removeArrangedSubview(item); item.removeFromSuperview() }
        func line(_ text: String, heading: Bool = false) {
            let label = NSTextField(labelWithString: text)
            if heading { label.font = .boldSystemFont(ofSize: 13) }
            stack.addArrangedSubview(label)
        }
        line("电池与适配器", heading: true)
        for (name, value) in sample.measurements { line("\(name)　\(value)") }
        line("CPU 占用最高的应用和进程", heading: true)
        if sample.processes.isEmpty { line("采样不可用") }
        for (name, percent) in sample.processes {
            line(String(format: "%6.1f%%　%@", percent, name))
        }
        line("同一应用的进程合并统计。100% 约为一个核心。")
        let stamp = DateFormatter.localizedString(from: sample.sampledAt, dateStyle: .none, timeStyle: .medium)
        line("采样于 \(stamp)")
        let actions = NSStackView(views: [
            NSButton(title: "刷新", target: self, action: #selector(refresh)),
            NSButton(title: "活动监视器", target: self, action: #selector(openActivityMonitor)),
            NSButton(title: "电池设置…", target: self, action: #selector(openBatterySettings))
        ])
        stack.addArrangedSubview(actions)
    }

    @objc private func openActivityMonitor() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    @objc private func openBatterySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}
