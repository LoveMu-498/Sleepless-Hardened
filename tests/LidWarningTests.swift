import Foundation
@main enum Tests {
 static func main() {
 var gate = LidWarningGate()
 var count = 0
 func check(_ x: Bool, _ label: String) { precondition(x, label); count += 1; print("PASS \(label)") }
 check(!gate.update(closed: false, disabled: true, now: 0), "open lid never warns")
 check(gate.update(closed: true, disabled: true, now: 1), "close while disabled warns")
 check(!gate.update(closed: true, disabled: true, now: 2), "no repeated warning")
 check(!gate.update(closed: nil, disabled: true, now: 3), "unknown lid does not reset")
 check(!gate.update(closed: true, disabled: true, now: 4), "unknown recovery does not repeat")
 _ = gate.update(closed: false, disabled: true, now: 5)
 check(!gate.update(closed: true, disabled: true, now: 5.2), "brief bounce does not rearm")
 _ = gate.update(closed: false, disabled: true, now: 6)
 _ = gate.update(closed: false, disabled: true, now: 7.1)
 check(gate.update(closed: true, disabled: true, now: 8), "stable reopen rearms")
 check(!gate.update(closed: true, disabled: false, now: 9), "sleep permitted has no safe sound")
 check(gate.update(closed: true, disabled: true, now: 10), "enable while closed warns")
 var start = LidWarningGate()
 check(!start.update(closed: true, disabled: nil, now: 0), "unknown disable state not a risk confirmation")
 check(start.update(closed: true, disabled: true, now: 1), "closed startup warns")
 print("\(count) lid checks passed")
 }
}
