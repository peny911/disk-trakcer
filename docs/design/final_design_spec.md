# DiskTracker — 最终软件与 UI 设计方案（团队评审定稿版）

> 本文档综合了 **macOS 系统架构师**、**macOS HIG UI/UX 设计师** 与 **产品/QA 体验专家** 两轮深度交叉评审的最终共识，作为 DiskTracker v1.0 研发与设计的唯一基准规格书。

---

## 1. 团队评审核心拍板摘要

经过两轮跨角色辩论，团队对初版方案进行了 **10 项关键升级与纠偏**：

1. **分发路线与权限定调**：彻底放弃 App Sandbox / Mac App Store，采用 **非沙盒 + Apple Developer ID 签名与 Notarization 公证直发（官网 DMG + Homebrew Cask）**，这是零 `sudo` 原生读取 Apple Silicon 与雷电/USB4 NVMe SMART 的硬前提。
2. **v1.0 彻底放弃 `smartctl` 桥接**：macOS 内核 `IOUSBMassStorageDriver` 会拦截普通 USB 3.x 桥接芯片（RTL9210/JMS583/ASM2362），即便调用 `smartctl` 也普遍失效且存在唤醒休眠机械硬盘风险。v1.0 专注 **100% 纯原生 `IONVMeSMARTInterface` + `IOATASMARTInterface`**，无 SMART 的外置 U 盘/普通 USB 盒走紧凑卡片优雅降级。
3. **APFS 容量严格对齐 Finder**：统一采用 `Total = ActualUsed + Purgeable + TrueFree` 与 `FinderAvailable = TrueFree + Purgeable`（默认十进制 `1000`），避免软件与 macOS Finder 数字打架；环形图与明细中以淡色透明段标注“含 XX GB 可清除”。
4. **托盘渲染改用 CoreGraphics 整数定宽**：淘汰 SwiftUI `NSHostingView`，采用单 `NSStatusItem` + `NSImage(size:flipped:drawingHandler:)`，去掉常驻底框胶囊与竖线分隔符，改用光学留白；常态 `isTemplate = true`，告警态用 `NSAppearance.currentDrawing()` 动态适配双屏明暗。
5. **刘海屏安全出厂默认（`~58 pt`）**：默认组合收紧为 **`实心空间饼图（16pt）+ 纯数字温度（43°）`**（`≤ 65pt` 红线内），不开机空跑 1s IO 轮询；设置页内置 **4 套一键预设** 与 **四档刘海宽度安全尺**。
6. **托盘读写零歧义与静默降噪**：`↓/↑` 统一改为 **`R / W`** 固定 4 字符槽位；新增 **`< 100 KB/s` 静默死区**（归零并降透明至 `38%`）；取消常驻健康度绿点，改为 **异常浮现红色警告三角**。
7. **多盘托盘归属防呆（上限 2 盘纵深堆叠）**：菜单栏支持利用 `22pt` 高度进行 **最多 2 盘双行堆叠**（`INT 39° / 990 47°` 仅 `46pt`；双盘空间胶囊条仅 `22pt`）；当“最热盘”切为非主盘时自动显出 3 字符短标；拔盘自动平滑收缩回单盘，重插按硬件序列号无感复原。
8. **`352pt` 手风琴 Popover 架构**：去掉冗余顶部品牌栏，多盘采用 **1 盘展开（`~245pt`）+ 其余盘 `46pt` 折叠摘要行**（内置迷你空间条、温度与独立 `⏏` 推出键），读写解耦为独立微栏，单卡内置 `访达打开` 与基于 `DiskArbitration` 的进程占用排查提示。
9. **24h 温度曲线休眠真断档与轻量持久化纳入 v1.0**：双层环形缓存（内存 `< 250 KB` + 原子落盘 `< 50 KB`），通过 `segmentID` 在休眠/离线期间实现 `Swift Charts` 真实断线留白（`☾ 休眠`）与悬浮精确读数。
10. **补齐致命 SMART 告警与防打扰机制**：强制监控 **`0E Media & Data Integrity Errors`**、**`Critical Warning`** 与 **`Available Spare`**，触发即在卡片顶部亮起 `32pt` 红色警示条（附一键复制报告）并点亮托盘红标；温度告警引入 **迟滞回差 + 30s 持续门槛 + 30min 冷却**。

