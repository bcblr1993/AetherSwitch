# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [2.2.0] - 2026-12-30 (Build 2026123002)

### Added
- **「合盖时保持唤醒」模式（原生 `SMAppService.daemon` 特权助手）**：在「保持常亮」选项菜单及 VoiceOver 自定义操作中新增「合盖时保持唤醒」选项（通过 IOKit `AppleClamshellState` 自动仅对 MacBook 显示），支持不外接显示器或电池模式下合盖继续运行下载、构建与后台服务。
- **一次授权、免密码切换与防过热安全恢复**：内置纯 Swift 6 轻量特权守护进程 `AetherSwitchPowerHelper`（149 KB，按需由 `launchd` 拉起，空闲 15 秒自动回收至 0 MB 驻留），采用基于自身签名的动态 Team ID 双向 XPC `setCodeSigningRequirement` 校验；与限时常亮到期、低电量（≤ 20%）自动释放全面联动，并通过 XPC 断连监听、`DispatchSource.makeProcessSource(.exit)` 与 `SIGTERM` 守护，确保应用退出或异常崩溃时均自动恢复 `pmset -a disablesleep 0`。
- **卡片状态提示、审批引导与快捷指令支持**：「保持常亮」卡片副标题支持合盖运行中、合盖倒计时及待审批状态展示；首次开启自动注册助手并在需要审批时提供「系统设置 → 登录项与扩展」一键跳转入口，回到前台自动检测并激活；`EnableKeepAwakeIntent` 同步新增可选参数 `Keep Awake When Lid Closed`。

### Tests
- 新增 `LidCloseKeepAwakeTests`（8 项用例，覆盖动态代码签名校验、会话引用计数与崩溃自恢复、定时/低电量/退出联动、审批流、台式机隔离、双语 253pt 不截断与 AppIntents），全量 **294 项测试** Swift 6 零警告 100% 通过。

## [2.1.1] - 2026-12-30 (Build 2026123001)

### Security & Release Compliance
- **收紧本机分布式通知 IPC、`/tmp` 回执写入与验收参数**：将 `togglePopover` / `selectTab` / `showAbout` / `setMenuBarStyle` / `checkForUpdates` 纳入 `AETHERSWITCH_AUTOMATION=1` 显式授权，防止第三方沙盒进程抢占焦点或改写偏好；所有 `--acceptance-*` CLI 参数增加 `AETHERSWITCH_ENABLE_ACCEPTANCE=1` 门禁；`reportStatus` 增加 100ms 速率限制，全部状态回执与 JSONL 日志改用 POSIX `O_NOFOLLOW` + `0600` 权限与属主校验，彻底消除符号链接 TOCTOU 与多用户泄露风险。
- **DMG 内嵌应用离线公证装订与 CI 供应链加固**：`finalize_release.sh` 在装订 `AetherSwitch.app` 公证票据后重新封装、签名、公证并装订最终 DMG，确保离线或受限网络用户拖拽安装及 Sparkle 升级均可离线通过 Gatekeeper 校验；CI 工作流 `actions/checkout` 与 `actions/cache` 锁定至不可变 commit SHA。

### Fixed
- **消除主线程阻塞、协作线程池饥饿与折叠态句柄泄漏**：退出应用时优先完成无阻塞 Gamma 恢复与常亮释放，并在独立非协作队列上限时（1.5s）恢复外屏背光；系统唤醒重置基线改为非阻塞调度；将 DDC I2C、`CoalescedBrightnessWriter`、定时采样与 Finder/DarkMode 子进程移出 Swift Concurrency 协作线程池，消除 `Thread.sleep` 忙等；面板折叠及 `.iconOnly` 模式下立即回收 `AppleSMC`、`IOAccelerator`、`IOReport`、`DiskDetails`、`prevCpuInfo`、`ProcessSampler` 与历史缓冲。
- **64 位网络计数、实时主接口切换与 DDC/CI 严格 VESA 兼容**：`NetworkMonitor` 升级为 `sysctl(NET_RT_IFLIST2)` 原生 64 位 `if_data64` 计数器避免高速网络 4 GiB 回绕丢数据，订阅 `SCDynamicStore` 通知实现切网/VPN 即时感知，扩展 `bridge*`/`ipsec*`/`vlan*`/`bond*`/`pdp_ip*` 接口支持并修正 IPv4/IPv6 地址优先级；`BrightnessDDCTransport` 重试自动兼容 VESA DDC/CI 1.1 含源地址校验和（`0x6E ^ 0x51`）并合并稳态重复 EDID 扫描、按规范截断 EDID 显示器名。
- **亮度/Gamma 竞态、常亮守护与格式化修复**：修复分屏内建亮度快速往返拖动误触发外屏同步、`DisplayGammaBlackout` 无锁读与写入顺序竞态、`ReportChannels.deinit` 析构先 `dlclose` 顺序、`NSWindow.didResizeNotification` 线程假设；低电量常亮守护支持开启时即时拦截/释放，限时常亮改用单调时钟防 NTP 漂移，Finder 重启失败自动回滚偏好，AppIntents 执行同步更新预设状态；修正 `UInt64` 通电时长 `%llu` 格式化及缺失的 `brightness.external_display` 键。

### Changed
- **UI、无障碍与交互打磨**：菜单栏外观设置窗口在非 `Stats 状态栏` 样式下展示内联提示与一键切换按钮，并补齐 `spacing`/`font` 无障碍标签；`GlassPillSegmentedControl` 支持键盘焦点环、方向键切换与底层段宽同步；面板与状态栏实时响应系统“降低透明度 / 增强对比度”变更；访达开关新增可见重启标识与 tooltip；修复 CPU 中心双轨重叠；「关于」页新增开源许可声明入口；Sparkle 点击“稍后提醒”后保留升级提示徽章；优化 `loadView()` 初始布局、弹窗打开 DDC 发现节流与 `< 50ms` 进程切页基线保留。

