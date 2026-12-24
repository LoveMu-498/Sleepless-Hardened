import Foundation

struct ScheduleError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

enum PlanMode: String, Codable, CaseIterable {
    case display, idle, clamshell
    var title: String {
        switch self {
        case .display: "亮屏档"
        case .idle: "熄屏档"
        case .clamshell: "合盖档"
        }
    }
}

enum PlanAction: String, Codable { case on, off }

enum PlanDuration {
    static let day = 1440
    static let limits = 120...1320
    static let requirement = "时段长度须为 2 至 22 小时"

    static func minutes(from start: Int, to end: Int) -> Int {
        (end - start + day) % day
    }

    static func boundedEnd(from start: Int, to end: Int) -> Int {
        let duration = min(limits.upperBound, max(limits.lowerBound, minutes(from: start, to: end)))
        return (start + duration) % day
    }
}

struct WeeklyRule: Codable, Equatable {
    var id: String
    var days: [Int] // ISO weekday: Monday=1 ... Sunday=7, referring to the start day.
    var at: String?
    var start: String?
    var end: String?
    var mode: PlanMode?
    var action: PlanAction?
    var target: PlanMode { mode ?? .clamshell }
    var startsOn: Bool { action == .on }
    var enabled: Bool?
    var isEnabled: Bool { enabled ?? true }

    static func minutes(_ text: String) throws -> Int {
        guard text.range(of: #"^([01][0-9]|2[0-3]):[0-5][0-9]$"#, options: .regularExpression) != nil else {
            throw ScheduleError("时间必须为 24 小时制 HH:mm：\(text)")
        }
        let parts = text.split(separator: ":").map { Int($0)! }
        return parts[0] * 60 + parts[1]
    }

    func validate() throws {
        guard !id.isEmpty, id.count <= 60, id.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw ScheduleError("规则 id 必须为 1–60 个可显示字符")
        }
        guard !days.isEmpty, Set(days).count == days.count, days.allSatisfy({ (1...7).contains($0) }) else {
            throw ScheduleError("\(id)：days 必须是互不重复的 1–7（周一至周日）")
        }
        if let at, start == nil, end == nil { _ = try Self.minutes(at) }
        else if at == nil, let start, let end {
            let duration = try PlanDuration.minutes(from: Self.minutes(start), to: Self.minutes(end))
            guard PlanDuration.limits.contains(duration) else {
                throw ScheduleError("「\(id)」的\(PlanDuration.requirement)，请调整开始或结束时间。")
            }
        } else { throw ScheduleError("\(id)：只能指定 at 或一组 start/end") }
    }
}

struct ScheduleConfig: Codable, Equatable {
    var version = 1
    var enabled = true
    var rules: [WeeklyRule] = []

    var enabledCount: Int { enabled ? rules.filter(\.isEnabled).count : 0 }

