import AppKit
import CoreText

private let sharedSRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

/// 面板内速率统一为"数值 + 空格 + 单位"。
func formatPanelRate(_ bytes: Double) -> String {
    if bytes >= 1_048_576 { return String(format: "%.1f MB/s", bytes / 1_048_576) }
    if bytes >= 1024 { return String(format: "%.0f KB/s", bytes / 1024) }
    return String(format: "%.0f B/s", max(0, bytes))
}

/// 在当前图形上下文中绘制统一的玻璃内嵌卡片底板与 0.5pt 发丝边框（无临时 CGGradient / 路径裁剪开销）。
@MainActor
func drawGlassCardSurface(
    in bounds: NSRect,
    radius: CGFloat = Palette.Radius.md,
    fill: NSColor = Palette.cardFill,
    isHovered: Bool = false,
    isFocused: Bool = false,
    accentWash: NSColor? = nil
) {
    guard bounds.width > 1, bounds.height > 1 else { return }
    let insetRect = bounds.insetBy(dx: 0.25, dy: 0.25)
    let clampedRadius = min(radius, min(insetRect.width, insetRect.height) / 2)
    let shape = NSBezierPath(roundedRect: insetRect, xRadius: clampedRadius, yRadius: clampedRadius)

    let resolvedFill = isHovered ? Palette.cardHoverFill : fill
    resolvedFill.setFill()
    shape.fill()

    if let accentWash {
        accentWash.setFill()
        shape.fill()
    }

    if isFocused {
        Palette.accent.setStroke()
        shape.lineWidth = 1.5
        shape.stroke()
        return
    }

    Palette.cardStroke.setStroke()
    shape.lineWidth = 0.5
    shape.stroke()

    if insetRect.width > clampedRadius * 2 + 2 {
        let isFlipped = NSGraphicsContext.current?.isFlipped ?? false
        let topY = isFlipped ? insetRect.minY + 0.5 : insetRect.maxY - 0.5
        Palette.cardTopHighlight.setStroke()
        let topEdge = NSBezierPath()
        topEdge.lineWidth = 0.5
        topEdge.move(to: NSPoint(x: insetRect.minX + clampedRadius, y: topY))
        topEdge.line(to: NSPoint(x: insetRect.maxX - clampedRadius, y: topY))
        topEdge.stroke()
    }
}

final class FlippedStackView: NSStackView {
    override var isFlipped: Bool { true }
}

/// 面板级快捷键分发根容器。
final class PanelRootStackView: NSStackView {
    var onKeyEquivalent: ((NSEvent) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let onKeyEquivalent, onKeyEquivalent(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// 0.5pt 发丝分隔线视图（非图层化轻量绘制）。
@MainActor
final class HairlineDividerView: NSView {
    private let horizontalInset: CGFloat

    init(horizontalInset: CGFloat = 0) {
        self.horizontalInset = horizontalInset
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: 1).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > horizontalInset * 2 else { return }
        Palette.drawingAppearance(for: effectiveAppearance).performAsCurrentDrawingAppearance {
            Palette.hairlineDivider.setStroke()
            let line = NSBezierPath()
            line.lineWidth = 0.5
            let y = (bounds.height / 2).rounded() - 0.25
            line.move(to: NSPoint(x: horizontalInset, y: y))
            line.line(to: NSPoint(x: bounds.width - horizontalInset, y: y))
            line.stroke()
        }
    }
}

/// 玻璃卡片容器（非图层化轻量绘制，避免子树触发 CoreAnimation 离屏合成缓存）。
@MainActor
final class SurfaceContainerStackView: NSStackView {
    var cornerRadius: CGFloat

    init(
        radius: CGFloat = Palette.Radius.sm,
        insets: NSEdgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10),
        spacing: CGFloat = 6
    ) {
        self.cornerRadius = radius
        super.init(frame: .zero)
        self.orientation = .vertical
        self.alignment = .leading
        self.spacing = spacing
        self.edgeInsets = insets
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.drawingAppearance(for: effectiveAppearance).performAsCurrentDrawingAppearance {
            drawGlassCardSurface(in: bounds, radius: cornerRadius)
        }
    }
}

/// 自定义胶囊分段标签栏（继承 NSSegmentedControl，非图层化直接绘制，支持完整键盘焦点、方向键切换与 VoiceOver 几何同步）。
@MainActor
final class GlassPillSegmentedControl: NSSegmentedControl {
    private var hoveredSegment: Int?
    private var trackingAreaRef: NSTrackingArea?
    private var isFocusedForRing = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override var selectedSegment: Int {
        didSet {
            if oldValue != selectedSegment {
                needsDisplay = true
            }
        }
    }

