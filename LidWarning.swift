import AppKit
import IOKit

// A warning is about a verified OS flag, not a claim about temperature or actual sleep.
struct LidWarningGate {
    private var warned = false
    private var openSince: TimeInterval?
    mutating func update(closed: Bool?, disabled: Bool?, now: TimeInterval) -> Bool {
        guard let closed else { return false } // Unknown is not a safe/open reading.
        if !closed {
            if openSince == nil { openSince = now }
            if now - openSince! >= 1 { warned = false }
            return false
        }
        openSince = nil
        if disabled == false { warned = false; return false }
        guard disabled == true, !warned else { return false }
        warned = true
        return true
    }
}

@MainActor
final class LidWarningMonitor {
    private var root: io_service_t = 0
    private var port: IONotificationPortRef?
    private var notification: io_object_t = 0
    private var ticker: Timer?
    private var gate = LidWarningGate()
    private var sound: NSSound?
    private(set) var lastEvent = "尚未触发"
    private(set) var eventRegistration: kern_return_t = -1
    var enabled = true

    init() {
        root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return }
        port = IONotificationPortCreate(kIOMainPortDefault)
        if let port {
            IONotificationPortSetDispatchQueue(port, .main)
            eventRegistration = IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { context, _, _, _ in
                guard let context else { return }
                MainActor.assumeIsolated {
                    Unmanaged<LidWarningMonitor>.fromOpaque(context).takeUnretainedValue().sample()
                }
            }, Unmanaged.passUnretained(self).toOpaque(), &notification)
        }
        // Covers missing notifications, startup with lid closed, and enabling while closed.
        ticker = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        RunLoop.main.add(ticker!, forMode: .common)
        sample()
    }

    func stop() {
        ticker?.invalidate(); ticker = nil
        if notification != 0 { IOObjectRelease(notification); notification = 0 }
        if let port { IONotificationPortDestroy(port); self.port = nil }
        if root != 0 { IOObjectRelease(root); root = 0 }
        sound?.stop()
    }

    private func flag(_ key: String) -> Bool? {
        guard root != 0, let property = IORegistryEntryCreateCFProperty(root, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
              CFGetTypeID(property) == CFBooleanGetTypeID() else { return nil }
        return (property as! NSNumber).boolValue
    }

    var lidClosed: Bool? { flag("AppleClamshellState") }

    func sample() {
        guard enabled else { return }
        if gate.update(closed: flag("AppleClamshellState"), disabled: flag("SleepDisabled"), now: ProcessInfo.processInfo.systemUptime) {
            let accepted = play()
            lastEvent = "\(ISO8601DateFormatter().string(from: Date())) 合盖且禁止休眠；播放请求\(accepted ? "已接受" : "失败")"
            NSLog("Sleepless lid warning: %@", lastEvent)
        }
    }

    @discardableResult func play() -> Bool {
        sound?.stop()
        sound = NSSound(contentsOfFile: "/System/Library/Sounds/Sosumi.aiff", byReference: true)
        sound?.volume = 0.8
        // Respect the user's audio routing and mute; never silently change system volume.
        return sound?.play() ?? false
    }

    var status: String {
        func text(_ value: Bool?) -> String { value.map { $0 ? "是" : "否" } ?? "未知" }
        return "合盖提醒：\(enabled ? "启用" : "关闭")；合盖=\(text(flag("AppleClamshellState")))；禁止休眠=\(text(flag("SleepDisabled")))；事件注册=\(eventRegistration)\n最近提醒：\(lastEvent)\n声音使用当前输出设备；静音、耳机或 HDMI 输出可能导致听不到，未响不代表安全。"
    }
}
