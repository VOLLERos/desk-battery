import AppKit
import SwiftUI

enum DashboardPage: String, CaseIterable {
    case overview = "仪表板", charge = "充电控制", sleep = "睡眠行为", energy = "能源使用"
    case schedule = "定时设置", shortcuts = "快捷指令", popup = "弹出窗口", status = "菜单栏", other = "其他"

    var icon: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .charge: return "battery.100.bolt"
        case .sleep: return "moon.fill"
        case .energy: return "leaf"
        case .schedule: return "calendar.badge.clock"
        case .shortcuts: return "square.stack.3d.up"
        case .popup: return "rectangle.3.group"
        case .status: return "menubar.rectangle"
        case .other: return "shippingbox"
        }
    }
}

final class BatteryDashboard: NSObject, NSWindowDelegate {
    static let shared = BatteryDashboard()
    private var window: NSWindow?
    private var timer: Timer?
    private var data: DashboardData?

    func show(monitor: Monitor) {
        if window == nil {
            let model = DashboardData(monitor: monitor)
            let view = DashboardRoot(model: model, onNavigate: { [weak self] page in
                self?.resize(for: page)
            })
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.contentViewController = NSHostingController(rootView: view)
            window.isReleasedWhenClosed = false
            window.title = "电池管家仪表板"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.minSize = .init(width: 680, height: 520)
            window.delegate = self
            self.window = window
            data = model
            resize(for: .overview)
            window.center()
        }
        data?.refresh()
        if timer == nil {
            let refresh = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
                if self?.window?.isVisible == true { self?.data?.refresh() }
            }
            refresh.tolerance = 1
            RunLoop.main.add(refresh, forMode: .common)
            timer = refresh
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func resize(for page: DashboardPage) {
        guard let window else { return }
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        let old = window.frame
        let width = min(visible.width, page == .overview ? 1100 : 700)
        let height = min(visible.height, 700)
        let x = min(visible.maxX - width, max(visible.minX, old.midX - width / 2))
        let y = min(visible.maxY - height, max(visible.minY, old.maxY - height))
        window.setFrame(.init(x: x, y: y, width: width, height: height), display: true)
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
    }
}

struct BoardPoint: Identifiable {
    let date: Date
    let value: Double
    var id: Date { date }
}

struct DashboardTelemetry {
    let battery: Battery?
    let amperes, volts, load, input, adapterAmps, adapterVolts: Double?
    let ratedPower, rawCapacity, maxCapacity, design: Int?
    let condition: String?
    let sampled = Date()

    init() {
        battery = Battery.read(includeHealth: true)
        let sys = Battery.devices("AppleSmartBattery").first ?? [:]
        let pack = Battery.devices("AppleSmartBatteryPack").first?["BatteryData"] as? [String: Any] ?? [:]
        let telemetry = sys["PowerTelemetryData"] as? [String: Any] ?? [:]
        let adapter = sys["AdapterDetails"] as? [String: Any] ?? [:]
        func n(_ dict: [String: Any], _ key: String) -> Int? { (dict[key] as? NSNumber)?.intValue }
        func milli(_ dict: [String: Any], _ key: String) -> Double? { n(dict, key).map { Double($0) / 1000 } }
        amperes = milli(sys, "Amperage")
        volts = milli(sys, "Voltage")
        load = battery?.systemWatts
        input = battery?.inputWatts
        adapterAmps = milli(telemetry, "SystemCurrentIn")
        adapterVolts = milli(telemetry, "SystemVoltageIn")
        ratedPower = n(adapter, "Watts")
        rawCapacity = n(pack, "AppleRawCurrentCapacity") ?? n(sys, "AppleRawCurrentCapacity")
        maxCapacity = battery?.maximumMAh
        design = battery?.designMAh
        switch battery?.healthCondition?.lowercased() {
        case "good", "normal": condition = "正常"
        case "service recommended", "service battery", "check battery": condition = "建议维修"
        case "fair", "replace soon": condition = "建议近期更换"
        case "poor", "replace now": condition = "建议更换"
        default: condition = battery?.healthCondition
        }
    }
    var health: Double? {
        guard let design, design > 0, let maxCapacity else { return nil }
        return Double(maxCapacity) * 100 / Double(design)
    }
    func number(_ value: Double?, _ unit: String, decimals: Int = 1) -> String {
        value.map { String(format: "%.*f %@", decimals, $0, unit) } ?? "—"
    }
    func integer(_ value: Int?, _ unit: String) -> String { value.map { "\($0)\(unit)" } ?? "—" }
}

final class DashboardData: ObservableObject {
    weak var monitor: Monitor?
    @Published var live = DashboardTelemetry()
    @Published var page: DashboardPage = .overview
    private(set) var percentHistory: [BoardPoint] = []
    private(set) var temperatureHistory: [BoardPoint] = []
    private(set) var loadHistory: [BoardPoint] = []
    private(set) var healthHistory: [BoardPoint] = []
    private var historyRefresh: Date = .distantPast
    init(monitor: Monitor) { self.monitor = monitor }

