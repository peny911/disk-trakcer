# DiskTracker — macOS 菜单栏磁盘监控软件设计方案

> 一款轻量、原生、低占用的 macOS 菜单栏（系统托盘）磁盘状态实时监测工具，支持自由组合托盘指示器，并在下拉面板中呈现温度曲线、SMART 健康度、通电时长、空间分布与实时读写吞吐。

---

## 1. 产品定位与核心目标

| 维度 | 设计目标 |
| :--- | :--- |
| **系统形态** | 纯菜单栏应用（`LSUIElement = true`，不占 Dock 栏，按需打开设置窗口） |
| **资源占用** | 常驻内存 `< 25 MB`，后台轮询 CPU 占用 `< 0.5%` |
| **原生体验** | 完美适配 macOS 亮色/暗色模式、Liquid Glass / Vibrancy 毛玻璃材质、刘海屏空间与 Retina (`@2x`/`@3x`) |
| **数据可信度** | 正确处理 APFS 容器与卷的空间共享（不重复累加容量），原生读取 NVMe SMART 指标 |
| **高度可定制** | 托盘区支持自由勾选 1 个或多个监控模块（温度、实时读写、空间简易饼图等）并拖拽排序 |

---

## 2. 技术选型与系统架构

### 2.1 为什么推荐原生 Swift + SwiftUI + AppKit 混合架构？

| 方案 | 内存占用 | 托盘动态绘制能力 | IOKit / SMART 访问 | 推荐度 |
| :--- | :--- | :--- | :--- | :--- |
| **SwiftUI + AppKit（推荐）** | **15–25 MB** | 极佳（CoreGraphics / `NSStatusItem` 像素级控制） | 直接调用 C/IOKit 框架，零桥接损耗 | ★★★★★ |
| Tauri (Rust + WebView) | 50–90 MB | 较弱（托盘自定义图文需靠位图生成或原生插件） | 需写 Objective-C/IOKit FFI | ★★★☆☆ |
| Electron | 150–300 MB | 弱，常驻能耗高 | 需 Node Native Addon | ★☆☆☆☆ |

- **最低系统要求建议**：`macOS 14.0 (Sonoma)` 及以上（原生支持 `Swift Charts`、`Observation` 宏、`SMAppService` 开机自启与现代 SwiftUI 动效）。
- **核心混合策略**：
  - **菜单栏宿主层（AppKit）**：使用 `NSStatusItem` + 自定义 `NSView`（或基于 CoreGraphics 的实时 `NSImage` 绘制）承载多模块组合显示，搭配 `NSPopover` 展示下拉详情，比纯 SwiftUI `MenuBarExtra` 拥有更精细的宽度防抖、自定义排版与多图标拼接能力。
  - **下拉面板与设置页（SwiftUI + Swift Charts）**：声明式构建磁盘卡片、温度面积曲线、饼状图/环形图和偏好设置。

### 2.2 整体架构图

```mermaid
flowchart TD
    subgraph Collectors["数据采集层 (macOS 系统框架)"]
        DA["DiskArbitration (磁盘插拔与卷拓扑)"]
        IO_Stat["IOKit IOBlockStorageDriver (实时读写字节/IOPS)"]
        IO_SMART["IOKit IONVMeSMARTInterface (原生 NVMe SMART)"]
        FS_API["FileManager / statfs (APFS 容器与可清除空间)"]
        SmartCtl["可选扩展: smartctl Helper (外置 USB 盒桥接芯片)"]
    end

    subgraph Core["核心调度与存储层"]
        Sched["分层轮询调度器 (IO: 1s / 温度: 5s / SMART: 60s)"]
        Norm["磁盘拓扑归一器 (物理盘 -> APFS 容器 -> 逻辑卷)"]
        Ring["环形时序缓存 (内存 24h 温度曲线 + 60s 读写曲线)"]
        Alert["阈值告警引擎 (高温 / 空间不足 / 健康度下降)"]
    end

    subgraph UI["界面表现层"]
        Tray["MenuBarController (单 NSStatusItem 复合渲染引擎)"]
        Pop["PopoverDashboardView (下拉菜单磁盘详情卡片)"]
        Prefs["SettingsWindow (托盘模块配置、排序、告警设置)"]
    end

    DA --> Norm
    FS_API --> Norm
    IO_Stat --> Sched
    IO_SMART --> Sched
    SmartCtl -.->|"按需回退"| Sched
    Sched --> Norm
    Norm --> Ring
    Norm --> Alert
    Ring --> Tray
    Ring --> Pop
    Prefs -->|"UserDefaults / AppStorage"| Tray
    Prefs --> Sched
```

