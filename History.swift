import AppKit
import SwiftUI
import Charts
import UniformTypeIdentifiers
import SQLite3

struct Reading: Identifiable {
    let date: Date
    let percent: Int
    let temperature: Double?
    let pluggedIn: Bool
    let charging: Bool
    let netWatts, loadWatts, inputWatts, health: Double?
    var id: Date { date }
}

private struct HistoryError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class BatteryHistory: ObservableObject {
    static let shared = BatteryHistory()
    @Published fileprivate var readings: [Reading] = []
    @Published fileprivate var errorMessage: String?
    private var database: OpaquePointer?
    private var window: NSWindow?
    private var last = Date.distantPast
    private static let month: TimeInterval = 30 * 86400

    private let storeURL: URL?
    init(storeURL: URL? = nil) { self.storeURL = storeURL }
    deinit { sqlite3_close(database) }

    private func openDatabase() throws {
        if database != nil { return }
        let manager = FileManager.default
        let directory = try storeURL?.deletingLastPathComponent() ?? manager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("电池管家", isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = (storeURL ?? directory.appendingPathComponent("history.sqlite")).path
        var handle: OpaquePointer?
        guard sqlite3_open(path, &handle) == SQLITE_OK else {
            sqlite3_close(handle)
            throw HistoryError(message: "无法打开电池历史数据库。")
        }
        database = handle
        sqlite3_busy_timeout(handle, 1500)
        do {
            try execute("BEGIN IMMEDIATE")
            try execute("CREATE TABLE IF NOT EXISTS readings (time INTEGER PRIMARY KEY, percent INTEGER NOT NULL, temperature REAL, plugged INTEGER NOT NULL, charging INTEGER NOT NULL)")
            var columns: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "PRAGMA table_info(readings)", -1, &columns, nil) == SQLITE_OK else { throw sqliteError() }
            var names = Set<String>()
            while sqlite3_step(columns) == SQLITE_ROW {
                names.insert(String(cString: sqlite3_column_text(columns, 1)))
            }
            sqlite3_finalize(columns)
            for name in ["net_w", "load_w", "input_w", "health_pct"] where !names.contains(name) {
                try execute("ALTER TABLE readings ADD COLUMN " + name + " REAL")
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            database = nil
            sqlite3_close(handle)
            throw error
        }
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw sqliteError() }
    }

    private func sqliteError() -> HistoryError {
        HistoryError(message: "电池历史读写失败：" + String(cString: sqlite3_errmsg(database)))
    }

    func sample(percent: Int, temperature: Double?, pluggedIn: Bool, charging: Bool,
                netWatts: Double?, loadWatts: Double?, inputWatts: Double?, health: Double?) {
        let now = Date()
        guard (0...100).contains(percent), now.timeIntervalSince(last) >= 300 || now < last else { return }
        do {
            try openDatabase()
            let time = Int64(now.timeIntervalSince1970)
            let cutoff = time - Int64(Self.month)
            var insert: OpaquePointer?
            let sql = "INSERT OR IGNORE INTO readings(time,percent,temperature,plugged,charging,net_w,load_w,input_w,health_pct) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)"
            guard sqlite3_prepare_v2(database, sql, -1, &insert, nil) == SQLITE_OK else { throw sqliteError() }
            defer { sqlite3_finalize(insert) }
            sqlite3_bind_int64(insert, 1, time)
            sqlite3_bind_int(insert, 2, Int32(percent))
            if let temperature, temperature.isFinite { sqlite3_bind_double(insert, 3, temperature) }
            else { sqlite3_bind_null(insert, 3) }
            sqlite3_bind_int(insert, 4, pluggedIn ? 1 : 0)
            sqlite3_bind_int(insert, 5, charging ? 1 : 0)
            for (index, value) in [netWatts, loadWatts, inputWatts, health].enumerated() {
                if let value, value.isFinite { sqlite3_bind_double(insert, Int32(index + 6), value) }
                else { sqlite3_bind_null(insert, Int32(index + 6)) }
            }
            guard sqlite3_step(insert) == SQLITE_DONE else { throw sqliteError() }
            try execute("DELETE FROM readings WHERE time < " + String(cutoff))
            last = now
            errorMessage = nil
            if window?.isVisible == true { try reload() }
        } catch { errorMessage = error.localizedDescription }
    }

