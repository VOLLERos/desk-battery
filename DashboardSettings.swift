import AppKit
import SwiftUI

/// Presents the same NSMenu as the status item so scheduled and manual actions share validation.
struct DashboardMenuButton: NSViewRepresentable {
    let title: String
    let symbol: String
    let menu: () -> NSMenu?

    final class Click: NSObject {
        var source: (() -> NSMenu?)?
        @objc func open(_ button: NSButton) {
            guard let menu = source?() else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -3), in: button)
        }
    }

    func makeCoordinator() -> Click { Click() }
    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(Click.open(_:)))
        button.bezelStyle = .rounded
        button.imagePosition = .imageLeading
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }
    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.source = menu
        button.title = title
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.image?.size = .init(width: 13,height: 13)
        button.setAccessibilityLabel(title)
    }
}

struct DashboardSettings: View {
    @ObservedObject private var assistant = ChargeAssistant.shared
    @AppStorage("below80") private var below80 = false
    @AppStorage("allowSleepOnUnplug") private var allowSleepOnUnplug = true
    @AppStorage("manualSleepFloor") private var manualSleepFloor = 20
    @AppStorage("cpuThreshold") private var cpuThreshold = 20
    @AppStorage("includeBackground") private var includeBackground = false
    @AppStorage("levelAlerts") private var levelAlerts = false
    @AppStorage("lowThreshold") private var lowThreshold = 20
    @AppStorage("metricSpacing") private var metricSpacing = 6
    @AppStorage("refreshSeconds") private var refreshSeconds = 5
    @AppStorage("menuRightClickPanel") private var rightClickPanel = false
    @AppStorage("appearance") private var appearance = "系统"
    @AppStorage("showDock") private var showDock = false
    @State private var notificationStatus = ""
    @State private var sleepAdvanced = false
    @ObservedObject var model: DashboardData
    @AppStorage("sleep") private var preventSleep = false
    @AppStorage("sleepFollowsLimit") private var sleepFollowsLimit = true
    @AppStorage("sleepTarget") private var sleepTarget = 80
    @AppStorage("temperature") private var temperature = 36
    @AppStorage("menuMetric") private var metric = "电量"

