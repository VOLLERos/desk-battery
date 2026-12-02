import Foundation
import UserNotifications

struct LevelCrossings {
    private var previous: (percent: Int, plugged: Bool, low: Int, target: Int)?
    mutating func update(percent: Int?, plugged: Bool?, low: Int, target: Int) -> String? {
        guard let percent, let plugged, (0...100).contains(percent) else { previous = nil; return nil }
        defer { previous = (percent, plugged, low, target) }
        guard let last = previous, plugged == last.plugged, last.low == low, last.target == target else { return nil }
        if plugged && last.percent < target && percent >= target { return "电量已达目标 \(target)%" }
        if !plugged && last.percent > low && percent <= low { return "电量已降至 \(percent)%" }
        return nil
    }
}

final class LevelAlerts: NSObject, UNUserNotificationCenterDelegate {
    static let shared = LevelAlerts()
    private var crossings = LevelCrossings()

    // Only an explicit click in Settings may request notification permission.
    func enable(_ finished: @escaping (String) -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { allowed, error in
            DispatchQueue.main.async {
                UserDefaults.standard.set(allowed, forKey: "levelAlerts")
                finished(error?.localizedDescription ?? (allowed ? "已开启" : "请在系统设置 → 通知 → 电池管家允许通知"))
            }
        }
    }
    func observe(_ battery: Battery?, low: Int, target: Int) {
        guard UserDefaults.standard.bool(forKey: "levelAlerts") else { crossings = LevelCrossings(); return }
        guard let message = crossings.update(percent: battery?.percent, plugged: battery?.pluggedIn, low: low, target: target) else { return }
        let content = UNMutableNotificationContent()
        content.title = "电池管家"
        content.body = message
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
}
