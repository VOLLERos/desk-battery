import Foundation
import SQLite3

@main
enum AutomationCheck {
    static func main() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir, withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        var events = LevelCrossings()
        func level(_ n: Int?, ac: Bool = true, target: Int = 80) -> String? {
            events.update(percent:n, plugged:ac, low:20, target:target)
        }
        precondition(level(79) == nil && level(80) != nil && level(80) == nil && level(81) == nil)
        precondition(level(18, ac:false) == nil && level(21, ac:false) == nil && level(19, ac:false) != nil)
        precondition(level(nil) == nil && level(99) == nil && level(100,target:100) == nil)
        let historyURL = dir.appendingPathComponent("legacy.sqlite")
        var db: OpaquePointer?
        precondition(sqlite3_open(historyURL.path, &db) == SQLITE_OK)
        let sql = "CREATE TABLE readings(time INTEGER PRIMARY KEY,percent INTEGER NOT NULL,temperature REAL,plugged INTEGER NOT NULL,charging INTEGER NOT NULL); INSERT INTO readings VALUES(strftime('%s','now')-600,83,27.5,1,0)"
        precondition(sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK)
        sqlite3_close(db)
        let history = BatteryHistory(storeURL:historyURL)
        history.sample(percent:82, temperature:29, pluggedIn:true,charging:false,netWatts:-3.2,loadWatts:16.5,inputWatts:13.3,health:98)
        history.sample(percent:81, temperature:nil, pluggedIn:true,charging:false,netWatts:nil,loadWatts:nil,inputWatts:nil,health:nil)
        let saved = BatteryHistory(storeURL:historyURL).recentSeries(hours:24)
        precondition(saved.count == 2 && saved[0].percent == 83 && saved[0].netWatts == nil && saved[1].netWatts == -3.2)
        let csv = BatteryHistory.csv(saved)
        precondition(csv.contains("true,false,,,,\n") && csv.contains("true,false,-3.2,16.5,13.3,98.0"))
        let policyFile = dir.appendingPathComponent("policy")
        try Data([1,0,0,36] + Array(repeating:UInt8(0),count:12)).write(to:policyFile)
        let initial = GuardPolicy.access(path:policyFile.path)
        precondition(initial == GuardPolicy())
        let updated = GuardPolicy.access(path:policyFile.path) { $0.thermal = true; $0.afterQuit = true; $0.holdUntil = 4600 }
        precondition(updated?.holdAfterQuit(at:1000) == true && updated?.holdAfterQuit(at:999) == false)
        precondition(updated?.holdAfterQuit(at:4600) == false && updated == GuardPolicy.access(path:policyFile.path))
        precondition(GuardPolicy.access(path:policyFile.path) { $0.threshold = 95 } == nil)
        try Data([255]).write(to:policyFile)
        precondition(GuardPolicy.access(path:policyFile.path) == nil)
        let sleepGuard = SleepGuard()
        func listed() throws -> Bool {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath:"/usr/bin/pmset"); p.arguments = ["-g","assertions"]; p.standardOutput = pipe
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let pid = ProcessInfo.processInfo.processIdentifier
            return String(decoding:data,as:UTF8.self).components(separatedBy:"\n").contains {
                $0.contains("pid \(pid)(") && $0.contains("PreventUserIdleSystemSleep")
            }
        }
        for (enabled,sleeping,ac,percent,want) in [
            (true,false,true,79,true),(true,false,true,80,false),(true,false,true,78,true),
            (true,false,false,78,false),(true,false,true,70,true),(true,true,true,70,false),
            (false,false,true,70,false)] {
            sleepGuard.reconcile(enabled:enabled,sleeping:sleeping,plugged:ac,percent:percent,target:80)
            let state = try listed()
            precondition(sleepGuard.active == want && state == want)
        }
        print("通过：旧 SQLite 无损升级、四个新增字段/CSV/空值、通知跨线去重、试验设置读回与退出租约边界、pmset 按 PID 确认防睡眠断言创建与释放。")
    }
}
