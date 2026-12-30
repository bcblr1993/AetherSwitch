import AppKit

/// 原生矢量品牌徽章（替代依赖 bundle 的应用图标，确保单元测试与正式包均呈现锐利液态开关标识）。
@MainActor
private final class AboutBrandIconView: DashboardCardView {
    override var drawsCard: Bool { false }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 56),
            heightAnchor.constraint(equalToConstant: 56)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        autoreleasepool {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let outerRect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let radius: CGFloat = 14
            let shape = NSBezierPath(roundedRect: outerRect, xRadius: radius, yRadius: radius)

            let topColor = isDark
                ? NSColor(srgbRed: 0.122, green: 0.290, blue: 0.659, alpha: 1)
                : NSColor(srgbRed: 0.141, green: 0.420, blue: 0.992, alpha: 1)
            let bottomColor = isDark
                ? NSColor(srgbRed: 0.063, green: 0.145, blue: 0.349, alpha: 1)
                : NSColor(srgbRed: 0.082, green: 0.259, blue: 0.722, alpha: 1)

            if let gradient = NSGradient(starting: topColor, ending: bottomColor) {
                gradient.draw(in: shape, angle: 90)
            } else {
                topColor.setFill()
                shape.fill()
            }

            NSColor(white: isDark ? 1 : 0, alpha: isDark ? 0.16 : 0.10).setStroke()
            shape.lineWidth = 0.5
            shape.stroke()

            let topEdge = NSBezierPath()
            topEdge.lineWidth = 0.5
            topEdge.move(to: NSPoint(x: outerRect.minX + radius, y: outerRect.minY + 0.5))
            topEdge.line(to: NSPoint(x: outerRect.maxX - radius, y: outerRect.minY + 0.5))
            NSColor(white: 1, alpha: 0.30).setStroke()
            topEdge.stroke()

            let glyphRect = NSRect(
                x: (bounds.width - 32) / 2,
                y: (bounds.height - 28) / 2,
                width: 32,
                height: 28
            )
            BrandGlyph.draw(
                in: glyphRect,
                color: NSColor(white: 1, alpha: 0.96),
                secondary: NSColor(srgbRed: 0.32, green: 0.82, blue: 0.92, alpha: 1)
            )
        }
    }
}

/// 保留 `NSButton.title` 供无障碍与测试读取，同时屏蔽系统默认文字绘制。
private final class SilentTitleButtonCell: NSButtonCell {
    override func drawTitle(_ title: NSAttributedString, withFrame frame: NSRect, in controlView: NSView) -> NSRect {
        .zero
    }
}

/// 关于页单层分组操作行按钮（34pt 高，无像素位图缓存）。
@MainActor
private final class AboutLinkRowButton: NSButton {
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?

    init(title: String, symbol: String, trailingHint: String?, tag: Int, target: AnyObject?, action: Selector) {
        super.init(frame: .zero)
        self.cell = SilentTitleButtonCell(textCell: title)
        self.title = title
        self.tag = tag
        self.target = target
        self.action = action
        self.isBordered = false
        self.setButtonType(.momentaryChange)
        self.translatesAutoresizingMaskIntoConstraints = false
        self.heightAnchor.constraint(equalToConstant: 34).isActive = true

        let iconView = NSImageView()
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        iconView.symbolConfiguration = .init(pointSize: 12, weight: .medium)
        iconView.contentTintColor = Palette.accent
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        let titleField = NSTextField(labelWithString: title)
        titleField.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        titleField.textColor = .labelColor

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let row = NSStackView(views: [iconView, titleField, spacer])
        if let trailingHint {
            let hintField = NSTextField(labelWithString: trailingHint)
            hintField.font = Palette.caption
            hintField.textColor = .tertiaryLabelColor
            row.addArrangedSubview(hintField)
        }

        let arrowView = NSImageView()
        arrowView.image = NSImage(systemSymbolName: "arrow.up.right", accessibilityDescription: nil)
        arrowView.symbolConfiguration = .init(pointSize: 9.5, weight: .semibold)
        arrowView.contentTintColor = .tertiaryLabelColor
        arrowView.setContentHuggingPriority(.required, for: .horizontal)
        row.addArrangedSubview(arrowView)

        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false

        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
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
        if isHovered || isHighlighted {
            Palette.drawingAppearance(for: effectiveAppearance).performAsCurrentDrawingAppearance {
                Palette.controlPillFill.setFill()
                NSBezierPath(roundedRect: bounds, xRadius: Palette.Radius.xs, yRadius: Palette.Radius.xs).fill()
            }
        }
        super.draw(dirtyRect)
    }
}

