import Foundation
import Darwin

struct CLIRequest: Codable {
    let id: String
    let session: String
    let expires: Date
    let command: String
    let value: String?
    let config: ScheduleConfig?
    let temporary: WakeEndConditions?
}
struct CLIReply: Codable { let ok: Bool; let message: String }
struct CLISession: Codable { let id: String; let pid: Int32 }

// A CLI process only submits typed requests. The single GUI process owns all pmset
// changes and schedules. Session IDs and short expiry prevent replay on next launch.
enum SleeplessCLI {
    static let help = """
    Sleepless — 本地计划（执行需要菜单栏应用正在运行）
      sleepless lid-status                合盖监测状态与最近提醒
      sleepless test-warning              试听警告音，不更改休眠状态
      sleepless status                    当前状态与下次执行
      sleepless temporary [--for MINUTES | --until YYYY-MM-DDTHH:mm] [--battery PERCENT]
                                          临时保持运行，未指定时间时最多 16 小时，电量先到即结束
      sleepless stop-temporary            仅结束临时保持运行
      sleepless on                        开启合盖模式，默认最多 16 小时
      sleepless off                       结束保持运行
      sleepless for MINUTES               开启合盖模式，1–1440 分钟后关闭
      sleepless until YYYY-MM-DDTHH:mm    开启合盖模式，到指定本地日期时间关闭
      sleepless cancel                    合盖档恢复默认时限，不删除每周计划
      sleepless skip-next                 跳过下次计划；时段内则取消本次自动开启
      sleepless schedule path             配置文件路径
      sleepless schedule list             显示已载入的配置
      sleepless schedule validate FILE    只校验，不应用
      sleepless schedule import FILE      校验并原子保存、立即应用

    配置：version=1, enabled=true, rules=[]；days 为周一=1 至周日=7。
    单点：{"id":"下班","days":[1,2,3,4,5],"at":"18:30"}
    时段：{"id":"通勤","days":[1,2,3,4,5],"start":"18:30","end":"20:30"}
    end 早于 start 表示跨午夜；星期按开始日。配置直接编辑后约 1 秒生效。
    每条可设 mode（display、idle、clamshell）、action（on、off）和 enabled（布尔值）。
    默认合盖档、关闭、启用。时段结束执行相反操作。错过开启不补开。
    时段长度为 2 至 22 小时，停用计划也适用。已启用的计划不得重叠，操作之间至少相隔 5 分钟。
    """

    static func localDate(_ text: String) throws -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        f.isLenient = false
        guard let date = f.date(from: text), f.string(from: date) == text else {
            throw ScheduleError("请输入完整本地日期时间，例如 2026-09-12T18:30")
        }
        return date
    }

    static func run(_ args: [String]) -> Int32 {
        do {
            if args.isEmpty || args == ["--help"] || args == ["help"] { print(help); return 0 }
            if args == ["schedule", "path"] { print(SchedulePaths.config.path); return 0 }
            var command: String
            var value: String?
            var config: ScheduleConfig?
            var temporary: WakeEndConditions?
            switch args.first! {
            case "lid-status", "test-warning", "status", "stop-temporary", "on", "off", "cancel", "skip-next":
                guard args.count == 1 else { throw ScheduleError("参数过多") }
                command = args[0]
            case "temporary":
                command = args[0]
                temporary = try temporaryConditions(Array(args.dropFirst()))
            case "for", "until":
                guard args.count == 2 else { throw ScheduleError("缺少时间参数") }
                command = args[0]; value = args[1]
                if command == "for" {
                    guard let n = Int(args[1]), (1...1440).contains(n) else { throw ScheduleError("分钟数必须为 1–1440") }
                } else { _ = try localDate(args[1]) }
            case "schedule":
                if args == ["schedule", "list"] { command = "schedule-list" }
                else if args.count == 3, ["validate", "import"].contains(args[1]) {
                    let data = try Data(contentsOf: URL(fileURLWithPath: args[2]))
                    config = try ScheduleConfig.decode(data)
                    value = String(data: data, encoding: .utf8)
                    if args[1] == "validate" { print("配置有效：\(config!.rules.count) 条规则"); return 0 }
                    command = "schedule-import"
                } else { throw ScheduleError("请用 schedule path/list/validate/import，详见 --help") }
            default: throw ScheduleError("未知命令，使用 --help 查看帮助")
            }
            let session = try JSONDecoder().decode(CLISession.self, from: Data(contentsOf: SchedulePaths.session))
            guard kill(session.pid, 0) == 0 else { throw ScheduleError("Sleepless 未运行，请先打开应用") }
            let id = UUID().uuidString
            let request = CLIRequest(id: id, session: session.id, expires: Date().addingTimeInterval(8),
                                     command: command, value: value, config: config, temporary: temporary)
            let url = SchedulePaths.inbox.appendingPathComponent(id + ".json")
            let replyURL = SchedulePaths.inbox.appendingPathComponent(id + ".reply")
            try JSONEncoder().encode(request).write(to: url, options: .atomic)
            defer {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: replyURL)
            }
            let end = Date().addingTimeInterval(10)
            while Date() < end {
                if let data = try? Data(contentsOf: replyURL) {
                    let reply = try JSONDecoder().decode(CLIReply.self, from: data)
                    print(reply.message)
                    return reply.ok ? 0 : 1
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
            throw ScheduleError("应用未及时响应；请用 status 核实结果，不会在下次启动时重放命令")
        } catch {
            FileHandle.standardError.write(Data(("Sleepless: \(error.localizedDescription)\n").utf8))
            return 1
        }
    }

    private static func temporaryConditions(_ args: [String], now: Date = Date()) throws -> WakeEndConditions {
        guard args.count.isMultiple(of: 2) else { throw ScheduleError("临时保持运行选项缺少参数") }
        var deadline: Date?
        var batteryLimit: Int?
        for index in stride(from: 0, to: args.count, by: 2) {
            let option = args[index]
            let value = args[index + 1]
            switch option {
            case "--for":
                guard deadline == nil, let minutes = Int(value), (1...1440).contains(minutes) else {
                    throw ScheduleError("请只设置一个定时条件，分钟数必须为 1–1440")
                }
                deadline = now.addingTimeInterval(Double(minutes * 60))
            case "--until":
                guard deadline == nil else { throw ScheduleError("请只设置一个定时条件") }
                deadline = try localDate(value)
            case "--battery":
                guard batteryLimit == nil, let percent = Int(value), (1...99).contains(percent) else {
                    throw ScheduleError("请只设置一个电量阈值，剩余电量必须为 1–99% 的整数")
                }
                batteryLimit = percent
            default: throw ScheduleError("不支持的临时保持运行选项：\(option)")
            }
        }
        let conditions = WakeEndConditions(deadline: deadline, batteryLimit: batteryLimit)
        try conditions.validate(now: now, requireEndCondition: false)
        return conditions
    }
}