---

## 2. 系统总体架构与工程规范

### 2.1 技术栈与运行指标

| 维度 | 定稿规格 |
| :--- | :--- |
| **开发语言与框架** | Swift 6 + AppKit（菜单栏宿主、CoreGraphics 渲染、`NSPopover`）+ SwiftUI & Swift Charts（弹窗卡片、曲线、设置页）+ 薄层 C/ObjC Bridging Shim（`NVMeSMARTLib.h`） |
| **系统要求** | `macOS 14.0 (Sonoma)` 及以上（同时兼容 Apple Silicon 与 Intel） |
| **权限与分发** | `LSUIElement = true`、**关闭 App Sandbox**、Developer ID 签名 + Notarization 公证（DMG + Homebrew Cask）、零遥测 |
| **常驻性能预算** | 后台常驻内存 **`< 25 MB`**（Popover 关闭 20s 后释放 `NSHostingController`）、平均 CPU **`< 0.5%`** |

### 2.2 架构分层图

```mermaid
flowchart TD
    subgraph Collectors["1. 原生数据采集层 (无 Root / 零外部依赖)"]
        DA["DiskArbitration (插拔监听 / 整盘安全卸载与占用反查)"]
        Topo["IOKit 拓扑追踪 (IOAPFSContainer -> IOAPFSMedia -> Whole IOMedia)"]
        IOStat["IOBlockStorageDriver (物理盘级实时 Bytes & IOPS)"]
        NVMe["IONVMeSMARTInterface + IOATASMARTInterface (原生 SMART)"]
        FS["URL.resourceValues (后台线程读取 FinderAvailable & TrueFree)"]
    end

    subgraph Engine["2. 核心引擎层 (节电调度与状态机)"]
        Power["电源与可见性守卫 (Sleep/Wake / ScreenLock / statusItem.isVisible)"]
        Sched["三级分层调度 (L1 IO 1s+EMA / L2 温度 5s / L3 SMART 60s)"]
        Ring["双层温度环形缓存 (5s×180 + 60s×1440 + segmentID 断档 + 原子落盘)"]
        Bind["DiskBinding / DiskAnchor (硬件序列号锚点 + 拔盘平滑回退)"]
        Alert["防打扰告警引擎 (迟滞回差 / 30s门槛 / 30min冷却 / 0E立即告警)"]
    end

    subgraph UI["3. 原生界面层"]
        Tray["Single NSStatusItem + CoreGraphics 整数定宽绘制 (Template / Multi-Screen)"]
        Pop["352pt NSPopover (手风琴多盘卡片 + 20s 懒释放)"]
        Prefs["540pt 原生 Settings (Sticky 预览剧场 + 4 预设 + 宽度安全尺)"]
    end

    DA --> Topo
    FS --> Topo
    Topo --> Bind
    IOStat --> Sched
    NVMe --> Sched
    Power --> Sched
    Sched --> Ring
    Ring --> Alert
    Bind --> Tray
    Ring --> Tray
    Alert --> Tray
    Ring --> Pop
    Alert --> Pop
    Prefs --> Tray
    Prefs --> Sched
    Prefs --> Alert
```

---

## 3. macOS 底层数据采集详细设计

### 3.1 原生 NVMe / SATA SMART 采集与防坑规范
- **服务匹配链路**：
  - 遍历 `IONVMeBlockStorageDevice`（内置 Apple Silicon 挂在 `AppleANS3NVMeController` / `AppleEmbeddedNVMeController`，雷电/USB4 外置挂在 `IONVMeController`），检查 `NVMe SMART Capable == true` 并向上回溯含 `kIONVMeSMARTUserClientTypeID` 的节点，调用 `IOCreatePlugInInterfaceForService` → `QueryInterface(kIONVMeSMARTInterfaceID)` → `SMARTReadData`。
  - 兼容原生 SATA 盘：并行支持 `IOATASMARTInterface`。
  - **资源释放铁律**：所有 `IOUserClient`、`IOCFPlugInInterface` 与 `io_service_t` 必须在每次读取或拔盘回调中严格成对释放，防止内核句柄泄漏。
