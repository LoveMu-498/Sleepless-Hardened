import Testing
@testable import Sleepless

@Test func waitsForAContinuousRelease() async throws {
    let clock = ContinuousClock()
    let settle = Duration.milliseconds(60)
    var samples = 0
    var lastRelease: ContinuousClock.Instant?
    let released = try await PowerKeyRelease.waitUntilReleased(
        timeout: .seconds(2), settle: settle, poll: .milliseconds(5)
    ) {
        samples += 1
        // A transient release followed by a held key must not count toward the settled interval.
        if samples == 4 { lastRelease = clock.now }
        return samples == 1 || samples >= 4
    }
    #expect(released)
    let start = try #require(lastRelease)
    #expect(clock.now - start >= settle)
}

@Test func holdingAKeyCancelsAfterTheDeadline() async throws {
    let released = try await PowerKeyRelease.waitUntilReleased(
        timeout: .milliseconds(60), settle: .milliseconds(20), poll: .milliseconds(5)
    ) { false }
    #expect(!released)
}

@Test func cancelledRequestCannotExecuteAfterRelease() async {
    let task = Task {
        try await PowerKeyRelease.waitUntilReleased(timeout: .seconds(2)) { true }
    }
    task.cancel()
    await #expect(throws: CancellationError.self) {
        _ = try await task.value
    }
}
