/**
 * [INPUT]: 按键显示服务的短暂标签、修饰键状态与外观偏好
 * [OUTPUT]: 可拖动、非激活且跨空间显示的 Default/Minimal/Svelte 原生浮层
 * [POS]: 独占所有屏幕文本生命周期，淡出结束即清空字符和按键标签，只持久化浮层坐标
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit

final class ScreenKeyOverlay: NSObject, NSWindowDelegate {
    private struct TimedLabel {
        let value: String
        let time: TimeInterval
    }

    private let panel: ScreenKeyPanel
    private let display = ScreenKeyOverlayView(frame: .zero)
    private var fadeWork: DispatchWorkItem?
    private var generation: UInt64 = 0
    private var appearance = ScreenKeyPreferences.appearance
    private var currentLabel = ""
    private var defaultHistory = ""
    private var history = [TimedLabel]()
    private var heldKeys = [String]()
    private var modifiers = [String]()
    private var svelteFadeWork: DispatchWorkItem?

    override init() {
        panel = ScreenKeyPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 74),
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
        display.state = ScreenKeyOverlayState(visualizer: appearance.visualizer, history: defaultHistory,
                                             current: currentLabel, held: heldKeys, modifiers: modifiers)
        let size = panelSize(for: appearance.visualizer, label: currentLabel)
        if panel.frame.size != size {
            panel.setContentSize(size)
        }
        display.frame = NSRect(origin: .zero, size: size)
        display.needsDisplay = true
        if appearance.visualizer == .svelte {
            showSvelteIfNeeded()
        } else if previousVisualizer == .svelte, currentLabel.isEmpty, heldKeys.isEmpty {
            panel.orderOut(nil)
        } else if previousVisualizer != appearance.visualizer, !currentLabel.isEmpty || !defaultHistory.isEmpty {
            scheduleFade(appearance)
        } else if timingChanged, !currentLabel.isEmpty || !defaultHistory.isEmpty {
            scheduleFade(appearance)
        }
    }

    func keyDown(_ label: String, held: [String], modifiers: [String], appearance: ScreenKeyAppearance) {
        self.modifiers = modifiers
        heldKeys = held
        currentLabel = label
        configure(appearance)
        switch appearance.visualizer {
        case .default:
            let now = ProcessInfo.processInfo.systemUptime
            history.removeAll { now - $0.time > appearance.linger }
            history.append(TimedLabel(value: label, time: now))
            while history.reduce(0, { $0 + $1.value.count }) > 120 { history.removeFirst() }
            defaultHistory = history.map(\.value).joined(separator: "   ")
        case .minimal:
            defaultHistory = ""
        case .svelte:
            defaultHistory = ""
        }
        display.state = ScreenKeyOverlayState(visualizer: appearance.visualizer, history: defaultHistory,
                                             current: currentLabel, held: heldKeys, modifiers: self.modifiers)
        present()
        scheduleFade(appearance)
    }

    func keyUp(held: [String], modifiers: [String], appearance: ScreenKeyAppearance) {
        heldKeys = held
        self.modifiers = modifiers
        configure(appearance)
        display.state = ScreenKeyOverlayState(visualizer: appearance.visualizer, history: defaultHistory,
                                             current: currentLabel, held: heldKeys, modifiers: modifiers)
        if appearance.visualizer == .minimal, !held.isEmpty {
            present()
        } else if appearance.visualizer == .svelte {
            present()
            scheduleFade(appearance)
        } else if !held.isEmpty {
            present()
        } else {
            scheduleFade(appearance)
        }
    }

    func mouseClick(_ label: String, modifiers: [String], appearance: ScreenKeyAppearance) {
        keyDown(label, held: [], modifiers: modifiers, appearance: appearance)
    }

    func showSvelteIfNeeded() {
        guard appearance.visualizer == .svelte else { return }
        display.state = ScreenKeyOverlayState(visualizer: .svelte, history: "", current: currentLabel,
                                             held: heldKeys, modifiers: modifiers)
        present()
    }

    func clear() {
        generation &+= 1
        fadeWork?.cancel()
        fadeWork = nil
        svelteFadeWork?.cancel()
        svelteFadeWork = nil
        currentLabel = ""
        defaultHistory = ""
        history.removeAll(keepingCapacity: false)
        heldKeys.removeAll(keepingCapacity: false)
        modifiers.removeAll(keepingCapacity: false)
        display.state = ScreenKeyOverlayState(visualizer: appearance.visualizer, history: "", current: "",
                                             held: [], modifiers: [])
        panel.orderOut(nil)
    }

    func windowDidMove(_ notification: Notification) {
        let origin = panel.frame.origin
        UserDefaults.standard.set([origin.x, origin.y], forKey: "screenKey.position")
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
                self.currentLabel = ""
                self.display.state = ScreenKeyOverlayState(visualizer: .svelte, history: "", current: "",
                                                           held: self.heldKeys, modifiers: self.modifiers)
                self.display.needsDisplay = true
            }
            svelteFadeWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + appearance.linger + appearance.fade, execute: work)
            return
        }
        if appearance.visualizer == .minimal, !heldKeys.isEmpty { return }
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

    private func panelSize(for visualizer: ScreenKeyVisualizer, label: String) -> NSSize {
        switch visualizer {
        case .default: return NSSize(width: 420, height: max(64, appearance.fontSize + 28))
        case .minimal: return NSSize(width: max(160, min(540, CGFloat(max(label.count, 4)) * appearance.fontSize * 0.72 + 36)),
                                     height: appearance.fontSize + 30)
        case .svelte: return NSSize(width: 300, height: 110)
        }
    }

    private func placeInitially() {
        let stored = UserDefaults.standard.array(forKey: "screenKey.position") as? [CGFloat]
        let savedPoint = stored.flatMap { $0.count == 2 ? NSPoint(x: $0[0], y: $0[1]) : nil }
        let screen = savedPoint.flatMap { point in NSScreen.screens.first { $0.visibleFrame.contains(point) } }
            ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let point = savedPoint ?? NSPoint(x: visible.minX + 28, y: visible.minY + 36)
        let frame = NSRect(origin: point, size: panel.frame.size)
        panel.setFrame(clamp(frame, to: visible), display: false)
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
    let history: String
    let current: String
    let held: [String]
    let modifiers: [String]
}

private final class ScreenKeyOverlayView: NSView {
    var displayAppearance = ScreenKeyPreferences.appearance
    var state = ScreenKeyOverlayState(visualizer: .default, history: "", current: "", held: [], modifiers: [])

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let bounds = self.bounds.insetBy(dx: 1, dy: 1)
        if displayAppearance.bezelEnabled || state.visualizer == .svelte {
            let bezel = NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14)
            (state.visualizer == .svelte ? NSColor(calibratedWhite: 0.06, alpha: 0.88) : displayAppearance.bezelColor).setFill()
            bezel.fill()
        }
        switch state.visualizer {
        case .default:
            drawText(state.history, in: bounds.insetBy(dx: 16, dy: 8), size: displayAppearance.fontSize, weight: .semibold)
        case .minimal:
            drawText((state.held.isEmpty ? state.current : state.held.joined(separator: "  ")),
                     in: bounds.insetBy(dx: 14, dy: 8),
                     size: displayAppearance.fontSize, weight: .bold)
        case .svelte:
            drawText(state.current, in: NSRect(x: bounds.minX + 12, y: bounds.minY + 10,
                     width: bounds.width - 24, height: 48), size: max(20, displayAppearance.fontSize * 0.72), weight: .semibold)
            drawSvelteModifiers(in: bounds)
        }
    }

    private func drawText(_ string: String, in rect: NSRect, size: CGFloat, weight: NSFont.Weight) {
        guard !string.isEmpty else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingHead
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: displayAppearance.textColor,
            .paragraphStyle: paragraph,
            .shadow: NSShadow()
        ]
        let measured = (string as NSString).size(withAttributes: attributes)
        let frame = NSRect(x: rect.minX, y: rect.midY - measured.height / 2,
                           width: rect.width, height: max(measured.height + 4, size + 6))
        (string as NSString).draw(in: frame, withAttributes: attributes)
    }

    private func drawSvelteModifiers(in bounds: NSRect) {
        let all = ["⌃", "⌥", "⇧", "⌘"]
        let width = CGFloat(42)
        let gap = CGFloat(13)
        let total = width * CGFloat(all.count) + gap * CGFloat(all.count - 1)
        var x = bounds.midX - total / 2
        for key in all {
            let active = state.modifiers.contains(key)
            let rect = NSRect(x: x, y: bounds.maxY - 39, width: width, height: 27)
            let pill = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
            (active ? NSColor(calibratedWhite: 1, alpha: 0.9) : NSColor(calibratedWhite: 1, alpha: 0.14)).setFill()
            pill.fill()
            let color: NSColor = active ? NSColor(calibratedWhite: 0.08, alpha: 1) : displayAppearance.textColor
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 16, weight: .semibold), .foregroundColor: color]
            let size = (key as NSString).size(withAttributes: attrs)
            (key as NSString).draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attrs)
            x += width + gap
        }
    }
}