- **`NVMeSMARTData`（512B Little-Endian）精确解析公式**：
  - **主温度**：`Int(compositeTempKelvin) - 273`（offset 1..2）；同时解析 `TEMPERATURE_SENSOR_1..8` 供复制 SMART 诊断报告使用。
  - **剩余健康度**：`max(0, 100 - Int(percentageUsed))`（防御 `percentageUsed > 100` 无符号下溢）。
  - **累计写入（TBW）**：`DATA_UNITS_WRITTEN`（128-bit LE，取低 64 位）× **`512,000` 字节**（`1000 × 512`，十进制，与 `smartctl` 100% 对齐）。
  - **通电小时数 / 通电次数 / 备用块**：解析 `POWER_ON_HOURS`、`POWER_CYCLES`、`AVAILABLE_SPARE` 及 `AVAILABLE_SPARE_THRESHOLD`。
  - **高危故障字段（必采）**：`CRITICAL_WARNING`（bit 0–4）与 `MEDIA_ERRORS`（0E 错误计数），任意非零即触发最高级别红色告警。

### 3.2 APFS 拓扑映射、默认过滤与 Finder 空间公式
- **精准硬件绑定**：通过 `IOAPFSContainer` → 父节点 `IOAPFSMedia` → `Whole == true` 物理 `IOMedia`，将逻辑卷（如 `/System/Volumes/Data`）100% 关联到其真实物理盘及其 SMART / IO 统计节点。
- **默认自动过滤规则**（设置页提供“显示虚拟与网络卷”开关供手动开启）：
  - 自动隐藏：`AppleDiskImageController` / `IOHDIXController`（`.dmg` / `.iso` / `.sparsebundle`）、`DAVolumeNetwork == true`（SMB/NFS/AFP）、APFS 系统辅助卷（`Preboot` / `VM` / `Recovery` / `Update`）及 Xcode Simulator 运行时卷。
  - 保留显示：Time Machine 外置备份盘（贴 `Time Machine` 徽标，严禁把本地快照计为独立磁盘）。
- **Finder 一致空间闭合公式（严格在后台队列调用，避免 CacheDelete XPC 阻塞主线程）**：
  - 默认采用 **macOS 十进制 1000 进制（GB/TB）**（设置页支持切回 1024 二进制）：
  - `ActualUsed = max(0, Total - FinderAvailable)`
  - `Purgeable  = max(0, FinderAvailable - TrueFree)`
  - `TrueFree   = volumeAvailableCapacityKey`
  - 三者之和严格等于 `Total`；ExFAT / HFS+ 等非 APFS 盘中 `Purgeable == 0`，自动隐藏可清除行。

### 3.3 实时读写、休眠节电与硬件锚点模型
- **物理盘级 IO 与防尖刺**：仅采样物理盘 `IOBlockStorageDriver.Statistics`；使用 `ContinuousClock` 计算真实 `dt`（丢弃 `dt < 0.2s`）；热插拔/唤醒后首个点仅重置计数基线不输出速度（防归零下溢爆表）；菜单栏采用 **1Hz + EMA（`alpha = 0.55`）** 静态重绘，不做 60fps 动画，严守 `< 0.5%` CPU。
- **全状态节电矩阵**：
  - **系统休眠**：立即挂起全部 Timer；`didWakeNotification` 后延迟 `2s` 恢复，递增温度曲线 `segmentID` 形成真断线。
  - **锁屏 / 息屏**：停 L1（1s IO）与托盘重绘，L2 温度降频至 `60s`。
  - **菜单栏不可见 / 刘海遮挡**：监听 `statusItem.isVisible` 与窗口 `occlusionState`，不可见且 Popover 关闭时完全暂停 L1 与托盘重绘。
  - **机械盘防唤醒**：外置旋转介质（`MediumType == Rotational`）严禁高频发送可能唤醒停转磁头的查询指令，仅在其存在活跃 IO 或用户手动展开详情时采样。
