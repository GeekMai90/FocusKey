/**
 * [INPUT]: 按键显示服务的组合键标签数组、修饰键状态、独立开关提示与外观偏好
 * [OUTPUT]: 可拖动、非激活、内容自适应紧致尺寸的 macOS 26 原生液态玻璃（NSGlassEffectView）浮层
 * [POS]: 状态提示与按键分别持有非激活面板，状态面板只接受开关值；按键浮层管理按键文本生命周期：Default/Minimal 淡出结束调用 clear() 释放全部状态并隐藏面板；Svelte 停留淡出清除按键文本并保留实时修饰键 HUD 与底板；切离 Svelte 时仅在当前无按键文本时立即调用 clear()（有文本时走淡出后再 clear()）；调用 clear()（含停用、检测到失权/安全输入、休眠或 IPC 终止性故障）时立即释放全部 token 与修饰符并隐藏面板，仅持久化用户拖动后的浮层坐标
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit

final class ScreenKeyOverlay: NSObject, NSWindowDelegate {
    var frame: NSRect { panel.frame }
    private let panel: ScreenKeyPanel
    private let display = ScreenKeyOverlayView(frame: .zero)
    private var backdropView: NSGlassEffectView?
    private var fadeWork: DispatchWorkItem?
    private var svelteFadeWork: DispatchWorkItem?
    private var generation: UInt64 = 0
    private var appearance = ScreenKeyPreferences.appearance
    private var currentTokens = [String]()
    private var currentModifiers = [String]()
    private var isModifierPreview = false
    private var isProgrammaticFrameUpdate = false

    override init() {
        panel = ScreenKeyPanel(contentRect: NSRect(x: 0, y: 0, width: 120, height: 52),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.delegate = self
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.setAccessibilityLabel("FocusKey 屏幕键显示")
        panel.alphaValue = 0
        display.displayAppearance = appearance
        placeInitially()
    }

    func configure(_ appearance: ScreenKeyAppearance) {
        let previousVisualizer = self.appearance.visualizer
        let timingChanged = self.appearance.linger != appearance.linger || self.appearance.fade != appearance.fade
        self.appearance = appearance
        display.displayAppearance = appearance
        applyStateAndResize()
        if appearance.visualizer == .svelte {
            if currentTokens.isEmpty {
                showSvelteIfNeeded()
            } else if previousVisualizer != .svelte || timingChanged {
                present()
                scheduleFade(appearance)
            }
        } else if previousVisualizer == .svelte, currentTokens.isEmpty {
            clear()
        } else if previousVisualizer != appearance.visualizer, !currentTokens.isEmpty {
            scheduleFade(appearance)
        } else if timingChanged, !currentTokens.isEmpty {
            scheduleFade(appearance)
        }
    }

    func keyDown(tokens: [String], isModifierOnly: Bool, modifiers: [String], appearance: ScreenKeyAppearance) {
        self.appearance = appearance
        currentTokens = tokens
        currentModifiers = modifiers
        isModifierPreview = isModifierOnly
        display.displayAppearance = appearance
        applyStateAndResize()
        present()
        scheduleFade(appearance)
    }

    func keyUp(hasHeldKeys: Bool, modifiers: [String], appearance: ScreenKeyAppearance) {
        self.appearance = appearance
        currentModifiers = modifiers
        display.displayAppearance = appearance
        if appearance.visualizer == .svelte {
            applyStateAndResize()
            present()
            scheduleFade(appearance)
            return
        }
        if !hasHeldKeys || !isModifierPreview {
            scheduleFade(appearance)
        }
    }

    func mouseClick(tokens: [String], modifiers: [String], appearance: ScreenKeyAppearance) {
        keyDown(tokens: tokens, isModifierOnly: false, modifiers: modifiers, appearance: appearance)
    }

    func showSvelteIfNeeded() {
        guard appearance.visualizer == .svelte, currentTokens.isEmpty else { return }
        applyStateAndResize()
        present()
    }

    func clear() {
        generation &+= 1
        fadeWork?.cancel()
        fadeWork = nil
        svelteFadeWork?.cancel()
        svelteFadeWork = nil
        currentTokens.removeAll(keepingCapacity: false)
        currentModifiers.removeAll(keepingCapacity: false)
        isModifierPreview = false
        display.state = ScreenKeyOverlayState(visualizer: appearance.visualizer, tokens: [], modifiers: [])
        display.needsDisplay = true
        panel.alphaValue = 0
        panel.orderOut(nil)
    }

    func windowDidMove(_ notification: Notification) {
        guard !isProgrammaticFrameUpdate else { return }
        let origin = panel.frame.origin
        UserDefaults.standard.set([origin.x, origin.y], forKey: "screenKey.position")
    }

    private func applyStateAndResize() {
        let state = ScreenKeyOverlayState(visualizer: appearance.visualizer, tokens: currentTokens,
                                          modifiers: currentModifiers)
        display.state = state
        let layout = display.preferredLayout(for: state, appearance: appearance)
        display.bezelRadius = layout.cornerRadius
        let targetSize = layout.size
        updateBackdrop(size: targetSize, cornerRadius: layout.cornerRadius)
        if panel.frame.size != targetSize {
            resizePreservingAnchor(to: targetSize)
        }
        display.needsDisplay = true
    }

    // --- macOS 26 原生 NSGlassEffectView 液态玻璃底板 ---
    private func updateBackdrop(size: NSSize, cornerRadius: CGFloat) {
        let wantsBackdrop = appearance.bezelEnabled || appearance.visualizer == .svelte
        let rect = NSRect(origin: .zero, size: size)

        guard wantsBackdrop else {
            if panel.contentView !== display {
                display.removeFromSuperview()
                panel.contentView = display
            }
            backdropView = nil
            display.frame = rect
            panel.hasShadow = false
            return
        }

        panel.hasShadow = true
        let tint: NSColor = appearance.visualizer == .svelte
            ? NSColor(calibratedWhite: 0.08, alpha: 0.55)
            : adjustedGlassTint(appearance.bezelColor)

        let glass: NSGlassEffectView
        if let existing = backdropView {
            glass = existing
        } else {
            display.removeFromSuperview()
            let created = NSGlassEffectView(frame: rect)
            created.style = .regular
            created.contentView = display
            backdropView = created
            panel.contentView = created
            glass = created
        }
        glass.frame = rect
        glass.cornerRadius = cornerRadius
        // 玻璃材质按前景明暗选取，避免浅色桌面让白字和键帽融入背景。
        let text = appearance.textColor.usingColorSpace(.sRGB) ?? .white
        let bright = 0.2126 * text.redComponent + 0.7152 * text.greenComponent + 0.0722 * text.blueComponent > 0.55
        glass.appearance = NSAppearance(named: bright ? .darkAqua : .aqua)
        glass.tintColor = tint
        display.frame = rect
    }

    private func adjustedGlassTint(_ color: NSColor) -> NSColor {
        let rgb = color.usingColorSpace(.deviceRGB) ?? color
        // 保留用户背景色倾向，同时克制不透明度以透出原生液态玻璃折射层次
        let glassAlpha = min(rgb.alphaComponent, 0.62)
        return NSColor(calibratedRed: rgb.redComponent, green: rgb.greenComponent, blue: rgb.blueComponent, alpha: glassAlpha)
    }

    private func resizePreservingAnchor(to targetSize: NSSize) {
        let oldFrame = panel.frame
        let screen = NSScreen.screens.first { $0.frame.intersects(oldFrame) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        var newOrigin = oldFrame.origin
        let relativeX = (oldFrame.midX - visible.minX) / max(visible.width, 1)
        if relativeX > 0.65 {
            newOrigin.x = oldFrame.maxX - targetSize.width
        } else if relativeX > 0.35 {
            newOrigin.x = round(oldFrame.midX - targetSize.width / 2)
        }
        let nextFrame = clamp(NSRect(origin: newOrigin, size: targetSize), to: visible)
        isProgrammaticFrameUpdate = true
        panel.setFrame(nextFrame, display: true)
        isProgrammaticFrameUpdate = false
    }

    private func present() {
        generation &+= 1
        fadeWork?.cancel()
        fadeWork = nil
        svelteFadeWork?.cancel()
        svelteFadeWork = nil
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    private func scheduleFade(_ appearance: ScreenKeyAppearance) {
        if appearance.visualizer == .svelte {
            generation &+= 1
            let currentGeneration = generation
            fadeWork?.cancel()
            fadeWork = nil
            svelteFadeWork?.cancel()
            svelteFadeWork = nil
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.currentTokens.removeAll(keepingCapacity: false)
                self.display.state = ScreenKeyOverlayState(visualizer: .svelte, tokens: [],
                                                           modifiers: self.currentModifiers)
                self.display.needsDisplay = true
            }
            svelteFadeWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + appearance.linger + appearance.fade, execute: work)
            return
        }
        generation &+= 1
        let currentGeneration = generation
        fadeWork?.cancel()
        fadeWork = nil
        svelteFadeWork?.cancel()
        svelteFadeWork = nil
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == currentGeneration else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = appearance.fade
                self.panel.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.clear()
            }
        }
        fadeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + appearance.linger, execute: work)
    }

    private func placeInitially() {
        let stored = UserDefaults.standard.array(forKey: "screenKey.position") as? [CGFloat]
        let savedPoint = stored.flatMap { $0.count == 2 ? NSPoint(x: $0[0], y: $0[1]) : nil }
        let screen = savedPoint.flatMap { point in NSScreen.screens.first { $0.visibleFrame.contains(point) } }
            ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let point = savedPoint ?? NSPoint(x: visible.minX + 28, y: visible.minY + 36)
        let frame = NSRect(origin: point, size: panel.frame.size)
        isProgrammaticFrameUpdate = true
        panel.setFrame(clamp(frame, to: visible), display: false)
        isProgrammaticFrameUpdate = false
    }

    private func clamp(_ frame: NSRect, to visible: NSRect) -> NSRect {
        var result = frame
        result.origin.x = min(max(result.minX, visible.minX), visible.maxX - result.width)
        result.origin.y = min(max(result.minY, visible.minY), visible.maxY - result.height)
        return result
    }
}

// 状态面板不接收按键数据，关闭时无需延长监听或保留上一次按键。
final class ScreenKeyNotice {
    static let duration: TimeInterval = 2
    private(set) var panel: NSPanel?

    func dismiss() {
        panel?.orderOut(nil)
        panel = nil
    }

    func show(enabled: Bool, near anchor: NSRect?) {
        dismiss()
        let screen = anchor.flatMap { frame in NSScreen.screens.first { $0.frame.intersects(frame) } } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        let label = NSTextField(labelWithString: enabled ? "屏幕按键显示已开启" : "屏幕按键显示已关闭")
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        label.textColor = .white
        label.sizeToFit()
        let size = NSSize(width: ceil(label.frame.width) + 60, height: 44)
        let x = anchor?.minX ?? area.minX + 28
        let y = anchor?.minY ?? area.minY + 36
        let above = y + max(96, anchor?.height ?? 0) + 10
        let origin = NSPoint(x: min(max(area.minX, x), area.maxX - size.width),
                             y: above + size.height <= area.maxY ? above : max(area.minY, y - size.height - 10))
        let window = ScreenKeyPanel(contentRect: NSRect(origin: origin, size: size),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.level = .floating
        let pill = NSView(frame: NSRect(origin: .zero, size: size))
        pill.wantsLayer = true
        pill.layer?.cornerRadius = size.height / 2
        pill.layer?.backgroundColor = NSColor(calibratedWhite: 0.10, alpha: 0.94).cgColor
        pill.layer?.borderWidth = 1
        pill.layer?.borderColor = NSColor.white.withAlphaComponent(0.23).cgColor
        let dot = NSView(frame: NSRect(x: 18, y: 17, width: 10, height: 10))
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 5
        dot.layer?.backgroundColor = (enabled ? NSColor.systemGreen : NSColor.systemOrange).cgColor
        pill.addSubview(dot)
        label.setFrameOrigin(NSPoint(x: 38, y: round((size.height - label.frame.height) / 2)))
        pill.addSubview(label)
        window.contentView = pill
        panel = window
        window.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration) { [weak self, weak window] in
            guard let window, self?.panel === window else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                window.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                if self?.panel === window { self?.dismiss() }
            }
        }
    }
}

private final class ScreenKeyPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct ScreenKeyOverlayState {
    let visualizer: ScreenKeyVisualizer
    let tokens: [String]
    let modifiers: [String]
}

private final class ScreenKeyOverlayView: NSView {
    struct LayoutSpec {
        let size: NSSize
        let cornerRadius: CGFloat
    }

    var bezelRadius: CGFloat = 0
    var displayAppearance = ScreenKeyPreferences.appearance
    var state = ScreenKeyOverlayState(visualizer: .default, tokens: [], modifiers: [])

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    private struct KeycapMetrics {
        let fontSize: CGFloat
        let chipHeight: CGFloat
        let chipRadius: CGFloat
        let gap: CGFloat
        let padX: CGFloat
        let padY: CGFloat
        let outerRadius: CGFloat
        let widths: [CGFloat]
        let totalSize: NSSize
    }

    private func keycapMetrics(for tokens: [String], appearance: ScreenKeyAppearance) -> KeycapMetrics {
        let fontSize = max(14, round(appearance.fontSize * 0.68))
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let chipHeight = ceil(fontSize * 1.48)
        let chipRadius = max(6, round(chipHeight * 0.24))
        let gap = max(5, round(fontSize * 0.26))
        let padX = max(9, round(fontSize * 0.42))
        let padY = max(7, round(fontSize * 0.34))
        let outerRadius = chipRadius + padY

        let displayTokens = tokens.isEmpty ? ["⌘"] : tokens
        let widths: [CGFloat] = displayTokens.map { token in
            let measured = (token as NSString).size(withAttributes: attrs).width
            let minWidth = token.count <= 1 ? chipHeight : chipHeight + 10
            return max(minWidth, ceil(measured + fontSize * 0.68))
        }
        let chipsWidth = widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * gap
        let totalWidth = min(460, ceil(chipsWidth + padX * 2))
        let totalHeight = ceil(chipHeight + padY * 2)
        return KeycapMetrics(
            fontSize: fontSize,
            chipHeight: chipHeight,
            chipRadius: chipRadius,
            gap: gap,
            padX: padX,
            padY: padY,
            outerRadius: outerRadius,
            widths: widths,
            totalSize: NSSize(width: totalWidth, height: totalHeight)
        )
    }

    func preferredLayout(for state: ScreenKeyOverlayState, appearance: ScreenKeyAppearance) -> LayoutSpec {
        switch state.visualizer {
        case .default:
            let metrics = keycapMetrics(for: state.tokens, appearance: appearance)
            return LayoutSpec(size: metrics.totalSize, cornerRadius: metrics.outerRadius)
        case .minimal:
            let text = joinedMinimalText(state.tokens)
            let fontSize = max(15, round(appearance.fontSize * 0.74))
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)]
            let measured = (text.isEmpty ? "⌘" : text as NSString).size(withAttributes: attrs)
            let padX = max(14, round(fontSize * 0.68))
            let padY = max(8, round(fontSize * 0.38))
            let width = max(64, min(380, ceil(measured.width + padX * 2)))
            let height = ceil(max(measured.height, fontSize * 1.2) + padY * 2)
            return LayoutSpec(size: NSSize(width: width, height: height), cornerRadius: min(height / 2, 16))
        case .svelte:
            return LayoutSpec(size: NSSize(width: 212, height: 86), cornerRadius: 16)
        }
    }

    private func joinedMinimalText(_ tokens: [String]) -> String {
        guard !tokens.isEmpty else { return "" }
        let hasLongWord = tokens.contains { $0.count > 1 }
        return tokens.joined(separator: hasLongWord ? " " : "")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let bounds = self.bounds
        if displayAppearance.bezelEnabled || state.visualizer == .svelte {
            let color = state.visualizer == .svelte ? NSColor(calibratedWhite: 0.08, alpha: 0.88) : displayAppearance.bezelColor
            color.withAlphaComponent(color.alphaComponent * 0.84).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: bezelRadius, yRadius: bezelRadius).fill()
        }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if !displayAppearance.bezelEnabled && state.visualizer != .svelte {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.8)
            shadow.shadowBlurRadius = 3
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.set()
        }
        switch state.visualizer {
        case .default:
            guard !state.tokens.isEmpty else { return }
            let metrics = keycapMetrics(for: state.tokens, appearance: displayAppearance)
            drawKeycaps(state.tokens, metrics: metrics, in: bounds)

        case .minimal:
            let text = joinedMinimalText(state.tokens)
            guard !text.isEmpty else { return }
            let fontSize = max(15, round(displayAppearance.fontSize * 0.74))
            drawCenteredText(text, in: bounds.insetBy(dx: 12, dy: 6), size: fontSize, weight: .semibold)

        case .svelte:
            let primary = state.tokens.filter { !["⌃", "⌥", "⇧", "⌘"].contains($0) }.joined(separator: " ")
            let topText = primary.isEmpty ? state.tokens.joined() : primary
            if !topText.isEmpty {
                drawCenteredText(topText, in: NSRect(x: bounds.minX + 10, y: bounds.minY + 8,
                                                     width: bounds.width - 20, height: 34),
                                 size: max(18, min(26, round(displayAppearance.fontSize * 0.65))), weight: .semibold)
            }
            drawSvelteModifiers(in: bounds)
        }
    }

    private func drawKeycaps(_ tokens: [String], metrics: KeycapMetrics, in bounds: NSRect) {
        let font = NSFont.systemFont(ofSize: metrics.fontSize, weight: .semibold)
        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: displayAppearance.textColor
        ]
        let chipsWidth = metrics.widths.reduce(0, +) + CGFloat(max(0, metrics.widths.count - 1)) * metrics.gap
        var x = round(bounds.midX - chipsWidth / 2)
        let y = round(bounds.midY - metrics.chipHeight / 2)

        let chipFill = displayAppearance.textColor.withAlphaComponent(0.16)
        let chipStroke = displayAppearance.textColor.withAlphaComponent(0.38)

        for (token, width) in zip(tokens, metrics.widths) {
            let chipRect = NSRect(x: x, y: y, width: width, height: metrics.chipHeight)
            let path = NSBezierPath(roundedRect: chipRect.insetBy(dx: 0.5, dy: 0.5),
                                    xRadius: metrics.chipRadius, yRadius: metrics.chipRadius)
            chipFill.setFill()
            path.fill()
            chipStroke.setStroke()
            path.lineWidth = 1
            path.stroke()

            let attributed = NSAttributedString(string: token, attributes: textAttrs)
            let textSize = attributed.size()
            let drawPoint = NSPoint(
                x: round(chipRect.midX - textSize.width / 2),
                y: round(chipRect.midY - textSize.height / 2)
            )
            attributed.draw(at: drawPoint)
            x += width + metrics.gap
        }
    }

    private func drawCenteredText(_ string: String, in rect: NSRect, size: CGFloat, weight: NSFont.Weight) {
        guard !string.isEmpty else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingMiddle
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: displayAppearance.textColor,
            .paragraphStyle: paragraph
        ]
        let measured = (string as NSString).size(withAttributes: attributes)
        let frame = NSRect(x: rect.minX, y: round(rect.midY - measured.height / 2),
                           width: rect.width, height: ceil(measured.height + 2))
        (string as NSString).draw(in: frame, withAttributes: attributes)
    }

    private func drawSvelteModifiers(in bounds: NSRect) {
        let all = ["⌃", "⌥", "⇧", "⌘"]
        let width: CGFloat = 38
        let height: CGFloat = 24
        let gap: CGFloat = 8
        let total = width * CGFloat(all.count) + gap * CGFloat(all.count - 1)
        var x = round(bounds.midX - total / 2)
        let y = bounds.maxY - height - 10
        for key in all {
            let active = state.modifiers.contains(key)
            let rect = NSRect(x: x, y: y, width: width, height: height)
            let pill = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
            (active ? NSColor(calibratedWhite: 1, alpha: 0.92) : NSColor(calibratedWhite: 1, alpha: 0.14)).setFill()
            pill.fill()
            let color: NSColor = active ? NSColor(calibratedWhite: 0.08, alpha: 1) : displayAppearance.textColor.withAlphaComponent(0.75)
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: color]
            let size = (key as NSString).size(withAttributes: attrs)
            (key as NSString).draw(at: NSPoint(x: round(rect.midX - size.width / 2), y: round(rect.midY - size.height / 2)), withAttributes: attrs)
            x += width + gap
        }
    }
}