### Tests
- 新增 `AuditFixRegressionTests`（10 项回归用例），全量 **286 项测试** Swift 6 零警告 100% 通过。

## [2.1.0] - 2026-12-10 (Build 2026121001)

### Changed
- **全量原生 UI 视觉与排版重构**：面板宽度扩展至 `320pt` 缓解 7 标签栏与英文文案拥挤；新增连续圆角令牌、收敛深浅双色语义色板与无障碍（降低透明度 / 增强对比度）自适应回退；将主面板标签栏升级为自定义胶囊分段控件（`GlassPillSegmentedControl`），统一总览卡片、底部亮度区与开机自启动为单层玻璃卡片，详情页主要进程表与详细信息表升级为带 0.5pt 发丝行分隔线的单层卡片。
- **重设计「关于」页与顶栏操作区**：移除占位图标与嵌套卡片，改为自绘矢量液态开关品牌图标、简洁 Hero 版本头、单层分组链接列表（官网 / GitHub / 问题反馈）与全宽柔和返回按钮；顶栏右侧图标按钮收紧为 `22×22pt` 圆角样式与品牌徽章对齐。
- **重构菜单栏外观设置窗口**：升级为 `604pt` 宽三段式分组卡片布局（实时胶囊预览舞台、常规与刷新设置卡、带语义色点与发丝分隔线的指标配置卡），保持轻量显式布局与关闭即时释放机制。

### Performance & Tests
- **严守内存峰值门禁**：移除容器与按钮的非必要图层子树合成开销及图表渐变临时缓冲，补齐切页离屏卡片位图释放；新增 `UIStyleRefactorTests`，全量 276 项测试 Swift 6 零警告通过，中英双语弹窗物理内存峰值均满足 ≤ 60 MB 门禁。

## [2.0.0] - 2026-12-02 (Build 2026120201)

### Fixed
- **内核句柄、电源断言与并发竞态彻底加固**：修复 `AccessoryBatteryMonitor` 中 IOKit 迭代器遍历悬挂与同型号外设多部件（AirPods 左/右/充电盒）去重吞并缺陷；将 `SystemPowerSourceMonitor` 全生命周期（start/stop/回调/RunLoop Source）串行化到主队列并引入代际校验彻底消除 UAF 与泄漏；修复 `Finder` 重启完成信号未等待导致的过早超时误报、深色模式锁并发、`IOPMAssertionCreateWithName` 失败未回退 UI 状态、磁盘卷临时卸载丢失 `preferredDiskPath`、非磁盘标签页漏填真实卷名、`GetSystemSnapshotIntent` 泄露硬件句柄与主线程卡顿，以及多屏滑条与系统亮度键渐变并发互相覆盖、`DPMS` 恢复丢失外部伽马 LUT 曲线及单屏 0 亮度误触发全屏关闭背光等问题。
- **物理计量、时间调度与低电量保护一致性**：修正 `IOReport` 能量通道 `"μj"` 换算系数（`1e6`）及 GPU/ANE 低负载 `0.0W` 显示；为 `AdaptiveSamplingPolicy` 补齐 `isStopped` 锁保护；将定时常亮倒计时从单调时钟改为挂钟墙时 `DispatchWallTime` 并适配睡眠唤醒重排；默认开启低电量（≤ 20%）自动释放保护且不因修改保护设置而重置剩余倒计时，仅无限期常亮随重启持久保存；退出应用 / `prepareForClose` 前同步释放图像缓存并不再重复重绘。
- **全面中英双语本地化与 AppIntents 打包集成**：补全核心热状态/温度描述、运行时间、系统亮度与错误提示、开机自启动状态、更新文案、详情表头及快捷指令（`EnableKeepAwakeIntent` / `TogglePresentationModeIntent` / `GetSystemSnapshotIntent`）双语本地化并打包 `{en,zh-Hans}.lproj/InfoPlist.strings`；在 `scripts/build_app.sh` 自动编译并校验 `Metadata.appintents/extract.actionsdata` 与带引号签名身份、强制要求 DMG 公证签名；补齐应用极简主菜单（恢复 `⌘W` / `⌘Q` 等标准快捷键）。
- **多屏抽屉布局、截断、CoW 内存峰值与无障碍体验**：多显示器超 3 屏时「分屏微调」抽屉内嵌受高度约束的 `NSScrollView` 防止挤出或裁切登录自启开关与底栏；去除 `MenuBarStatusView` 大尺寸图像复制缓冲并按 1% 量化 `.bar`/`.pie` 渲染键值以压低 CoW 内存峰值；收窄弹窗标签（如 `Home`/`RAM`/`Net`/`Batt`）及详情/设置页列宽确保 `253pt`–`270pt` 下中英文零截断，并同步刷新设置窗口背景刷新率选择与 VoiceOver 自定义动作、焦点恢复。

### Changed
- **全量测试纯内存零污染隔离**：所有测试改用 `InMemoryUserDefaults` 与自清理临时目录，彻底清除 `~/Library/Preferences/` 游离测试 `.plist` 与 `/tmp` 残留png，移除废弃 `BrightnessTransition` 死代码夹具与 `Thread.sleep`/`usleep`/高 PID 竞态。
- **构建、图标与 CI 门禁强化**：`generate_icon.swift` 支持矩形画布、空白图非零报错、任意透明 PNG 无损重缩放、流干 `stderr` 及原生 `zlib` 9 级自适应过滤无损 PNG 优化；`--acceptance-cycle` 与 `verify_popover_memory.py` / `verify_login_item.py` 扩展支持 `about`、`drawer` 及中英文双语验证；强化 `sync_to_website.sh`、`generate_appcast.sh`、`preflight_check.sh`、`monitor_endurance.sh` 与 GitHub Actions 工作流校验。

## [1.12.1] - 2026-11-24 (Build 2026112402)