- **双层温度环形缓存 + 原子落盘**：
  - 高频层：`5s × 180 = 15m`（约 `1.4 KB/盘`）；降采样层：`60s × 1440 = 24h`（含 `min/avg/max` 与 `segmentID`，约 `23 KB/盘`）。
  - 每 10 分钟及退出时以 `.atomic` 写入 `~/Library/Application Support/DiskTracker/temp_history.bin`（`< 50 KB`）。
- **持久化硬件锚点与菜单栏监控白名单（杜绝 `diskN` 漂移）**：
  ```swift
  struct MonitoredDiskRule: Codable, Equatable {
      let anchor: DiskAnchor           // 硬件序列号 / Volume UUID
      var showInMenuBar: Bool          // 核心开关：未勾选则绝不出现在菜单栏与托盘聚合计算中
      var hideInPopover: Bool          // 可选：是否连下拉面板也隐藏
  }

  enum DiskBinding: Codable, Equatable {
      case hottest                     // 仅在【已勾选 showInMenuBar】的在线盘中取最热
      case allAggregated               // 仅汇总【已勾选 showInMenuBar】的在线盘读写
      case primaryMonitored            // 【已勾选 showInMenuBar】中的主盘（默认首位/启动盘）
      case specific([DiskAnchor])      // 1～2 块指定物理盘（须已勾选）
  }

  struct DiskAnchor: Codable, Equatable {
      let hardwareID: String           // 优先 IOKit 硬件 SerialNumber / NVMe NGUID；降级 Volume UUID
      let fallbackName: String
      let shortTag: String             // ≤ 3 字符短标，如 "INT" / "990"
  }
  ```
- **勾选范围与菜单栏联动规则**：
  - **未勾选的磁盘**：不会出现在菜单栏饼图/胶囊条、温度、读写汇总或双盘堆叠中（下拉面板中仍可查看与安全推出，除非另勾选隐藏）。
  - **仅勾选 1 块盘**（首次安装默认勾选内置启动盘）：菜单栏所有已启用的模块严格只展示该盘数据，零归属歧义；同时**「双盘双显」预设及空间/温度的双盘堆叠样式自动置灰禁用**，并附明确提示 `需先在「磁盘」中勾选 ≥2 块硬盘`（绝不越权自动帮用户勾选其他硬盘）。
  - **勾选 2 块及以上盘**：自动解锁「双盘双显」预设与双盘堆叠样式（若含 SMART 的已勾选盘不足 2 块，仅禁用双盘堆叠温度并提示）；单槽位模式下在已勾选集合内按策略聚合。
  - **状态降级区分**：① 用户在设置中**主动取消勾选**导致已勾选盘 `< 2` 块时，自动回退为单盘样式并禁用双盘选项；② 外置盘**临时拔出离线**但仍保留勾选状态时，不改写用户设置，托盘先平滑收缩为单盘，插回后按硬件序列号自动恢复双盘堆叠。
  - **全部取消勾选（0 块）**：菜单栏平滑回退为极简 `16×12pt` 应用主图标，确保始终可点击打开面板与设置。

---

## 4. 托盘（菜单栏）图标最终像素级设计规范

### 4.1 宿主渲染与视觉铁律
- **容器**：单 `NSStatusItem`（底层预留 `statusItems: [NSStatusItem]` 扩展接口）+ CoreGraphics `NSImage(size:flipped:drawingHandler:)`。
- **去噪原则**：常态**严禁**加底色胶囊或边框（仅点击打开 Popover 时由系统呈现标准激活态）；**去掉模块间竖线分隔符**，改用格式塔光学间距（左右外边距 `4pt`、同模块图文间距 `3pt`、相邻模块间距 `8pt`）。
- **双屏明暗自适应**：常态纯单色设置 `image.isTemplate = true`；触发告警色时切 `isTemplate = false`，并在 `drawingHandler` 内通过 `NSAppearance.currentDrawing()` 动态解析亮/暗色：
  - 温热预警（`55–64°C`）：亮色菜单栏 `#C26D00` / 暗色菜单栏 `#FFB340`
  - 高温/高危告警（`≥65°C` 或 `0E`）：亮色菜单栏 `#D70015` / 暗色菜单栏 `#FF453A`