    override var intrinsicContentSize: NSSize {
        // 保持 fittingSize <= 270pt，同时由外层约束拉伸至面板全宽（296pt）。
        NSSize(width: 268, height: 28)
    }

    override func layout() {
        super.layout()
        // 同步各段宽度至底层 NSSegmentedControl cell，确保系统 Tooltip 与 VoiceOver 命中框与自绘胶囊完全对齐。
        let rects = segmentRects()
        for (idx, rect) in rects.enumerated() where idx < segmentCount {
            if abs(width(forSegment: idx) - rect.width) > 0.5 {
                setWidth(rect.width, forSegment: idx)
            }
        }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            isFocusedForRing = true
            needsDisplay = true
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            isFocusedForRing = false
            needsDisplay = true
        }
        return resigned
    }

    override func keyDown(with event: NSEvent) {
        let count = segmentCount
        guard count > 0 else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 123: // Left Arrow
            let base = selectedSegment >= 0 ? selectedSegment : 0
            let next = (base - 1 + count) % count
            if isEnabled(forSegment: next) {
                selectedSegment = next
                _ = sendAction(action, to: target)
            }
        case 124: // Right Arrow
            let base = selectedSegment >= 0 ? selectedSegment : -1
            let next = (base + 1) % count
            if isEnabled(forSegment: next) {
                selectedSegment = next
                _ = sendAction(action, to: target)
            }
        case 49, 36, 76: // Space / Return / Enter
            if selectedSegment >= 0, isEnabled(forSegment: selectedSegment) {
                _ = sendAction(action, to: target)
            } else if isEnabled(forSegment: 0) {
                selectedSegment = 0
                _ = sendAction(action, to: target)
            }
        default:
            super.keyDown(with: event)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let next = segmentIndex(at: pt)
        if next != hoveredSegment {
            hoveredSegment = next
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredSegment != nil {
            hoveredSegment = nil
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let idx = segmentIndex(at: pt), isEnabled(forSegment: idx) {
            selectedSegment = idx
            needsDisplay = true
            _ = sendAction(action, to: target)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private func labelFont(selected: Bool) -> NSFont {
        let baseSize: CGFloat = L10n.currentLanguage == "en" ? 10.5 : 11.0
        return NSFont.systemFont(ofSize: baseSize, weight: selected ? .semibold : .medium)
    }

    private func segmentRects() -> [NSRect] {
        let count = segmentCount
        guard count > 0 else { return [] }
        let inner = bounds.insetBy(dx: 2.5, dy: 2.5)
        guard inner.width > 10, inner.height > 4 else { return [] }
        let measureFont = labelFont(selected: true)
        let widths: [CGFloat] = (0..<count).map { idx in
            let title = label(forSegment: idx) ?? ""
            return ceil((title as NSString).size(withAttributes: [.font: measureFont]).width) + 12
        }
        let totalPreferred = max(1, widths.reduce(0, +))
        let extra = inner.width - totalPreferred
        let perSegmentDelta = extra / CGFloat(count)
        var rects: [NSRect] = []
        rects.reserveCapacity(count)
        var x = inner.minX
        for (idx, preferred) in widths.enumerated() {
            let w = (idx == count - 1) ? (inner.maxX - x) : max(20, preferred + perSegmentDelta)
            rects.append(NSRect(x: x, y: inner.minY, width: w, height: inner.height))
            x += w
        }
        return rects
    }

    private func segmentIndex(at point: NSPoint) -> Int? {
        for (idx, rect) in segmentRects().enumerated() where rect.contains(point) {
            return idx
        }
        return nil
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.drawingAppearance(for: effectiveAppearance).performAsCurrentDrawingAppearance {
            let outerRect = bounds.insetBy(dx: 0.25, dy: 0.25)
            let outerRadius: CGFloat = 9
            let trackPath = NSBezierPath(roundedRect: outerRect, xRadius: outerRadius, yRadius: outerRadius)
            Palette.segmentTrackFill.setFill()
            trackPath.fill()
            if isFocusedForRing {
                Palette.accent.setStroke()
                trackPath.lineWidth = 1.5
            } else {
                Palette.cardStroke.setStroke()
                trackPath.lineWidth = 0.5
            }
            trackPath.stroke()

            let rects = segmentRects()
            let innerRadius: CGFloat = 6.5

            if let hoveredSegment, hoveredSegment != selectedSegment, rects.indices.contains(hoveredSegment) {
                let hoverRect = rects[hoveredSegment].insetBy(dx: 0.5, dy: 0.5)
                Palette.segmentHoverFill.setFill()
                NSBezierPath(roundedRect: hoverRect, xRadius: innerRadius, yRadius: innerRadius).fill()
            }

            if selectedSegment >= 0, rects.indices.contains(selectedSegment) {
                let thumbRect = rects[selectedSegment]
                let thumbPath = NSBezierPath(roundedRect: thumbRect, xRadius: innerRadius, yRadius: innerRadius)
                Palette.segmentThumbFill.setFill()
                thumbPath.fill()
                Palette.cardTopHighlight.withAlphaComponent(0.65).setStroke()
                thumbPath.lineWidth = 0.5
                thumbPath.stroke()
            }

            for (idx, rect) in rects.enumerated() {
                let title = label(forSegment: idx) ?? ""
                let isSelected = idx == selectedSegment
                let font = labelFont(selected: isSelected)
                let color: NSColor = isSelected ? .labelColor : .secondaryLabelColor
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
                let size = (title as NSString).size(withAttributes: attrs)
                let drawRect = NSRect(
                    x: rect.minX + (rect.width - size.width) / 2,
                    y: rect.minY + (rect.height - size.height) / 2 - 0.5,
                    width: ceil(size.width) + 2,
                    height: ceil(size.height)
                )
                (title as NSString).draw(in: drawRect, withAttributes: attrs)
            }
        }
    }
}

/// 顶栏圆角图标按钮（仅在悬停或激活态绘制轻量胶囊，闲置零图层开销）。
@MainActor
final class GlassIconButton: NSButton {
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?
    var isToggled = false {
        didSet {
            guard oldValue != isToggled else { return }
            contentTintColor = isToggled ? Palette.accent : .secondaryLabelColor
            needsDisplay = true
        }
    }

    init(symbol: String, hint: String, target: AnyObject?, action: Selector) {
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        self.target = target
        self.action = action
        self.isBordered = false
        self.title = ""
        self.image = NSImage(systemSymbolName: symbol, accessibilityDescription: hint)
        self.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        self.contentTintColor = .secondaryLabelColor
        self.toolTip = hint
        self.setAccessibilityLabel(hint)
        self.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 22),
            heightAnchor.constraint(equalToConstant: 22)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        contentTintColor = isToggled ? Palette.accent : .labelColor
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        contentTintColor = isToggled ? Palette.accent : .secondaryLabelColor
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if isToggled || isHovered || isHighlighted {
            Palette.drawingAppearance(for: effectiveAppearance).performAsCurrentDrawingAppearance {
                let pillRect = bounds.insetBy(dx: 0.5, dy: 0.5)
                let path = NSBezierPath(roundedRect: pillRect, xRadius: 6, yRadius: 6)
                if isToggled {
                    Palette.accent.withAlphaComponent(0.14).setFill()
                    path.fill()
                    Palette.accent.withAlphaComponent(0.28).setStroke()
                    path.lineWidth = 0.5
                    path.stroke()
                } else {
                    (isHighlighted ? Palette.controlPillHoverFill : Palette.controlPillFill).setFill()
                    path.fill()
                    Palette.cardStroke.setStroke()
                    path.lineWidth = 0.5
                    path.stroke()
                }
            }
        }
        super.draw(dirtyRect)
    }
}

/// 底部栏与关于页链接的轻量化胶囊幽灵按钮（无常驻图层开销）。
@MainActor
final class GlassGhostButton: NSButton {
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?
    private let baseTint: NSColor
    var isProminentAccent = false {
        didSet {
            guard oldValue != isProminentAccent else { return }
            contentTintColor = isProminentAccent ? Palette.accent : baseTint
            needsDisplay = true
        }
    }

    init(title: String, symbol: String? = nil, tint: NSColor = .secondaryLabelColor, target: AnyObject?, action: Selector) {
        self.baseTint = tint
        super.init(frame: .zero)
        self.title = title
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            self.image = img
            self.imagePosition = .imageLeading
            self.imageHugsTitle = true
            self.symbolConfiguration = .init(pointSize: 10, weight: .medium)
        }
        self.target = target
        self.action = action
        self.isBordered = false
        self.font = Palette.caption
        self.contentTintColor = tint
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: base.width + 12, height: max(22, base.height + 6))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if isProminentAccent || isHovered || isHighlighted {
            Palette.drawingAppearance(for: effectiveAppearance).performAsCurrentDrawingAppearance {
                let pillRect = bounds.insetBy(dx: 0.5, dy: 0.5)
                let path = NSBezierPath(roundedRect: pillRect, xRadius: 6, yRadius: 6)
                if isProminentAccent {
                    Palette.accent.withAlphaComponent(isHovered ? 0.22 : 0.14).setFill()
                    path.fill()
                    Palette.accent.withAlphaComponent(0.35).setStroke()
                    path.lineWidth = 0.5
                    path.stroke()
                } else {
                    (isHighlighted ? Palette.controlPillHoverFill : Palette.controlPillFill).setFill()
                    path.fill()
                    Palette.cardStroke.setStroke()
                    path.lineWidth = 0.5
                    path.stroke()
                }
            }
        }
        super.draw(dirtyRect)
    }
}

/// 同步 CPU 位图直赋 `layer.contents` 的基础卡片与绘图原语。
/// 严禁常驻 `CGContext` 像素缓存，避免 CoreGraphics Copy-On-Write 产生双份 Retina 脏页。
@MainActor
class DashboardCardView: NSView {
    override var isFlipped: Bool { true }
    /// 详细信息列表等不需要卡片底的视图可关闭此项。
    var drawsCard: Bool { true }
    var cardCornerRadius: CGFloat { Palette.Radius.md }
    var hoverable: Bool { false }
    var cardAccentWash: NSColor? { nil }