### Changed
- **全新液态玻璃双开关应用图标（`AppIcon.icns` & 官网 `icon.png`）**：全面重设计应用主图标，告别旧版扁平深蓝 S 线条，采用符合 macOS 原生 Liquid Glass 控制中心美学的曜石蓝液态玻璃超椭圆底板，搭配青绿流光毛玻璃开关与深烟熏遥测脉冲槽；通过 `generate_icon.swift` 精确抠除底色生成透明 `1024x1024` sRGB PNG（标准 `824x824` 视觉框 + 柔和 Dock 投影）及全分辨率 `.icns` 图标包，深浅色 Dock 与壁纸边缘均锐利自然。
- **重绘菜单栏与面板头部矢量标识（`BrandGlyph`）**：按新应用图标的「上层开启态开关 + 下层脉冲遥测开关」双胶囊几何同步重绘单色矢量标识；主胶囊采用 `evenOdd` 复合路径镂空右侧旋钮（避免破坏背景底色），并自动适配 `flipped` 模板图与非 `flipped` `MenuBarStatusView` 绘图坐标系。

### Tests
- 在 `MenuBarSnapshotTests` 新增双开关几何拓扑及 `flipped` / 非 `flipped` 上下方向一致性像素级单元测试，并补全浅色/深色 `BrandGlyph` 与 `AppIcon` 视觉核验。

## [1.12.0] - 2026-11-24 (Build 2026112401)

### Added
- **多显示器独立亮度抽屉与外屏跟随开关**：`BrightnessManager` 新增 `DisplayBrightnessItem` 快照与按屏幕独立调节接口 `setDisplayBrightness(_:for:)`，复用按端点隔离的 I2C 锁与 EDID 校验，不覆盖其他屏幕；面板亮度区在检测到多屏或外接屏时提供按需展开的「分屏微调」抽屉与「外屏跟随系统自动亮度」开关，默认收起零子视图开销，收起或关闭弹窗立即销毁子控件并保持弹窗总高度 ≤ 800pt、完整支持键盘与 VoiceOver 无障碍。
- **原生 `AppIntents` 快捷指令与 Spotlight 集成**：基于 macOS 14+ 系统原生 `AppIntents` 框架（零第三方依赖、零新增权限），新增 `EnableKeepAwakeIntent`（开启限时常亮与低电量自动释放）、`TogglePresentationModeIntent`（一键原子联动隐藏桌面图标与防休眠常亮）与 `GetSystemSnapshotIntent`（输出结构化系统状态摘要），并通过 `AetherSwitchShortcuts` 注册快捷指令与 Spotlight 入口。
- **零权限只读外设电量监控**：新增 `AccessoryBatteryMonitor`，仅通过原生 IOKit `IOPS` 与只读 `IORegistry` 采集蓝牙鼠标、触控板、键盘与耳机电量并自动分类去重，绝不引入 `CoreBluetooth` 或触发蓝牙隐私弹窗；内置 60 秒节流缓存且仅在电池详情页展开时按需采样（折叠态与非电池页零调用），电池详情页原生中英双语展示并在无外设时自动隐藏。
- **事件驱动低电量 / 高温自适应节能守护**：新增单一事实来源 `AdaptiveSamplingPolicy` 与 `AdaptiveSamplingObserver`（监听系统低电量模式与热状态通知，零轮询定时器），折叠态在低电量或 `.serious`/`.critical` 热压力下自动将后台采样间隔翻倍（2.0x）以降低能耗，展开交互态恢复 1.0x 流畅采样，概览紧凑系统状态条同步显示双语「节能降频 / Power Save」提示。

### Performance & Memory
- **物理内存峰值瘦身**：`L10n` 在 `.lproj` 本地化包加载成功时不再构造与常驻内置双语兜底大字典；`DashboardCardView`、`Palette` 与 `NativePanelController` 优化离屏位图与符号缓存回收；`MenuBarSettingsController` 改用轻量显式布局与自绘静态标签，在引入 `AppIntents` 的同时为 ≤ 50 MB 物理内存峰值门禁预留充裕余量。

### Tests
- 新增 `Stage3CoreAndIntentsTests`、`Stage3UIAndPowerGuardTests` 与 `Stage3IntegrationTests` 自动化测试，覆盖分屏亮度 UI→Core 接线、零权限外设电量解析/去重/60s 缓存与中英双语渲染、低电量/高温折叠态采样间隔翻倍与恢复、`AppIntents` 全流程执行及 `.lproj` 懒加载验证。

## [1.11.0] - 2026-11-23 (Build 2026112302)

### Added
- **内核级智能限时常亮与低电量自动释放**：保持常亮开关支持无限期、30 分钟、1 小时、2 小时定时选项与「低电量（≤ 20%）自动释放」开关；定时释放直接通过 `IOPMAssertionCreateWithDescription` 内核超时机制完成，低电量监听使用 `IOPSNotificationCreateRunLoopSource` 系统事件回调（零应用内轮询定时器），面板卡片实时展示剩余倒计时与低电量/到期释放提示。
- **零额外系统调用 SoC 功耗与充电瓦数监控**：复用既有 `IOReport` `"Energy Model"` 通道解析 CPU / GPU / 整机 SoC 功耗（`W`），并在电池采样单次 `AppleSmartBattery` 读取中解析充电器握手功率（充电瓦数）与瞬时充放电功率，接入 CPU、GPU 与电池详情页（不支持或采样为 `nil` 时自动隐藏）。
- **原生零依赖中英双语国际化（`zh-Hans` + `en`）**：新增 `L10n` 与 `zh-Hans.lproj` / `en.lproj` `Localizable.strings`（全量双语键 100% 对齐），覆盖菜单栏状态项、设置窗口、全部面板卡片与详情页，并随 `build_app.sh` 自动打入 `.app` 资源目录与自检。
- **全键盘快捷键与 VoiceOver 无障碍升级**：支持 `⌘1~7` 切换标签页、`⌘,` 打开菜单栏外观设置、`⌘R` 立即刷新、`⌘Q` 退出；概览监控卡与快捷开关卡支持焦点描边、Space/Return 键盘激活与 `accessibilityPerformPress()`，隐藏桌面/隐藏文件开关标注「将重启访达」无障碍提示，状态栏提供实时双语无障碍读数。

