# AetherSwitch (ControlLite) - Test Scenarios & Quality Matrix

本文档定义 AetherSwitch 的自动化测试与发布验收场景矩阵，严格对齐 `AGENTS.md` 质量红线，确保每次签发前达到零警告、零缺陷（Zero Defect）。

---

## 一、自动化单元测试与脚本门禁矩阵

| 编号 | 测试套件 / 门禁脚本 | 验证目标 | 预期结果 |
| :--- | :--- | :--- | :--- |
| **TC-01** | `testNetworkSpeedFormatting` | 校验网络瞬时速率的单位转换（B/s, KB/s, MB/s） | 边界换算准确，无精度溢出或格式异常 |
| **TC-02** | `testRAMPercentBounds` | 校验物理内存计算公式与百分比区间 | 百分比严格处于 `[0, 100]`，GB 数值与系统对齐 |
| **TC-03** | `testDiskUsageBounds` | 校验 POSIX `statfs` 分卷容量与零除边界保护 | 总空间 > 0 时比例准确，0 容量虚拟卷安全返回 `0%` |
| **TC-04** | `testLightweightSampling` | 校验折叠状态下的按需裁剪轻量采样机制 | 仅采集菜单栏可见指标，未显示高阶传感器与进程采样休眠 |
| **TC-05** | `testFullMetricsSampling` | 校验展开状态下的全量采样（CPU/GPU/SSD/温度/风扇） | 正常读取 Apple Silicon GPU、多核 CPU、SMC 温度与只读风扇转速 |
| **TC-06** | `testCurrentStatesQuery` | 校验 4 大开关初始系统状态读取 | 正确获取当前常亮断言、桌面显隐、隐藏文件与深色模式状态 |
| **TC-07** | `testKeepAwakeAssertionLifecycle` | 校验 IOKit 电源断言的申请与释放闭环 | 激活时获得有效 `assertionID`，释放时清零且不报错 |
| **TC-08** | `StatusBarInteractionTests` | 校验 macOS 14/15 标准按钮路径与 macOS 26/27 Scene 路径 | 双栈自适应通过，左键开合面板、右键/Ctrl+左键菜单与零高度自愈正常 |
| **TC-09** | `scripts/verify_popover_memory.py` | 中英文（`--lang zh-Hans` / `--lang en`）逐页遍历概览、全部详情页、关于页与多屏亮度抽屉，同开菜单栏外观设置与 Sparkle 并关闭回收 | `sampledMaximumMB`、`postCloseFootprintMB` 与 `processPeakMB` 全部 **≤ 50.0 MB**，关闭后 `popoverOpen == false` |
| **TC-10** | `scripts/monitor_endurance.sh` | 折叠态精确匹配进程 PID 连续监测内核累计 CPU 时间、内存峰值与主线程响应 | 连续监测间隔内核累计 CPU **≤ 0.1%**，Physical Footprint 实时与峰值 **≤ 50 MB** |
| **TC-11** | `swift test -Xswiftc -warnings-as-errors` | `macOS 14.0+` / Swift 6 零警告全量单元测试（纯内存 `InMemoryUserDefaults` 隔离） | 0 警告、0 失败，宿主机 `~/Library/Preferences/` 与 `/tmp/` 零测试残留 |

---

## 二、人工集成与发布前体验验收场景

### 场景 1：菜单栏常驻、刘海屏精简默认与视觉防抖
* **步骤**：首次全新启动应用（无历史偏好存档），观察顶部菜单栏渲染并切换显示样式。
* **验收要求**：
  * 首次启动默认开启 `CPU + RAM + 网络` 高频 3 列（避免 13"/14" MacBook 刘海屏因过宽遮挡隐藏），支持在「菜单栏外观」设置或各详情页按需开启 `GPU`、`SSD`、`温度` 共 6 项指标；
  * 网速或数值跳动时，等宽数字与固定宽度策略生效，状态栏图标与文字不发生横向抖动或省略号截断；
  * 温度指标按独立量程（25–110°C）与热状态色彩映射着色，不误套百分比阈值；
  * Physical Footprint（物理内存驻留集）实时值与进程峰值严格 **≤ 50 MB**（折叠态典型常驻约 14 MB）。

### 场景 2：原生下拉面板展开、详情遍历与折叠能耗门禁
* **步骤**：点击菜单栏图标展开面板，依次切换概览、CPU、GPU、内存、磁盘、网络、电池详情页并打开「菜单栏外观」设置窗口，随后全部关闭进入折叠态静置监测。
* **验收要求**：
  * 面板即时展开，概览页准确呈现四宫格、系统状态条（热状态/温度、风扇转速、Swap、运行时长）、Top 进程与网络实时吞吐；
  * 展开期间切换为 `1.0s` 全量采样；全流程（含已启动的 Sparkle 更新器与设置窗口同开）Physical Footprint 实时值与进程峰值严格 **≤ 50 MB**；
  * 收起面板后视图树与高阶采样（多核 CPU、GPU、SMC 传感器、进程列表）彻底释放休眠，按连续监测间隔的内核累计 CPU 时间验证，折叠态后台空载 CPU 占用严格 **≤ 0.1%**。

### 场景 3：4 大核心开关操作响应
* **步骤**：依次点击 4 个快捷开关。
* **验收要求**：
  1. **保持常亮**：状态胶囊高亮为琥珀橙，副标题显示“屏幕永不熄灭休眠”；
  2. **隐藏桌面**：桌面图标瞬间隐去，副标题显示“桌面图标已彻底隐藏”；
  3. **显示隐藏文件**：Finder 刷新并显露点号隐藏文件；
  4. **深色模式**：通过短生命周期 `/usr/bin/osascript` 子进程安全切换系统深色/浅色外观，主进程无 OSA 组件常驻内存增长。

### 场景 4：应用优雅退出与电源/亮度状态自动归还
* **步骤**：开启“保持常亮”后，直接退出应用。
* **验收要求**：
  * 应用进程秒级干净退出，不阻塞主线程，不产生僵尸子进程；
  * 终端执行 `pmset -g assertions` 确认 `PreventUserIdleDisplaySleep` 断言已被系统自动安全销毁。