    private(set) var drawCountForTesting: Int = 0
    private var isFocusedForRing = false
    private(set) var isHovered = false
    private var hoverTrackingArea: NSTrackingArea?

    /// 离屏/切页时主动释放旧 Retina 位图，避免新旧页面位图同时驻留推高物理内存峰值。
    func releaseBackingImage(markNeedsDisplay: Bool = true) {
        layer?.contents = nil
        if markNeedsDisplay {
            needsDisplay = true
        }
    }

    var hasBackingImageForTesting: Bool {
        layer?.contents != nil
    }

    // AppKit 会给较大的图层（详情页图表与列表）自动开启 drawsAsynchronously，
    // 首次绘制时为此建立 IOSurface/Metal 渲染资源，物理内存峰值瞬间多出 ~12MB。
    // 这里改为自己在 CPU 位图里执行 draw(_:)，把结果直接作为图层内容。
    override var wantsUpdateLayer: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
            self.hoverTrackingArea = nil
        }
        guard hoverable else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        guard hoverable, !isHovered else { return }
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        guard hoverable, isHovered else { return }
        isHovered = false
        needsDisplay = true
    }

    override func updateLayer() {
        autoreleasepool {
            guard let layer else { return }
            layer.cornerCurve = .continuous
            let scale = window?.backingScaleFactor ?? layer.contentsScale
            let width = Int((bounds.width * scale).rounded(.up))
            let height = Int((bounds.height * scale).rounded(.up))
            // 先释放旧位图再分配新 CGContext，避免同一视图重绘期间双份 Retina 位图同时在内存中重叠。
            layer.contents = nil
            guard width > 0, height > 0,
                  let context = CGContext(
                      data: nil,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: 0,
                      space: window?.colorSpace?.cgColorSpace ?? sharedSRGBColorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                  )
            else { return }
            context.scaleBy(x: scale, y: -scale)
            context.translateBy(x: 0, y: -bounds.height)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            drawCountForTesting &+= 1
            Palette.drawingAppearance(for: effectiveAppearance).performAsCurrentDrawingAppearance { draw(bounds) }
            NSGraphicsContext.restoreGraphicsState()
            layer.contentsScale = scale
            layer.contents = context.makeImage()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            isFocusedForRing = true
            needsDisplay = true
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            isFocusedForRing = false
            needsDisplay = true
        }
        return resigned
    }

    override func draw(_ dirtyRect: NSRect) {
        autoreleasepool {
            guard drawsCard else { return }
            drawGlassCardSurface(
                in: bounds,
                radius: cardCornerRadius,
                isHovered: isHovered,
                isFocused: isFocusedForRing,
                accentWash: cardAccentWash
            )
        }
    }

    func hairlineDivider(atY y: CGFloat, inset: CGFloat = 10) {
        guard bounds.width > inset * 2 else { return }
        Palette.hairlineDivider.setStroke()
        let line = NSBezierPath()
        line.lineWidth = 0.5
        line.move(to: NSPoint(x: inset, y: y))
        line.line(to: NSPoint(x: bounds.width - inset, y: y))
        line.stroke()
    }

    func text(_ value: String, in rect: NSRect, font: NSFont, color: NSColor = .labelColor, alignment: NSTextAlignment = .left, minimumFontSize: CGFloat? = nil) {
        guard let context = NSGraphicsContext.current?.cgContext, rect.width > 0 else { return }
        var resolvedFont = font
        if let minimumFontSize, minimumFontSize < font.pointSize {
            var currentSize = font.pointSize
            while currentSize > minimumFontSize {
                let candidate = NSFont.systemFont(ofSize: currentSize, weight: fontWeight(of: font))
                let measured = ceil((value as NSString).size(withAttributes: [.font: candidate]).width)
                if measured <= rect.width {
                    resolvedFont = candidate
                    break
                }
                currentSize -= 0.5
            }
            if resolvedFont.pointSize == font.pointSize {
                let measured = ceil((value as NSString).size(withAttributes: [.font: resolvedFont]).width)
                if measured > rect.width {
                    resolvedFont = NSFont.systemFont(ofSize: minimumFontSize, weight: fontWeight(of: font))
                }
            }
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: resolvedFont, .foregroundColor: color]
        let original = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attributes))
        let originalWidth = CGFloat(CTLineGetTypographicBounds(original, nil, nil, nil))
        let line: CTLine
        let width: CGFloat
        if originalWidth <= rect.width {
            line = original
            width = originalWidth
        } else {
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
            let truncated = CTLineCreateTruncatedLine(original, Double(rect.width), .end, ellipsis) ?? original
            line = truncated
            width = CGFloat(CTLineGetTypographicBounds(truncated, nil, nil, nil))
        }
        let offset = alignment == .right ? rect.width - width : alignment == .center ? (rect.width - width) / 2 : 0
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rect)
        context.translateBy(x: rect.minX + max(0, offset), y: rect.minY + resolvedFont.ascender)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(line, context)
    }

    private func fontWeight(of font: NSFont) -> NSFont.Weight {
        let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        let rawWeight = (traits?[.weight] as? NSNumber)?.doubleValue ?? 0
        return NSFont.Weight(rawValue: rawWeight)
    }

    /// 在 rect 中居中绘制 SF Symbol。
    func symbol(_ name: String, in rect: NSRect, size: CGFloat, weight: NSFont.Weight = .semibold, tint: NSColor) {
        guard let image = Palette.symbol(name, size: size, weight: weight, tint: tint) else { return }
        let origin = NSPoint(x: rect.midX - image.size.width / 2, y: rect.midY - image.size.height / 2)
        image.draw(in: NSRect(origin: origin, size: image.size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    func capsuleBar(percent: Double, in rect: NSRect, tint: NSColor) {
        let radius = rect.height / 2
        Palette.track.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        let clamped = min(100, max(0, percent))
        guard clamped > 0.2 else { return }
        let width = rect.width * CGFloat(clamped) / 100
        tint.setFill()
        NSBezierPath(roundedRect: NSRect(x: rect.minX, y: rect.minY, width: max(rect.height, width), height: rect.height), xRadius: radius, yRadius: radius).fill()
    }

    func ring(center: NSPoint, radius: CGFloat, lineWidth: CGFloat, percent: Double, tint: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setStrokeColor(Palette.track.cgColor)
        context.strokeEllipse(in: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        let fraction = min(100, max(0, percent)) / 100
        guard fraction > 0 else { return }
        context.setStrokeColor(tint.cgColor)
        context.addArc(center: center, radius: radius, startAngle: -.pi / 2, endAngle: -.pi / 2 + CGFloat(fraction) * 2 * .pi, clockwise: false)
        context.strokePath()
    }

    func segmentedRing(center: NSPoint, radius: CGFloat, lineWidth: CGFloat, values: [(Double, NSColor)]) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineWidth(lineWidth)
        context.setLineCap(.butt)
        context.setStrokeColor(Palette.track.cgColor)
        context.strokeEllipse(in: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        let visibleSegments = values.filter { $0.0 > 2.0 }.count
        let gap: CGFloat = visibleSegments >= 2 ? 0.045 : 0
        var angle = -CGFloat.pi / 2
        var remaining = 100.0
        for (percent, color) in values {
            let value = min(remaining, max(0, percent))
            let sweep = CGFloat(value / 100) * 2 * .pi
            let end = angle + sweep
            if value > 0 {
                let drawStart = angle + (sweep > gap * 1.5 ? gap / 2 : 0)
                let drawEnd = end - (sweep > gap * 1.5 ? gap / 2 : 0)
                if drawEnd > drawStart {
                    context.setStrokeColor(color.cgColor)
                    context.addArc(center: center, radius: radius, startAngle: drawStart, endAngle: drawEnd, clockwise: false)
                    context.strokePath()
                }
            }
            angle = end
            remaining -= value
        }
    }

    func historyGraph(_ samples: [Double], in rect: NSRect, tint: NSColor, maximum: Double, grid: Bool = true) {
        if grid {
            Palette.gridLine.setStroke()
            for step in 0...2 {
                let y = rect.minY + rect.height * CGFloat(step) / 2
                let line = NSBezierPath()
                line.move(to: NSPoint(x: rect.minX, y: y))
                line.line(to: NSPoint(x: rect.maxX, y: y))
                line.lineWidth = 0.5
                line.stroke()
            }
        }
        guard !samples.isEmpty else {
            text(L10n.string("chart.waiting_sample"), in: rect.insetBy(dx: 4, dy: 4), font: Palette.caption, color: .tertiaryLabelColor)
            return
        }
        // 固定 60 点窗口，短历史从右端开始，避免几秒数据铺满整张图。
        let points = samples.enumerated().map { index, sample in
            NSPoint(
                x: rect.minX + rect.width * CGFloat(60 - samples.count + index) / 59,
                y: rect.maxY - rect.height * CGFloat(min(1, max(0, sample / maximum)))
            )
        }
        let area = NSBezierPath()
        area.move(to: NSPoint(x: points[0].x, y: rect.maxY))
        points.forEach { area.line(to: $0) }
        area.line(to: NSPoint(x: rect.maxX, y: rect.maxY))
        area.close()
        tint.withAlphaComponent(0.15).setFill()
        area.fill()

        let path = NSBezierPath()
        path.move(to: points[0])
        points.dropFirst().forEach { path.line(to: $0) }
        path.lineWidth = 1.75
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        tint.setStroke()
        path.stroke()

        if let last = points.last {
            tint.withAlphaComponent(0.24).setFill()
            NSBezierPath(ovalIn: NSRect(x: last.x - 3.5, y: last.y - 3.5, width: 7, height: 7)).fill()
            tint.setFill()
            NSBezierPath(ovalIn: NSRect(x: last.x - 1.75, y: last.y - 1.75, width: 3.5, height: 3.5)).fill()
        }
    }

    func tableHeader(_ title: String, trailing: String? = nil, dividerY: CGFloat = 19.5, originY: CGFloat = 0, inset: CGFloat = 10) {
        let contentInset = drawsCard ? inset : 2
        let textWidth = max(20, bounds.width - contentInset * 2)
        text(
            title,
            in: NSRect(x: contentInset, y: originY, width: trailing == nil ? textWidth : 120, height: 15),
            font: Palette.captionStrong,
            color: .secondaryLabelColor
        )
        if let trailing {
            text(
                trailing,
                in: NSRect(x: contentInset + 100, y: originY, width: max(20, textWidth - 100), height: 15),
                font: Palette.caption,
                color: .secondaryLabelColor,
                alignment: .right
            )
        }
        hairlineDivider(atY: dividerY, inset: drawsCard ? inset : 0)
    }
}