    func refresh() {
        let s = DashboardTelemetry()
        if s.sampled.timeIntervalSince(historyRefresh) > 30 {
            let saved = BatteryHistory.shared.recentSeries(hours: 24)
            percentHistory = saved.map { BoardPoint(date: $0.date, value: Double($0.percent)) }
            temperatureHistory = saved.compactMap { point in
                point.temperature.map { BoardPoint(date: point.date, value: $0) }
            }
            loadHistory = saved.compactMap { p in p.loadWatts.map { BoardPoint(date: p.date, value: $0) } }
            healthHistory = saved.compactMap { p in p.health.map { BoardPoint(date: p.date, value: $0) } }
            historyRefresh = s.sampled
        }
        live = s
    }

    func menu(_ prefix: String) -> NSMenu? {
        monitor?.dashboardMenu().items.first(where: { $0.title.hasPrefix(prefix) })?.submenu
    }
}

private struct DashboardRoot: View {
    @ObservedObject var model: DashboardData
    let onNavigate: (DashboardPage) -> Void
    @Environment(\.colorScheme) var scheme
    private let sections: [(String,[DashboardPage])] = [
        ("电池保养",[.charge,.sleep,.energy]), ("自动化",[.schedule,.shortcuts]), ("外观",[.popup,.status,.other])
    ]

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                nav(.overview).padding(.top, 44)
                Divider().padding(.vertical, 7)
                ForEach(sections, id: \.0) { section in
                    Text(section.0).font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 10).padding(.top, 8)
                    ForEach(section.1, id: \.self) { nav($0) }
                }
                Spacer()
                HStack {
                    Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }.help("退出电池管家")
                    Spacer()
                    Button { BatteryHistory.shared.show() } label: { Image(systemName: "chart.xyaxis.line") }.help("电池历史")
                    Button { select(.other) } label: { Image(systemName: "gearshape") }.help("其他设置")
                }.buttonStyle(.borderless).padding([.horizontal,.bottom], 9)
            }.padding(.horizontal, 12).frame(width: 200)
                .background(.ultraThinMaterial)
            Divider()
            if model.page == .overview {
                DashboardOverview(model: model, openCharge: { select(.charge) })
            } else {
                DashboardSettings(model: model).id(model.page)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinearGradient(colors: scheme == .dark ? [Color(white: 0.13),Color(white: 0.22)] :
                                    [Color(white: 0.96),Color(white: 0.91)], startPoint: .top, endPoint: .bottom))
        .ignoresSafeArea()
    }
    private func select(_ page: DashboardPage) {
        if page == model.page { return }
        model.page = page
        onNavigate(page)
    }
    private func nav(_ p: DashboardPage) -> some View {
        Button { select(p) } label: {
            HStack(spacing: 9) {
                Image(systemName: p.icon).frame(width: 18)
                Text(p.rawValue)
                Spacer()
            }.font(.system(size: 13, weight: model.page == p ? .semibold : .medium))
                .foregroundStyle(model.page == p ? Color.accentColor : Color.primary)
                .padding(.horizontal, 11).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 9).fill(model.page == p ? Color.secondary.opacity(0.17) : .clear))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("dashboard-" + p.rawValue)
    }
}

