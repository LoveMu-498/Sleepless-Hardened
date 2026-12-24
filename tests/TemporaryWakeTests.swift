import Foundation

@main enum TemporaryWakeTests {
    static func main() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let deadline = now.addingTimeInterval(60)
        let combined = WakeEndConditions(deadline: deadline, batteryLimit: 40)
        let onBattery = BatteryPower(onBattery: true, percent: 40)
        let pluggedIn = BatteryPower(onBattery: false, percent: 20)
        try combined.validate(now: now)
        precondition(combined.endReason(now: now, power: pluggedIn) == nil, "threshold only applies on battery")
        precondition(combined.endReason(now: now, power: onBattery) == "剩余电量已达到 40%", "threshold is inclusive")
        precondition(combined.endReason(now: deadline, power: pluggedIn) == "定时结束", "deadline applies on AC")
        precondition(combined.endReason(now: deadline.addingTimeInterval(180), power: onBattery) == "定时结束", "late wake expires the session")
        precondition(combined.endReason(now: now, power: nil) == "无法读取电池电量", "unreadable threshold cannot be enforced")
        let timer = WakeEndConditions(deadline: deadline, batteryLimit: nil)
        precondition(timer.endReason(now: now, power: nil) == nil, "timed session works without a battery")
        let batteryOnly = WakeEndConditions(deadline: nil, batteryLimit: 40)
        try batteryOnly.validate(now: now)
        precondition(batteryOnly.endReason(now: now, power: BatteryPower(onBattery: true, percent: 41)) == nil, "battery-only session holds above threshold")
        precondition((try? WakeEndConditions(deadline: nil, batteryLimit: nil).validate(now: now)) == nil)
        try WakeEndConditions(deadline: nil, batteryLimit: nil).validate(now: now, requireEndCondition: false)
        let modes: [WakeMode?] = [nil, .display, .idle, .clamshell]
        for from in modes {
            for to in modes {
                let required = (from == .clamshell) != (to == .clamshell)
                precondition(WakeModeChange(from: from, to: to).needsConfirmation == required)
            }
        }
        precondition(WakeMode.display.assertionType == "PreventUserIdleDisplaySleep")
        precondition(WakeMode.idle.assertionType == "PreventUserIdleSystemSleep")
        precondition(WakeMode.clamshell.assertionType == nil)
        precondition((try? WakeEndConditions(deadline: now, batteryLimit: 40).validate(now: now)) == nil)
        precondition((try? WakeEndConditions(deadline: nil, batteryLimit: 100).validate(now: now)) == nil)
        let initial = try WakePreferences.defaults.conditions(now: now)
        precondition(initial == WakeEndConditions(deadline: now.addingTimeInterval(57600), batteryLimit: 20))
        precondition(initial.endReason(now: now, power: BatteryPower(onBattery: false, percent: nil)) == nil)
        precondition(initial.endReason(now: now, power: BatteryPower(onBattery: true, percent: nil)) == "无法读取电池电量")
        var saved = WakePreferences.defaults
        WakeConditionEdit.timer(.minutes(15)).apply(to: &saved)
        let later = now.addingTimeInterval(120)
        let updatedBattery = try WakeConditionEdit.battery(30).merged(with: combined, now: later)
        precondition(updatedBattery == WakeEndConditions(deadline: deadline, batteryLimit: 30), "editing battery preserves the actual deadline")
        let updatedTimer = try WakeConditionEdit.timer(.minutes(15)).merged(with: combined, now: later)
        precondition(updatedTimer == WakeEndConditions(deadline: later.addingTimeInterval(900), batteryLimit: 40))
        let clearedTimer = try WakeConditionEdit.timer(.off).merged(with: combined, now: now)
        precondition(clearedTimer == WakeEndConditions(deadline: now.addingTimeInterval(57600), batteryLimit: 40))
        let savedTimer = try saved.conditions(now: later)
        precondition(savedTimer.deadline == later.addingTimeInterval(900), "saved duration starts at the next launch time")
        for selection in [WakeTimerChoice.off, .minutes(15), .until(deadline)] {
            let preferences = WakePreferences(timer: selection, batteryLimit: nil)
            let decoded = try JSONDecoder().decode(WakePreferences.self, from: JSONEncoder().encode(preferences))
            precondition(decoded == preferences)
        }
        precondition((try? WakeTimerChoice.until(deadline).deadline(from: deadline)) == nil)
        print("41 keep-awake condition and transition checks passed")
    }
}