- **逻辑画布**：统一按 `22pt` 高度垂直居中绘制，视觉核心高度 `16–18pt`，全部宽度为确定性整数 `pt`，确保相邻图标 **`0 px` 抖动**。

### 4.2 四大模块精确像素规格

| 模块 | 最终样式变体（v1.0） | 精确像素 / 排版规格 | 状态与防呆行为 |
| :--- | :--- | :--- | :--- |
| **1. 空间简易饼图** | ① **实心饼图（默认）**<br>② **极简环形图**<br>③ **双盘堆叠胶囊条**<br>可选文字：`无 / 剩余(388G) / 百分比(61%)` | • **画布**：`16×16pt` 偶像素对齐<br>• **实心饼图**：外框 `r=6.75pt`、`1.25pt` 描边（`85%`透明），**`1.0pt` 内边距**，内部扇形 `r=5.0pt`（`100%`）；`96%–99.9%` 封顶 `348°` 防假满盘<br>• **环形图**：`r=6.0pt`、`2.25pt` 描边、底轨 `22%`，`<92%` 圆头 / `≥92%` 限角 `345°`<br>• **双盘胶囊条**：`22pt` 总宽，上下两条 `18×4.5pt` 圆角进度条，间距 `2.5pt` | 占比严格对齐 Finder `ActualUsed / Total`；`>85%` 琥珀，`>92%` 红色警告。 |
| **2. 磁盘温度** | ① **纯数字单行（默认）** `43°`<br>② **异源短标双行** `990 / 47°`<br>③ **双盘纵深堆叠** `INT 39°` / `990 47°` | • **单行（`~26pt`）**：去掉模糊温度计，直接用 `SF Pro Text 12pt Medium` + `.monospacedDigit()`<br>• **短标双行（`~26pt`）**：上行 `7.5pt Medium`（`tracking +0.3pt`、`60%`透明、限3字符），下行 `10.5pt Semibold` 等宽数字，净空 `1.5pt`<br>• **双盘堆叠（`~46pt`）**：上下两行 `9pt Semibold` 等宽对齐（主盘恒在上、副盘恒在下） | 若数据源为“最热盘”且最热盘切为非主盘时，自动切换带短标双行态，消除归属歧义；副盘拔出自动平滑缩回单盘。 |
| **3. 实时读写速度** | **紧凑双行纯数值 `R / W`**（宽 `44pt`）<br>*（对数双柱电平条移至 v1.1）* | • 标识 `R` / `W`：`7.5pt Bold`（`58%`透明）左对齐<br>• 数值：`9pt Semibold`（`SF Pro` 等宽数字）右对齐，固定 4 字符防抖槽位（如 `418M`、`1.8G`、`  0K`），行高 `10pt` | **`< 100 KB/s` 静默死区**：显示 `0K` 并将该行透明压至 `38%`，彻底消除后台微小写入的闪烁干扰。 |
| **4. 默认锚点 & 异常红标** | ① **无启用模块回退主图标**<br>② **异常浮现警告三角** | • 主图标：`16×12pt` 对标 `internaldrive` 视觉重量（`1.4pt` 描边，纯单色）<br>• 异常浮现：取消常驻健康绿点；仅当任一盘出现 `0E` 错误、`Critical Warning` 或严重过热时，托盘最右侧强制浮现 `12pt` 红色警告三角 | 配合原生 `0.6s` 多行 `toolTip`，悬停即列出全部在线盘的名称、可用空间、温度与实时读写。 |

### 4.3 4 套一键预设与刘海屏宽度安全尺