struct BoardCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 19).fill(scheme == .dark ? Color(white: 0.27) : .white))
            .overlay(RoundedRectangle(cornerRadius: 19).strokeBorder(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(scheme == .dark ? 0.33 : 0.12), radius: 5, y: 2)
    }
}

private struct DashboardOverview: View {
    @ObservedObject var model: DashboardData
    let openCharge: () -> Void
    var s: DashboardTelemetry { model.live }
    @State private var expandedPower = false

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Button { expandedPower.toggle() } label: {
                        HStack {
                            stripItem("powerplug.fill","电源适配器",s.number(s.input,"W"),.yellow)
                            Divider().frame(height: 14)
                            stripItem("laptopcomputer","MacBook",s.number(s.load,"W"),.blue)
                            Divider().frame(height: 14)
                            stripItem("battery.75","电池",s.number(s.battery?.netBatteryWatts,"W"),.green)
                            Spacer()
                            Image(systemName: expandedPower ? "chevron.up" : "chevron.down")
                        }.padding(.horizontal, 16).frame(height: 35).background(.regularMaterial, in: Capsule())
                    }.buttonStyle(.plain).help("展开电源信息")
                    if expandedPower {
                        BoardCard { HStack { Text("适配器额定功率"); Spacer(); Text(s.integer(s.ratedPower," W")); Button("供电详情…") { PowerDetails.shared.show() } } }
                    }
                    HStack(alignment: .top, spacing: 16) {
                        spec("电池规格","bolt.fill",[
                            ("电流",s.number(s.amperes,"A",decimals: 2)),("电压",s.number(s.volts,"V",decimals: 2)),
                            ("功率",s.number(s.battery?.netBatteryWatts,"W",decimals: 2)),("系统负载",s.number(s.load,"W",decimals: 2)),
                            ("低电量模式",ProcessInfo.processInfo.isLowPowerModeEnabled ? "已开启" : "已关闭"),("电池电量",s.integer(s.rawCapacity," mAh")),("充满 / 剩余时间",s.integer(s.battery?.minutesToFull ?? s.battery?.minutesToEmpty," 分钟"))])
                        spec("电池健康","heart.fill",[
                            ("设计容量",s.integer(s.design," mAh")),("最大容量",s.integer(s.maxCapacity," mAh") + (s.health.map { String(format: "（%.0f%%）", $0) } ?? "")),
                            ("macOS 状态",s.condition ?? "未报告"),("系统最大容量",s.integer(s.battery?.systemHealthPercent,"%")),("循环次数",s.integer(s.battery?.cycles,""))])
                        spec("电源适配器规格","powerplug.fill",[
                            ("电流",s.number(s.adapterAmps,"A",decimals: 2)),("电压",s.number(s.adapterVolts,"V",decimals: 2)),
                            ("实测功率",s.number(s.input,"W",decimals: 2)),("额定功率",s.integer(s.ratedPower," W")),("额定电压 / 电流",s.number(s.battery?.adapterRatedVolts,"V") + " / " + s.number(s.battery?.adapterRatedAmps,"A"))])
                    }
                    HStack(alignment: .top, spacing: 16) {
                        VStack(spacing: 20) {
                            chart("电池电量",s.integer(s.battery?.percent,"%"),"battery.75", model.percentHistory,.green, "%")
                            chart("系统负载",s.number(s.load,"W"),"bolt.circle",model.loadHistory,.purple," W")
                        }
                        VStack(spacing: 20) {
                            chart("电池温度",s.number(s.battery?.celsius,"°C"),"thermometer.medium",model.temperatureHistory,.blue," °C")
                            chart("最大容量",s.number(s.health,"%",decimals: 0),"heart.fill",model.healthHistory,.orange,"%")
                        }
                        VStack(alignment: .leading,spacing: 12) {
                            Text("使用大量能耗的 App").font(.caption).foregroundStyle(.secondary)
                            BoardCard { Button("查看进程 CPU 占用…") { PowerDetails.shared.show() }.buttonStyle(.borderless).frame(maxWidth: .infinity, minHeight: 34) }
                            Text("校准").font(.caption).foregroundStyle(.secondary)
                            BoardCard { Button("查看校准设置…", action: openCharge).buttonStyle(.borderless) }
                            Text("手动睡眠控制").font(.caption).foregroundStyle(.secondary)
                            BoardCard { DashboardMenuButton(title: "限时阻止睡眠", symbol: "moon", menu: { model.menu("限时防自动睡眠") }) }
                            Button("查看电池历史…") { BatteryHistory.shared.show() }.buttonStyle(.borderless)
                        }.frame(width: max(145, (geometry.size.width - 76) / 3))
                    }
                }.padding(20)
            }
        }
    }
    func stripItem(_ icon: String, _ title: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 5) { Image(systemName: icon).foregroundStyle(color); Text(title).foregroundStyle(.secondary); Text(value).monospacedDigit().fontWeight(.semibold) }.font(.caption)
    }
    func spec(_ title: String, _ icon: String, _ rows: [(String,String)]) -> some View {
        BoardCard {
            VStack(alignment: .leading, spacing: 4) {
                Label(title,systemImage: icon).font(.system(size: 12, weight: .semibold)).padding(.bottom,4)
                ForEach(rows,id: \.0) { title,value in
                    HStack { Text(title).foregroundStyle(.secondary); Spacer(minLength: 4); Text(value).monospacedDigit() }.font(.system(size: 11))
                }
                Spacer(minLength: 0)
            }.frame(minHeight:138)
        }
    }
    func chart(_ name: String, _ value: String, _ icon: String, _ values: [BoardPoint], _ color: Color, _ unit: String) -> some View {
        VStack(alignment:.leading,spacing: 8) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            HStack { Text(value).bold().monospacedDigit(); Spacer(); Image(systemName: icon).foregroundStyle(.secondary) }
            BoardCard {
                DashboardChart(points: values,color: color).frame(height:148)
                    .accessibilityLabel(name + "趋势").accessibilityValue(value)
                    .overlay { if values.isEmpty { Text("等待采样").font(.caption).foregroundStyle(.secondary) } }
            }.help(values.count < 2 ? "至少两次采样后显示变化趋势" : "\(values.count) 个真实采样点")
        }.frame(maxWidth:.infinity)
    }
}