---

## 3. macOS 磁盘数据采集关键技术方案

macOS 上磁盘监控最大的坑在于 **APFS 卷容量重复计算** 和 **外置磁盘 SMART 权限/协议限制**，以下是针对性设计：

### 3.1 指标来源与刷新频率分级

为避免高频读取 SMART 唤醒休眠硬盘或消耗电量，采用**三级分层轮询**：

| 采集层级 | 指标内容 | 系统接口 / 实现方式 | 默认刷新频率 | 休眠友好策略 |
| :--- | :--- | :--- | :--- | :--- |
| **L1 实时层** | 读写速度 (MB/s)、IOPS、队列活跃度 | `IOKit` 遍历 `IOBlockStorageDriver`，差分计算 `Bytes (Read)` / `Bytes (Write)` | `1s`（弹窗展开或开启托盘速度时）<br>`休眠暂停` | 仅当托盘启用“读写速度”或下拉面板打开时以 `1s` 采集，否则暂停 |
| **L2 状态层** | 磁盘温度、空间使用量、APFS 可清除空间 | `IONVMeSMARTInterface` + `URL.resourceValues` (`volumeAvailableCapacityForImportantUsageKey`) | `5s`（温度）<br>`15s`（空间） | 温度数据写入环形缓冲区（每 5s/30s 采样点，支持 15m/1h/24h 曲线） |
| **L3 寿命层** | 通电小时数、健康度 (`100 - PercentageUsed`)、累计写入 (TBW)、通电次数、备用块、接口协议 | `NVMeSMARTData` / `ATASMARTData` + `IOStorageDeviceCharacteristics` | `60s`（或磁盘挂载/唤醒时立即刷新） | 避免对休眠中的机械硬盘发送唤醒指令 |

### 3.2 关键技术难点与解决方案

1. **内置 SSD 与外置雷电/USB4 NVMe（零依赖原生支持）**
   - Apple Silicon（M1/M2/M3/M4）内置 SSD 与雷电/USB4 直通 PCIe NVMe 硬盘盒（如搭载 ASM2464 / JHL7440 的 Samsung 990 PRO 外置盒）均暴露 `IONVMeBlockStorageDevice` 服务。
   - 通过 `IOCreatePlugInInterfaceForService` 获取 `IONVMeSMARTInterface`，**无需 Root 权限、无需安装额外内核驱动**即可直接读取 `NVMeSMARTData` 结构体（温度、PercentageUsed、PowerOnHours、DataUnitsWritten、AvailableSpare）。
2. **普通 USB 硬盘盒（SATA / NVMe over USB Bridge）兼容性**
   - macOS 原生 USB 驱动默认屏蔽了 SAT（SCSI-to-ATA Translation）直通，无法仅靠 IOKit 读取部分普通 USB 硬盘盒的温度和 SMART。
   - **分级降级策略**：
     - 优先使用原生 `IOKit` 读取；
     - 在设置中提供“增强外置盘识别（调用本机 `smartctl`）”开关（兼容 Homebrew 安装的 `smartmontools`）；
     - 若某外置 U 盘或不支持 SMART 的硬盘盒确实无法读取温度/通电时长，则卡片自动优雅降级：隐藏 SMART 区域并标注“当前接口不支持 SMART”，但**完整保留磁盘空间饼图与实时读写速度**。
3. **APFS 容量精准展示**
   - macOS 的 `Macintosh HD`、`Data`、`Preboot`、`VM` 共享同一个 APFS Container。
   - 数据层按 **物理磁盘（Physical Store）** 为主卡片单元，空间饼图展示物理容器级的 **已用空间 / 可清除空间（Purgeable）/ 可用空间**，展开后可查看下属挂载卷（Volumes）。