/// 全宽柔和玻璃质感返回按钮（30pt 高，连续圆角）。
@MainActor
private final class AboutBackButton: NSButton {
    private var isHovered = false
    private var trackingAreaRef: NSTrackingArea?

    init(title: String, target: AnyObject?, action: Selector) {
        super.init(frame: .zero)
        self.title = title
        self.target = target
        self.action = action
        self.isBordered = false
        self.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)
        self.imagePosition = .imageLeading
        self.imageHugsTitle = true
        self.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        self.font = Palette.bodyStrong
        self.contentTintColor = .labelColor
        self.translatesAutoresizingMaskIntoConstraints = false
        self.heightAnchor.constraint(equalToConstant: 30).isActive = true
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
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        Palette.drawingAppearance(for: effectiveAppearance).performAsCurrentDrawingAppearance {
            let pillRect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: pillRect, xRadius: 9, yRadius: 9)
            (isHovered || isHighlighted ? Palette.controlPillHoverFill : Palette.controlPillFill).setFill()
            path.fill()
            Palette.cardStroke.setStroke()
            path.lineWidth = 0.5
            path.stroke()
        }
        super.draw(dirtyRect)
    }
}

/// 面板内的“关于”与版本检查视图，替代阻塞式 NSAlert。
@MainActor
final class AboutPanelView: NSStackView {
    private let onOpenLink: (Int) -> Void
    private let onClose: () -> Void

    init(
        versionString: String,
        buildString: String,
        onOpenLink: @escaping (Int) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.onOpenLink = onOpenLink
        self.onClose = onClose
        super.init(frame: .zero)

        let icon = AboutBrandIconView()

        let appName = NSTextField(labelWithString: "AetherSwitch")
        appName.font = .systemFont(ofSize: 17, weight: .semibold)

        let version = NSTextField(labelWithString: L10n.format("about.version_format", versionString, buildString))
        version.font = Palette.captionMono
        version.textColor = .secondaryLabelColor

        let summary = NSTextField(wrappingLabelWithString: L10n.string("about.summary"))
        summary.font = NSFont.systemFont(ofSize: 11.5)
        summary.textColor = .secondaryLabelColor
        summary.alignment = .center

        let actionCard = SurfaceContainerStackView(
            radius: Palette.Radius.md,
            insets: NSEdgeInsets(top: 2, left: 0, bottom: 2, right: 0),
            spacing: 0
        )
        actionCard.alignment = .centerX

        let linkRows: [(String, String, String?, Int)] = [
            (L10n.string("about.website"), "globe", "aethernative.com", 0),
            (L10n.string("about.github"), "chevron.left.forwardslash.chevron.right", "bcblr1993", 1),
            (L10n.string("about.issues"), "exclamationmark.bubble", nil, 2),
            (L10n.string("about.licenses"), "doc.text", "MIT", 3)
        ]

        for (index, item) in linkRows.enumerated() {
            let row = AboutLinkRowButton(
                title: item.0,
                symbol: item.1,
                trailingHint: item.2,
                tag: item.3,
                target: self,
                action: #selector(handleLink(_:))
            )
            actionCard.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: actionCard.widthAnchor, constant: -4).isActive = true
            if index < linkRows.count - 1 {
                let divider = HairlineDividerView(horizontalInset: 0)
                actionCard.addArrangedSubview(divider)
                divider.widthAnchor.constraint(equalTo: actionCard.widthAnchor, constant: -24).isActive = true
            }
        }

        let back = AboutBackButton(title: L10n.string("about.back"), target: self, action: #selector(handleClose))

        orientation = .vertical
        alignment = .centerX
        spacing = 6
        edgeInsets = NSEdgeInsets(top: 22, left: 0, bottom: 8, right: 0)

        for child in [icon, appName, version, summary, actionCard, back] {
            addArrangedSubview(child)
        }
        setCustomSpacing(10, after: icon)
        setCustomSpacing(3, after: appName)
        setCustomSpacing(10, after: version)
        setCustomSpacing(18, after: summary)
        setCustomSpacing(14, after: actionCard)

        NSLayoutConstraint.activate([
            summary.widthAnchor.constraint(equalTo: widthAnchor, constant: -28),
            actionCard.widthAnchor.constraint(equalTo: widthAnchor),
            back.widthAnchor.constraint(equalTo: widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handleLink(_ sender: NSButton) {
        onOpenLink(sender.tag)
    }

    @objc private func handleClose() {
        onClose()
    }
}