    // JSON with // and /* */ comments. Preserve strings, whitespace and byte offsets;
    // replacing comments with spaces must not turn invalid `1/*...*/2` into `12`.
    static func removingComments(_ data: Data) throws -> Data {
        var bytes = Array(data)
        var index = 0
        var inString = false
        var escaped = false
        while index < bytes.count {
            let byte = bytes[index]
            if inString {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { inString = false }
                index += 1
            } else if byte == 34 {
                inString = true
                index += 1
            } else if byte == 47, index + 1 < bytes.count, bytes[index + 1] == 47 {
                while index < bytes.count, bytes[index] != 10, bytes[index] != 13 {
                    bytes[index] = 32
                    index += 1
                }
            } else if byte == 47, index + 1 < bytes.count, bytes[index + 1] == 42 {
                bytes[index] = 32; bytes[index + 1] = 32
                index += 2
                var closed = false
                while index < bytes.count {
                    if bytes[index] == 42, index + 1 < bytes.count, bytes[index + 1] == 47 {
                        bytes[index] = 32; bytes[index + 1] = 32
                        index += 2; closed = true; break
                    }
                    if bytes[index] != 10, bytes[index] != 13 { bytes[index] = 32 }
                    index += 1
                }
                guard closed else { throw ScheduleError("配置中的块注释未闭合（缺少 */）") }
            } else { index += 1 }
        }
        return Data(bytes)
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 65_536 else { throw ScheduleError("配置不能超过 64 KiB") }
        let data = try removingComments(data)
        // Reject misspellings rather than silently discarding safety-related configuration.
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: ["version", "enabled", "rules"]),
              let rows = object["rules"] as? [[String: Any]],
              rows.allSatisfy({ Set($0.keys).isSubset(of: ["id", "days", "at", "start", "end", "enabled", "mode", "action"]) }) else {
            throw ScheduleError("配置字段不正确；仅支持 version、enabled、rules 及 id/days/at/start/end/enabled/mode/action")
        }
        let result = try JSONDecoder().decode(Self.self, from: data)
        try result.validate()
        return result
    }

    func validate() throws {
        guard version == 1, rules.count <= 100, Set(rules.map(\.id)).count == rules.count else {
            throw ScheduleError("配置版本必须为 1，规则 id 唯一且最多 100 条")
        }
        try rules.forEach { try $0.validate() }
        guard enabled else { return }
        // Compare a circular week in local wall-clock minutes, including Sunday overnight.
        var slots: [(start: Int, end: Int, name: String)] = []
        for rule in rules where rule.isEnabled {
            let start = try WeeklyRule.minutes(rule.at ?? rule.start!)
            let end = try rule.end.map(WeeklyRule.minutes) ?? start
            let duration = PlanDuration.minutes(from: start, to: end)
            for day in rule.days {
                let minute = (day - 1) * 1440 + start
                slots.append((minute, minute + duration, rule.id))
            }
        }
        slots.sort { $0.start < $1.start }
        for i in slots.indices {
            let current = slots[i]
            let next = slots[(i + 1) % slots.count]
            if next.start + (i == slots.count - 1 ? 10080 : 0) < current.end + 5 {
                throw ScheduleError("「\(current.name)」与「\(next.name)」时间冲突。请错开至少 5 分钟，或停用其中一条。")
            }
        }
    }

    func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

struct ScheduleOccurrence: Equatable {
    let key: String
    let ruleID: String
    let mode: PlanMode
    let startsOn: Bool
    let legacy: Bool
    let start: Date
    let end: Date?
}

struct ScheduleDecision {
    var ruleIDs: [String] = []
    var openMode: PlanMode?
    var until: Date?
    var closeTemporary = Set<PlanMode>()
    var mustOff = false
    var resume = false
    var reason = ""
}

// Calendar calculation and session policy are independent of AppKit and pmset.
// Only live, observed interval starts can grant a resume; that grant never persists.
struct ScheduleEngine {
    var config = ScheduleConfig()
    var deadline: Date?
    var pendingOff = false
    private(set) var previous: Date
    private(set) var resumeEligible = false
    private var skipped = Set<String>()
    private var consumed = Set<String>()
    private var suppressNextResume = false
    private var suppressUntilIdle = false
    private var initialEvaluation = true
    private var highWater: Date
    private var timezoneID: String

    init(now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) {
        previous = now
        highWater = now
        timezoneID = calendar.timeZone.identifier
    }

