<div align="center">

<img src="docs/screenshots/app-icon.png" width="112" height="112" alt="DiskTracker App Icon" />

# DiskTracker

**轻量、原生、零依赖的 macOS 菜单栏磁盘监控工具**

实时追踪磁盘温度曲线、SMART 健康度、通电时长、累计写入（TBW）、APFS 空间分布与读写吞吐，支持在菜单栏自由组合多个监控微件。

<p>
  <img src="https://img.shields.io/badge/macOS-14.0%2B-007AFF?style=flat-square&logo=apple&logoColor=white" alt="macOS 14+" />
  <img src="https://img.shields.io/badge/Swift-6%20%7C%20Native-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift Native" />
  <img src="https://img.shields.io/badge/Apple%20Silicon-Native-111827?style=flat-square" alt="Apple Silicon" />
  <img src="https://img.shields.io/badge/Memory-%3C%2025%20MB-10B981?style=flat-square" alt="Low Memory" />
  <img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT License" />
</p>

<p>
  <a href="#界面预览">界面预览</a> •
  <a href="#核心特性">核心特性</a> •
  <a href="#安装使用">安装使用</a> •
  <a href="#从源码构建">从源码构建</a> •
  <a href="#隐私与开源协议">隐私与开源</a>
</p>

<br />

<img src="docs/screenshots/hero-overview.png" width="100%" alt="DiskTracker Hero Overview — macOS Menu Bar, Popover & Settings" />

</div>

---

## 界面预览

### 1. 菜单栏 4 套一键预设（暗色 / 亮色自适应）

采用纯 **CoreGraphics** 整数定宽渲染，常态遵循 macOS 无底框模板单色规范，仅在高温或高危告警时自适应着色，高负载刷新下相邻菜单栏图标 **0 px 抖动**；支持自由勾选 **空间饼图 / 磁盘温度 / 实时读写（R/W）** 组合，并提供最多 **2 盘纵深堆叠**。

<p align="center">
  <img src="docs/screenshots/menubar-presets.png" width="100%" alt="Menu Bar Presets in Dark & Light Mode" />
</p>

### 2. 下拉详情面板（Dark & Light 原生毛玻璃）

点击菜单栏图标展开 `352pt` 手风琴面板，默认聚焦并记住你上次展开的硬盘：
- **Finder 一致空间环形图**：三段闭合展示「已用 / APFS 可清除 / 可用」，与 macOS 访达容量严格对齐。
- **温度历史曲线（15m / 1h / 24h）**：内置轻量级 24h 原子持久化，合盖休眠期间精准断线留白（`☾ 休眠`），鼠标悬停可查任意时刻温度。
- **完整 SMART 指标**：通电时长、剩余寿命、累计写入（TBW）、可用备用块与 **`0E` 介质错误高危红警**。
- **外置盘安全推出**：点击 `⏏` 展开防误点二次确认条（5 秒自动取消），若被进程占用自动反查占用进程名。

<p align="center">
  <img src="docs/screenshots/popover-dark-light.png" width="100%" alt="Popover Dark Mode and Light Mode" />
</p>

### 3. 原生 4 栏偏好设置

内置置顶 **实时菜单栏预览** 与 **刘海屏宽度安全尺**，支持按硬盘硬件序列号精细勾选「菜单栏监控白名单」（未勾选硬盘绝不出现在菜单栏；勾选少于 2 块盘时自动禁用双盘双显），以及 4 档可自定义数据刷新频率（含 SMART 寿命周期）。

<p align="center">
  <img src="docs/screenshots/settings-overview.png" width="100%" alt="Preferences — Menu Bar & Disks Management" />
</p>

---

## 核心特性

- **100% 原生零依赖 SMART 采集**
  - 直接调用 macOS `IOKit`（`IONVMeSMARTInterface` + `IOATASMARTInterface`），**无需 Root 权限、无需安装额外内核驱动或 `smartmontools`**，开箱即读 Apple Silicon 内置 SSD 及雷电/USB4 外置 NVMe（如 Samsung 990 PRO）的温度、健康度、通电小时数、TBW 与 `0E` 错误。
  - 普通不支持 SMART 的 USB 盘自动降级为紧凑精简卡片，完整保留空间分布、实时读写与安全推出。
