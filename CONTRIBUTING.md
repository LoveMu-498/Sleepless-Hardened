# 贡献指南

功能建议和普通缺陷可通过本仓库的 Issues 反馈。报告时提供 macOS 版本、芯片类型、Sleepless 版本、所用档位和复现步骤。提交截图、计划配置或日志前，先移除用户名及私人路径。权限问题请按[安全说明](SECURITY.md)私下报告。

用带 macOS 26 SDK 或更新版 SDK 的完整 Xcode 在 Apple 芯片 Mac 上运行：

```sh
./build.sh
xcrun swift test --build-system swiftbuild \
  --scratch-path build/swiftpm/tests --only-use-versions-from-resolved-file
mkdir -p build/tests
xcrun swiftc -parse-as-library Schedule.swift tests/ScheduleTests.swift -o build/tests/schedule
xcrun swiftc -parse-as-library Schedule.swift TemporaryWake.swift tests/TemporaryWakeTests.swift -o build/tests/temporary-wake
xcrun swiftc -parse-as-library LidWarning.swift tests/LidWarningTests.swift -o build/tests/lid-warning
build/tests/schedule
build/tests/temporary-wake
build/tests/lid-warning
```

这些命令构建应用和运行逻辑测试。合盖、睡眠动作、提醒音和「快捷指令」的系统集成需要分别在实机验证。提出影响管理员授权的修改时，请说明命令、参数、授权边界和失败后的恢复行为。
