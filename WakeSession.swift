import Foundation
import UserNotifications

struct WakeSession {
    private(set) var started: Date?
    private var milestone = 0
    private var deadline: Date?
    private var remaining: TimeInterval = 0
    static let cap: TimeInterval = 16 * 3600

    func defaultEnd(_ now: Date) -> Date { (started ?? now).addingTimeInterval(Self.cap) }

    mutating func observe(active: Bool, until end: Date?, now: Date) -> String? {
        guard active else {
            guard started != nil else { return nil }
            self = Self()
            return "保持运行已结束。"
        }
        if started == nil { started = now }
        let block = Int(max(0, now.timeIntervalSince(started ?? now)) / 14400)
        let previous = milestone
        milestone = max(block, previous)
        let left = end?.timeIntervalSince(now) ?? .infinity
        let before = deadline == end ? remaining : left
        deadline = end
        remaining = left
        guard left > 0 else { return nil }
        if before > 60, left <= 60 { return "保持运行将在 1 分钟内结束。" }
        if before > 600, left <= 600 { return "保持运行将在 10 分钟内结束。" }
        if block > previous { return "已连续保持运行 \(block * 4) 小时。" }
        return nil
    }
}

final class WakeNotifications: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private var requested = false

    func authorize() {
        guard !requested else { return }
        requested = true
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { allowed, _ in
            EventLog.shared.record("notification.authorization", ["allowed": String(allowed)])
        }
    }

    func send(_ message: String, sound: Bool = true) {
        let content = UNMutableNotificationContent()
        content.title = "Sleepless"
        content.body = message
        if sound { content.sound = .default }
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { error in
            EventLog.shared.record(error == nil ? "notification.submitted" : "notification.failed")
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        completion(notification.request.content.sound == nil ? [.banner] : [.banner, .sound])
    }
}
