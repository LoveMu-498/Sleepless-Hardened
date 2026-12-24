# 安全与系统权限

疑似权限问题请使用本仓库 **Security → Advisories → Report a vulnerability** 私下报告。请提供版本、macOS 版本、受影响的行为和可复现条件，并移除个人数据。

## 保持运行的权限

亮屏和熄屏档使用 macOS 的进程级休眠请求，无需管理员权限。会话结束时释放 Sleepless 自己持有的请求。

合盖档使用系统级的 `SleepDisabled` 标志，可能影响该 Mac 上的其他程序和正常休眠行为。这个 `pmset` 选项的表现可能随 macOS 和硬件变化。启用合盖模式前，Sleepless 需要以下两条精确命令的授权：

```sh
/usr/bin/pmset -a disablesleep 0
/usr/bin/pmset -a disablesleep 1
```

如需启用合盖档，由管理员先检查本机是否已有这两条命令的精确授权，避免为同一账号重复配置。新配置可用 `sudo /usr/sbin/visudo -f /etc/sudoers.d/sleepless-hardened-disablesleep` 编辑。以 [sudoers 模板](sleepless.sudoers.template) 为准，把 `__USER__` 换成本机账号短名。保存后用 `sudo /usr/sbin/visudo -c` 检查有效语法。这是账号级授权，同一账号下的其他进程也能运行这两条命令。

## 恢复正常休眠

结束合盖会话或正常退出时，Sleepless 尝试恢复正常休眠并回读系统状态。恢复需要管理员认证时，macOS 会显示认证窗口。若应用崩溃或被强制结束，下次启动会检查状态并提供恢复入口。也可以由管理员直接恢复并检查：

```sh
sudo /usr/bin/pmset -a disablesleep 0
/usr/bin/pmset -g | grep SleepDisabled
```

读到 `SleepDisabled 0` 才确认该标志已复位。读取失败或输出缺少该字段时，应继续核实系统状态。确定已恢复正常休眠后，可由管理员移除为此版本新建的授权文件，并用 `sudo /usr/sbin/visudo -c` 复查。旧版和本版共享一个系统休眠标志，同一时间只应运行其中一个。

合盖警告音通过当前系统音频输出播放。蓝牙、耳机或音量设置会影响是否能听到。判断 Mac 是否正在睡眠，应检查实际状态。

## 构建签名

`./build.sh` 生成本地 ad-hoc 签名。Apple Developer ID 签名、公证和 Gatekeeper 分发验证是独立步骤。源码构建获取锁定的 SwiftPM 依赖，运行中的应用使用本机系统接口与本地文件。

## 本机诊断日志

应用将电源操作、会话时间和显示器状态等事件写入 `~/Library/Logs/Sleepless Hardened/`。日志达到 2 MiB 时轮换，保留当前文件和最近两份历史文件。提交问题时请先检查要分享的片段。