| 预设名称 | 组合内容 | 精确预估宽度 | 适用场景 |
| :--- | :--- | :--- | :--- |
| **极简锚点** | 仅实心空间饼图（`16pt`） | **`~24 pt`** | 菜单栏极度紧凑的用户 |
| **轻盈核心（出厂默认）** | 实心空间饼图（`16pt`）+ 纯数字温度（`26pt`） | **`~58 pt`** | 所有 Mac（`≤65pt` 刘海绝对安全，且默认不开 1s IO 极度省电） |
| **效能全览** | 实心空间饼图（`16pt`）+ 温度（`26pt`）+ 双行 `R/W`（`44pt`） | **`~108 pt`** | 开发者与视频剪辑重度读写用户 |
| **双盘双显** | 双盘胶囊条（`22pt`）+ 双盘堆叠温度（`46pt`）+ 聚合 `R/W`（`44pt`） | **`~122 pt`** | 内置 SSD + 外置雷电 NVMe 双盘主力工作流 |

- **刘海屏宽度安全尺（设置页实时反馈）**：
  - **`≤ 65 pt`**（绿 · 刘海极佳）｜ **`66–100 pt`**（蓝 · 标准舒适）｜ **`101–140 pt`**（琥珀 · 14" 刘海屏偏宽预警）｜ **`> 140 pt`**（红 · 极易被刘海折叠）

---

## 5. 下拉菜单（`352pt` 手风琴 Popover）与设置窗口设计

### 5.1 Popover 视觉与自适应布局规范
- **尺寸与材质**：宽 **`352 pt`**（内边距 `12pt`，卡片宽 `328pt`），最大高 **`540 pt`**；原生 `NSVisualEffectView(.popover)` 毛玻璃；常态静谧克制（正常数据全用中性色，仅预警/告警上琥珀/红）。
- **多盘手风琴聚焦策略（去掉多余的「聚焦/全展」切换）**：
  - **1 块盘**：隐藏顶部盘数栏（仅保留极简刷新），直接展示完整单卡（总高 `~310pt`）。
  - **2 块及以上盘**：顶部 `34pt` 单行清爽顶栏（左：`N 块磁盘在线`；右：当前采样周期摘要 + 立即刷新 `↻`，全程单行不换行）。统一采用 **手风琴聚焦模式**：始终完整展开 1 块焦点盘，其余盘以 **`46pt` 折叠摘要行** 展示（图标 + 盘名 + `56×5pt` 迷你空间条 + 可用容量 + 温度 + 独立 `⏏` 推出键），点击任意折叠行即可平滑切换展开；告警盘自动置顶并带左侧 `2.5pt` 语义竖条。
  - **记住展开状态**：按硬盘 `hardwareID`（序列号 / Volume UUID）持久化记住用户**上次点击展开的那块盘**；下次点开菜单或重启软件时自动恢复该盘为展开态（若该外置盘当前离线，则临时回退展开启动盘，插回后自动恢复；若某盘突发 `0E` 致命错误则优先聚焦提示）。
  - **底部固定操作栏（Footer，`40pt`）**：左下角放置大热区 **`⚙ 偏好设置...`（`⌘,`）** 图标+文字按钮（替代原先右上角小齿轮），右下角放 **`复制报告`** 与 **`退出`（`⌘Q`）**。
