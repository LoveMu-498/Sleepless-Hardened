import Foundation

@main enum ScheduleTests {
    static func main() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Singapore")!
        let f = ISO8601DateFormatter()
        func date(_ text: String) -> Date { f.date(from: text + "+08:00")! }
        let base = date("2026-09-11T17:00:00") // Friday
        let window = WeeklyRule(id: "通勤", days: [5], start: "18:00", end: "20:00")
        let point = WeeklyRule(id: "下班", days: [5], at: "18:30")
        func engine(_ rules: [WeeklyRule], at: Date = base) -> ScheduleEngine {
            var result = ScheduleEngine(now: at, calendar: cal)
            result.config = ScheduleConfig(rules: rules)
            return result
        }
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ name: String) {
            precondition(condition(), name); count += 1; print("PASS \(name)")
        }
        var e = engine([window])
        check(e.evaluate(now: date("2026-09-11T18:00:01"), calendar: cal).mustOff, "interval entry turns off")
        e.acknowledgeOff()
        check(e.evaluate(now: date("2026-09-11T18:59:59"), calendar: cal).mustOff, "interval holds off")
        check(e.evaluate(now: date("2026-09-11T20:00:01"), calendar: cal).resume, "live interval end enables")
        check(!e.evaluate(now: date("2026-09-11T20:00:02"), calendar: cal).resume, "end never repeats")
        e = engine([window])
        check(e.evaluate(now: date("2026-09-11T18:00:01"), calendar: cal, temporaryWakeActive: true).mustOff,
              "temporary mode does not disable the clamshell close rule")
        check(!e.evaluate(now: date("2026-09-11T20:00:01"), calendar: cal).resume,
              "ending temporary mode during a commute does not rearm clamshell mode")
        e = engine([window]); _ = e.evaluate(now: date("2026-09-11T18:00:01"), calendar: cal)
        check(!e.evaluate(now: date("2026-09-11T20:00:01"), calendar: cal, temporaryWakeActive: true).resume,
              "temporary mode blocks clamshell resume at the interval boundary")
        e = engine([window]); _ = e.evaluate(now: date("2026-09-11T18:00:01"), calendar: cal)
        e.suppressResume()
        check(!e.evaluate(now: date("2026-09-11T20:00:01"), calendar: cal).resume, "manual off suppresses resume")
        e = engine([window], at: date("2026-09-11T18:30:00"))
        check(e.evaluate(now: date("2026-09-11T18:30:01"), calendar: cal).mustOff, "launch inside interval enforces off")
        check(!e.evaluate(now: date("2026-09-11T20:00:01"), calendar: cal).resume, "launch inside interval grants no resume")
        e = engine([window]); _ = e.evaluate(now: date("2026-09-11T18:00:01"), calendar: cal)
        check(!e.evaluate(now: date("2026-09-11T20:05:00"), calendar: cal).resume, "late end never enables")
        e = engine([window]); e.didWake()
        _ = e.evaluate(now: date("2026-09-11T18:30:00"), calendar: cal)
        check(!e.evaluate(now: date("2026-09-11T20:00:01"), calendar: cal).resume, "wake crossing start grants no resume")
        e = engine([window, WeeklyRule(id: "接驳", days: [5], start: "18:45", end: "21:00")])
        _ = e.evaluate(now: date("2026-09-11T18:00:01"), calendar: cal)
        check(e.evaluate(now: date("2026-09-11T20:00:01"), calendar: cal).mustOff, "overlap prevents early resume")
        check(e.evaluate(now: date("2026-09-11T21:00:01"), calendar: cal).resume, "overlap resumes once all end")
        e = engine([window, point]); _ = e.evaluate(now: date("2026-09-11T18:00:01"), calendar: cal)
        _ = e.evaluate(now: date("2026-09-11T18:30:01"), calendar: cal); e.acknowledgeOff()
        check(!e.evaluate(now: date("2026-09-11T20:00:01"), calendar: cal).resume, "point off cancels interval resume")
        e = engine([window, WeeklyRule(id: "接驳", days: [5], start: "18:45", end: "21:00")])
        _ = e.evaluate(now: date("2026-09-11T18:00:01"), calendar: cal)
        e.suppressResume()
        _ = e.evaluate(now: date("2026-09-11T18:45:01"), calendar: cal)
        check(!e.evaluate(now: date("2026-09-11T21:00:01"), calendar: cal).resume, "manual off cancels whole overlapping interval")
        e = engine([point])
        check(e.evaluate(now: date("2026-09-11T18:30:01"), calendar: cal).mustOff, "point fires")
        check(e.evaluate(now: date("2026-09-11T18:31:00"), calendar: cal).mustOff, "failed close remains pending")
        e.acknowledgeOff()
        check(!e.evaluate(now: date("2026-09-11T18:32:00"), calendar: cal).mustOff, "verified close clears pending")
        e = engine([]); e.deadline = date("2026-09-11T17:01:00")
        check(e.evaluate(now: date("2026-09-11T17:02:00"), calendar: cal).mustOff, "expired deadline catches up")
        e.acknowledgeOff(); check(e.deadline == nil, "deadline only clears after acknowledgement")
        e = engine([window]); _ = try e.skipNext(now: base, calendar: cal)
        check(!e.evaluate(now: date("2026-09-11T18:01:00"), calendar: cal).mustOff, "skip entire next interval")
        check(!e.evaluate(now: date("2026-09-11T20:00:01"), calendar: cal).resume, "skipped interval never enables")
        e = engine([WeeklyRule(id: "夜班", days: [5], start: "23:30", end: "01:30")])
        check(e.evaluate(now: date("2026-09-12T00:00:00"), calendar: cal).mustOff, "overnight attributed to start weekday")
        check(e.evaluate(now: date("2026-09-12T01:30:01"), calendar: cal).resume, "overnight resumes next day")
        e = engine([window]); _ = e.evaluate(now: date("2026-09-11T18:30:00"), calendar: cal)
        _ = e.evaluate(now: date("2026-09-11T17:30:00"), calendar: cal)
        _ = e.evaluate(now: date("2026-09-11T18:30:00"), calendar: cal)
        check(!e.evaluate(now: date("2026-09-11T20:00:01"), calendar: cal).resume, "clock rewind never re-arms old start")
        e = engine([window]); _ = e.evaluate(now: date("2026-09-11T18:30:00"), calendar: cal)
        e.replaceConfig(ScheduleConfig(rules: []), now: date("2026-09-11T18:40:00"))
        check(!e.evaluate(now: date("2026-09-11T20:00:01"), calendar: cal).resume, "editing config cancels old resume")
        for bad in ["24:00", "8:30", "12:60", "18:30; echo hi"] {
            check((try? WeeklyRule.minutes(bad)) == nil, "reject invalid time \(bad)")
        }
        check((try? WeeklyRule(id: "bad", days: [0], at: "12:00").validate()) == nil, "reject invalid weekday")
        check((try? WeeklyRule(id: "bad", days: [1], start: "12:00", end: "12:00").validate()) == nil, "reject zero-length interval")
        let invalid = Data(#"{"version":1,"enabled":true,"rules":[],"enable":false}"#.utf8)
        check((try? ScheduleConfig.decode(invalid)) == nil, "reject unknown config keys")
        func allowed(_ rows: [WeeklyRule]) -> Bool {
            (try? ScheduleConfig(rules: rows).validate()) != nil
        }
        let night = WeeklyRule(id: "夜间", days: [7], start: "23:00", end: "01:00", mode: .idle, action: .on)
        let monday = WeeklyRule(id: "周一", days: [1], at: "01:05", mode: .display, action: .on)
        check(allowed([night, monday]), "Sunday rollover allows exactly five minutes")
        for time in ["00:00", "01:00", "01:04"] {
            var conflict = monday
            conflict.at = time
            check(!allowed([night, conflict]), "reject conflict across week " + time)
            conflict.enabled = false
            check(allowed([night, conflict]), "disabled conflict allowed")
        }
        check(!allowed([window,point]), "point within interval")
        check(!allowed([window,WeeklyRule(id:"晚班",days:[5],start:"18:59",end:"21:00")]), "interval overlap")
        check(!allowed([point,WeeklyRule(id:"晚班",days:[5],at:"18:34")]), "near points")
        check(!allowed([WeeklyRule(id:"短",days:[5],start:"18:00",end:"18:04")]), "short duration")
        for mode in PlanMode.allCases {
            var on = window
            on.mode = mode
            on.action = .on
            e = engine([on])
            let start = e.evaluate(now: date("2026-09-11T18:00:01"), calendar: cal, temporaryWakeActive: true)
            check(start.openMode == mode && start.until == date("2026-09-11T20:00:00"), "switch at start")
            let stop = e.evaluate(now: date("2026-09-11T20:00:01"), calendar: cal)
            check(mode == .clamshell ? stop.mustOff : stop.closeTemporary.contains(mode), "close only target")
            e = engine([on])
            check(e.evaluate(now: date("2026-09-11T18:01:00"),calendar:cal).openMode == nil, "no delayed opening")
            e = engine([on]); e.didWake()
            check(e.evaluate(now: date("2026-09-11T18:00:01"),calendar:cal).openMode == nil, "no wake opening")
            on.action = .off
            e = engine([on])
            _ = e.evaluate(now: date("2026-09-11T18:00:01"), calendar: cal)
            check(e.evaluate(now: date("2026-09-11T20:00:01"),calendar:cal).openMode == mode, "reverse opening")
            var once = point
            once.mode = mode
            once.action = .on
            e = engine([once])
            check(e.evaluate(now: date("2026-09-11T18:30:01"),calendar:cal).openMode == mode, "single opening")
            once.enabled = false
            e = engine([once])
            check(e.occurrences(now: base,calendar:cal).isEmpty, "disabled excluded")
        }
        let config = ScheduleConfig(rules: [window, night, monday])
        let decoded = try ScheduleConfig.decode(config.encoded())
        check(decoded == config, "configuration round trip")
        let commented = Data("// 中文说明\n{\"version\":1,/*字段*/\"enabled\":true,\"rules\":[]} //末尾".utf8)
        let clean = try ScheduleConfig.decode(commented)
        check(clean.rules.isEmpty && clean.enabled, "line and block comments accepted")
        let literal = Data(#"{"version":1,"enabled":true,"rules":[{"id":"https://a/*b*/\"c","days":[1],"at":"12:00"}]}"#.utf8)
        let literalConfig = try ScheduleConfig.decode(literal)
        check(literalConfig.rules[0].id == "https://a/*b*/\"c", "comment markers and escaped quotes inside strings preserved")
        check((try? ScheduleConfig.decode(Data("/* missing end".utf8))) == nil, "unterminated comment rejected")
        check((try? ScheduleConfig.decode(Data(#"{"version":1/*x*/2,"enabled":true,"rules":[]}"#.utf8))) == nil, "comments cannot join tokens")
        var dst = Calendar(identifier: .gregorian); dst.timeZone = TimeZone(identifier: "America/New_York")!
        let spring = f.date(from: "2026-03-08T00:00:00-05:00")!
        let entries = ScheduleEngine.occurrences(ScheduleConfig(rules: [WeeklyRule(id: "DST", days: [7], at: "02:30")]), around: spring, calendar: dst)
        let first = entries.first { $0.start > spring }!
        check(dst.component(.hour, from: first.start) == 3, "DST missing time moves to next valid time")
        let autumn = f.date(from: "2026-11-01T00:00:00-04:00")!
        let repeated = ScheduleEngine.occurrences(ScheduleConfig(rules: [WeeklyRule(id: "DST", days: [7], at: "01:30")]), around: autumn, calendar: dst)
        check(repeated.filter { dst.isDate($0.start, inSameDayAs: autumn) }.count == 1, "DST repeated hour occurs once")
        print("\(count) schedule checks passed")
    }
}
