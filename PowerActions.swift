import Foundation
import IOKit.pwr_mgt

enum ImmediatePowerAction: Int, CaseIterable {
    case sleep, displaySleep, displayThenSleep

    var symbol: String {
        switch self {
        case .sleep: "moon.zzz"
        case .displaySleep: "display"
        case .displayThenSleep: "moon.stars"
        }
    }

    var title: String {
        switch self {
        case .sleep: "立即休眠"
        case .displaySleep: "立即熄屏"
        case .displayThenSleep: "先熄屏再休眠"
        }
    }
}

enum SystemPowerRequests {
    static func requestSystemSleep() throws {
        let noPort = mach_port_t(MACH_PORT_NULL)
        let connection = IOPMFindPowerManagement(noPort)
        guard connection != noPort else { throw ScheduleError("无法连接 macOS 电源管理") }
        defer { IOServiceClose(connection) }
        let result = IOPMSleepSystem(connection)
        guard result == kIOReturnSuccess else { throw ScheduleError("macOS 拒绝了休眠请求（\(result)）") }
    }

    static func requestDisplaySleep() async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask(priority: .userInitiated) { try sendDisplaySleepRequest() }
            try await group.waitForAll()
        }
    }

    private static func sendDisplaySleepRequest() throws {
        try Task.checkCancellation()
        let output = try PowerCommand.run("/usr/bin/pmset", ["displaysleepnow"], timeout: 5)
        let detail = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard output.status == 0, detail.isEmpty else {
            // pmset can print a display request failure without a nonzero exit status.
            NSLog("Sleepless: displaysleepnow failed (%d): %@", output.status, detail)
            throw ScheduleError("macOS 未接受熄屏请求")
        }
    }
}
