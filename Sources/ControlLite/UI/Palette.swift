import AppKit

/// 面板负载等级；菜单栏使用 Stats 的独立利用率配色。
enum LoadLevel: Equatable, CaseIterable {
    case low, moderate, elevated, critical

    static let moderateThreshold = 50.0
    static let elevatedThreshold = 70.0
    static let criticalThreshold = 85.0

    static let temperatureModerateThreshold = 65.0
    static let temperatureElevatedThreshold = 80.0
    static let temperatureCriticalThreshold = 92.0

    init(percent: Double) {
        if percent >= Self.criticalThreshold { self = .critical }
        else if percent >= Self.elevatedThreshold { self = .elevated }
        else if percent >= Self.moderateThreshold { self = .moderate }
        else { self = .low }
    }

    init(temperatureCelsius: Double) {
        guard temperatureCelsius.isFinite else { self = .low; return }
        if temperatureCelsius >= Self.temperatureCriticalThreshold { self = .critical }
        else if temperatureCelsius >= Self.temperatureElevatedThreshold { self = .elevated }
        else if temperatureCelsius >= Self.temperatureModerateThreshold { self = .moderate }
        else { self = .low }
    }
}

/// 原生面板的统一色板、字体、圆角标尺与图标缓存。
@MainActor
enum Palette {
    // MARK: 连续圆角标尺

    enum Radius {
        static let xs: CGFloat = 8
        static let sm: CGFloat = 10
        static let md: CGFloat = 12
        static let lg: CGFloat = 14
        static let full: CGFloat = 9999
    }

    // MARK: 语义与数据系列色彩

    private static func adaptive(light: UInt32, dark: UInt32) -> NSColor {
        func color(_ hex: UInt32) -> NSColor {
            NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        }
        let lightColor = color(light), darkColor = color(dark)
        return NSColor(name: nil) {
            $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkColor : lightColor
        }
    }

