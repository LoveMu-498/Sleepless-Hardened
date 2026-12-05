import Foundation
import IOKit.ps
import IOKit.pwr_mgt

enum WakeMode: Int, CaseIterable, Identifiable {
    case display, idle, clamshell

    var id: Self { self }

    var title: String {
        switch self {
        case .display: "亮屏不休眠"
        case .idle: "熄屏不休眠"
        case .clamshell: "合盖不休眠"
        }
    }

    var label: String {
        switch self {
        case .display: "亮屏"
        case .idle: "熄屏"
        case .clamshell: "合盖"
        }
    }

    var symbol: String {
        switch self {
        case .display: "sun.max"
        case .idle: "moon.stars"
        case .clamshell: "laptopcomputer"
        }
    }

    var systemSound: String {
        switch self {
        case .display: "Tink"
        case .idle: "Glass"
        case .clamshell: "Basso"
        }
    }

    var soundVolume: Float {
        switch self {
        case .display: 0.42
        case .idle: 0.54
        case .clamshell: 0.66
        }
    }

    var assertionType: String? {
        switch self {
        case .display: kIOPMAssertionTypePreventUserIdleDisplaySleep
        case .idle: kIOPMAssertionTypePreventUserIdleSystemSleep
        case .clamshell: nil
        }
    }
}

struct WakeModeChange: Equatable {
    let from: WakeMode?
    let to: WakeMode?

    var needsConfirmation: Bool {
        from != to && (from == .clamshell || to == .clamshell)
    }
}

struct WakeEndConditions: Codable, Equatable {
    let deadline: Date?
    let batteryLimit: Int?

    func validate(now: Date, requireEndCondition: Bool = true) throws {
        if requireEndCondition, deadline == nil, batteryLimit == nil { throw ScheduleError("请至少设置一个结束条件") }
        if let deadline, deadline <= now { throw ScheduleError("结束时间必须晚于现在") }
        if let batteryLimit, !(1...99).contains(batteryLimit) { throw ScheduleError("剩余电量必须为 1–99% 的整数") }
    }

    func endReason(now: Date, power: BatteryPower?) -> String? {
        if let deadline, now >= deadline { return "定时结束" }
        guard let batteryLimit else { return nil }
        guard let power else { return "无法读取电池电量" }
        guard power.onBattery else { return nil }
        guard let percent = power.percent else { return "无法读取电池电量" }
        return percent <= batteryLimit ? "剩余电量已达到 \(batteryLimit)%" : nil
    }
}

enum WakeTimerChoice: Codable, Equatable {
    case off
    case minutes(Int)
    case until(Date)

    static let presets = [15, 30, 60, 120]

    func deadline(from now: Date) throws -> Date? {
        switch self {
        case .off: return nil
        case .minutes(let minutes):
            guard Self.presets.contains(minutes) else { throw ScheduleError("请选择有效的倒计时。") }
            return now.addingTimeInterval(Double(minutes) * 60)
        case .until(let date):
            guard date > now else { throw ScheduleError("请选择晚于现在的结束时间。") }
            return date
        }
    }
}

struct WakePreferences: Codable, Equatable {
    var timer: WakeTimerChoice
    var batteryLimit: Int?

    static let defaults = Self(timer: .off, batteryLimit: 20)

    func conditions(now: Date) throws -> WakeEndConditions {
        WakeEndConditions(deadline: try timer.deadline(from: now), batteryLimit: batteryLimit)
    }
}

enum WakeConditionEdit {
    case timer(WakeTimerChoice)
    case battery(Int?)

    func apply(to preferences: inout WakePreferences) {
        switch self {
        case .timer(let timer): preferences.timer = timer
        case .battery(let limit): preferences.batteryLimit = limit
        }
    }

    func merged(with current: WakeEndConditions, now: Date) throws -> WakeEndConditions {
        switch self {
        case .timer(let timer): WakeEndConditions(deadline: try timer.deadline(from: now), batteryLimit: current.batteryLimit)
        case .battery(let limit): WakeEndConditions(deadline: current.deadline, batteryLimit: limit)
        }
    }
}

struct BatteryPower {
    let onBattery: Bool
    let percent: Int?

    static func read() -> Self? {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [AnyObject] else { return nil }
        var hasInternalBattery = false
        for source in sources {
            guard let battery = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any],
                  battery[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            hasInternalBattery = true
            guard
                  let state = battery[kIOPSPowerSourceStateKey] as? String,
                  state == kIOPSBatteryPowerValue || state == kIOPSACPowerValue,
                  let current = battery[kIOPSCurrentCapacityKey] as? Int,
                  let max = battery[kIOPSMaxCapacityKey] as? Int,
                  max > 0, max <= Int.max / 100, (0...max).contains(current) else { continue }
            return Self(onBattery: state == kIOPSBatteryPowerValue, percent: current * 100 / max)
        }
        if !hasInternalBattery, IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String? == kIOPSACPowerValue {
            return Self(onBattery: false, percent: nil)
        }
        return nil
    }
}

@MainActor
final class TemporaryWake {
    static let assertionName = "Sleepless: Temporary Keep Awake"
    private var id: IOPMAssertionID?
    private(set) var conditions: WakeEndConditions?
    private(set) var mode: WakeMode?

    func start(_ conditions: WakeEndConditions, mode: WakeMode = .idle, now: Date = Date()) throws {
        guard id == nil else { throw ScheduleError("请先结束当前临时保持运行") }
        try apply(conditions, mode: mode, now: now)
    }

    func apply(_ conditions: WakeEndConditions, mode: WakeMode, now: Date = Date()) throws {
        guard let assertionType = mode.assertionType else { throw ScheduleError("合盖模式须单独确认") }
        try conditions.validate(now: now)
        let power = conditions.batteryLimit == nil ? nil : BatteryPower.read()
        if let reason = conditions.endReason(now: now, power: power) { throw ScheduleError(reason) }
        var assertion: IOPMAssertionID = 0
        let timeout = conditions.deadline.map { $0.timeIntervalSince(now) } ?? 0
        let result = IOPMAssertionCreateWithDescription(
            assertionType as CFString, Self.assertionName as CFString,
            nil, nil, nil, timeout, kIOPMAssertionTimeoutActionRelease as CFString, &assertion
        )
        guard result == kIOReturnSuccess else { throw ScheduleError("无法请求防止闲置休眠（\(result)）") }
        if let id {
            do { try release(id) }
            catch {
                IOPMAssertionRelease(assertion)
                throw error
            }
        }
        id = assertion
        self.conditions = conditions
        self.mode = mode
    }

    func stop() throws {
        guard let id else { return }
        try release(id)
        self.id = nil
        conditions = nil
        mode = nil
    }

    private func release(_ id: IOPMAssertionID) throws {
        let result = IOPMAssertionRelease(id)
        guard result == kIOReturnSuccess || IOPMAssertionCopyProperties(id) == nil else {
            throw ScheduleError("无法结束临时保持运行（\(result)）")
        }
    }

    func expireIfNeeded(now: Date) throws -> String? {
        guard let id, let conditions else { return nil }
        let power = conditions.batteryLimit == nil ? nil : BatteryPower.read()
        if let reason = conditions.endReason(now: now, power: power) {
            try stop()
            return reason
        }
        if IOPMAssertionCopyProperties(id) == nil {
            self.id = nil
            self.conditions = nil
            self.mode = nil
            return "系统已结束防闲置休眠请求"
        }
        return nil
    }
}
