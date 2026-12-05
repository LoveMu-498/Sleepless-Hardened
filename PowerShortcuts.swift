import AppKit
import CoreGraphics
import KeyboardShortcuts

enum PowerKeyRelease {
    private static let modifiers: CGEventFlags = [
        .maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn,
    ]

    static func wait(for key: CGKeyCode?) async throws -> Bool {
        try await waitUntilReleased {
            let state = CGEventSourceStateID.combinedSessionState
            if !CGEventSource.flagsState(state).isDisjoint(with: modifiers) { return false }
            if let key { return !CGEventSource.keyState(state, key: key) }
            // Shortcuts does not tell the intent which key invoked it. Wait for keyboard activity
            // (including repeat and release events) to settle, without monitoring keystrokes.
            return [CGEventType.keyDown, .keyUp, .flagsChanged].allSatisfy {
                CGEventSource.secondsSinceLastEventType(state, eventType: $0) >= 0.15
            }
        }
    }

    static func waitUntilReleased(
        timeout: Duration = .seconds(5),
        settle: Duration = .milliseconds(150),
        poll: Duration = .milliseconds(20),
        isReleased: () -> Bool
    ) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        var releasedAt: ContinuousClock.Instant?
        while clock.now < deadline {
            try Task.checkCancellation()
            let now = clock.now
            if isReleased() {
                if let releasedAt, now - releasedAt >= settle { return true }
                releasedAt = releasedAt ?? now
            } else {
                releasedAt = nil
            }
            try await clock.sleep(until: min(now + poll, deadline))
        }
        return false
    }
}

@MainActor
final class PowerShortcuts: ObservableObject {
    typealias Shortcut = KeyboardShortcuts.Shortcut

    @Published private(set) var shortcuts: [ImmediatePowerAction: Shortcut] = [:]
    @Published private(set) var errors: [ImmediatePowerAction: String] = [:]
    @Published private(set) var isSaving = false
    private var pressed: Set<ImmediatePowerAction> = []
    private var saveTask: Task<Void, Never>?

    func start(perform: @escaping (ImmediatePowerAction, CGKeyCode) -> Void) {
        for action in ImmediatePowerAction.allCases {
            let name = Self.name(for: action)
            shortcuts[action] = KeyboardShortcuts.getShortcut(for: name)
            KeyboardShortcuts.onKeyDown(for: name) { [weak self] in
                guard let self, !isSaving else { return }
                pressed.insert(action)
            }
            KeyboardShortcuts.onKeyUp(for: name) { [weak self] in
                guard let self, pressed.remove(action) != nil, !isSaving,
                      let shortcut = shortcuts[action],
                      let key = CGKeyCode(exactly: shortcut.carbonKeyCode) else { return }
                perform(action, key)
            }
            if shortcuts[action] != nil, !KeyboardShortcuts.isEnabled(for: name) {
                errors[action] = "当前键位无法注册。请重新录制。"
            }
        }
    }

    func resetPresses() { pressed.removeAll() }

    func activeShortcut(for action: ImmediatePowerAction) -> Shortcut? {
        KeyboardShortcuts.isEnabled(for: Self.name(for: action)) ? shortcuts[action] : nil
    }

    func conflict(for shortcut: Shortcut, excluding action: ImmediatePowerAction) -> String? {
        ImmediatePowerAction.allCases.first { $0 != action && shortcuts[$0] == shortcut }
            .map { "这个组合键已用于「\($0.title)」。" }
    }

    func change(_ shortcut: Shortcut?, for action: ImmediatePowerAction) {
        guard !isSaving else { return }
        resetPresses()
        errors[action] = nil
        isSaving = true
        // RecorderCocoa resigns focus and resumes global registration after its binding setter.
        saveTask = Task {
            defer { isSaving = false }
            if let shortcut, let key = CGKeyCode(exactly: shortcut.carbonKeyCode) {
                guard (try? await PowerKeyRelease.wait(for: key)) == true else {
                    errors[action] = "请松开组合键后重新录制。"
                    return
                }
                if let conflict = conflict(for: shortcut, excluding: action) {
                    errors[action] = conflict
                    return
                }
            }

            let name = Self.name(for: action)
            let previous = shortcuts[action]
            KeyboardShortcuts.setShortcut(shortcut, for: name)
            if shortcut != nil, !KeyboardShortcuts.isEnabled(for: name) {
                KeyboardShortcuts.setShortcut(previous, for: name)
                errors[action] = "无法注册这个组合键，可能已被其他应用占用。"
                return
            }
            shortcuts[action] = shortcut
        }
    }

    func stop() {
        resetPresses()
        saveTask?.cancel()
        KeyboardShortcuts.isEnabled = false
    }

    private static func name(for action: ImmediatePowerAction) -> KeyboardShortcuts.Name {
        switch action {
        case .sleep: .init("immediateSleep")
        case .displaySleep: .init("immediateDisplaySleep")
        case .displayThenSleep: .init("immediateDisplayThenSleep")
        }
    }
}
