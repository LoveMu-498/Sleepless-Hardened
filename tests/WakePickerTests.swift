import Foundation
import Testing
@testable import Sleepless

@MainActor @Test func endingClearsSelectionWithoutChoosingAnotherLane() {
    for mode in WakeMode.allCases {
        let model = WakeModePickerModel()
        model.sync(active: mode, request: nil)
        #expect(model.selection(preview: nil) == mode)
        model.sync(active: nil, request: nil)
        #expect(model.selection(preview: nil) == nil)
        #expect(model.titleDirection(mode) == 0)
        #expect(model.selection(preview: .idle) == .idle)
        #expect(model.selection(preview: nil) == nil)
    }
}

@MainActor @Test func confirmationKeepsOriginalSelectionUntilFolded() {
    let modes: [WakeMode?] = [nil, .display, .idle, .clamshell]
    for from in modes {
        for to in modes {
            let request = WakeModeChange(from: from, to: to)
            guard request.needsConfirmation else { continue }
            for result in [from, to] {
                let model = WakeModePickerModel()
                model.sync(active: from, request: nil)
                model.sync(active: from, request: request)
                #expect(model.selection(preview: nil) == from)
                model.sync(active: result, request: nil)
                #expect(model.pending == request)
                #expect(model.selection(preview: nil) == from)
                model.finishConfirmation(result)
                #expect(model.pending == nil)
                #expect(model.selection(preview: nil) == result)
            }
        }
    }
}

@MainActor @Test func titleEntersFromTheDestinationSide() {
    let model = WakeModePickerModel()
    model.sync(active: .display, request: nil)
    #expect(model.titleDirection(.idle) == 1)
    model.sync(active: .idle, request: nil)
    #expect(model.titleDirection(.display) == -1)
    #expect(model.titleDirection(.idle) == 0)
    #expect(model.titleDirection(.clamshell) == 1)
    model.sync(active: .clamshell, request: nil)
    #expect(model.titleDirection(.display) == -1)
}

@MainActor @Test func settingsOverviewReflectsConfirmedSession() {
    #expect(SleeplessSettingsModel().page == .overview)
    let limits = WakeEndConditions(deadline: .now, batteryLimit: 20)
    for mode in WakeMode.allCases {
        var session = SettingsSession(mode: mode, conditions: limits)
        #expect(session.title == mode.title)
        #expect(session.detail.contains("电池供电"))
        #expect(session.detail.contains("20%"))
        session.unknown = true
        #expect(!session.title.contains(mode.title))
        #expect(!session.detail.contains("20%"))
    }
}

@MainActor @Test func weeklyPlanBatchEnableIsAtomic() throws {
    let model = WeeklyPlanEditorModel()
    let a = WeeklyRule(id: "甲", days: [1], at: "08:00", mode: .display, action: .on)
    let b = WeeklyRule(id: "乙", days: [1], at: "08:04", mode: .idle, action: .off, enabled: false)
    let original = try ScheduleConfig(rules: [a, b]).encoded()
    try model.load(original)
    model.setEnabled(true)
    #expect(model.error != nil)
    #expect(try model.dataToSave() == original)
    model.setEnabled(false)
    model.setEnabled(true, id: "乙")
    let saved = try ScheduleConfig.decode(model.dataToSave())
    #expect(saved.enabledCount == 1)
    #expect(saved.rules.last?.isEnabled == true)
}

@MainActor @Test func weeklyPlanPreservesLegacyDisabledFile() throws {
    let model = WeeklyPlanEditorModel()
    let rule = WeeklyRule(id: "早班", days: [1], start: "07:00", end: "09:00")
    let original = try ScheduleConfig(enabled: false, rules: [rule]).encoded()
    try model.load(original)
    #expect(model.config.enabledCount == 0)
    #expect(try model.dataToSave() == original)
    model.setEnabled(true)
    let restored = try ScheduleConfig.decode(model.dataToSave())
    #expect(restored.enabledCount == 1)
    let draft = WeeklyRuleDraft(rule: restored.rules[0])
    #expect(!draft.startsOn && draft.mode == .clamshell)
    #expect(draft.asRule().action == nil)
}