    static func occurrences(_ config: ScheduleConfig, around now: Date, calendar: Calendar) -> [ScheduleOccurrence] {
        guard config.enabled else { return [] }
        let day = calendar.startOfDay(for: now)
        var result: [ScheduleOccurrence] = []
        // Yesterday covers overnight windows; the next eight days cover every weekly rule.
        for offset in -1...8 {
            guard let date = calendar.date(byAdding: .day, value: offset, to: day) else { continue }
            let weekday = (calendar.component(.weekday, from: date) + 5) % 7 + 1
            for rule in config.rules where rule.isEnabled && rule.days.contains(weekday) {
                let text = rule.at ?? rule.start!
                let minute = try! WeeklyRule.minutes(text) // Config validated at the boundary.
                guard let start = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0,
                                                of: date, matchingPolicy: .nextTime, repeatedTimePolicy: .first,
                                                direction: .forward) else { continue }
                var end: Date?
                if let endText = rule.end {
                    let endMinute = try! WeeklyRule.minutes(endText)
                    let endDay = endMinute < minute ? calendar.date(byAdding: .day, value: 1, to: date)! : date
                    end = calendar.date(bySettingHour: endMinute / 60, minute: endMinute % 60, second: 0,
                                        of: endDay, matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
                    guard let end, end > start else { continue }
                }
                let parts = calendar.dateComponents([.year, .month, .day], from: date)
                let key = "\(rule.id)|\(parts.year!)-\(parts.month!)-\(parts.day!)|\(text)"
                result.append(.init(key: key, ruleID: rule.id, mode: rule.target, startsOn: rule.startsOn, legacy: rule.mode == nil && rule.action == nil, start: start, end: end))
            }
        }
        return result.sorted { $0.start == $1.start ? $0.key < $1.key : $0.start < $1.start }
    }

    func occurrences(now: Date, calendar: Calendar = .autoupdatingCurrent) -> [ScheduleOccurrence] {
        Self.occurrences(config, around: now, calendar: calendar).filter { !skipped.contains($0.key) }
    }

    func active(now: Date, calendar: Calendar = .autoupdatingCurrent) -> [ScheduleOccurrence] {
        occurrences(now: now, calendar: calendar).filter { $0.start <= now && ($0.end.map { now < $0 } ?? false) }
    }

    mutating func replaceConfig(_ newConfig: ScheduleConfig, now: Date) {
        config = newConfig
        initialEvaluation = true
        previous = now
        resumeEligible = false
        skipped.removeAll()
        // Retain consumed events across edits; never replay a past automatic enable.
    }

    mutating func suppressResume() { resumeEligible = false; suppressUntilIdle = true }
    mutating func didWake() { suppressResume(); suppressNextResume = true }

    mutating func skipNext(now: Date, calendar: Calendar = .autoupdatingCurrent, protectedDeadline: Date? = nil) throws -> String {
        let all = occurrences(now: now, calendar: calendar)
        // During an interval, skipping means remaining OFF at its end, not enabling now.
        let current = active(now: now, calendar: calendar).filter { !$0.startsOn }
        if !current.isEmpty {
            current.forEach { skipped.insert($0.key) }
            resumeEligible = false
            return "已跳过当前关闭时段，本次不会自动开启"
        }
        let next = all.first { $0.start > now }
        if let deadline, deadline != protectedDeadline, deadline > now, !all.contains(where: { $0.startsOn && $0.end == deadline }),
           next == nil || deadline <= next!.start {
            self.deadline = nil
            return "已取消本次定时关闭"
        }
        guard let next else { throw ScheduleError("没有可跳过的计划") }
        skipped.insert(next.key)
        return "已跳过 \(next.ruleID) 的下一次执行"
    }

