# Sleepless Hardened

macOS 菜单栏工具，可在下载、同步或长任务期间让 Mac 保持运行。适用于搭载 Apple 芯片且运行 macOS 26 或更新版本的 Mac。

| 档位 | 行为 |
| --- | --- |
| 亮屏 | 保持显示器和 Mac 唤醒 |
| 熄屏 | 允许显示器休眠，开盖时防止 Mac 闲置休眠 |
| 合盖 | 请求在合盖后继续运行，需另行配置管理员授权 |

三档都可以设置时间和剩余电量结束条件，先达到的条件生效。每周计划适用于合盖模式。右键菜单提供立即休眠、立即熄屏和先熄屏再休眠。全局快捷键在应用设置中录制。

<!-- capture-readme-demo -->
## 每周计划演示

[![演示视频封面](docs/media/sleepless-weekly-plan-preview.png)](https://github.com/user-attachments/assets/62c98095-1337-4a3a-808e-1d3563fca0a5)

[观看演示](https://github.com/user-attachments/assets/62c98095-1337-4a3a-808e-1d3563fca0a5) · 用原生每周计划编辑器添加「下班通勤」，并检查周一至周五 18:00–19:00 显示在列表中。编辑隔离的示例规则，不改变 macOS 电源状态。

## 从源码运行

准备带 macOS 26 SDK 或更新版 SDK 的完整 Xcode。进入源码目录运行下列命令。首次构建时 SwiftPM 会获取锁定版本的 KeyboardShortcuts。

```sh
./build.sh
open build/Sleepless.app
```

构建在当前目录生成本地临时签名的应用。左键点击菜单栏图标，选择「亮屏」或「熄屏」即可开始。这两档使用应用进程持有的 macOS 休眠请求，无需管理员权限，合盖时仍由 macOS 决定是否休眠。

要使用「合盖」档，先阅读[权限与恢复说明](SECURITY.md)。请在通风桌面使用合盖保持运行，开启后留意电量和设备温度。系统更新或硬件差异可能影响合盖行为。如果已有上游或旧版 Sleepless，先结束它的保持运行并退出，再启动此版本。两个版本会操作同一个系统休眠开关。

## 计划和自动化

- [时间设置、每周计划、快捷键和 CLI](SCHEDULING.zh-CN.md)
- [构建与测试](CONTRIBUTING.md)

应用在本机保存设置、计划和 CLI 请求。App Intents 元数据随构建生成，macOS「快捷指令」中的发现和执行需要在具备 Apple 团队签名的构建上验证。

## 来源与许可证

本项目是 Adam Boudjemaa 的 Sleepless 的独立衍生版，基于上游 [v1.2.7](https://github.com/Aboudjem/Sleepless/releases/tag/v1.2.7)（`2a690e50724ffc17440ef58e5e0c9f69c82452fa`）。原项目提供菜单栏合盖保持运行与电量保护。本版本增加亮屏和熄屏会话、每周计划、CLI、合盖警告和电源快捷操作，并调整管理员授权与休眠恢复方式。

源码使用 [MIT 许可证](LICENSE)，保留 Adam Boudjemaa 的原始版权声明。全局快捷键使用 Sindre Sorhus 的 [KeyboardShortcuts 3.1.0](https://github.com/sindresorhus/KeyboardShortcuts/tree/772133d9dbe800fdac0473226822994c5c162c58)，其 [MIT 许可证](KeyboardShortcuts-LICENSE.txt) 随源码和应用包提供。
