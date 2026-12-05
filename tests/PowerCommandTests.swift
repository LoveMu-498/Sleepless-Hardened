import Foundation
import Testing
@testable import Sleepless

private func sleepState(_ stdout: String, status: Int32 = 0, stderr: String = "", registry: Bool? = nil) -> SleepDisabledState {
    SleepDisabledState.read(.init(status: status, stdout: stdout, stderr: stderr), registryFlag: registry)
}

@Test func sleepReadbackRequiresAffirmativeEvidence() {
    #expect(sleepState("System-wide power settings:\n SleepDisabled\t\t0\nCurrently in use:\n") == .normal)
    #expect(sleepState(" SleepDisabled\t1", registry: false) == .disabled)
    #expect(sleepState(" SleepDisabled\t0", status: 1, registry: false) == .unknown)
    #expect(sleepState(" SleepDisabled\t0", stderr: "read failed", registry: false) == .unknown)
    #expect(sleepState("Currently in use:\n standby 1") == .unknown)
    #expect(sleepState("Currently in use:\n standby 1", registry: false) == .normal)
    #expect(sleepState("Currently in use:\n standby 1", registry: true) == .disabled)
    #expect(sleepState("SleepDisabled false", registry: false) == .unknown)
    #expect(sleepState("SleepDisabled 1\nSleepDisabled 0", registry: false) == .unknown)
    #expect(sleepState("", registry: false) == .unknown)
}

@Test func powerCommandCapturesBothStreamsAndExitStatus() throws {
    let output = try PowerCommand.run("/bin/sh", ["-c", "printf 'output'; printf 'error' >&2; exit 7"])
    #expect(output.status == 7)
    #expect(output.stdout == "output")
    #expect(output.stderr == "error")
}

@Test func powerCommandDeadlineBoundsWait() {
    let clock = ContinuousClock()
    let start = clock.now
    #expect(throws: PowerCommand.Failure.timedOut) {
        _ = try PowerCommand.run("/bin/sleep", ["10"], timeout: 0.05)
    }
    #expect(clock.now - start < .seconds(3))
}
