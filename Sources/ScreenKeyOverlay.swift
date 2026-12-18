/**
 * [INPUT]: 按键显示服务的组合键标签数组、修饰键状态与外观偏好
 * [OUTPUT]: 可拖动、非激活、内容自适应紧致尺寸的 Default/Minimal/Svelte 原生浮层
 * [POS]: 独占所有屏幕文本生命周期，淡出结束即清空字符和按键标签，只持久化用户拖动后的浮层坐标
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit

final class ScreenKeyOverlay: NSObject, NSWindowDelegate {
    private let panel: ScreenKeyPanel
    private let display = ScreenKeyOverlayView(frame: .zero)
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
        panel.contentView = display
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
        placeInitially()
        configure(appearance)
    }

    func configure(_ appearance: ScreenKeyAppearance) {
        let previousVisualizer = self.appearance.visualizer
        let timingChanged = self.appearance.linger != appearance.linger || self.appearance.fade != appearance.fade
        self.appearance = appearance
        display.displayAppearance = appearance
        applyStateAndResize()
        if appearance.visualizer == .svelte {
            showSvelteIfNeeded()
        } else if previousVisualizer == .svelte, currentTokens.isEmpty {
            panel.orderOut(nil)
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
        if !isModifierOnly {
            scheduleFade(appearance)
        } else {
            scheduleFade(appearance)
        }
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
        guard appearance.visualizer == .svelte else { return }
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
        panel.orderOut(nil)
    }

    func windowDidMove(_ notification: Notification) {
        guard !isProgrammaticFrameUpdate else { return }
        let origin = panel.frame.origin
        UserDefaults.standard.set([origin.x, origin.y], forKey: "screenKey.position")
    }

    private func applyStateAndResize() {
        let state = ScreenKeyOverlayState(visualizer: appearance.visualizer, tokens: currentTokens, modifiers: currentModifiers)
        display.state = state
        let targetSize = display.preferredSize(for: state, appearance: appearance)
        if panel.frame.size != targetSize {
            resizePreservingAnchor(to: targetSize)
        }
        display.frame = NSRect(origin: .zero, size: targetSize)
        display.needsDisplay = true
    }

    private func resizePreservingAnchor(to targetSize: NSSize) {
        let oldFrame = panel.frame
        let screen = NSScreen.screens.first { $0.frame.intersects(oldFrame) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        var newOrigin = oldFrame.origin
        // 靠右放置时右对齐扩展，居中时中心扩展，靠左时左对齐扩展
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
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    private func scheduleFade(_ appearance: ScreenKeyAppearance) {
        if appearance.visualizer == .svelte {
            generation &+= 1
            let currentGeneration = generation
            svelteFadeWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.currentTokens.removeAll(keepingCapacity: false)
                self.display.state = ScreenKeyOverlayState(visualizer: .svelte, tokens: [], modifiers: self.currentModifiers)
                self.display.needsDisplay = true
            }
            svelteFadeWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + appearance.linger + appearance.fade, execute: work)
            return
        }
        generation &+= 1
        let currentGeneration = generation
        fadeWork?.cancel()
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
        let totalWidth = min(460, ceil(chipsWidth + padX * 2 + 2))
        let totalHeight = ceil(chipHeight + padY * 2 + 2)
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

    func preferredSize(for state: ScreenKeyOverlayState, appearance: ScreenKeyAppearance) -> NSSize {
        switch state.visualizer {
        case .default:
            return keycapMetrics(for: state.tokens, appearance: appearance).totalSize
        case .minimal:
            let text = joinedMinimalText(state.tokens)
            let fontSize = max(15, round(appearance.fontSize * 0.74))
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)]
            let measured = (text.isEmpty ? "⌘" : text as NSString).size(withAttributes: attrs)
            let padX = max(14, round(fontSize * 0.68))
            let padY = max(8, round(fontSize * 0.38))
            let width = max(64, min(380, ceil(measured.width + padX * 2 + 2)))
            let height = ceil(max(measured.height, fontSize * 1.2) + padY * 2 + 2)
            return NSSize(width: width, height: height)
        case .svelte:
            return NSSize(width: 212, height: 86)
        }
    }

    private func joinedMinimalText(_ tokens: [String]) -> String {
        guard !tokens.isEmpty else { return "" }
        let hasLongWord = tokens.contains { $0.count > 1 }
        return tokens.joined(separator: hasLongWord ? " " : "")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let bounds = self.bounds.insetBy(dx: 1, dy: 1)

        switch state.visualizer {
        case .default:
            let metrics = keycapMetrics(for: state.tokens, appearance: displayAppearance)
            drawBezel(in: bounds, radius: metrics.outerRadius, forceBezel: false)
            guard !state.tokens.isEmpty else { return }
            drawKeycaps(state.tokens, metrics: metrics, in: bounds)

        case .minimal:
            let radius = min(bounds.height / 2, 14)
            drawBezel(in: bounds, radius: radius, forceBezel: false)
            let text = joinedMinimalText(state.tokens)
            guard !text.isEmpty else { return }
            let fontSize = max(15, round(displayAppearance.fontSize * 0.74))
            drawCenteredText(text, in: bounds.insetBy(dx: 12, dy: 6), size: fontSize, weight: .semibold)

        case .svelte:
            drawBezel(in: bounds, radius: 14, forceBezel: true)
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

    private func drawBezel(in rect: NSRect, radius: CGFloat, forceBezel: Bool) {
        guard displayAppearance.bezelEnabled || forceBezel else { return }
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        let fill = forceBezel ? NSColor(calibratedWhite: 0.08, alpha: 0.90) : displayAppearance.bezelColor
        fill.setFill()
        path.fill()

        let rim = NSColor(calibratedWhite: 1, alpha: 0.16)
        rim.setStroke()
        path.lineWidth = 0.75
        path.stroke()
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

        let chipFill = displayAppearance.textColor.withAlphaComponent(0.11)
        let chipStroke = displayAppearance.textColor.withAlphaComponent(0.20)

        for (token, width) in zip(tokens, metrics.widths) {
            let chipRect = NSRect(x: x, y: y, width: width, height: metrics.chipHeight)
            let path = NSBezierPath(roundedRect: chipRect.insetBy(dx: 0.5, dy: 0.5),
                                    xRadius: metrics.chipRadius, yRadius: metrics.chipRadius)
            chipFill.setFill()
            path.fill()
            chipStroke.setStroke()
            path.lineWidth = 0.75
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
            (active ? NSColor(calibratedWhite: 1, alpha: 0.92) : NSColor(calibratedWhite: 1, alpha: 0.12)).setFill()
            pill.fill()
            let color: NSColor = active ? NSColor(calibratedWhite: 0.08, alpha: 1) : displayAppearance.textColor.withAlphaComponent(0.7)
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: color]
            let size = (key as NSString).size(withAttributes: attrs)
            (key as NSString).draw(at: NSPoint(x: round(rect.midX - size.width / 2), y: round(rect.midY - size.height / 2)), withAttributes: attrs)
            x += width + gap
        }
    }
}
