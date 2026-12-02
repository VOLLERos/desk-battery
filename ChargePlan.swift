import Foundation
import CryptoKit

struct PlanUpdate: Codable {
    let previousDigest: String
    let plans: [ChargePlan]

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

enum ScheduledOperation: String, Codable {
    case full = "临时充满", calibration = "开始校准"
}

struct ChargePlan: Codable {
    var id = UUID()
    let hour: Int
    let minute: Int
    let weekdays: Set<Int>  // Calendar weekday numbers, Sunday = 1
    let percent: Int
    var enabledSince: Date?
    var lastRun: Date?
    var result: String?
    var operation: ScheduledOperation?


    func isDue(from previous: Date, to now: Date, calendar: Calendar) -> Bool {
        // Only cross the scheduled minute while the process is awake and polling.
        guard let enabledSince, now > previous, now.timeIntervalSince(previous) <= 40,
              let minuteStart = calendar.dateInterval(of: .minute, for: now)?.start,
              minuteStart > previous, minuteStart >= enabledSince,
              calendar.component(.hour, from: now) == hour,
              calendar.component(.minute, from: now) == minute,
              weekdays.contains(calendar.component(.weekday, from: now))
        else { return false }
        return lastRun.map { !calendar.isDate($0, inSameDayAs: now) } ?? true
    }

    func overlaps(_ other: ChargePlan) -> Bool {
        hour == other.hour && minute == other.minute && !weekdays.isDisjoint(with: other.weekdays)
    }
}