### Architecture & Performance
- **面板 UI 模块化拆分**：将 `NativePanelController` 拆分为 `StatsPrimitives`、`OverviewCards`、`DetailVisualView`、`DetailTableViews`、`AboutPanelView` 与精简后的 `NativePanelController` 6 个独立模块，保留同步位图直赋 `layer.contents` 渲染与固定 ≤ 800pt 弹窗高度预算。
- **Core 层 P2 打磨**：`ProcessSampler` 合并重复 `proc_pid_rusage` 遍历并按 `(pid, started)` 缓存进程名减少 `proc_pidpath` 调用；`SystemMonitor` 在 GPU 列隐藏且非概览/GPU 页时主动释放 `gpuService` 句柄；`fetchRAMDetailed` 改用内核 `host_page_size`；`selectDisk(path:)` 持久化至注入 `UserDefaults` 并消除 `selectNetwork` 双重写。

### Tests
- 新增 `Stage2CoreTests`、`Stage2UIAccessibilityAndL10nTests` 与 `Stage2IntegrationTests` 自动化单测，覆盖内核限时常亮与低电量事件回调、IOReport 功耗与充电瓦数解析及渲染、进程名缓存、UI→Core 跨模块接线、中英双语键对齐与切换、键盘快捷键/VoiceOver 以及全部标签页 ≤ 800pt 高度门禁。

## [1.10.2] - 2026-11-23 (Build 2026112301)

### Added
- 新增只读 `AppleSMC` 风扇转速监控（读取 `FNum` 与 `F0Ac`/`F1Ac` 等，兼容 `flt` 与 `fpe2` 编码）：概览页紧凑系统状态条与 CPU 详情页显示「风扇 1850 RPM」或多风扇读数，无风扇机型（如 MacBook Air）自动隐藏；折叠态随温度传感器一同释放 SMC 连接，无常驻开销。
- 概览页新增 28pt 紧凑系统状态条（温控状态 / 核心温度、风扇、交换内存、运行时长），概览总高度保持在 800pt 内。
- 新安装默认菜单栏精简为 3 列（CPU + 内存 + 网络，宽度 < 155pt），防止刘海屏遮挡，已保存的偏好不受影响。
- 应用已在运行时再次打开（`applicationShouldHandleReopen`），自动展开状态栏面板。
- 新增 `scripts/preflight_check.sh` 发版预检（工作区干净度、版本 / 构建号 / CHANGELOG 对齐、构建号单调递增、Developer ID 证书与 Sparkle 私钥、磁盘空间）与 `scripts/finalize_release.sh` 公证后原子定稿（公证 → staple `.app`/`.dmg` → 重打 `.tar.gz` → 最终 `SHA256SUMS.txt` → 签名 `appcast.xml`）。

### Fixed
- 修复 Apple Silicon M5 因性能簇频点表缺失（`pCount == 0`）导致 CPU 频率整体显示不可用的问题，动态匹配 `pmgr` 频点表并独立保留可读簇频率。
- 修复无块存储驱动的卷（DMG / 虚拟卷）每秒重置 SMART 缓存、击穿 60 秒节流的问题；磁盘百分比计算增加零容量守卫。
- 深色模式切换由常驻 `NSAppleScript` 改为带超时回收的短生命周期 `/usr/bin/osascript` 子进程；状态读取移除阻塞的跨进程 `CFPreferencesSynchronize`。
- 引入 `PanelTab` 强类型枚举，未知标签统一归一化为「概览」；修复网络详情图首帧插入 4 个重复采样点的问题。
- 状态栏最小高度自愈增加 Objective-C 方法签名与参数类型校验及重入保护；移除启动时预分配但未使用的 `NSPopover`；迁移废弃的 `NSApp.activate(ignoringOtherApps:)`。

### Performance & Concurrency
- `FollowingBrightnessTransition` 与 `DisplayGammaBlackout` 不再在 `OSAllocatedUnfairLock` / `os_unfair_lock` 内调用硬件或 WindowServer IPC；Gamma 过渡的中间 60Hz 帧不再执行 JSON 编码与 `defaults.synchronize()`，只在首次备份原始曲线和最终恢复时写入。
- 每次采样只读取一次 CPU SMC 温度键（原先读两次）；arm64 跳过 Intel 专属 `TC0*` 键。
- 外接屏 DDC 的 I2C 锁按显示器隔离，慢副屏不再阻塞其他屏；`Get VCP` 只发一次；缓存电源端点，退出时不再反复扫描 EDID；新增「外屏跟随系统亮度」开关。
- 折叠态定时器设置 20% 容差，后台采样以 `.utility` QoS 运行，便于调度到能效核心；面板各卡片增加 `Equatable` 快照比对，数值未变化时跳过重绘。

### Engineering
- CI 与 `build_app.sh` 的 `swift build` / `swift test` 启用 `-Xswiftc -warnings-as-errors`，零警告成为硬门禁；`build_app.sh` 增加中途失败时的清理 `trap`。
- `verify_popover_memory.py` 同时打开菜单栏设置窗口，并在关闭回收后再次校验 `processPeakMB <= 50.0`；子进程异常时输出日志尾部。
- 删除零引用的 `scripts/make_dmg.sh` 与生产代码中的死代码 `BrightnessTransition.swift`；修正官网 `app.yaml` 与 `TEST_SCENARIOS.md` 中过时的内存与指标描述。

### Tests
- `AppState`、面板、设置窗口、网络与系统监控支持注入独立 `UserDefaults` 和虚拟时钟，单测不再污染宿主偏好；移除 `Thread.sleep`，测试总耗时明显缩短。
- 新增 `Stage1CoreHardeningTests`、`Stage1UIHardeningTests` 等 TDD 单测，覆盖锁外 IPC、SMART 节流、osascript 注入、`PanelTab` 归一化、M5 频率、风扇转速（有风扇 / 无风扇展示且高度 ≤ 800pt）、DDC 端点隔离、双栈状态栏交互与默认 3 列（总计 201 项测试全部通过）。