    @AppStorage("showPopupOnLaunch") private var showPopupOnLaunch = false
    @AppStorage("popupShowPercent") private var popupShowPercent = true
    @AppStorage("additionalMenuMetrics") private var moreMetrics = ""
    private var chosen: [String] {
        [metric] + moreMetrics.split(separator: "|").map(String.init).filter { $0 != metric }
    }
    private func row<End: View>(_ name: String, _ icon: String, @ViewBuilder end: () -> End) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon).frame(width: 18).foregroundStyle(.secondary)
            Text(name).fontWeight(.medium)
            Spacer(minLength: 10)
            end()
        }.frame(minHeight: 34)
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                switch model.page {
                case .overview: EmptyView()
                case .charge: charge
                case .sleep: sleep
                case .energy: energy
                case .schedule: schedule
                case .shortcuts: shortcuts
                case .popup: popup
                case .status: status
                case .other: other
                }
            }.padding(.horizontal,20).padding(.top,24).padding(.bottom,22)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    @ViewBuilder private var charge: some View {
        row("充电上限","battery.75") {
            DashboardMenuButton(title: (assistant.config?.limit ?? model.monitor?.displayedLimit).map { "\($0) %" } ?? "读取上限…",
                                symbol: "chevron.up.chevron.down") { model.menu("系统充电上限") }
        }
        row("允许低于 80% 的充电上限","exclamationmark.triangle") {
            Toggle("",isOn:$below80).labelsHidden().toggleStyle(.switch)
        }
        if below80 {
            row("助手充电上限","battery.50") {
                Menu(assistant.config.map { "\($0.limit)%" } ?? "需连接助手") {
                    ForEach(50..<80, id: \.self) { n in
                        Button("\(n)%") { assistant.perform(.limit(n)) }.disabled(!assistant.allows(.limit(n)))
                    }
                }.fixedSize().disabled(assistant.caps == nil)
            }
        }
        row("自动放电","bolt.slash") {
            Toggle("",isOn:Binding(get: { assistant.policy?.automaticDischarge == true }, set: { enabled in
                assistant.editPolicy { $0.automaticDischarge = enabled }
                if !enabled, let deadline = assistant.config?.adapterDisableUntil,
                   deadline == assistant.ownedDischargeDeadline { assistant.perform(.restoreAdapter) }
            })).labelsHidden().toggleStyle(.switch).disabled(assistant.policy == nil || !assistant.allows(.discharge))
        }
        row("航海模式","paperplane.fill") { Text("回落后重新充电").foregroundStyle(.secondary) }
        BoardCard {
            row("差异","arrow.down.right") {
                Picker("差异",selection: Binding(get: { assistant.config?.lowerLimitDelta ?? 5 },
                    set: { assistant.perform(.delta($0)) })) {
                        ForEach(0...20,id:\.self) { Text("\($0)%").tag($0) }
                    }.labelsHidden().fixedSize().disabled(!assistant.allows(.delta(5)))
            }
            Text(assistant.allows(.delta(5)) ? "下次回充取决于助手设定的差异。" : "原生模式由 macOS 决定回充幅度。").font(.caption).foregroundStyle(.secondary)
        }
        row("过热保护","flame") {
            policyToggle(assistant.policy?.thermal ?? false) { policy, enabled in
                policy.thermal = enabled; policy.threshold = temperature
            }
        }.padding(.top, 9)
        BoardCard {
            HStack {
                Spacer()
                Text("最高温度")
                Picker("提醒温度", selection: $temperature) {
                    ForEach(25...45, id: \.self) { Text("\($0) °C").tag($0) }
                }.labelsHidden().fixedSize().onChange(of:temperature) { value in
                    if assistant.policy?.thermal == true { assistant.editPolicy { $0.threshold = value } }
                }
                Text("当前温度").foregroundStyle(.secondary)
                Text(model.live.number(model.live.battery?.celsius,"°C")).monospacedDigit()
                Spacer()
            }.frame(minHeight: 30)
        }
        row("校准模式","slider.horizontal.3") {
            Button("开始校准") { assistant.perform(.calibrate) }.disabled(!assistant.allows(.calibrate))
        }.padding(.top, 12)
        BoardCard {
            HStack {
                calibration("battery.25","放电至","\(assistant.config?.calibrationDischargeThreshold ?? 10)%")
                Image(systemName: "chevron.right")
                calibration("battery.100","充电至","100%")
                Image(systemName: "chevron.right")
                calibration("clock","保持满电","\(assistant.config?.calibrationHoldDurationMinutes ?? 120) 分钟")
                Image(systemName: "chevron.right")
                calibration("battery.75","恢复至","原上限")
            }.foregroundStyle(.secondary)
            if let progress = assistant.calibration { Text(progress.label).font(.caption) }
            Divider()
            HStack {
                DashboardMenuButton(title:"定时校准…",symbol:"clock.arrow.circlepath") { model.menu("定时充电上限") }
                Spacer()
                Button("取消校准") { assistant.perform(.cancelCalibration) }.disabled(!assistant.allows(.cancelCalibration) || assistant.calibration?.canCancel != true)
            }
        }
    }

    private func calibration(_ icon: String, _ name: String, _ value: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon).font(.title3)
            Text(name)
            Text(value).monospacedDigit()
        }.font(.caption).frame(maxWidth:.infinity)
    }

    @ViewBuilder private var sleep: some View {
        row("达到充电上限前阻止睡眠","moon.fill") {
            Toggle("达到充电上限前阻止睡眠",isOn:$preventSleep).labelsHidden().toggleStyle(.switch)
        }
        BoardCard {
            row("跟随当前充电上限","arrow.triangle.2.circlepath") {
                Toggle("",isOn:$sleepFollowsLimit).labelsHidden().toggleStyle(.switch)
            }
            row(sleepFollowsLimit ? "上限未知时使用" : "防睡眠目标","battery.75") {
                Picker("防睡眠目标",selection:$sleepTarget) {
                    ForEach(Array(stride(from:50,through:100,by:5)),id:\.self) { Text("\($0)%").tag($0) }
                }.labelsHidden().fixedSize()
            }
        }
        row("手动睡眠控制","moon.zzz") {
            DashboardMenuButton(title:"限时阻止睡眠…",symbol:"clock") { model.menu("限时防自动睡眠") }
        }
        BoardCard {
            row("在以下电量时重新允许睡眠","battery.25") {
                Text("\(manualSleepFloor)%").monospacedDigit()
            }
            Slider(value:Binding(get:{Double(manualSleepFloor)}, set:{manualSleepFloor = Int($0)}),
                   in:5...95,step:5).accessibilityLabel("手动防睡眠电量下限")
            HStack { Text("5%"); Spacer(); Text("95%") }.font(.caption2).foregroundStyle(.secondary)
            Divider()
            row("拔下充电器时重新允许睡眠","powerplug") {
                Toggle("",isOn:$allowSleepOnUnplug).toggleStyle(.switch).labelsHidden()
            }
        }
        DisclosureGroup("显示高级设置", isExpanded: $sleepAdvanced) {
            row("睡眠时停充","powersleep") {
                hardwareToggle(assistant.config?.disableChargingPreSleep ?? false, action: AssistantAction.sleep)
            }
            row("退出时停充（最多 1 小时）","power") {
                policyToggle(assistant.policy?.afterQuit ?? false) { policy, enabled in
                    policy.afterQuit = enabled; policy.holdUntil = 0
                }
            }
        }
    }

    private func policyToggle(_ value: Bool, change: @escaping (inout GuardPolicy,Bool) -> Void) -> some View {
        HStack {
            Text(assistant.policy == nil ? "需安装并启动助手" : "停充效果待实测").font(.caption).foregroundStyle(.secondary)
            Toggle("",isOn: Binding(get: { value }, set: { enabled in assistant.editPolicy { change(&$0, enabled) } }))
                .labelsHidden().toggleStyle(.switch).disabled(assistant.policy == nil || assistant.caps == nil || AssistantClient.live.competing())
        }
    }

    private func hardwareToggle(_ value: Bool, action: @escaping (Bool) -> AssistantAction) -> some View {
        Toggle("", isOn: Binding(get: { value }, set: { assistant.perform(action($0)) }))
            .labelsHidden().toggleStyle(.switch).disabled(!assistant.allows(action(!value))).help(assistant.message)
    }

    @ViewBuilder private var energy: some View {
        row("显示 CPU 占用高于","gauge.medium") {
            Picker("CPU 阈值",selection:$cpuThreshold) {
                ForEach([10,20,50,80],id:\.self) { Text("\($0)%").tag($0) }
            }.labelsHidden().fixedSize()
        }
        row("包含后台进程","list.bullet") { Toggle("", isOn:$includeBackground).labelsHidden().toggleStyle(.switch) }
        row("低电量模式","leaf") { Text(ProcessInfo.processInfo.isLowPowerModeEnabled ? "已开启" : "已关闭").foregroundStyle(.secondary) }
        row("系统负载","bolt.fill") { Text(model.live.number(model.live.load,"W")) }
        row("供电与进程详情","laptopcomputer") { Button("查看详情…") { PowerDetails.shared.show() } }
        row("系统电池设置","gear") { Button("打开…") { openSystemSettings() } }
    }
    @ViewBuilder private var schedule: some View {
        row("定时充电上限","calendar.badge.clock") {
            DashboardMenuButton(title:"管理计划…",symbol:"calendar") { model.menu("定时充电上限") }
        }
        BoardCard { Text("按星期与时间调整上限、临时充满或开始校准。仅在本程序运行且 Mac 醒着时执行。后两项需助手支持。").foregroundStyle(.secondary) }
    }
    @ViewBuilder private var shortcuts: some View {
        row("可用的快捷指令","square.stack.3d.up") {
            Button("打开“快捷指令” App") {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.apple.shortcuts") {
                    NSWorkspace.shared.openApplication(at:url, configuration:.init())
                }
            }
        }
        row("读取电池状态","square.stack.3d.up") {
            Button("复制命令") {
                if let path = Bundle.main.executableURL?.path {
                    NSPasteboard.general.clearContents()
                    let quoted = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
                    NSPasteboard.general.setString(quoted + " --status", forType: .string)
                }
            }
        }
        BoardCard { Text("在「快捷指令」中添加「运行 Shell 脚本」，粘贴此命令可读取电量、温度与充电状态。").foregroundStyle(.secondary) }
    }
    @ViewBuilder private var popup: some View {
        row("启动时显示","eye") {
            Toggle("启动时显示", isOn: $showPopupOnLaunch).labelsHidden().toggleStyle(.switch)
        }
        row("显示百分比","percent") {
            Toggle("显示百分比", isOn: $popupShowPercent).labelsHidden().toggleStyle(.switch)
        }
        Button("在编辑模式下打开") { model.monitor?.showPanelEditor() }.buttonStyle(.bordered).clipShape(Capsule())
    }
    @ViewBuilder private var status: some View {
        row("菜单栏项目间距","arrow.left.and.right") {
            Stepper("\(metricSpacing) 点",value:$metricSpacing,in:0...20).fixedSize()
        }
        row("菜单栏更新间隔","timer") {
            Stepper("\(refreshSeconds) 秒",value:$refreshSeconds,in:2...20)
                .onChange(of:refreshSeconds) { _ in model.monitor?.updateRefreshInterval() }.fixedSize()
        }
        row("菜单栏右击","cursorarrow.click") {
            Picker("右击操作",selection:$rightClickPanel) { Text("快捷菜单").tag(false); Text("同左击").tag(true) }.labelsHidden().fixedSize()
        }
        Label("已选菜单栏项目",systemImage:"menubar.rectangle").font(.headline)
        BoardCard {
            ScrollView(.horizontal,showsIndicators:false) {
                HStack { ForEach(chosen,id:\.self) { name in
                    Label(name,systemImage: metricIcon(name)).padding(.horizontal,9).padding(.vertical,6)
                        .background(.thinMaterial,in:RoundedRectangle(cornerRadius:7))
                        .contextMenu {
                            Button("向前移动") { moveMetric(name, by: -1) }.disabled(chosen.first == name)
                            Button("向后移动") { moveMetric(name, by: 1) }.disabled(chosen.last == name)
                        }.help("右键调整显示顺序")
                }}
            }
            .frame(minHeight: 44)
        }
        Label("菜单栏项目目录",systemImage:"book").font(.headline).padding(.top, 8)
        BoardCard {
            VStack(alignment: .leading,spacing: 13) {
                metricGroup("电池健康",["最大容量","循环次数"])
                metricGroup("电池规格",["电量","温度","电池净功率","电压","电流"])
                metricGroup("电源适配器规格",["适配器输入"])
                metricGroup("能源使用",["系统负载"])
                Divider()
                HStack { Spacer(); Button("重置") { metric = "电量"; moreMetrics = "" }; Button("清除附加项") { moreMetrics = "" }.disabled(moreMetrics.isEmpty) }
            }
        }
    }
    private func moveMetric(_ name: String, by offset: Int) {
        var list = chosen
        guard let index = list.firstIndex(of: name), list.indices.contains(index + offset) else { return }
        list.swapAt(index,index + offset)
        metric = list[0]
        moreMetrics = list.dropFirst().joined(separator: "|")
    }
    private func metricIcon(_ name: String) -> String {
        switch name {
        case "最大容量": return "heart"
        case "循环次数": return "arrow.clockwise"
        case "温度": return "thermometer.medium"
        case "电量": return "battery.75"
        case "适配器输入": return "powerplug"
        case "系统负载": return "laptopcomputer"
        default: return "bolt"
        }
    }
    private func metricGroup(_ title: String, _ names: [String]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.callout).fontWeight(.medium)
            HStack(spacing: 7) {
                ForEach(names,id:\.self) { name in
                    Button {
                        var list = chosen
                        if list.contains(name) {
                            guard list.count > 1 else { return }
                            list.removeAll { $0 == name }
                        } else { list.append(name) }
                        metric = list[0]
                        moreMetrics = list.dropFirst().joined(separator: "|")
                    } label: {
                        Label(name,systemImage:metricIcon(name)).font(.caption).padding(.horizontal,9).padding(.vertical,5)
                            .background(chosen.contains(name) ? Color.accentColor : .clear, in: Capsule())
                            .foregroundStyle(chosen.contains(name) ? Color.white : Color.primary)
                            .overlay(Capsule().stroke(Color.accentColor,lineWidth:1.5))
                    }.buttonStyle(.plain)
                    .accessibilityValue(chosen.contains(name) ? "已选择" : "未选择")
                }
            }
        }
    }
    @ViewBuilder private var other: some View {
        row("显示程序坞图标","dock.rectangle") {
            Toggle("",isOn:$showDock).labelsHidden().toggleStyle(.switch)
                .onChange(of:showDock) { NSApp.setActivationPolicy($0 ? .regular : .accessory) }
        }
        row("外观模式","circle.lefthalf.filled") {
            Picker("外观",selection:$appearance) { ForEach(["系统","浅色","深色"],id:\.self) { Text($0) } }
                .labelsHidden().fixedSize().onChange(of:appearance) { Monitor.setAppearance($0) }
        }
        row("MagSafe LED 指示充电状态","lightbulb") {
            hardwareToggle(assistant.config?.controlMagSafeLED == "enabled", action: AssistantAction.led)
        }
        Text(assistant.message).font(.caption).foregroundStyle(.secondary)
        Divider()
        row("电量通知","bell") {
            Toggle("",isOn:Binding(get:{levelAlerts},set:{ enabled in
                if enabled { LevelAlerts.shared.enable { notificationStatus = $0 } }
                else { levelAlerts = false; notificationStatus = "" }
            })).labelsHidden().toggleStyle(.switch)
        }
        row("电池供电时提醒","battery.25") {
            Picker("低电量",selection:$lowThreshold) {
                ForEach([10,15,20,25,30],id:\.self) { Text("\($0)%").tag($0) }
            }.fixedSize().labelsHidden()
        }
        Text(notificationStatus.isEmpty ? "接电达到防睡眠目标时也会提醒。" : notificationStatus)
            .font(.caption).foregroundStyle(.secondary)
        row("电池历史","chart.xyaxis.line") { Button("查看或导出…") { BatteryHistory.shared.show() } }
        row("系统电池设置","gear") { Button("打开…") { openSystemSettings() } }
        row("电池管家","info.circle") { Text(Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "—") }
    }

    private func openSystemSettings() {
        if let url = URL(string:"x-apple.systempreferences:com.apple.Battery-Settings.extension") { NSWorkspace.shared.open(url) }
    }
}