---

## 4. 下拉菜单（Popover）界面与交互设计

点击菜单栏图标后，弹出宽度 `360pt`、自适应高度（最大 `560pt`，多盘时内部流畅滚动）的原生毛玻璃 `NSPopover`。

### 4.1 信息层级结构

1. **顶部全局栏（Header）**
   - 左侧：应用名 + 当前在线物理盘数量（如 `2 块磁盘在线`），多盘场景提供横向切换胶囊（`全部概览` / `Apple SSD` / `Samsung 990 PRO`）。
   - 右侧：立即刷新按钮、设置按钮（⚙）。
2. **单盘详情卡片（Disk Card）**
   - **卡片头部**：
     - 磁盘类型图标（内置 SSD / 外置雷电 NVMe / USB / 机械盘）+ 名称 + 挂载点。
     - 协议与容量标签（如 `NVMe PCIe · 2 TB`、`USB4 / TB4`）。
     - 右上角核心状态徽章：**当前温度**（带状态色，如 `42°C`）+ **健康度**（如 `健康 98%`）。
   - **核心可视化双栏区**：
     - **左侧 — 磁盘空间饼状图/环形图**：清晰展示已用百分比，区分「已用数据」「APFS 可清除」「可用空间」，鼠标悬停扇区显示精确 GB 与占比。
     - **右侧 — 实时读写吞吐**：当前读取 `R` 与写入 `W` 速率，配微型双色活跃指示条。
   - **温度历史曲线区（Temperature Curve）**：
     - 使用 `Swift Charts` 绘制平滑渐变面积折线图，右上角可切换时间跨度（`15m` / `1h` / `24h`）。
     - 底部标注该时段 `最低 / 平均 / 最高` 温度；超过警戒线（如 `65°C`）用虚线标出阈值参考线。
   - **SMART 关键指标网格（2×2 或 4 列紧凑指标卡）**：
     - **通电小时数**：如 `1,284 小时`（悬浮显示折合天数 `53.5 天`）
     - **健康度 / 剩余寿命**：如 `98%`（已磨损 `2%`）
     - **累计写入 (TBW)**：如 `18.4 TB`
     - **通电次数 / 备用块**：如 `312 次` / `备用 100%`
3. **底部状态栏（Footer）**
   - 左侧：采样状态（`实时监测中 · 1s`）或快捷推出外置盘按钮（⏏）。
   - 右侧：`设置...`（`⌘,`）、`退出`（`⌘Q`）。

---

## 5. 托盘（菜单栏）图标设计方案

macOS 菜单栏高度固定为 **`22pt`**（实际视觉安全绘制区为 **`16pt–18pt`**），且用户可能同时开启多个监控模块。因此图标设计遵循四大原则：

> [!IMPORTANT]
> **菜单栏图标设计四原则**
> 1. **等宽数字防抖（Tabular Numerals）**：所有数字必须使用 `SF Pro / SF Mono` 的等宽数字变体（`monospacedDigit`）并固定占位宽，杜绝每秒刷新时左侧其他菜单栏图标左右晃动。
> 2. **默认模板单色，异常语义着色**：常态下严格遵循 macOS `Template Image` 单色规范（浅色菜单栏呈深黑、深色菜单栏呈纯白），仅在**高温告警**、**低空间预警**或用户主动开启“彩色模式”时启用语义色（绿/琥珀/红）。
> 3. **像素级对齐（Pixel Alignment）**：饼图外圈描边采用 `1.25pt`–`1.5pt`，所有坐标对齐 Retina 物理像素网格，避免 16px 小尺寸发虚。
> 4. **统一单宿主拼接（Unified Composite Item）**：将用户勾选的多个模块渲染在同一个 `NSStatusItem` 内，内部以 `6pt` 紧凑间距和微弱分隔符排版，既节省刘海屏空间，又保证点击任意位置都精准弹出同一个监控面板。

### 5.1 各模块图标规格说明