## [1.10.1] - 2026-11-07

### Fixed
- 修复磁盘页切换分卷（`selectedDiskPath`）后，概览页与折叠态菜单栏 `SSD` 指标仍回退读取根分区 `/` 的容量不一致问题。
- 修复在「概览」与「CPU / 内存 / 磁盘」详情页之间切换时清空进程差分基线的问题，切页时直接复用已有基线，消除 1 秒空白等待。
- 修复温度指标直接套用 0–100% 负载阈值与量程导致 50°C 正常温度显示黄色警告的问题，为温度圆环、柱状图、饼图与按利用率着色建立独立量程（25–110°C）与分级阈值。
- 修复网络详情页切换活动网络接口时历史速率曲线与旧接口采样点拼接的问题。
- 修复状态栏宿主窗口（`NSStatusBarWindow`）实例变更后 `didResizeNotification` 高度自愈监听未重绑定的问题。
- 修复面板被临时多行错误提示撑高后，错误消失时窗口高度无法自动回落的问题。
- 修复概览页首次展开时无障碍（VoiceOver）与占位文本将已就绪的内存进程误报为「采样中」的问题。
- 修复「菜单栏外观」设置窗口中「指标顺序」下拉列表不随左右移动实时更新顺序的问题。

### Performance & Concurrency
- 折叠态未开启菜单栏温度显示或切离温度相关页面时，主动关闭 `AppleSMC` 内核连接（`TemperatureSensor`），实现零冗余内核句柄常驻。
- 仅在「概览」页查询快捷开关状态，并将 `SystemFinderControl` 的桌面图标与隐藏文件查询合并为单次 `CFPreferencesAppSynchronize`，大幅降低主线程偏好设置同步开销；`killall Finder` 超时回收补充 `SIGKILL` 兜底与空设备重定向。
- `DisplayBacklightControl` 将 `hasRecovery` / `isOff` 高频只读查询拆分为独立的无阻塞 `OSAllocatedUnfairLock` 状态，消除外屏 DPMS 背光验证期间对主线程亮度滑块的阻塞。

### Tests
- 新增 10 项 TDD 单元测试覆盖分卷持久化、跨页进程基线复用、温度独立量程与着色、网络接口切换重置、SMC 连接释放、状态栏窗口重绑、背光锁并发无阻塞、面板高度回落、无障碍状态与指标顺序同步（总计 177 项测试全部通过）。

## [1.10.0] - 2026-11-06

### Added
- 菜单栏与面板新增全方位硬件温度监控：Stats 菜单栏新增可独立开关与排序的「温度（TMP）」列（支持数值、柱状图、饼图组件），并新增「图标 + 实时温度」显示样式。
- 概览页新增硬件温度卡片（汇总 CPU、GPU、电池温度与系统热状态等级）及 CPU / 内存占用 Top 进程速览；CPU、GPU 与电池详情页补齐 Apple Silicon（M1–M5）SMC 传感器温度、风扇转速与电池温度回退采样。

### Fixed
- 修复 macOS 27（`NSSceneStatusItem`）下状态栏图标仅能显示网速等数据波动但无法点击的问题：当 `MenuBarAgent` 尚未完成异步场景握手或处于 `XX-None[0]` 状态将宿主 `NSStatusBarWindow` 的 `menuBarHeight` 置零时，自动锁定窗口最小高度 `>= 22pt` 并监听尺寸重置自愈，确保合成点击事件始终命中按钮。
- 修复 macOS 27 下右键菜单通过临时修改 `statusItem.menu` 触发导致的场景导航状态翻转问题，改用直接锚定按钮弹出菜单，并补齐 `rightMouseDown` 与 `Control + 左键` 唤起快捷菜单支持。
- 修复紧凑单行（`.compact`）、图标加网速（`.iconAndSpeed`）等文本菜单栏样式随网速字符长度变化频繁触发状态栏宽度重算与抖动的问题。

### Tests
- 新增 `StatusBarInteractionTests` 等 7 项 TDD 单元测试，覆盖 macOS 27 `_performOneShotAction:` 左键面板切换、`XX-None[0]` 窗口零高度自愈、`_performSecondaryAction:type:` 右键及 `Control + 左键` 快捷菜单、文本样式宽度防抖及温度/进程采样（总计 167 项测试全部通过）。

## [1.9.3] - 2026-11-05

### Fixed
- 修复采样进行中切换标签页或调整菜单栏指标时刷新请求被丢弃的问题，现在会在当次采样完成后自动补跑一次最新状态采样。
- 修复 `ReportChannels`（`libIOReport.dylib`）释放时未调用 `dlclose` 导致的动态库引用计数累积。
- 修复菜单栏外观设置中存在隐藏指标时，点击「向左 / 向右」移动可见指标需多次点击才能越过隐藏项的问题。
- 修复外接磁盘卷在 10 秒缓存期内被拔出时未立即重扫并回退到启动盘的问题，并在切换磁盘卷时立即触发面板刷新。

### Performance
- `SystemMonitor.selectDisk` 与 `selectNetwork` 改为非阻塞登记，避免深度采样持有 `sampleLock` 期间阻塞主线程交互。
- `Palette` 图标缓存增加颜色区分与容量上限保护；`SystemBrightnessHardware` 移除重复的 `DisplayServices`/`IOKit` 动态库加载与死代码，统一复用 `NativeBrightnessControl`。

### Security & Refactoring
- 抽离 CLI 诊断与验收逻辑至 `RuntimeAcceptance`，并在写入运行状态回执前通过 `lstat` 拒绝符号链接路径。

### Tests
- 新增采样合并、动态库句柄释放、隐藏指标跳过排序、非阻塞磁盘/网络选择、符号链接防护、图标缓存上限与外接卷拔出即时回退等 8 项 TDD 单元测试（总计 160 项测试全部通过）。

## [1.9.2] - 2026-10-21

