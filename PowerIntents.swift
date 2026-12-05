import AppIntents
import AppKit

struct SleepMacIntent: AppIntent {
    static let title: LocalizedStringResource = "立即休眠"
    static let description = IntentDescription("结束 Sleepless 的当次保持运行，并请求 macOS 休眠。")
    static var supportedModes: IntentModes { .background }

    func perform() async throws -> some IntentResult {
        try await runPowerIntent(.sleep)
        return .result()
    }
}

struct SleepDisplayIntent: AppIntent {
    static let title: LocalizedStringResource = "立即熄屏"
    static let description = IntentDescription("关闭显示器。Mac 可能继续运行。")
    static var supportedModes: IntentModes { .background }

    func perform() async throws -> some IntentResult {
        try await runPowerIntent(.displaySleep)
        return .result()
    }
}

struct SleepDisplayAndMacIntent: AppIntent {
    static let title: LocalizedStringResource = "先熄屏再休眠"
    static let description = IntentDescription("结束 Sleepless 的当次保持运行，然后请求熄屏和休眠。")
    static var supportedModes: IntentModes { .background }

    func perform() async throws -> some IntentResult {
        try await runPowerIntent(.displayThenSleep)
        return .result()
    }
}

@MainActor
private func runPowerIntent(_ action: ImmediatePowerAction) async throws {
    guard let delegate = NSApplication.shared.delegate as? AppDelegate else {
        throw ScheduleError("请先打开 Sleepless，再运行此动作。")
    }
    try await delegate.runPowerIntent(action)
}