- **单盘展开卡片（`~245pt`）5 段式解耦结构**：
  1. **顶栏（`34pt`）**：磁盘图标 + 盘名（`13pt Semibold`）+ 协议与总容量（`11pt Secondary`）；右侧常驻温度（`15pt Bold tabular`）与 `•••` 菜单（含复制 SMART 报告）；**Hover 时左侧浮现 `在访达中打开`**，外置盘常驻独立 **`⏏ 推出`** 按钮。
     - **防误点二次确认**：点击 `⏏` 不会立即卸载，而是在对应磁盘行/卡片内平滑展开 **内联确认条**（`确认安全推出「盘名」？` + `[取消]` + `[确认推出]`，超过 5 秒未操作自动取消，避免弹出系统模态框打断 Popover 焦点）。
     - **确认后卸载与占用反查**：点击「确认推出」后执行 `DADiskUnmount(Whole)` → `DADiskEject`；若被进程占用，在卡内弹出 Inline 条提示 *“无法推出：正被 `Terminal` 占用”*。
  2. **`0E` / `Critical Warning` 红色高危警示条（按需出现，`32pt`）**：位于顶栏正下方，展示 `检测到 SMART 介质错误 (0E: N) · 请立即备份数据` + 常驻 **`复制报告`** 按钮。
  3. **空间环形图区（`68pt`）**：`64×64pt` 环形图（`7pt` 线宽），三段严格闭合：**实色已用** → `1.5°`微缝 → **同色系 `24%` 透明可清除段** → **中性纯空闲轨**；圆心显示 `61% 已用`；右侧三行：`● 已用 612 GB` / `○ 可用 388 GB`（对齐 Finder） / `↳ 含可清除 70 GB`（非 APFS 自动隐藏）。
  4. **独立实时吞吐微栏（`26pt`）**：浅底圆角条，左右分列 `R 520 MB/s` 与 `W 164 MB/s` + 底部 `2pt` 实时比例微条。
  5. **可交互温度曲线（`78pt`）**：支持 **`15m | 1h | 24h`** 切换；动态 Y 轴（常规 `[min-3, max+3]`，最高温接近警戒线 10°C 内自动显示虚线阈值）；休眠区间按 `segmentID` 真实断线并填充极淡底纹与 `☾ 休眠` 标注；**鼠标悬停显示竖向游标与精确时间/温度（悬停断档区提示 `系统休眠 · 未采样`）**。
  6. **去重 SMART 4 宫格**：`通电时长`（悬停折合天数） / `剩余寿命` / `累计写入 (TBW)` / `可用备用块`（悬停看启停次数与 0E 计数）。
- **无 SMART 普通 USB 盘紧凑卡片（`~156pt`）**：仅展示顶栏（含 `⏏`）+ 空间环形图 + 实时读写微栏 + `24pt` 底部说明（`当前 USB 桥接暂不支持原生 SMART · 仅展示空间与读写`），不留空白曲线框。

### 5.2 设置窗口（`540pt` 原生 Toolbar 4 Tab）
1. **菜单栏**：置顶 Sticky 实时预览剧场（暗/亮/告警模拟 + 宽度安全尺）→ 4 套一键预设卡片 → 可拖拽排序（`≡`）模块轨与微缩图形样式选择器。
2. **磁盘**：物理盘拓扑树，每块盘首屏提供显性的 **「菜单栏监控」勾选框**（未勾选的盘不会出现在菜单栏显示与聚合计算中；首次安装默认仅勾选内置启动盘，外置盘按需勾选并按硬件序列号持久记住），以及 3 字符短标（Short Tag）编辑框、下拉面板隐藏开关、虚拟/网络卷过滤开关、SMART 通道只读状态与「复制完整 SMART 报告（可选脱敏序列号）」。
3. **告警**：全局温度阈值（默认预警 `55°C` / 告警 `65°C`）+ 外置盘独立覆盖建议（如 `60°C / 70°C`）、低空间阈值（Finder 口径 `<10%` 或 `<30GB`）、`0E` 强制通知开关、迟滞回差与冷却策略说明。
4. **通用**：
   - `SMAppService` 开机自启、温度单位（`°C / °F`）、容量进制（`1000` 对齐 Finder / `1024` 二进制）、容量口径切换（对齐 Finder / 严格物理剩余）。
   - **分级刷新频率自定义**（带安全下限防耗电）：
     - 实时读写速度：`1 秒（默认）` / `2 秒` / `5 秒`（仅在显示读写或展开面板时生效）
     - 磁盘温度：`5 秒（默认）` / `10 秒` / `30 秒` / `60 秒`
     - 磁盘空间：`15 秒（默认）` / `30 秒` / `60 秒`（插拔/挂载事件立即触发）
     - SMART 寿命指标：`30 秒` / `60 秒（默认）` / `5 分钟` / `10 分钟` / `仅打开面板或手动刷新`（启动、插盘或点刷新时仍会立即拉取一次）
   - 关于与零遥测隐私说明。