### Fixed
- 面板内容区被经典滚动条挤掉约 17 pt：系统设置“始终显示滚动条”（接鼠标时的默认值）下，CPU、磁盘等需要滚动的页面右侧的数值、开关和图表被截断。内容宽度现在跟随可视区。
- CPU、内存、磁盘页的“主要进程”榜单只采样了约 8% 的进程：`proc_listallpids` 返回进程个数而不是字节数，旧代码按字节数换算导致缓冲区过小，榜单几乎只剩 PID 最小的系统守护进程，真正的耗资源大户不会上榜。
- 切换“隐藏桌面 / 显示隐藏文件”时，重启 Finder（最长等待 3 秒）发生在与状态查询共用的锁内，期间点击任何其他开关会让主线程卡住最多 3 秒。两者现在分开加锁。
- 网络页曲线在离开页面期间不再累积，回来时旧采样会与新采样拼成一条看似连续的曲线，现在回到该页会重新开始。
- 接口只有链路本地 IPv6 地址时，后出现的全局 IPv6 地址无法取代它，现在全局地址优先。

### Security
- 会改变系统状态的外部命令（保持常亮、隐藏桌面、显示隐藏文件、深色模式；其中两项会重启 Finder）此前对任意本机进程开放（系统范围的分布式通知）。现在默认不响应，需以环境变量 `AETHERSWITCH_AUTOMATION=1` 启动才开启；界面类与只读命令不受影响。

### Accessibility
- 概览的指标卡、网络卡和各详情页的图表此前是整块自绘、没有任何无障碍描述，VoiceOver 读不到数值；现在朗读名称与读数（含“不可用”状态）。

### Performance
- 网络接口选项的显示名称改为一次枚举系统接口后查表，不再为每个选项各枚举一次（8 个选项约 26 ms 降至 3 ms）。

### Tests
- 新增进程列表覆盖率、滚动布局、Finder 锁、自动化策略、无障碍描述、网络显示与面板生命周期的回归测试（共 18 项）。

## [1.9.1] - 2026-10-20

### Fixed
- 菜单栏外观设置增加网络显隐开关，与网络详情页双向同步并持久保存。
- 精简 CPU、内存等数值组件的空白：普通读数预留两位百分比宽度，显示 100% 时扩展，隐藏指标后同步收缩视图。
- 修复进程采样中的重复 PID 字典风险，完善网络计数器回绕、IPv6 地址与主接口识别。
- 完善休眠唤醒后采样重置、定时器调度、磁盘读取、系统运行时间及亮度拖动保护。
- 网络地址解析和交换空间查询仅在相关详情页启用，减少折叠菜单栏的系统调用。
- 菜单栏按变化列标记重绘，并使用原生 CPU 位图提交图层，避免系统显示列表重复栅格化文字。
- Finder 重启增加超时保护，深色模式变更异步执行。

## [1.9.0] - 2026-10-06

### Added
- 新的 S 形开关品牌图标，应用图标与菜单栏使用共享原生几何。
- 网络接口自动/手动选择、IPv4 地址、Wi-Fi 信息与本次监测累计流量；切换、断线、睡眠唤醒和计数器重置时重建速率基线。
- 原生电池页：电量、充电状态、预计时间、最大容量与循环次数，30 秒缓存，不支持时明确提示。
- 菜单栏指标排序与 1/2/5/10 秒后台刷新设置，展开时保持每秒刷新。

### Performance
- 缓存菜单栏布局、字体和段落样式，仅在实际显示读数或颜色变化时重绘；启动盘容量缓存 30 秒。
- 根据可见菜单栏指标和当前页面采样；隐藏指标停止读取，仅图标模式收起时停止采样定时器。
- Wi-Fi 详情只在网络页读取并缓存 15 秒；高阶硬件采样继续按页面启停。

### Fixed
- 无菜单栏开关的详情页不再访问已移除控件的间距约束。
- 网络流量采用单接口口径，避免物理与虚拟接口重复汇总；历史图与累计时间范围明确标注。
- 官网图标与功能介绍更新，移除过时的 15 MB 内存宣传值。

## [1.8.0] - 2026-10-06

### Added
- 菜单栏外观参考 Stats 的 Mini、柱状图、饼图及网速组件，可分别设置 CPU、GPU、RAM、SSD 的组件、标签、对齐和颜色。
- 按利用率显示蓝 / 橙 / 红，也支持黑白、系统强调色、固定色和真实内存压力色；字体、间距、网络圆点 / 箭头 / I/O 图标、单位与方向顺序均可调整。
- 面板齿轮和菜单栏右键菜单提供外观设置入口，带实时预览；设置立即生效，重启后保留。

### Fixed
- 菜单栏按当前字体测量最宽百分比，避免 `100%` 被裁切；关闭设置窗口时释放预览与订阅资源。

## [1.7.0] - 2026-10-05

### Added
- CPU、GPU、内存和磁盘详情面板对齐 Stats 的主要指标与信息结构，保留最近 60 次采样历史、分段仪表和主要进程榜单。
- CPU 增加只读 SMC 温度、IOReport 活跃驻留频率、真实核心分类与各核心负载；GPU 增加渲染 / Tiler 分项、多屏合计呈现帧率和神经引擎功率。
- 内存展示应用 / 联结 / 压缩、系统压力等级、缓存、可用及交换已用 / 总量，主要进程采用物理占用。
- 磁盘可选择启动卷和外接卷，显示对应物理设备读写、型号、文件系统及支持设备的 NVMe SMART 健康、温度、寿命、备用和通电时长。

### Fixed
- 修正 Apple Silicon 进程 CPU 的 Mach tick 时间换算，保留多核进程超过 100% 的真实占用；避免 PID 复用与计数器重置造成假读数。
- 不再将 GPU 设备利用率冒充缺失的渲染 / Tiler 数据，也不再把内存压力等级伪造成百分比；不可用硬件指标明确显示不可用。
- 详情区支持滚动，长详情与较矮屏幕保留底部亮度、登录项及更新操作；折叠时释放深度采样资源。