    private static func dynamicSurface(
        light: @escaping () -> NSColor,
        dark: @escaping () -> NSColor
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark() : light()
        }
    }

    private static var reduceTransparency: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    private static var increaseContrast: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    /// 常态数据主色。
    static let accent = adaptive(light: 0x246BFD, dark: 0x5C94FA)
    /// 次要数据系列（CPU 系统态、磁盘写入、压缩内存）。
    static let secondarySeries = adaptive(light: 0x6E56CF, dark: 0xAD8FFF)
    static let download = adaptive(light: 0x246BFD, dark: 0x5C94FA)
    static let upload = adaptive(light: 0x0E9384, dark: 0x52D1EB)
    static let wiredAccent = adaptive(light: 0xD97706, dark: 0xFABE52)
    static let unavailable = NSColor.tertiaryLabelColor

    /// 按负载等级着色：浅色背景用偏深饱和色值，深色背景用高明度柔和色值。
    static let levelLow = adaptive(light: 0x168A47, dark: 0x4CDB90)
    static let levelModerate = adaptive(light: 0xB57600, dark: 0xFABE52)
    static let levelElevated = adaptive(light: 0xCC5608, dark: 0xFF9F43)
    static let levelCritical = adaptive(light: 0xD62839, dark: 0xFF7A75)

    static func color(for level: LoadLevel) -> NSColor {
        switch level {
        case .low: return levelLow
        case .moderate: return levelModerate
        case .elevated: return levelElevated
        case .critical: return levelCritical
        }
    }

    /// 面板指标色（数字、进度条、环形图共用）。
    static func tint(for percent: Double) -> NSColor { color(for: LoadLevel(percent: percent)) }

    /// 面板温度指标色与归一化进度（25°C ~ 110°C 映射至 0% ~ 100%）。
    static func temperatureTint(for celsius: Double) -> NSColor { color(for: LoadLevel(temperatureCelsius: celsius)) }
    static func temperaturePercent(for celsius: Double) -> Double {
        guard celsius.isFinite else { return 0 }
        return min(100, max(0, (celsius - 25.0) / (110.0 - 25.0) * 100.0))
    }

    /// 弹窗使用毛玻璃（vibrant）外观，次要文字色依赖系统实时混合才可见；
    /// 自绘位图时改按对应的普通深 / 浅色外观解析颜色。
    static func drawingAppearance(for appearance: NSAppearance) -> NSAppearance {
        NSAppearance(named: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .darkAqua : .aqua)!
    }

    // MARK: 表面层级与发丝描边（含降透明 / 高对比度无障碍回退）

    static let cardFill = dynamicSurface(
        light: {
            reduceTransparency
                ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.96)
                : NSColor(white: 1, alpha: 0.72)
        },
        dark: {
            reduceTransparency
                ? NSColor(srgbRed: 0.145, green: 0.149, blue: 0.165, alpha: 0.96)
                : NSColor(white: 1, alpha: 0.06)
        }
    )

    static let cardHoverFill = dynamicSurface(
        light: {
            reduceTransparency
                ? NSColor(srgbRed: 0.97, green: 0.975, blue: 0.99, alpha: 1.0)
                : NSColor(white: 1, alpha: 0.90)
        },
        dark: {
            reduceTransparency
                ? NSColor(srgbRed: 0.19, green: 0.196, blue: 0.22, alpha: 0.98)
                : NSColor(white: 1, alpha: 0.10)
        }
    )

    static let cardActiveTint = dynamicSurface(
        light: { accent.withAlphaComponent(0.06) },
        dark: { accent.withAlphaComponent(0.08) }
    )

    static let cardStroke = dynamicSurface(
        light: { NSColor(white: 0, alpha: increaseContrast ? 0.24 : 0.075) },
        dark: { NSColor(white: 1, alpha: increaseContrast ? 0.28 : 0.085) }
    )

    static let cardTopHighlight = dynamicSurface(
        light: { NSColor(white: 1, alpha: increaseContrast ? 1.0 : 0.92) },
        dark: { NSColor(white: 1, alpha: increaseContrast ? 0.36 : 0.18) }
    )

    static let hairlineDivider = dynamicSurface(
        light: { NSColor(white: 0, alpha: increaseContrast ? 0.18 : 0.065) },
        dark: { NSColor(white: 1, alpha: increaseContrast ? 0.22 : 0.075) }
    )

    static let segmentTrackFill = dynamicSurface(
        light: {
            reduceTransparency
                ? NSColor(srgbRed: 0.90, green: 0.91, blue: 0.93, alpha: 0.96)
                : NSColor(white: 0, alpha: 0.055)
        },
        dark: {
            reduceTransparency
                ? NSColor(srgbRed: 0.11, green: 0.11, blue: 0.13, alpha: 0.96)
                : NSColor(white: 0, alpha: 0.24)
        }
    )

    static let segmentThumbFill = dynamicSurface(
        light: {
            reduceTransparency
                ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1.0)
                : NSColor(white: 1, alpha: 0.96)
        },
        dark: {
            reduceTransparency
                ? NSColor(srgbRed: 0.24, green: 0.25, blue: 0.28, alpha: 1.0)
                : NSColor(white: 1, alpha: 0.16)
        }
    )

    static let segmentHoverFill = dynamicSurface(
        light: { NSColor(white: 0, alpha: 0.04) },
        dark: { NSColor(white: 1, alpha: 0.06) }
    )

    static let controlPillFill = dynamicSurface(
        light: { NSColor(white: 0, alpha: 0.045) },
        dark: { NSColor(white: 1, alpha: 0.06) }
    )

    static let controlPillHoverFill = dynamicSurface(
        light: { NSColor(white: 0, alpha: 0.09) },
        dark: { NSColor(white: 1, alpha: 0.13) }
    )

    static let track = dynamicSurface(
        light: { NSColor(white: 0, alpha: 0.075) },
        dark: { NSColor(white: 1, alpha: 0.10) }
    )

    static let gridLine = dynamicSurface(
        light: { NSColor(white: 0, alpha: 0.05) },
        dark: { NSColor(white: 1, alpha: 0.065) }
    )

    // MARK: 字体（数字一律等宽，避免数值跳动时左右抖动）

    static let micro = NSFont.systemFont(ofSize: 10, weight: .medium)
    static let caption = NSFont.systemFont(ofSize: 10.5)
    static let captionStrong = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
    static let captionMono = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
    static let body = NSFont.systemFont(ofSize: 12)
    static let bodyStrong = NSFont.systemFont(ofSize: 12, weight: .semibold)
    static let valueSmall = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    static let value = NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
    static let valueLarge = NSFont.monospacedDigitSystemFont(ofSize: 19, weight: .semibold)
    static let brandTitle = NSFont.systemFont(ofSize: 14, weight: .semibold)

    // MARK: 图标（按结构化键缓存，避免每次绘制拼接临时 description 字符串，带容量上限与关闭清理）

    private struct SymbolKey: Hashable {
        let name: String
        let size: CGFloat
        let weight: CGFloat
        let tint: NSColor
    }

    static let maxSymbolCacheEntries = 64
    private static var symbolCache: [SymbolKey: NSImage] = [:]
    static var symbolCacheCount: Int { symbolCache.count }

    static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .semibold, tint: NSColor) -> NSImage? {
        let key = SymbolKey(name: name, size: size, weight: weight.rawValue, tint: tint)
        if let cached = symbolCache[key] { return cached }
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
            .applying(.init(paletteColors: [tint]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return nil }
        if symbolCache.count >= maxSymbolCacheEntries {
            symbolCache.removeAll(keepingCapacity: true)
        }
        symbolCache[key] = image
        return image
    }

    static func clearSymbolCache() {
        symbolCache.removeAll(keepingCapacity: false)
    }
}
