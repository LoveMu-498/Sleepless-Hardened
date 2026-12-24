import AppKit
import Testing
@testable import Sleepless

@Test func continuousSessionAndReset() throws {
    var session = WakeSession()
    let start = Date(timeIntervalSince1970: 1800000000)
    #expect(session.observe(active: true, until: nil, now: start) == nil)
    for hour in [4, 8, 12, 16, 20, 24, 28] {
        let time = start.addingTimeInterval(Double(hour) * 3600)
        #expect(session.observe(active: true, until: nil, now: time)?.contains("\(hour) 小时") == true)
        #expect(session.observe(active: true, until: nil, now: time) == nil)
        #expect(session.defaultEnd(time) == start.addingTimeInterval(57600))
    }
    let next = start.addingTimeInterval(120000)
    #expect(session.observe(active: false, until: nil, now: next) != nil)
    #expect(session.observe(active: false, until: nil, now: next) == nil)
    #expect(session.defaultEnd(next) == next.addingTimeInterval(57600))
    #expect(try WakePreferences.defaults.conditions(now: next).deadline == session.defaultEnd(next))
}

@Test func countdownRespectsEditsAndMissedIntervals() {
    var session = WakeSession()
    let end = Date()
    func at(_ seconds: Double) -> String? {
        session.observe(active: true, until: end, now: end.addingTimeInterval(-seconds))
    }
    #expect(at(900) == nil)
    #expect(at(599)?.contains("10 分钟") == true)
    #expect(at(598) == nil)
    #expect(at(60)?.contains("1 分钟") == true)
    #expect(at(0) == nil)
    #expect(session.observe(active: false, until: nil, now: end) != nil)
    #expect(at(90) == nil)
    #expect(at(0) == nil)
    #expect(session.observe(active: true, until: end.addingTimeInterval(20), now: end) == nil)
}

@Test func onlyAnUninterruptedPullCanConfirmUnlimited() {
    let width: CGFloat = 264
    var drag = WakeTimerDrag()
    let edge = CGPoint(x: width, y: 15)
    let soft = CGPoint(x: width - 21, y: 15)
    drag.move(soft, width: width, now: 0)
    #expect(drag.pull > 0 && drag.pull < 1)
    #expect(drag.entered == nil)
    #expect(drag.release(soft, width: width, now: 5) == .cancel)
    drag.move(edge, width: width, now: 6)
    #expect(drag.release(edge, width: width, now: 6.89) == .cancel)
    #expect(drag.release(edge, width: width, now: 6.91) == .unlimited)
    drag.move(soft, width: width, now: 7)
    #expect(drag.release(edge, width: width, now: 8) == .cancel)
    drag.move(edge, width: width, now: 9)
    drag.move(CGPoint(x: width, y: -25), width: width, now: 9.1)
    #expect(drag.release(edge, width: width, now: 11) == .unlimited)
    drag.move(edge, width: width, now: 13)
    #expect(drag.release(CGPoint(x: 500, y: 14), width: width, now: 14) == .unlimited)
    #expect(drag.release(CGPoint(x: 135, y: 15), width: width, now: 15) == .select(.minutes(60)))
}

@Test func glassFollowsPointerAndRearmsOnlyAfterAnotherHold() throws {
    var drag = WakeTimerDrag()
    func move(_ x: CGFloat, _ time: Double, _ y: CGFloat = 15) throws -> CGFloat {
        drag.move(CGPoint(x: x, y: y), width: 264, now: time)
        return try #require(drag.thumbOrigin)
    }
    let a = try move(115.75, 0)
    let b = try move(116.25, 0.1)
    #expect(abs(b - a - 0.5) < 0.001)
    let partial = try move(234, 0.2)
    #expect(drag.entered == nil)
    let full = try move(244, 1)
    #expect(full > partial)
    let far = try move(1700, 1.4, 300)
    #expect(far == full)
    #expect(drag.entered == 1)
    _ = try move(243.9, 1.8)
    #expect(drag.entered == nil)
    _ = try move(500, 2)
    #expect(drag.release(CGPoint(x: 600, y: -80), width: 264, now: 2.5) == .cancel)
    #expect(drag.release(CGPoint(x: 600, y: -80), width: 264, now: 3) == .unlimited)
}

@Test func allTimerPositionsStillSubmitOnRelease() {
    for width: CGFloat in [246, 264, 300] {
        var hold = WakeTimerDrag()
        let center = CGPoint(x: width - 14, y: 15)
        hold.move(center, width: width, now: 0)
        #expect(hold.release(center, width: width, now: 0.91) == .unlimited)
        #expect(hold.release(CGPoint(x: width + 517, y: -215), width: width, now: 1) == .unlimited)
        let lane = (width - WakeTimerDrag.extraWidth) / 6
        for (index, option) in WakeTimerOption.all.enumerated() {
            let point = CGPoint(x: lane * (CGFloat(index) + 0.5), y: 15)
            var drag = WakeTimerDrag()
            drag.move(point, width: width, now: 1)
            #expect(drag.pull == 0)
            #expect(drag.release(point, width: width, now: 3) == .select(option))
        }
    }
}

@Test func eventsRotateAndKeepOperation() throws {
    let fm = FileManager.default
    let directory = fm.temporaryDirectory.appendingPathComponent("Sleepless-test-" + UUID().uuidString)
    defer { try? fm.removeItem(at: directory) }
    let log = EventLog(directory: directory, limit: 800)
    EventLog.$operation.withValue("example") {
        for i in 0..<40 { log.record("test", ["counter": String(i)]) }
    }
    log.drain()
    let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    #expect(files.count == 3)
    for file in files {
        let data = try Data(contentsOf: file)
        #expect(data.count <= 800)
        for row in data.split(separator: 10) {
            let object = try JSONSerialization.jsonObject(with: Data(row)) as? [String: Any]
            #expect(object?["operation"] as? String == "example")
        }
    }
    #expect(UUID(uuidString: EventLog.build) != nil)
}

@Test func defaultDeadlineCannotBeSkipped() {
    let now = Date()
    var engine = ScheduleEngine(now: now)
    let limit = now.addingTimeInterval(57600)
    engine.deadline = limit
    #expect(throws: ScheduleError.self) { try engine.skipNext(now: now, protectedDeadline: limit) }
    #expect(engine.deadline == limit)
}

@MainActor @Test func nativeTimerFormFitsBothAppearances() throws {
    _ = NSApplication.shared
    for style in [NSAppearance.Name.aqua, .darkAqua] {
        let form = WakeSettingsView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 298, height: 200),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: style)
        window.contentView = form
        let base = form.fittingSize.height
        form.selectTimer(.custom)
        let expanded = form.fittingSize.height
        #expect(expanded > base)
        #expect(!form.isUnlimited)
        form.showUnlimited(true)
        #expect(form.isUnlimited)
        #expect(form.fittingSize.height < expanded)
        form.showUnlimited(false)
        #expect(!form.isUnlimited)
        #expect(form.fittingSize.height == base)
    }
}

@MainActor @Test func feedbackClipsAreShortAndSeparateFromTheLidAlarm() throws {
    let assets = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("assets")
    let cues = [InteractionCue.end] + WakeMode.allCases.map(InteractionCue.mode)
    let files = cues.map { $0.file(in: assets) }
    #expect(Set(files).count == cues.count)
    for (cue, url) in zip(cues, files) {
        #expect(url.lastPathComponent != "Sosumi.aiff")
        let sound = try #require(NSSound(contentsOf: url, byReference: true))
        #expect(sound.duration > 0)
        if cue == .end { #expect(sound.duration < 0.4) }
    }
}
