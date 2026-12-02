import AppKit
import SwiftUI
import Charts

final class PanelReadings: ObservableObject {
    @Published var editing = false
    @Published var battery: Battery?
    @Published var originalLimit: Int?
    @Published var verifiedLimit: Int?
    @Published var limitMessage = ""
    @Published var busy = false
    @Published var trend: [(date: Date, percent: Int, temperature: Double?)] = []
    @Published var loadedCPU = false
    @Published var highCPU: (name: String, percent: Double)?
    @Published var heat = false
    private var lastControllerRead = Date.distantPast
    private var lastDetails = Date.distantPast

    func refresh(_ value: Battery?, heat: Bool, visible: Bool) {
        battery = value
        self.heat = heat
        if Date().timeIntervalSince(lastControllerRead) >= 10 {
            lastControllerRead = Date()
            originalLimit = Self.originalSetting()
        }
        guard visible, Date().timeIntervalSince(lastDetails) >= 20 else { return }
        lastDetails = Date()
        trend = BatteryHistory.shared.recentSeries(hours: 24).map { ($0.date, $0.percent, $0.temperature) }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let top = PowerDetailsSample.busiestProcesses(appsOnly: !UserDefaults.standard.bool(forKey: "includeBackground")).first
            DispatchQueue.main.async {
                self?.highCPU = top
                self?.loadedCPU = true
            }
        }
    }

    private static func originalSetting() -> Int? {
        let ids = ["com.apphousekitchen.aldente-pro-setapp", "com.apphousekitchen.aldente-pro", "com.apphousekitchen.aldente"]
        for id in ids where !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
            let prefs = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Preferences/").appendingPathComponent(id + ".plist")
            guard let data = try? Data(contentsOf: prefs),
                let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                let number = values["chargeVal"] as? NSNumber, (0...100).contains(number.intValue) else { continue }
            return number.intValue
        }
        return nil
    }

    func chargeUpdate(_ value: Int?, message: String, busy: Bool) {
        if let value { verifiedLimit = value }
        self.busy = busy
        limitMessage = message
    }
}

private struct InsetSurface: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.background {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(scheme == .dark ? Color(white: 0.245) : Color(white: 0.98))
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(LinearGradient(colors: scheme == .dark ? [.white.opacity(0.28), .white.opacity(0.07), .white.opacity(0.17)] : [.white, .black.opacity(0.09), .black.opacity(0.16)],
                            startPoint: .top, endPoint: .bottom), lineWidth: 0.8)
                }
        }
    }
}
private extension View {
    func insetSurface(_ radius: CGFloat) -> some View { modifier(InsetSurface(radius: radius)) }
}

private enum PanelWidget: String, CaseIterable, Identifiable {
    case status = "状态说明", flow = "供电流向", apps = "应用负载", chart = "电池电量", specs = "电池详情"
    var id: Self { self }
    static func decode(_ value: String) -> [Self] {
        var seen = Set<Self>()
        return value.split(separator: ",").compactMap { raw in
            guard let item = Self(rawValue: String(raw)), seen.insert(item).inserted else { return nil }
            return item
        }
    }
}

