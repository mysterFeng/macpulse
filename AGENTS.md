# MacPulse

纯原生 macOS 菜单栏实时 CPU / 内存监控与安全清理工具（`MacPulse.app`）。

## 一、架构与技术约束

- **纯原生 Swift + SwiftUI（`MenuBarExtra`）**：严禁引入 Electron / WebView / 重型第三方框架。
- **零 Xcode 依赖**：直接使用 macOS CommandLineTools（`swiftc` + `codesign`）编译与签名 `.app`，构建脚本可参考 `/Users/builder/Documents/AI-Coding/termbridge/scripts/build-macos-app.zsh`（含矢量 `.icns` 生成与本地/ad-hoc 签名）。
- **超低常驻开销目标**：后台空闲 CPU `< 0.2%`、内存约 `20 MB`、包体积 `2–3 MB`。
  - 使用 macOS 底层 C API 读取实时指标：`host_processor_info`（CPU）、`vm_statistics64`（内存/压缩内存）、`libproc` / `proc_pidinfo`（进程 CPU/内存），**严禁每秒 `fork` 调用 `top` / `ps`**。
  - **分级采样**：弹窗收起时每 `3s` 仅采集全局 CPU 与内存摘要；仅在菜单弹窗打开时每 `2s` 刷新进程排行。

## 二、MVP 范围（v0.1）

1. **状态栏实时胶囊**：显示 `CPU % · MEM %`，正常为淡色；连续高负载或检测到孤儿/异常满核进程时切换橙/红警示态。
2. **弹窗仪表盘与 Top 排行**：实时展示 CPU/内存（含压缩内存）明细及 Top 8 耗能进程列表，支持单项一键结束（`SIGTERM` → 超时补 `SIGKILL`）。
3. **异常 / 僵尸进程「一键安全清理」卡片**：规则对齐全局技能 `/Users/builder/.agents/skills/mac-perf-doctor/scripts/mac_perf_doctor.py`：
   - 孤儿 `termbridge-desktop`（`PPID == 1`）
   - 异常高 CPU 的 `/usr/libexec/replayd`（结束后系统自动干净重启）
   - 陈旧或高 CPU 的 `agent-browser` 无头 Chrome 及守护进程
   - 历史单测残留的 `tmux -L termbridge-(test|e2e)-` 服务
4. **硬编码保护名单（禁止终止，UI 置灰）**：
   - PID `0` / `1` 与自身进程；
   - 系统核心：`WindowServer`、`kernel_task`、`launchd`、`loginwindow`、`Dock`、`Finder`；
   - 活跃工作应用：`Termbridge` 主进程、活跃 `termbridge-desktop`（`PPID != 1`）、`termbridge-agent`、主 `tmux -L termbridge`（非 `-test-`/`-e2e-`）、`/Applications/Google Chrome.app`、`/Applications/Lark.app`、`/Applications/Feishu.app`。

## 三、v1.1 规划

- 开发者缓存瘦身页签（Gradle / npm / pub / Pods / 构建产物），严格锁定保护苹果证书/描述文件（`~/Library/Keychains/`、`~/Library/MobileDevice/Provisioning Profiles/`）与安卓签名配置（`~/.android/`、`*.keystore`）。
- 开机自启动开关（`SMAppService` 或 LaunchAgent）。

## 四、本机验收标准

- `swiftc` 仅依赖 CommandLineTools 可一键编出 `bin/MacPulse.app` 并通过 `codesign --verify --deep --strict`。
- 安装到 `/Applications/MacPulse.app` 或 `~/Applications/MacPulse.app` 实际启动验证状态栏显示、Top 列表与安全清理逻辑。
- 空闲运行 1 分钟 CPU 占 `< 0.5%`，且点击保护名单进程不会执行终止操作。