---

## 6. 迭代版本路线图与 v1.0 QA 验收红线

### 6.1 分阶段范围

| 版本 | 核心交付范围 |
| :--- | :--- |
| **v1.0（首发完整可用版）** | 纯原生 `IONVMeSMARTInterface` + `IOATASMARTInterface` + `IOBlockStorageDriver` + `DiskArbitration`；单 `NSStatusItem` CoreGraphics 定宽无底框渲染（4 预设 + 饼图/环形/双盘胶囊 + 纯数字/短标/双盘堆叠温度 + `R/W` 静默死区 + 异常红标 + Tooltip）；`352pt` 手风琴 Popover（含独立 `⏏` 与占用反查、访达打开、Finder 对齐空间、`15m/1h/24h` 休眠断档悬浮温度曲线、`0E` 红警、无 SMART 紧凑降级）；防打扰告警、复制脱敏 SMART 报告、开机自启、公证 DMG + Homebrew Cask。 |
| **v1.1（体验进阶）** | Sparkle 自动更新；一键「推出全部外置盘」；可选对数双柱 I/O 电平表；高级实验性 `smartctl` 外置桥接扩展（附防机械盘唤醒守卫）。 |
| **v2.0（生态扩展）** | 磁盘高读写进程 Top 3 诊断；60s 读写速率 Sparkline 曲线；多 `NSStatusItem` 拆分模式（适配 Bartender/Ice）；桌面 Widget & macOS 快捷指令集成。 |

### 6.2 v1.0 发布前 8 条必过 QA 验收红线（Release Blockers）

1. **零像素抖动 & 刘海屏安全**：高负载持续读写 60s 逐帧核验，左侧系统图标水平偏移量 = `0 px`；默认预设宽 `≤ 60 pt` 在 14" MBP 刘海屏不被遮挡；宽度超 `100 pt` / `140 pt` 设置页精准分段预警。
2. **休眠断档与 IO 防尖刺**：合盖休眠 `≥ 10 分钟`及跨夜唤醒后，温度曲线在休眠时段精准断线留白；唤醒后 3s 内 IO 不得出现超带宽尖刺或负值；重启 App 后 24h 曲线完整恢复。
3. **热拔插稳定性 & 硬件锚点**：连续热插拔雷电 SSD 3 次（含意外拔线）零崩溃无僵尸数值；拔出后双盘堆叠自动收缩为单盘，换口重插按硬件序列号自动恢复绑定与曲线。
4. **默认过滤 & 无 SMART 降级**：同时挂载 `.dmg`、SMB 网络卷与普通 U 盘时，前两者默认隐藏；U 盘自动降级为 `~156pt` 紧凑无 SMART 卡片且点击 `⏏` 可成功推出（被占用时明确报出占用进程名）。
5. **低占用与机械盘保命**：默认配置关闭 Popover 静置 1h，常驻内存 `< 25 MB`、平均 CPU `< 0.5%`；连续开关 Popover 20 次静置 30s 内存回落无泄漏；外置停转机械盘 30 分钟内不得被轮询唤醒。
6. **防打扰告警 & `0E` 立即红警**：温度在阈值 `±1°C` 反复波动 5 分钟仅推 1 次通知并尊重专注模式；Mock 注入 `Media Errors > 0` 或 `Critical Warning != 0` 时，即便健康度 `99%`，1 个周期内卡片与托盘必须立刻红色置顶警示。
7. **APFS 容量对账 & 静默降噪**：主可用空间与 macOS Finder 偏差 `< 1%` 且清晰展示可清除空间；空载 `< 100 KB/s` 时 `R/W` 静默归零降暗无闪烁；5 盘并发时 `352pt` 手风琴流畅无裁切。
8. **公证直发 & 报告脱敏**：安装包通过 `spctl -a -vv` 与 `stapler validate`；复制 SMART 报告勾选脱敏后绝不泄露真实硬件序列号。