@Test func planEndpointsLinkAndPreserveTheRemainingTime() throws {
    var draft = WeeklyRuleDraft(name: "晚间")
    draft.start = 1380
    draft.end = 35
    draft.select(.on, at: .end)
    #expect(draft.operation(.start) == .off)
    #expect(draft.asRule().action == .off)
    #expect(draft.asRule().end == "00:35")
    draft.select(.ignore, at: .start)
    #expect(draft.asRule().at == "00:35")
    #expect(draft.asRule().action == .on)
    draft.select(.ignore, at: .end)
    #expect(draft.operation(.end) == .on)
    draft.select(.off, at: .end)
    #expect(draft.asRule().action == .off)
    #expect(draft.asRule().at == "00:35")
    draft.select(.on, at: .start)
    #expect(draft.operation(.end) == .off)
    #expect(draft.asRule().start == "23:00")
    draft.select(.ignore, at: .end)
    #expect(draft.asRule().at == "23:00")
    #expect(draft.asRule().action == .on)
    #expect(WeeklyRuleDraft(rule: draft.asRule()).asRule() == draft.asRule())
    try draft.asRule().validate()
}

@Test func restoringIntervalPromotesSingleActionAndUsesLocalMinute() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
    let now = Date(timeIntervalSince1970: 31 * 60 + 59)
    for ignored in WeeklyRuleDraft.Endpoint.allCases {
        for operation in [WeeklyRuleDraft.Operation.on, .off] {
            var draft = WeeklyRuleDraft(name: "演示")
            draft.select(.ignore, at: ignored)
            draft.select(operation, at: ignored.other)
            let single = draft.asRule()
            draft.restoreInterval(now: now, calendar: calendar)
            #expect(draft.ignored == nil)
            #expect(draft.asRule().start == single.at)
            #expect(draft.asRule().action == single.action)
            #expect(draft.asRule().end == "08:31")
            #expect(draft.operation(.end) != operation)
            try draft.asRule().validate()
        }
    }
}

@Test func intervalGrowsForwardAndWrapsOnlyAfterMidnight() {
    let rail = CGRect(x: 0, y: 0, width: 100, height: 8)
    func filled(_ start: CGFloat, _ end: CGFloat, _ progress: CGFloat, _ x: CGFloat) -> Bool {
        PlanInterval(start: start, end: end, progress: progress)
            .path(in: rail).contains(CGPoint(x: x, y: 4))
    }
    #expect(filled(10, 90, 0.5, 45))
    #expect(!filled(10, 90, 0.5, 55))
    #expect(!filled(80, 20, 0, 85))
    #expect(filled(80, 20, 0.5, 95))
    #expect(!filled(80, 20, 0.5, 5))
    #expect(filled(80, 20, 0.75, 5))
    #expect(!filled(80, 20, 0.75, 15))
    #expect(filled(80, 20, 1, 15))
    #expect(!filled(80, 20, 1, 50))
}

@Test func planTimeAcceptsLocalizedDigitsAndChecksBounds() {
    #expect(PlanTime.minutes(" ９", "٥") == 545)
    #expect(PlanTime.minutes("０", "०७") == 7)
    #expect(PlanTime.minutes("23", "59") == 1439)
    #expect(PlanTime.minutes("24", "00") == nil)
    #expect(PlanTime.minutes("8", "60") == nil)
    #expect(PlanTime.minutes("", "01") == nil)
    #expect(PlanTime.minutes("-1", "0") == nil)
}

@Test func timelineSnapAndMidnightBoundary() {
    #expect(PlanTime.snap(533, fine: false) == 540)
    #expect(PlanTime.snap(533, fine: true) == 533)
    #expect(PlanTime.snap(554, fine: false) == 555)
    #expect(PlanTime.snap(553, fine: false) == 553)
    #expect(PlanTime.snap(1439, fine: false) == 1439)
    let rail = CGRect(x: 0, y: 0, width: 100, height: 8)
    let path = PlanInterval(start: 50, end: 50, progress: 0.75).path(in: rail)
    #expect(path.contains(CGPoint(x: 90, y: 4)))
    #expect(path.contains(CGPoint(x: 10, y: 4)))
    #expect(!path.contains(CGPoint(x: 30, y: 4)))
}