struct DashboardChart: View {
    let points: [BoardPoint]
    let color: Color
    var body: some View {
        Canvas { context, size in
            guard let first = points.first, let last = points.last else { return }
            let low = points.map(\.value).min()!, high = points.map(\.value).max()!
            let pad = max(1, (high - low) * 0.1)
            let duration = max(1, last.date.timeIntervalSince(first.date))
            var line = Path()
            for (i,p) in points.enumerated() {
                let x = size.width * p.date.timeIntervalSince(first.date) / duration
                let y = size.height * (1 - (p.value-low+pad)/(high-low+2*pad))
                if i == 0 { line.move(to: .init(x: x, y: y)) }
                else { line.addLine(to: .init(x:x,y:y)) }
                if points.count == 1 { context.fill(Path(ellipseIn: .init(x: x, y: y-2, width: 4, height: 4)), with: .color(color)) }
            }
            context.stroke(line, with: .color(color), lineWidth: 2)
            if points.count > 1 {
                var area = line
                area.addLine(to: CGPoint(x:size.width,y:size.height))
                area.addLine(to: CGPoint(x:0,y:size.height))
                area.closeSubpath()
                context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.3),color.opacity(0.02)]),
                                                          startPoint: .zero,endPoint: CGPoint(x:0,y:size.height)))
            }
        }
    }
}