#### 模块 A：磁盘温度（Temperature）
- **推荐形态 1（紧凑数字型，宽 ~34pt）**：微型温度计/芯片角标 + `42°`（或 `42°C`），最省空间。
- **推荐形态 2（双行带盘标识，宽 ~32pt）**：适合同时监控多块盘，上行极小标签 `INT` / `990`（`7.5pt` 粗体、70% 不透明度），下行 `42°C`（`10pt` 等宽粗体）。
- **状态视觉反馈**：`< 55°C` 常规模板色；`55–69°C` 琥珀色圆点或数字着色；`≥ 70°C` 红色高亮。

#### 模块 B：当前读写速度（Read / Write Speed）
- **经典双行堆叠（Stacked Dual-Line，宽 ~52pt）**：macOS 系统监控的黄金布局，充分利用 `22pt` 高度：
  - 上行（读取）：`↓ 420 MB/s` 或 `R 420M`（`8.5pt` 等宽数字，行高 `9.5pt`）
  - 下行（写入）：`↑  86 MB/s` 或 `W  86M`（`8.5pt` 等宽数字，行高 `9.5pt`）
- **简洁单位格式**：自动缩放 `K` / `M` / `G`（如 `0.0 K`、`128 M`、`2.4 G`），避免宽字符串占满菜单栏；当速率为 `0` 时降低不透明度至 `50%` 减少视觉干扰。
- **可选附加项**：左侧搭配 `10×14pt` 双柱状微型电平表（左柱读、右柱写，随速率跳动）。

#### 模块 C：磁盘空间 · 简易饼状图（Disk Space Pie）
在 `16×16pt` 画布上提供两种高辨识度风格供用户选择：
1. **经典实心饼图（Filled Pie — 默认推荐）**：
   - 外框：`1.25pt` 圆环（半径 `7pt`）
   - 内部：留 `1.5pt` 呼吸内边距，从 12 点钟方向顺时针填充扇形（占比 = 已用空间比例）。即使在极小尺寸下，留白内边距也能让“20% / 50% / 85%”一眼区分，不会糊成一团。
2. **极简环形图（Donut Ring）**：
   - 底部轨道：`2.5pt` 描边、`25%` 不透明度圆环
   - 进度弧线：`2.5pt` 圆头描边（`lineCap = .round`），顺时针绘制已用比例。
- **可选文字组合**：用户可选择「仅饼图（`18pt`）」、「饼图 + 百分比（`◔ 68%`）」、「饼图 + 剩余空间（`◔ 312G`）」。
- **预警变色**：已用空间 `> 85%` 琥珀色，`> 92%` 红色提醒。

#### 模块 D：默认品牌锚点图标（App Icon）
- 当用户**未勾选任何数据模块**（或勾选“始终显示应用图标”）时显示：一枚 `16×16pt` 圆角极简硬盘/NVMe 轮廓图标，左下角带一颗微小状态指示点（绿/黄/红反映所有磁盘中最差的综合状态）。

### 5.2 多模块组合与多盘绑定规则

当用户在设置中同时勾选多个托盘项目（例如：**饼状图 + 温度 + 读写速度**）：
- **统一排布示例**：`[ ◔ 68%  ·  42°C  ·  R 420M / W 86M ]`（总宽约 `136pt`，可通过拖拽调整先后顺序）。
- **多盘绑定策略**（每个已启用模块可独立设置数据源）：
  - **指定某块物理盘**（例如：饼图盯 `Macintosh HD`，温度盯外置 `Samsung 990 PRO`）
  - **智能聚合策略**：
    - 温度默认支持「显示当前最热磁盘」
    - 读写速度默认支持「全部磁盘吞吐汇总」或「最活跃磁盘」
    - 空间饼图支持选择主系统盘或同时添加多个小饼图（每个饼图悬停提示对应盘名）。

---

## 6. 设置窗口（Settings）设计

设置窗口采用原生 macOS `Settings` 场景（TabView 分栏），包含 4 个标签页：

1. **菜单栏（Menu Bar）**
   - 顶部内置**实时菜单栏预览条**（支持切换模拟亮/暗背景），调整配置立即所见即所得。
   - 模块列表支持**勾选启用** + **拖拽排序**（温度、读写速度、空间饼图、健康度角标）。
   - 每个模块可展开精细选项：数据源磁盘、显示样式（实心饼图/环形图、单行/双行、是否带单位）、是否允许告警着色。