    mutating func evaluate(now: Date, calendar: Calendar = .autoupdatingCurrent, temporaryWakeActive: Bool = false) -> ScheduleDecision {
        let clockChanged = now < previous || timezoneID != calendar.timeZone.identifier
        if clockChanged { suppressResume() }
        let nearby = occurrences(now: now, calendar: calendar)
        let earlier = now.timeIntervalSince(previous) > 86400 ? occurrences(now: previous, calendar: calendar) : []
        let all = Dictionary((nearby + earlier).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first }).values.sorted { $0.start < $1.start }
        let closing = all.filter { !$0.startsOn }
        if temporaryWakeActive, closing.contains(where: { $0.legacy && $0.mode == .clamshell && $0.start <= now && ($0.end ?? .distantPast) > previous }) {
            suppressResume()
        }
        let current = closing.filter { $0.start <= now && ($0.end.map { now < $0 } ?? false) }
        let crossed = all.filter { $0.start > previous && $0.start <= now && !consumed.contains($0.key) }
        let wasActive = closing.contains { $0.start <= previous && ($0.end.map { previous < $0 } ?? false) }
        for event in crossed { consumed.insert(event.key) }
        if initialEvaluation, current.contains(where: { $0.start <= previous }) { suppressUntilIdle = true }
        if !clockChanged, !suppressNextResume, !suppressUntilIdle, crossed.contains(where: { !$0.startsOn && $0.start > highWater && $0.end != nil && $0.end! > now }) { resumeEligible = true }
        var decision = ScheduleDecision()
        let ending = all.filter { event in
            event.startsOn && (event.end.map { $0 > previous && $0 <= now } ?? false)
        }
        let stops = crossed.filter { !$0.startsOn && $0.end == nil } + ending
        decision.ruleIDs = (crossed + ending + current).map(\.ruleID)
        for event in stops + current where event.mode != .clamshell {
            decision.closeTemporary.insert(event.mode)
        }
        let pointDue = stops.contains { $0.mode == .clamshell }
        if !clockChanged, !suppressNextResume,
           let event = crossed.last(where: { $0.startsOn && $0.start > highWater && now.timeIntervalSince($0.start) < 5 }) {
            decision.openMode = event.mode
            decision.until = event.end
        }
        let deadlineDue = deadline.map { $0 <= now } ?? false
        if deadlineDue || pointDue {
            pendingOff = true
            suppressResume()
            decision.reason = deadlineDue ? "定时结束" : "计划时间已到"
        }
        decision.mustOff = pendingOff || current.contains { $0.mode == .clamshell }
        if current.contains(where: { $0.mode == .clamshell }) { decision.reason = "合盖档计划关闭时段内" }
        if !decision.mustOff, wasActive, current.isEmpty, resumeEligible, !clockChanged {
            // Don't enable late after suspension, a long main-thread stall or a missed end.
            if let event = closing.last(where: { ($0.end ?? .distantPast) > previous && ($0.end ?? .distantFuture) <= now }),
               let end = event.end, now.timeIntervalSince(end) < 5 {
                decision.ruleIDs.append(event.ruleID)
                decision.resume = true
                decision.openMode = event.mode
            }
            resumeEligible = false
        }
        if decision.mustOff || deadlineDue { decision.openMode = nil }
        if current.isEmpty { suppressUntilIdle = false }
        initialEvaluation = false
        previous = now
        highWater = max(highWater, now)
        suppressNextResume = false
        timezoneID = calendar.timeZone.identifier
        consumed.formIntersection(Set(all.map(\.key)))
        return decision
    }

    mutating func acknowledgeOff() {
        pendingOff = false
        if let deadline, deadline <= previous { self.deadline = nil }
    }

    func summary(now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> String {
        if pendingOff { return "关闭未成功，正在重试" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "M/d EEE HH:mm"
        let current = active(now: now, calendar: calendar)
        var candidates = occurrences(now: now, calendar: calendar).filter { $0.start > now }.map {
            ($0.start, ($0.startsOn ? "尝试开启" : "关闭") + $0.mode.title)
        }
        for event in current {
            if let end = event.end, event.startsOn || resumeEligible {
                candidates.append((end, (event.startsOn ? "关闭" : "尝试开启") + event.mode.title))
            }
        }
        if let deadline { candidates.append((deadline, "关闭合盖档")) }
        guard let next = candidates.min(by: { $0.0 < $1.0 }) else { return "暂无待执行的计划" }
        return "\(formatter.string(from: next.0)) \(next.1)"
    }
}

struct SchedulePaths {
    static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Sleepless Hardened")
    static let config = root.appendingPathComponent("schedule.json")
    static let session = root.appendingPathComponent("session.json")
    static let inbox = root.appendingPathComponent("requests", isDirectory: true)
    static let deadline = root.appendingPathComponent("deadline.json")

    static func prepare() throws {
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        if !FileManager.default.fileExists(atPath: config.path) { try ScheduleConfig().encoded().write(to: config, options: .atomic) }
    }
}
