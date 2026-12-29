# MacPulse

纯原生 Swift + SwiftUI macOS 菜单栏实时 CPU / 内存监控与安全清理工具（零 Xcode 依赖、零 Electron、超低开销）。

## 核心功能

- **v0.1（MVP）**
  - 状态栏实时显示 `CPU % · MEM %`，高负载或发现异常进程时变色提醒
  - Popover 实时 Top 8 CPU / 内存进程排行与安全结束
  - 异常 / 僵尸进程一键安全清理卡片（规则同步自 `mac-perf-doctor`）
  - 内置系统核心与活跃工作应用硬保护名单
- **v1.1（规划）**
  - 开发者构建缓存瘦身（严格保留苹果证书与安卓 keystore）
  - 开机自启动开关

## 构建说明

使用 macOS CommandLineTools（`swiftc` + `codesign`）直接构建 `MacPulse.app`，无需安装完整 Xcode。详见 [AGENTS.md](./AGENTS.md)。
