import Foundation

struct ScheduleError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

struct WeeklyRule: Codable, Equatable {
    var id: String
    var days: [Int] // ISO weekday: Monday=1 ... Sunday=7, referring to the start day.
    var at: String?
    var start: String?
    var end: String?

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
            guard try Self.minutes(start) != Self.minutes(end) else { throw ScheduleError("\(id)：开始和结束不能相同") }
        } else { throw ScheduleError("\(id)：只能指定 at 或一组 start/end") }
    }
}

struct ScheduleConfig: Codable, Equatable {
    var version = 1
    var enabled = true
    var rules: [WeeklyRule] = []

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
              rows.allSatisfy({ Set($0.keys).isSubset(of: ["id", "days", "at", "start", "end"]) }) else {
            throw ScheduleError("配置字段不正确；仅支持 version、enabled、rules 及 id/days/at/start/end")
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
    let start: Date
    let end: Date?
}

struct ScheduleDecision {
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
            for rule in config.rules where rule.days.contains(weekday) {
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
                result.append(.init(key: key, ruleID: rule.id, start: start, end: end))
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

    mutating func skipNext(now: Date, calendar: Calendar = .autoupdatingCurrent) throws -> String {
        let all = occurrences(now: now, calendar: calendar)
        // During an interval, skipping means remaining OFF at its end, not enabling now.
        let current = active(now: now, calendar: calendar)
        if !current.isEmpty {
            current.forEach { skipped.insert($0.key) }
            resumeEligible = false
            return "已跳过当前通勤时段，本次不会自动开启"
        }
        let next = all.first { $0.start > now }
        if let deadline, deadline > now, next == nil || deadline <= next!.start {
            self.deadline = nil
            return "已取消本次定时关闭"
        }
        guard let next else { throw ScheduleError("没有可跳过的计划") }
        skipped.insert(next.key)
        return "已跳过 \(next.ruleID) 的下一次执行"
    }

    mutating func evaluate(now: Date, calendar: Calendar = .autoupdatingCurrent, temporaryWakeActive: Bool = false) -> ScheduleDecision {
        let clockChanged = now < previous || timezoneID != calendar.timeZone.identifier
        if clockChanged || temporaryWakeActive { suppressResume() }
        let nearby = occurrences(now: now, calendar: calendar)
        let earlier = now.timeIntervalSince(previous) > 86400 ? occurrences(now: previous, calendar: calendar) : []
        let all = Dictionary((nearby + earlier).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first }).values.sorted { $0.start < $1.start }
        let current = all.filter { $0.start <= now && ($0.end.map { now < $0 } ?? false) }
        let crossed = all.filter { $0.start > previous && $0.start <= now && !consumed.contains($0.key) }
        let wasActive = all.contains { $0.start <= previous && ($0.end.map { previous < $0 } ?? false) }
        for event in crossed { consumed.insert(event.key) }
        if initialEvaluation, current.contains(where: { $0.start <= previous }) { suppressUntilIdle = true }
        if !clockChanged, !suppressNextResume, !suppressUntilIdle, crossed.contains(where: { $0.start > highWater && $0.end != nil && $0.end! > now }) { resumeEligible = true }
        var decision = ScheduleDecision()
        let pointDue = crossed.contains { $0.end == nil }
        let deadlineDue = deadline.map { $0 <= now } ?? false
        if deadlineDue || pointDue {
            pendingOff = true
            suppressResume()
            decision.reason = deadlineDue ? "定时结束" : "通勤时间已到"
        }
        decision.mustOff = pendingOff || !current.isEmpty
        if !current.isEmpty { decision.reason = "通勤时段内" }
        if !decision.mustOff, wasActive, current.isEmpty, resumeEligible, !clockChanged {
            // Don't enable late after suspension, a long main-thread stall or a missed end.
            let lastEnd = all.compactMap(\.end).filter { $0 > previous && $0 <= now }.max()
            decision.resume = lastEnd.map { now.timeIntervalSince($0) <= 90 } ?? false
            resumeEligible = false
        }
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
        if let end = current.compactMap(\.end).max() {
            return "通勤至 \(formatter.string(from: end))，\(resumeEligible ? "结束后开启" : "结束后保持关闭")"
        }
        var candidates = occurrences(now: now, calendar: calendar).filter { $0.start > now }.map { ($0.start, "通勤") }
        if let deadline { candidates.append((deadline, "定时")) }
        guard let next = candidates.min(by: { $0.0 < $1.0 }) else { return "未设置自动关闭" }
        return "将在 \(formatter.string(from: next.0)) 恢复正常休眠（\(next.1)）"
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