## [1.6.1] - 2026-10-03

### Fixed
- 修复连续拖动时内屏等待 DDC 操作、动画反复重启的问题。内屏直接使用 macOS 原生平滑亮度接口，外屏持续跟随最新目标。
- 外屏硬件亮度逐步调节，慢速 DDC 写入只保留最新目标；低亮度软件渐变限制步幅，避免过期动画帧集中执行造成跳变。
- 合并滑条状态更新，仅在提示文字影响高度时重新测量面板，消除连续输入触发全页布局的停顿。
- 系统亮度通知独立处理，外屏过渡期间也能及时接收亮度键或系统滑条的新值；退出后停止待执行写入。
- 增加连续输入、反向拖动、迟到写入、原生接口参数及减少动态效果的回归测试和真机时序验收。

## [1.6.0] - 2026-10-03

### Added
- 亮度进入全黑与恢复时使用约 200 ms 的平滑渐变；连续拖动可中断旧过渡并跟随最新目标，空闲时无动画定时器。
- 外屏亮度下方 25% 使用原始 Gamma 曲线连续调暗，上方使用 DDC 硬件亮度；0% 软件全黑、读数与硬件读回统一换算。
- 新增「零亮度时关闭外屏背光」选项，默认关闭并记住设置。验证 DPMS 电源读回，调亮、停用选项或退出时恢复；异常退出后按记录恢复本软件拥有的背光与色彩状态。不能可靠恢复的 LG HDR 4K 型号禁用 DDC 关背光。

### Fixed
- 修复快速拖动回原值时丢弃硬件响应，导致外屏亮度与界面不同的问题。
- 修复面板刷新吞掉待同步系统亮度变化、连续亮度通知使外屏写入一直延后的问题。
- 所有 DDC 事务串行执行；背光恢复使用重新识别的连接，Get/Set VCP 使用各自的校验规则，不将 I2C 成功当作背光关闭成功。

## [1.5.2] - 2026-10-03

### Fixed
- 修复软件滑条不跟随 macOS 系统亮度的问题：监听原生亮度变化通知，更新读数，并将亮度键、系统亮度滑条或原生自动亮度的变化同步到其余可控显示器；面板关闭时仍可同步，无后台轮询。
- 合并快速变化，只写入跟随屏幕，避免回写系统源屏幕、重复通知形成反馈循环，以及覆盖用户正在拖动的软件滑条。
- 系统亮度恢复时同步恢复外屏软件全黑；0% 的进入与恢复绕过微小变化过滤。屏幕连接变化与系统唤醒时重新识别亮度接口。
- 新增真机系统亮度变化验收，核对软件滑条、DDC 外屏读回及释放面板后的同步，并分别恢复原亮度。

## [1.5.1] - 2026-10-03

### Fixed
- 修复外接显示器在 0% 时仍显示画面：最低硬件亮度之上使用系统 Gamma 曲线使画面全黑，面板明确标注「软件全黑」。调高滑条或正常退出应用时恢复每块外屏原有色彩曲线。
- 修复从全黑调高时亮度接口失效的问题：恢复时重新连接唯一匹配的 DDC 接口，并为临时通信失败增加有限重试。
- 保留其他软件或系统新设置的色彩曲线，防止屏幕重新连接、退出时的晚到操作覆盖新状态。

### Note
- 软件全黑不会使外接显示器关机或关闭背光；内置屏继续使用 macOS 原生亮度。新增真机全黑与恢复验收命令，无新增依赖和后台轮询。

## [1.5.0] - 2026-10-02

### Added
- 面板新增原生「屏幕亮度」滑条，同步调整内置屏与支持 DDC/CI 的外接显示器，显示当前百分比、屏幕数量与控制失败原因。
- 通过硬件读回校验实际亮度；快速拖动合并请求、屏幕连接变化重新识别，后台不轮询。原生亮度与外接 DDC 均使用系统接口，无新增依赖。
- 新增只读亮度诊断及可恢复原值的真机同步验收命令。
- 「保持常亮」保存上一次开启或关闭，退出时释放电源断言，重新启动应用时恢复；配合开机自启动可在机器重启并登录后恢复。

## [1.4.0] - 2026-10-02

### Added
- 面板底部与菜单栏右键菜单新增「开机自启动」选项，默认关闭，开启后在登录 macOS 时自动运行。
- 使用 macOS 原生登录项管理，无额外依赖；以系统真实状态显示开关，支持系统设置中的外部修改、待审批提示与失败反馈。

## [1.3.1] - 2026-10-01

### Fixed
- 在线更新的窗口（发现新版本、下载进度、安装并重新启动、错误提示）改为跟随系统语言显示简体中文。应用此前只声明了英文，系统按英文处理整个应用，Sparkle 自带的中文翻译没有生效。

### Note
- 从 1.3.0 升级到 1.3.1 这一步仍由 1.3.0 的英文窗口引导，升级后的更新窗口即为中文。

## [1.3.0] - 2026-10-01

### Added
- 在线更新：点击面板底部的「检查更新」或右键菜单中的「检查更新」，发现新版本后按提示下载，安装完成自动重新启动，不再需要手动下载覆盖安装。更新清单与更新包均经过 Ed25519 签名校验。
- 默认每天在后台静默检查一次更新（可在右键菜单关闭「自动检查更新」），发现新版本时底部按钮显示「更新至 x.y.z」，不会弹窗打扰。

### Changed
- 引入原生更新组件 Sparkle 2.9.6 作为唯一的第三方组件，App 体积增加约 3 MB；物理内存与后台 CPU 门禁重新验收通过。
- 打包时自检更新配置（清单地址、公钥、框架、库路径），并核对公钥与发布者钥匙串私钥一致。
- 隐私说明更新：应用每天访问一次官网获取签名更新清单，不附带系统指标或个人信息。

### Note
- 1.3.0 之前的版本不包含在线更新，需要手动安装 1.3.0 一次。