- **极致轻量化与省电设计**
  - 纯原生 Swift + AppKit + SwiftUI 编写，关闭面板 20 秒后懒释放视图树，后台常驻内存 **`< 25 MB`**、平均 CPU **`< 0.5%`**。
  - 四级独立刷新频率全部可自定义（读写 `1s` / 温度 `5s` / 空间 `15s` / SMART `60s` 或按需），系统休眠自动挂起、锁屏降频、空载 `< 100 KB/s` 静默降暗、不唤醒休眠机械硬盘。
- **防打扰告警体系**
  - 温度告警内置 `5°C` 迟滞回差 + `30s` 持续门槛 + `30min` 冷却，并区分内置 SSD 与外置雷电 NVMe 阈值。
  - 一旦检测到 `0E` 介质错误或 `Critical Warning`，立即置顶红色警示条、推送系统通知并在菜单栏浮现警告三角。
- **实用效率与运维细节**
  - **开机自动启动**：支持在「偏好设置 → 通用」顶部或托盘图标右键菜单一键开启（优先调用原生 `SMAppService`，自签名环境下自动回退标准用户级 `LaunchAgent`）。
  - **GitHub Releases 自动检查更新**：每日自动检测（支持手动检查与忽略指定版本）；发现新版本后在下拉面板顶部与系统通知中提醒，并支持**一键下载 `.dmg`、自动校验 SHA-256 并打开挂载**。
  - 自动过滤 `.dmg` 镜像、SMB/NFS 网络卷与 APFS 系统辅助卷。
  - 一键复制脱敏 SMART 诊断报告（自动隐藏真实序列号），方便验盘、维权或技术排查。

---

## 安装使用

### 方式一：下载 DMG 安装包（推荐）

1. 前往本仓库的 **[Releases 页面](https://github.com/peny911/disk-trakcer/releases/latest)** 下载最新版 `DiskTracker-<version>-arm64.dmg`。
2. 双击打开 `.dmg`，将 `DiskTracker.app` 拖入 `Applications` 文件夹即可运行。

> **首次打开提示**：若下载的是免费开源自签名版本，macOS 可能会提示“无法验证开发者”。可在「系统设置 → 隐私与安全性」中点击 **仍要打开**，或在终端执行：
> ```bash
> xattr -dr com.apple.quarantine /Applications/DiskTracker.app
> ```

### 系统要求

- **macOS 14.0 (Sonoma)** 及以上（Apple Silicon 原生支持）

---

## 从源码构建

仅需安装 Apple Command Line Tools（无需完整 Xcode）即可编译与打包：

```bash
# 1. 克隆仓库
git clone https://github.com/peny911/disk-trakcer.git
cd disk-trakcer

# 2. 运行全部单元测试（含本机 IOKit SMART 采集验证）
swift test

# 3. 编译 Release 版并一键生成 .app 与 .dmg 安装包
./scripts/build-dmg.sh
```

构建完成后安装包位于 `dist/DiskTracker-1.0.0-arm64.dmg`。

> 若拥有 Apple Developer ID 证书，可通过环境变量启用公证打包：
> ```bash
> SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
> NOTARY_PROFILE="your-notary-profile" \
> ./scripts/build-dmg.sh
> ```

---

## 设计文档与交互原型

本项目完整的设计架构方案、团队评审决策记录以及可直接在浏览器打开体验的高保真 UI 原型已归档在 [`docs/design/`](docs/design/) 目录：

- [最终软件与 UI 设计规格书](docs/design/final_design_spec.md)
- [高保真可交互桌面 + 设置原型（HTML）](docs/design/final_ui_prototype.html)
- [托盘图标多预设交互预览（HTML）](docs/design/final_tray_icons_inline.html)

---

## 隐私与开源协议

- **100% 本地运行 · 零遥测**：所有硬件信息、读写采样与 24h 温度快照（`< 50 KB`，存于 `~/Library/Application Support/DiskTracker/`）仅保存在本机；仅在开启自动检查更新或手动点击「检查更新」时访问 GitHub Releases 公开接口，绝不上传任何本地数据。
- 本项目基于 **[MIT License](LICENSE)** 开源，任何人均可免费下载、使用、修改与分发。