@Test func planThumbLayoutKeepsBothHitAreasOnOneTrack() {
    for (start, end) in [(0, 5), (5, 0), (540, 550), (550, 540), (1434, 1439), (1439, 1434)] {
        let positions = PlanThumbPositions(start: start, end: end, width: 416, single: false)
        #expect(min(positions.start, positions.end) >= 0)
        #expect(max(positions.start, positions.end) <= 416)
        #expect(abs(positions.start - positions.end) >= 34)
        #expect((positions.start < positions.end) == (start < end))
    }
    let single = PlanThumbPositions(start: 0, end: 5, width: 416, single: true)
    #expect(single.end == 416.0 * 5 / 1440)
}

@Test func durationBoundariesApplyToOldAndDisabledFiles() throws {
    for (end, allowed) in [("10:59",false), ("11:00",true), ("07:00",true), ("07:01",false), ("09:00",false)] {
        for enabled in [true, false] {
            let rule = WeeklyRule(id: "通勤", days: [1], start: "09:00", end: end, enabled: enabled)
            let data = try JSONEncoder().encode(ScheduleConfig(enabled: enabled, rules: [rule]))
            #expect(((try? ScheduleConfig.decode(data)) != nil) == allowed)
        }
    }
    let old = Data(#"{"version":1,"enabled":false,"rules":[{"id":"旧通勤","days":[5],"start":"23:00","end":"00:59"}]}"#.utf8)
    #expect(throws: ScheduleError.self) { try ScheduleConfig.decode(old) }
}

@Test func draggedEndpointsJumpOnlyAfterCrossing() {
    var draft = WeeklyRuleDraft(name: "早班")
    draft.start = 540
    draft.end = 660
    #expect(draft.constrained(540, at: .end, pointer: 541) == 660)
    #expect(draft.constrained(540, at: .end, pointer: 540) == 660)
    #expect(draft.constrained(540, at: .end, pointer: 539) == 420)
    draft.end = 420
    #expect(draft.constrained(540, at: .end, pointer: 540) == 420)
    #expect(draft.constrained(540, at: .end, pointer: 541) == 660)
    #expect(draft.constrained(419, at: .start, pointer: 419) == 300)
    for fixed in [0, 1, 119, 540, 1380, 1439] {
        draft.start = fixed
        for minute in 0..<1440 {
            let result = draft.constrained(minute, at: .end, pointer: CGFloat(minute))
            let duration = (result - fixed + 1440) % 1440
            guard (120...1320).contains(duration) else {
                Issue.record("Unsafe duration for \(fixed) and \(minute)")
                return
            }
        }
    }
    draft.select(.ignore, at: .start)
    #expect(draft.constrained(0, at: .end, pointer: 0) == 0)
}

@Test func scrubbedWrapMatchesBothEndpointsAndStopsAtTheDayEdge() {
    var draft = WeeklyRuleDraft(name: "跨日")
    draft.start = 540
    draft.end = 660
    #expect(draft.previewProgress(at: .end, pointer: 660) == 0)
    #expect(draft.previewProgress(at: .end, pointer: 600) == 0.5)
    #expect(draft.previewProgress(at: .end, pointer: 540) == 1)
    #expect(draft.previewProgress(at: .start, pointer: 600) == -0.5)
    let rail = CGRect(x: 0, y: 0, width: 448, height: 9)
    for backwards in [false, true] {
        let gap = 416.0 / 12
        let preview = PlanInterval(start: 170, end: 170 + gap, progress: 1, preview: backwards ? -1 : 1)
        let wrapped = PlanInterval(start: backwards ? 170 + 2 * gap : 170,
                                   end: backwards ? 170 + gap : 170 - gap, progress: 1)
        for x in 0..<448 {
            let point = CGPoint(x: CGFloat(x) + 0.5, y: 4)
            #expect(preview.path(in: rail).contains(point) == wrapped.path(in: rail).contains(point))
        }
    }
    draft.start = 60
    draft.end = 180
    #expect(draft.previewProgress(at: .end, pointer: 90) == 0)
    draft.select(.ignore, at: .start)
    #expect(draft.previewProgress(at: .end, pointer: 60) == 0)
}

@Test func eachDragRestoresItsOwnPressTime() {
    var draft = WeeklyRuleDraft(name: "工作")
    draft.start = 540
    draft.end = 1020

    for (release, expected) in [(605, 1020), (420, 420), (605, 420)] {
        var drag = PlanTimeDrag(minute: draft.end)
        drag.fine = true
        draft.end = 660
        drag.position = CGFloat(release)
        draft.end = drag.result(in: draft, at: .end)
        #expect(draft.end == expected)
        #expect(draft.start == 540)
    }
}

@Test func invalidReleaseRestoresPressTimeEvenAfterValidMovement() {
    var draft = WeeklyRuleDraft(name: "工作")
    draft.start = 540
    draft.end = 1020
    var drag = PlanTimeDrag(minute: draft.end)
    draft.end = 660
    drag.position = 600
    #expect(drag.isInvalid(in: draft, at: .end))
    #expect(drag.result(in: draft, at: .end) == 1020)
    drag.fine = true
    drag.position = 421
    #expect(drag.result(in: draft, at: .end) == 1020)
    drag.position = 420
    #expect(drag.result(in: draft, at: .end) == 420)
    draft.select(.ignore, at: .start)
    drag.position = 540
    #expect(drag.result(in: draft, at: .end) == 540)
}

@MainActor @Test func onlyChangedAndAppliedPlansClearDraft() throws {
    let model = WeeklyPlanEditorModel()
    let rule = WeeklyRule(id: "午间", days: [3], at: "12:30", mode: .idle, action: .on)
    let original = try Data("// 原始注释\n".utf8) + ScheduleConfig(rules: [rule]).encoded()
    try model.load(original)
    model.setEnabled(true)
    model.saveChanges { _ in Issue.record("Unchanged plans must not be rewritten") }
    #expect(!model.hasChanges)
    #expect(try model.dataToSave() == original)

    model.setEnabled(false)
    #expect(model.hasChanges)
    model.saveChanges { _ in throw ScheduleError("文件已变更") }
    #expect(model.hasChanges)
    #expect(model.original == original)
    #expect(model.error != nil)
    model.saveChanges { _ = try ScheduleConfig.decode($0) }
    #expect(!model.hasChanges)
    #expect(model.error == nil)
    try model.load(original)
    model.setEnabled(false)
    model.setEnabled(true)
    #expect(!model.hasChanges)
    #expect(try model.dataToSave() == original)
}

@MainActor @Test func jsonRepairsAndRevertsTrackExactBytes() throws {
    let model = WeeklyPlanEditorModel()
    let original = try ScheduleConfig().encoded()
    try model.load(original)
    model.switchEditor()
    #expect(!model.hasChanges)
    model.json += "\n"
    #expect(model.hasChanges)
    model.json.removeLast()
    #expect(!model.hasChanges)
    model.json += "{"
    model.switchEditor()
    #expect(model.isJSON && model.hasChanges)
    try model.load(Data("{".utf8))
    #expect(!model.hasChanges)
    model.json = String(decoding: original, as: UTF8.self)
    model.switchEditor()
    #expect(!model.isJSON && model.hasChanges)
    #expect(try model.dataToSave() == original)
}

@MainActor @Test func operationMutePersistsWithoutChangingOtherPreferences() throws {
    let domain = "SleeplessFeedbackTests-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let player = InteractionSounds(defaults: defaults)
    #expect(player.enabled)
    player.setEnabled(false)
    let reopened = InteractionSounds(defaults: defaults)
    #expect(!reopened.enabled)
    for cue in [InteractionCue.end] + WakeMode.allCases.map(InteractionCue.mode) {
        #expect(!reopened.play(cue))
    }
    #expect(defaults.persistentDomain(forName: domain)?.count == 1)
}

@Test func compactEndConditionsReflectOnlySelections() {
    var preferences = WakePreferences.defaults
    #expect(preferences.menuSummary(unlimitedPending: false) == "电量 ≤ 20%")
    preferences.timer = .minutes(30)
    #expect(preferences.menuSummary(unlimitedPending: false).contains("30 分钟"))
    let summary = preferences.menuSummary(unlimitedPending: true)
    #expect(summary.contains("本次不限时") && !summary.contains("30 分钟") && summary.contains("20%"))
    preferences.batteryLimit = nil
    preferences.timer = .off
    #expect(preferences.menuSummary(unlimitedPending: false).isEmpty)
}