## [1.2.0] - 2026-09-30

### Added
- CPU、GPU、内存、磁盘、网络详情页新增「在菜单栏显示」开关，可单独控制每个指标是否出现在菜单栏，设置会被保存。
- 数字、进度条与环形图按利用率 4 档变色：低于 50% 绿色、50–70% 黄色、70–85% 橙色、85% 以上红色，浅色与深色外观分别调校。

### Changed
- 菜单栏宽度随显示的指标自动收缩（5 项全开约 226pt，原 324pt）；全部关闭时只显示图标。
- 菜单栏列标题改用主文字色，彩色壁纸上更清晰。

### Fixed
- v1.1.1 中弹窗的次要文字（标签、峰值、详细信息等）在毛玻璃背景上几乎看不清。
- 底部「检查更新」栏会随页面内容高度上下跳动。

## [1.1.1] - 2026-09-30

### Performance
- 详情页卡片改为在 CPU 位图中绘制，不再触发 AppKit 自动开启的异步（GPU）图层绘制；弹窗切页时的进程物理内存峰值由约 49 MB 降至约 27 MB，概览页常驻内存由约 30 MB 降至约 25 MB，界面保持不变。

## [1.1.0] - 2026-09-30

### Added
- 全新「叠放滑杆」App 图标，菜单栏、按钮图标与面板标题使用同一图形；`scripts/generate_icon.swift` 可重新生成图标。
- 面板内「关于」页面，提供版本、构建号与官网、GitHub、问题反馈入口，替代阻塞式对话框。
- 验收日志记录每一步的进程物理内存峰值，便于定位切页峰值。

### Changed
- 面板与菜单栏统一使用 70% / 85% 负载阈值；红色只表示过载，上传与磁盘写入不再使用告警红。
- 菜单栏常态数值跟随系统文字色，在任何壁纸下保持清晰。
- 面板改用 SF Symbols 图标、半透明卡片、等宽数字与统一字号；环形图按负载着色，图表增加网格线。
- 网络与磁盘速率统一显示为「数值 + 单位」。

### Fixed
- 内存卡片不论负载都显示红色。

### Removed
- 未参与编译的 SwiftUI 面板与组件（含写死的假温度读数）。

## [1.0.2] - 2026-09-30

### Fixed
- 详情图表复用固定尺寸的绘制区域，卡片文字采用系统 CoreText 绘制并及时归还临时内存，减少 Retina 屏幕切页时的内存峰值。
- 面板间距更紧凑，网络峰值与全部指标保持完整展示。
- 菜单栏直接绘制最新采样与样式值，修复指标延迟一轮及样式切换未即时生效。

### Changed
- 恢复概览指标四宫格、彩色进度条、网络卡片与带状态说明的快捷开关，并保持原生 AppKit 控件和真实采样逻辑。
- 对齐 Stats 的 CPU、GPU、内存、磁盘和网络弹出详情结构，加入真实历史曲线与系统分项；统一面板高度以避免切页抖动。
- 改进浅色与深色外观下的卡片排版、字段对比度、图标层级和开关对齐。
- 菜单栏恢复双行彩色指标列与末尾滑杆图标；磁盘容量明确标为 APFS 共享容器空间。
- 正式构建保留旧候选包和校验清单，便于验收与回退；清理 SwiftPM 编译中间产物。

## [1.0.1] - 2026-09-28

### Fixed
- 内存使用量扣除可回收文件缓存，补计 speculative 页面，与 Stats 的内核口径一致。
- CPU tick 差值支持计数器回绕；网络接口按 AF_LINK 去重，短间隔刷新保留上一有效速率。
- GPU 展示原始驱动利用率，无可用计数器时明确显示不可用。
- 移除模拟磁盘读写、错误的磁盘进程排名、虚构 ANE 负载与预填历史。
- Finder 缺省配置不再误报桌面隐藏；电源断言生命周期与采样并发同步。
- 检查更新失败不再误报最新版本；改用系统浏览器下载安装包。
- 重新打开面板时 CPU 总体读数沿用连续采样基线，短间隔刷新保留有效读数。
- 原生面板即时同步开关、展示更新结果与失败重试，错误提示按内容调整高度。
- 磁盘速率改用物理驱动累计计数，设备重置与重新展开时重新建立基线；只在磁盘页采样。
- 开关操作期间禁止重复请求，后台旧状态快照不再覆盖最新结果；增加操作失败反馈。

### Changed
- 生产面板与菜单栏采用 AppKit 原生控件；收起后释放面板视图与弹出窗口。
- 启用 Swift 6 严格模式，测试截图输出到临时目录。
- 构建保留旧产物，Developer ID 显式使用安全时间戳。
- 正式构建在生成产物前校验主干、干净工作区与 Developer ID 证书。
- 移除后台未使用的显示模式查询，明确后台采样临时对象的释放边界。

## [1.0.0] - 2026-09-26

### Added
- **Core Toggles**: 初始发布 4 大系统级核心快捷开关（保持常亮、隐藏桌面、显示隐藏文件、黑暗模式）。
- **IOKit Power Assertion**: 保持屏幕常亮采用系统原生 `IOPMAssertion` 电源断言，无僵尸子进程，应用退出自动安全释放。
- **Live Hardware Metrics**: 原生 Mach 内核与 IOKit 硬件监控引擎，支持实时 CPU、Apple Silicon GPU、RAM、SSD 存储及实时网络上下行速率。
- **Adaptive Frequency Scheduling**: 自适应能耗采样调度器，面板折叠时休眠 CPU 与 GPU 高频采样，面板展开时激活 1.0s 全量指标。
- **Ultra-Lightweight MenuBar UI**: 原生 SwiftUI + AppKit 毛玻璃（`.ultraThinMaterial`）面板，等宽数字排版杜绝菜单栏刷新抖动。
- **Release Automation**: 集成 `./scripts/build_app.sh` 自动化门禁、Developer ID 签名与 SHA256 校验流水线。