    private func reload() throws {
        try openDatabase()
        var select: OpaquePointer?
        let sql = "SELECT time, percent, temperature, plugged, charging, net_w, load_w, input_w, health_pct FROM readings WHERE time >= ? ORDER BY time"
        guard sqlite3_prepare_v2(database, sql, -1, &select, nil) == SQLITE_OK else { throw sqliteError() }
        defer { sqlite3_finalize(select) }
        sqlite3_bind_int64(select, 1, Int64(Date().timeIntervalSince1970 - Self.month))
        func number(_ index: Int32) -> Double? {
            sqlite3_column_type(select, index) == SQLITE_NULL ? nil : sqlite3_column_double(select, index)
        }
        var result: [Reading] = []
        var step = sqlite3_step(select)
        while step == SQLITE_ROW {
            result.append(Reading(date: Date(timeIntervalSince1970: sqlite3_column_double(select, 0)),
                                  percent: Int(sqlite3_column_int(select, 1)),
                                  temperature: sqlite3_column_type(select, 2) == SQLITE_NULL ? nil : sqlite3_column_double(select, 2),
                                  pluggedIn: sqlite3_column_int(select, 3) != 0,
                                  charging: sqlite3_column_int(select, 4) != 0,
                                  netWatts: number(5), loadWatts: number(6), inputWatts: number(7), health: number(8)))
            step = sqlite3_step(select)
        }
        guard step == SQLITE_DONE else { throw sqliteError() }
        readings = result
    }

    func recentSeries(hours: Int) -> [Reading] {
        do { try reload() } catch { errorMessage = error.localizedDescription; return [] }
        let cutoff = Date().addingTimeInterval(-Double(hours) * 3600)
        return readings.filter { $0.date >= cutoff }
    }

    func show() {
        do { try reload() } catch { errorMessage = error.localizedDescription }
        if window == nil {
            let controller = NSHostingController(rootView: HistoryView(history: self))
            let panel = NSWindow(contentViewController: controller)
            panel.title = "电池历史"
            panel.isReleasedWhenClosed = false
            panel.setContentSize(NSSize(width: 600, height: 430))
            panel.center()
            window = panel
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    fileprivate func export(_ visible: [Reading]) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "电池历史.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try Self.csv(visible).write(to: url, atomically: true, encoding: .utf8) }
        catch { errorMessage = error.localizedDescription }
    }

    static func csv(_ visible: [Reading]) -> String {
        let date = ISO8601DateFormatter()
        var csv = "time_utc,percent,temperature_c,plugged_in,charging,net_w,load_w,input_w,capacity_ratio_pct\n"
        for reading in visible {
            let temperature = reading.temperature.map { String($0) } ?? ""
            let power = [reading.netWatts, reading.loadWatts, reading.inputWatts, reading.health].map { value in value.map { String($0) } ?? "" }
            csv += ([date.string(from: reading.date), String(reading.percent), temperature,
                    String(reading.pluggedIn), String(reading.charging)] + power).joined(separator: ",") + "\n"
        }
        return csv
    }
}

private struct HistoryView: View {
    @ObservedObject var history: BatteryHistory
    @State private var days = 1
    @State private var series = "电池温度（°C）"
    private func value(_ point: Reading) -> Double? {
        switch series {
        case "电池净功率（W）": return point.netWatts
        case "系统负载（W）": return point.loadWatts
        case "适配器输入（W）": return point.inputWatts
        default: return point.temperature
        }
    }

    var body: some View {
        let cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        let visible = history.readings.filter { $0.date >= cutoff }
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Picker("时段", selection: $days) {
                    Text("24 小时").tag(1)
                    Text("7 天").tag(7)
                    Text("30 天").tag(30)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 240)
                Spacer()
                Button("导出 CSV…") { history.export(visible) }.disabled(visible.isEmpty)
            }
            if let problem = history.errorMessage { Text(problem).foregroundStyle(.red) }
            if visible.isEmpty {
                Text("这段时间还没有采样。打开电池管家后，每五分钟记录一次。").frame(maxHeight: .infinity)
            } else {
                Text("电量（%）").font(.headline)
                Chart(visible) { point in
                    PointMark(x: .value("时间", point.date), y: .value("电量", point.percent))
                        .symbolSize(12).foregroundStyle(Color.accentColor)
                }.chartYScale(domain: 0...100).chartXScale(domain: cutoff...Date())
                Picker("第二张图", selection: $series) {
                    ForEach(["电池温度（°C）","电池净功率（W）","系统负载（W）","适配器输入（W）"], id: \.self) { Text($0) }
                }.fixedSize()
                Chart(visible) { point in
                    if let temperature = value(point) {
                        PointMark(x: .value("时间", point.date), y: .value(series, temperature))
                            .symbolSize(12).foregroundStyle(.orange)
                    }
                }.chartXScale(domain: cutoff...Date())
                Text("共 \(visible.count) 条采样 · 仅记录应用运行期间，保留最近 30 天").foregroundStyle(.secondary)
            }
        }.padding(22).frame(minWidth: 490, minHeight: 370)
    }
}