struct BatteryPopover: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject private var assistant = ChargeAssistant.shared
    @AppStorage("cpuThreshold") private var cpuThreshold = 20
    @ObservedObject var data: PanelReadings
    let request: (Int?) -> Void
    let dashboard: () -> Void
    let details: () -> Void
    let history: () -> Void
    @AppStorage("popupShowPercent") private var showPercent = true
    @AppStorage("popupWidgets") private var visibleWidgets = PanelWidget.allCases.map(\.rawValue).joined(separator: ",")
    @State private var adjusting: Int?
    @State private var expandFlow = false
    private let blue = Color(red: 0.12, green: 0.56, blue: 0.91)
    private var cell: Battery? { data.battery }
    private var shownLimit: Int? { adjusting ?? data.originalLimit ?? assistant.config?.limit ?? data.verifiedLimit }
    private var limitText: String {
        if let value = shownLimit { return "上限：\(value)%" }
        return data.busy ? "读取中…" : "上限待查"
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 13) {
                HStack(spacing: 8) {
                    Menu {
                        if let original = data.originalLimit { Text("原版设定　\(original)%") }
                        if let system = data.verifiedLimit { Text("上次核对的上限　\(system)%") }
                        Button(AssistantClient.installed ? "读取助手上限" : "读取系统上限") { request(nil) }
                        Divider()
                        ForEach(Array(stride(from: 80, through: 100, by: 5)), id: \.self) { p in
                            Button { request(p) } label: {
                                if data.verifiedLimit == p { Label("\(p)%", systemImage: "checkmark") }
                                else { Text("\(p)%") }
                            }
                        }
                    } label: {
                        Text(limitText).font(.system(size: 13, weight: .semibold)).padding(.horizontal, 10)
                            .frame(height: 29).insetSurface(16)
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .disabled(data.busy).help("读取或设置 macOS 充电上限")
                    Spacer(minLength: 2)
                    let draining = assistant.config?.adapterDisableUntil != nil
                    hardwareButton(draining ? "恢复" : "放电", "minus.circle", action: draining ? .restoreAdapter : .discharge,
                                   detail: "放电至上限时恢复供电，单次最多 20 分钟")
                    let topping = (assistant.config?.chargeOnceTarget ?? 0) > 0
                    hardwareButton(topping ? "取消" : "充满", "plus.circle", action: topping ? .cancelFull : .full,
                                   detail: "充满一次并恢复助手上限")
                    Button(action: dashboard) {
                        Image(systemName: "square.grid.2x2").font(.system(size: 15, weight: .medium))
                            .frame(width: 29, height: 29).insetSurface(15)
                    }.buttonStyle(.plain).help("打开仪表板和设置").accessibilityLabel("打开仪表板和设置")
                }
                chargeBar
            }.padding(.horizontal, 16).padding(.top, 15).padding(.bottom, 13)
            ScrollView(showsIndicators: true) {
                VStack(alignment: .leading, spacing: 8) {
                    if data.editing { widgetEditor }
                    else {
                        ForEach(PanelWidget.decode(visibleWidgets)) { widget in
                            switch widget {
                            case .status: explanation.onLongPressGesture { data.editing = true }
                            case .flow: flow
                            case .apps: appCard
                            case .chart: chartCard
                            case .specs: specifications
                            }
                        }
                        if PanelWidget.decode(visibleWidgets).isEmpty { Button("选择小组件") { data.editing = true } }
                    }
                }.padding(.horizontal, 16).padding(.vertical, 6)
            }
            if !data.editing {
                Button("长按进入编辑模式。") { data.editing = true }
                    .font(.system(size: 10)).foregroundStyle(.secondary).buttonStyle(.plain)
                    .fixedSize().padding(.vertical, 5).onLongPressGesture { data.editing = true }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(scheme == .dark ? Color(white: 0.13) : Color(white: 0.92)).foregroundStyle(.primary)
    }

    private var appCard: some View {
        Button(action: details) {
                        HStack(spacing: 6) {
                            if let process = data.highCPU, process.percent >= Double(cpuThreshold) {
                                Image(systemName: "cpu")
                                Text(process.name).lineLimit(1)
                                Text(String(format: "%.0f%% CPU", process.percent)).monospacedDigit()
                                    .foregroundStyle(.secondary)
                            } else { Text(data.loadedCPU ? "没有 CPU 占用达到 \(cpuThreshold)% 的项目" : "读取应用负载…") }
                        }.font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity)
                            .frame(height: 45).insetSurface(17)
                    }.buttonStyle(.plain).help("查看进程 CPU 占用")
    }

    private var widgetEditor: some View {
        let enabled = PanelWidget.decode(visibleWidgets)
        return VStack(alignment: .leading, spacing: 10) {
            HStack { Text("编辑小组件").font(.headline); Spacer(); Button("完成") { data.editing = false } }
            ForEach(enabled + PanelWidget.allCases.filter { !enabled.contains($0) }) { widget in
                HStack(spacing: 10) {
                    Toggle(widget.rawValue, isOn: Binding(get: { enabled.contains(widget) }, set: { include in
                        var updated = enabled.filter { $0 != widget }
                        if include { updated.append(widget) }
                        storeWidgets(updated)
                    })).toggleStyle(.checkbox)
                    Spacer()
                    if let index = enabled.firstIndex(of: widget) {
                        Button { moveWidget(enabled, index, -1) } label: { Image(systemName: "chevron.up") }
                            .disabled(index == 0).accessibilityLabel("上移" + widget.rawValue)
                        Button { moveWidget(enabled, index, 1) } label: { Image(systemName: "chevron.down") }
                            .disabled(index + 1 == enabled.count).accessibilityLabel("下移" + widget.rawValue)
                    }
                }.padding(9).insetSurface(10)
            }
        }
    }
    private func storeWidgets(_ values: [PanelWidget]) {
        visibleWidgets = values.map(\.rawValue).joined(separator: ",")
    }
    private func moveWidget(_ widgets: [PanelWidget], _ index: Int, _ step: Int) {
        let destination = index + step
        guard widgets.indices.contains(destination) else { return }
        var next = widgets
        next.swapAt(index, destination)
        storeWidgets(next)
    }

    private func hardwareButton(_ title: String, _ icon: String, action: AssistantAction, detail: String) -> some View {
        Button { assistant.perform(action) } label: {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Image(systemName: icon).font(.system(size: 16))
            }.padding(.horizontal, 10).frame(height: 29).insetSurface(16)
        }.buttonStyle(.plain).disabled(!assistant.allows(action)).help(assistant.allows(action) ? detail : assistant.message).accessibilityLabel(title)
    }

    private var chargeBar: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let percent = cell?.percent ?? 0
            let position = Double(shownLimit ?? 0) / 100 * width
            ZStack(alignment: .leading) {
                Capsule().fill(scheme == .dark ? .white.opacity(0.12) : .black.opacity(0.16))
                if percent > 0 {
                    Capsule().fill(LinearGradient(colors: [blue.opacity(0.72), blue.opacity(0.50)],
                        startPoint: .top, endPoint: .bottom)).frame(width: width * Double(percent) / 100)
                }
                Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.8)
                HStack(spacing: 8) {
                    if showPercent { Text(cell?.percent.map { "\($0)%" } ?? "—").fontWeight(.bold).monospacedDigit() }
                    Spacer()
                    Image(systemName: cell?.pluggedIn == true ? "powerplug.fill" : "battery.75")
                    if cell?.pluggedIn == true { Image(systemName: cell?.charging == true ? "bolt.fill" : "pause.fill") }
                    Spacer()
                }.font(.system(size: 12)).padding(.leading, 10).padding(.trailing, width * 0.23)
                if shownLimit != nil {
                    Capsule().fill(.white.opacity(0.88)).frame(width: 7, height: 34).shadow(radius: 2)
                        .offset(x: min(max(position - 3.5, 0), width - 7))
                } else {
                    Text("待读取").font(.system(size: 9)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 8)
                }
            }.frame(height: 24).frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                    guard !data.busy, event.startLocation.x >= width * 0.77 else { return }
                    adjusting = snapped(event.location.x, width: width)
                }.onEnded { _ in
                    if let chosen = adjusting { adjusting = nil; request(chosen) }
                })
                .accessibilityElement(children: .ignore).accessibilityLabel("充电上限")
                .accessibilityValue(shownLimit.map { "\($0)%" } ?? "尚未读取")
                .accessibilityAdjustableAction { direction in
                    guard !data.busy else { return }
                    let start = data.verifiedLimit ?? 80
                    switch direction {
                    case .increment: request(min(100, start + 5))
                    case .decrement: request(max(80, start - 5))
                    default: break
                    }
                }
                .help("蓝色为当前电量。拖动右侧滑块，松开后设置 80% 至 100% 的系统上限。未取得设定值时显示待读取。")
        }.frame(height: 31)
    }

    private func snapped(_ x: CGFloat, width: CGFloat) -> Int {
        min(100, max(80, Int((x / max(1, width) * 20).rounded()) * 5))
    }

    private var explanation: some View {
        let description: String = {
            if data.busy || !data.limitMessage.isEmpty { return data.limitMessage }
            guard let cell else { return "尚未取得内建电池读数。" }
            let level = cell.percent.map { "目前电量为 \($0)%。" } ?? ""
            let controller = data.originalLimit.map { "AlDente 正在运行，原版设定的上限为 \($0)%。" } ?? ""
            if AssistantClient.installed { return assistant.message + "。" + level }
            if data.heat { return "电池温度已达到提醒值。\(level)可在仪表板查看温度历史。" }
            if cell.pluggedIn == true && cell.charging == false { return "已接入电源，电池当前未充电。\(level)\(controller)下方功率图会随负载更新。" }
            if cell.pluggedIn == true && cell.charging == true { return "MacBook 已接入电源。\(level)\(controller)系统报告电池正在充电，瞬时功率可能随任务负载变化。" }
            if cell.pluggedIn == true { return "MacBook 已接入电源。\(level)当前充电状态尚未报告。" }
            if cell.pluggedIn == false { return "MacBook 正在使用电池供电。\(level)" }
            return level + "供电来源尚未报告。"
        }()
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("怎么回事？").font(.system(size: 12, weight: .bold))
                Spacer()
                if cell?.pluggedIn == true { Image(systemName: "powerplug.fill").foregroundStyle(.mint) }
                Image(systemName: "battery.75").foregroundStyle(.secondary)
            }
            Text(description).font(.system(size: 12.5, weight: .medium)).lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .topLeading).textSelection(.enabled)
        }.padding(11).frame(maxWidth: .infinity, minHeight: 75, alignment: .topLeading).insetSurface(18)
            .onTapGesture { if !data.busy { data.limitMessage = "" } }
    }

    private var flow: some View {
        VStack(spacing: 6) {
            GeometryReader { geometry in
                let width = geometry.size.width
                let batteryPower = abs(cell?.netBatteryWatts ?? 0)
                let total = batteryPower + (cell?.inputWatts ?? 0)
                let proportion = total > 0 ? min(0.66, max(0.33, batteryPower / total)) : 0.5
                let split = geometry.size.height * proportion
                let height = geometry.size.height
                let meter = max(85, width - 96)
                HStack(spacing: 5) {
                    VStack(spacing: 20) {
                        flowNode("battery.75", label: "电池", width: 43).frame(height: split - 10)
                        flowNode("powerplug.fill", label: "电源适配器", width: 43).frame(height: height - split - 10)
                    }
                    ZStack {
                        stream(value: cell?.netBatteryWatts, upper: true, split: proportion)
                        stream(value: cell?.inputWatts, upper: false, split: proportion)
                    }.frame(width: meter, height: height)
                    Button { withAnimation(.easeInOut(duration: 0.15)) { expandFlow.toggle() } } label: {
                        VStack(spacing: 5) {
                            Image(systemName: "laptopcomputer").font(.system(size: 18))
                            Text(power(cell?.systemWatts)).monospacedDigit()
                        }.font(.system(size: 10, weight: .semibold)).frame(maxWidth: .infinity, maxHeight: .infinity)
                            .insetSurface(12)
                    }.buttonStyle(.plain).padding(.vertical, 13).help("展开或收起功率读数")
                        .accessibilityLabel("MacBook 功率，展开详情")
                }
            }.frame(height: 146)
            if expandFlow {
                HStack {
                    Text("电池净功率").foregroundStyle(.secondary)
                    Spacer()
                    Text(cell?.netBatteryWatts.map { String(format: "%+.2f W", $0) } ?? "—").monospacedDigit()
                }.font(.caption).padding(.horizontal, 8)
            }
        }.accessibilityElement(children: .contain)
    }

    private func flowNode(_ icon: String, label: String, width: CGFloat) -> some View {
        Image(systemName: icon).font(.system(size: 18, weight: .medium)).foregroundStyle(.secondary)
            .frame(width: width).frame(maxHeight: .infinity).insetSurface(12).accessibilityLabel(label)
    }
    private func power(_ value: Double?) -> String {
        value.map { String(format: "%.1f W", abs($0)) } ?? "—"
    }
    private func stream(value: Double?, upper: Bool, split: Double) -> some View {
        let shape = FlowBand(upper: upper, split: split)
        let tones = scheme == .dark ? [Color(white: 0.24), Color(white: 0.25), Color(red: 0.25, green: 0.28, blue: 0.32)] :
            [Color(white: 0.98), Color(white: 0.93), Color(red: 0.80, green: 0.86, blue: 0.92)]
        return GeometryReader { proxy in
            shape.fill(LinearGradient(colors: tones, startPoint: .leading, endPoint: .trailing))
                .overlay(shape.stroke(.primary.opacity(0.16), lineWidth: 0.8))
            Text(power(value)).font(.system(size: 12, weight: .bold)).monospacedDigit()
                .position(x: proxy.size.width / 2, y: proxy.size.height * (upper ? split / 2 : (1 + split) / 2))
        }.accessibilityLabel((upper ? "电池功率 " : "适配器输入功率 ") + power(value))
    }

    private var chartCard: some View {
        let now = Date()
        let dates = min(data.trend.first?.date ?? now.addingTimeInterval(-3600), now.addingTimeInterval(-60))...max(data.trend.last?.date ?? now, now)
        let values = data.trend.map(\.percent) + [data.originalLimit ?? assistant.config?.limit ?? data.verifiedLimit].compactMap { $0 }
        let low = max(0, (values.min() ?? 50) - 16)
        let high = min(100, max(low + 1, (values.max() ?? 80) + 6))
        return Button(action: history) {
            VStack(spacing: 7) {
                HStack { Text("电池电量"); Spacer(); Image(systemName: "battery.75"); Text(cell?.percent.map { "\($0)%" } ?? "—").monospacedDigit() }
                    .font(.system(size: 13, weight: .bold)).padding(.horizontal, 11)
                Chart {
                    ForEach(data.trend, id: \.date) { point in
                        AreaMark(x: .value("时间", point.date), yStart: .value("底", low), yEnd: .value("电量", point.percent))
                            .foregroundStyle(LinearGradient(colors: [.green.opacity(0.23), .green.opacity(0)], startPoint: .top, endPoint: .bottom))
                        LineMark(x: .value("时间", point.date), y: .value("电量", point.percent))
                            .foregroundStyle(Color(red: 0.44, green: 0.80, blue: 0.51)).lineStyle(StrokeStyle(lineWidth: 1.8))
                        if data.trend.count == 1 {
                            PointMark(x: .value("时间", point.date), y: .value("电量", point.percent)).foregroundStyle(.green)
                        }
                    }
                    if let limit = data.originalLimit ?? assistant.config?.limit ?? data.verifiedLimit { RuleMark(y: .value("上限", limit)).foregroundStyle(.orange).lineStyle(StrokeStyle(lineWidth: 1, dash: [5,3])) }
                }.chartXAxis(.hidden).chartYAxis(.hidden).chartYScale(domain: low...high)
                    .chartXScale(domain: dates).frame(height: 74)
            }.padding(.vertical, 12).insetSurface(18)
        }.buttonStyle(.plain).help("查看电池历史和导出 CSV")
    }
    private var specifications: some View {
        VStack(spacing: 0) {
            fact("heart", "最大容量", capacityText)
            fact("arrow.counterclockwise.clock", "循环次数", cell?.cycles.map(String.init) ?? "—")
            Divider().padding(.vertical, 4)
            fact("thermometer.medium", "电池温度", cell?.celsius.map { String(format: "%.1f °C", $0) } ?? "—")
            fact("clock", cell?.minutesToEmpty != nil ? "预计剩余时间" : "预计充满时间", (cell?.minutesToEmpty ?? cell?.minutesToFull).map { "\($0) 分钟" } ?? "—")
            Divider().padding(.vertical, 4)
            fact("bolt", "电池电压", cell?.voltage.map { String(format: "%.2f V", $0) } ?? "—")
            fact("waveform.path", "电池电流", cell?.currentAmps.map { String(format: "%+.2f A", $0) } ?? "—")
            fact("powerplug", "适配器输入", power(cell?.inputWatts))
        }.padding(11).insetSurface(18)
    }
    private var capacityText: String {
        guard let capacity = cell?.maximumMAh, capacity > 0 else { return "—" }
        if let design = cell?.designMAh, design > 0 {
            return "\(capacity) mAh     \(Int((100 * Double(capacity) / Double(design)).rounded()))%"
        }
        return "\(capacity) mAh"
    }
    private func fact(_ icon: String, _ title: String, _ value: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon).frame(width: 17)
            Text(title)
            Spacer()
            Text(value).fontWeight(.semibold).monospacedDigit()
        }.font(.system(size: 12)).frame(height: 22)
    }
}

private struct FlowBand: Shape {
    let upper: Bool
    let split: Double
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height, mid = h * split
        let topL: CGFloat = upper ? 1 : mid + 10
        let topR: CGFloat = upper ? 17 : mid + 0.5
        let bottomL: CGFloat = upper ? mid - 10 : h - 1
        let bottomR: CGFloat = upper ? mid - 0.5 : h - 17
        var p = Path()
        p.move(to: CGPoint(x: 1, y: topL))
        p.addCurve(to: CGPoint(x: w - 1, y: topR), control1: CGPoint(x: w * 0.43, y: topL), control2: CGPoint(x: w * 0.60, y: topR))
        p.addLine(to: CGPoint(x: w - 1, y: bottomR))
        p.addCurve(to: CGPoint(x: 1, y: bottomL), control1: CGPoint(x: w * 0.60, y: bottomR), control2: CGPoint(x: w * 0.43, y: bottomL))
        p.closeSubpath()
        return p
    }
}