2. **磁盘管理（Disks）**
   - 列出系统检测到的全部物理磁盘与挂载卷，支持隐藏虚拟磁盘（如 `.dmg` 镜像、Time Machine 快照）或隐藏指定外置盘。
   - 设置各磁盘自定义别名（如将 `APPLE SSD AP1024Z` 重命名为 `内置主盘`）。
3. **告警与阈值（Alerts）**
   - 温度告警阈值滑块（默认 `65°C` 提醒，`75°C` 紧急通知）
   - 空间不足阈值（默认剩余 `< 10%` 或 `< 20 GB`）
   - SMART 健康度下降或出现介质错误时推送 macOS 系统通知。
4. **通用（General）**
   - 开机自动启动（`SMAppService.mainApp`）
   - 刷新间隔（`1s` / `2s` / `5s`）、温度单位（`°C` / `°F`）、容量进制（macOS 标准十进制 `1000` vs 二进制 `1024`）
   - 高级：外置 USB SMART 增强（自动探测 `/opt/homebrew/bin/smartctl`）。

---

## 7. 推荐工程目录结构与开发路线图

### 7.1 Xcode 项目目录规划

```text
DiskTracker/
├── App/
│   ├── DiskTrackerApp.swift          # App 入口 & AppDelegate 桥接
│   └── StatusBarController.swift     # NSStatusItem 复合渲染 & NSPopover 管理
├── Core/
│   ├── Models/
│   │   ├── DiskDevice.swift          # 物理磁盘、APFS 容器、卷模型
│   │   ├── SmartMetrics.swift        # 温度、通电时长、健康度、TBW
│   │   └── TrayConfig.swift          # 托盘模块配置与排序状态
│   ├── Collectors/
│   │   ├── DiskTopologyCollector.swift   # DiskArbitration + APFS 空间
│   │   ├── IOStatsCollector.swift        # IOKit 实时读写字节统计
│   │   ├── NVMeSmartCollector.swift      # 原生 IONVMeSMARTInterface 封装
│   │   └── SmartCtlBridge.swift          # 可选外置 USB smartctl 桥接
│   └── Engine/
│       ├── DiskMonitorEngine.swift   # 分层轮询调度、环形温度历史缓存
│       └── AlertManager.swift        # 阈值告警与系统通知
├── UI/
│   ├── Tray/
│   │   ├── TrayRenderer.swift        # CoreGraphics 矢量饼图/温度/双行速率绘制
│   │   └── TrayModuleViews.swift     # 模块排版组合逻辑
│   ├── Popover/
│   │   ├── PopoverRootView.swift     # 下拉主容器
│   │   ├── DiskCardView.swift        # 单盘信息卡片
│   │   ├── TempChartView.swift       # Swift Charts 温度历史曲线
│   │   └── SpaceDonutView.swift      # 空间饼图/环形图组件
│   └── Settings/
│       ├── SettingsView.swift        # 四栏偏好设置主视图
│       └── MenuBarPreviewStrip.swift # 设置页实时托盘预览条
└── Resources/
    ├── Assets.xcassets
    └── Info.plist                    # LSUIElement = YES
```

### 7.2 分阶段实施计划

- **Phase 1 — MVP 跑通核心链路**：搭建菜单栏应用骨架 + `DiskArbitration` 磁盘枚举 + `IOKit` 实时读写速率 + 原生 `IONVMeSMARTInterface` 温度/健康度/通电时长读取 + 基础下拉卡片。
- **Phase 2 — 托盘多模块与数据可视化**：实现自定义复合 `NSStatusItem`（支持多选：温度 / 双行读写 / 实心与环形空间饼图）、`Swift Charts` 温度曲线（15m/1h/24h）、APFS 空间分布饼图与完整设置页。
- **Phase 3 — 兼容性增强与打磨**：外置 USB 盘 `smartctl` 可选增强、温控/低空间通知、深浅色像素级细节调优、开机自启与 DMG 打包签名。
