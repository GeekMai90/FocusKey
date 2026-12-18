/**
 * [INPUT]: SwiftUI/AppKit 原生组件、macOS 26 Liquid Glass API、SettingsSection 定义与辅助功能外观设置
 * [OUTPUT]: 五分区枚举（含彩色连续圆角图标与搜索关键词）、共享 Hyper/Meh 键帽录制控件、原生玻璃按钮/容器兼容封装与分组设置行辅助视图
 * [POS]: 统一 FocusKey 设置窗口的 macOS 26 Tahoe 视觉规范，并在 macOS 14/15 自动降级为原生系统控件外观
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case general
    case launcher
    case keyboard
    case screenKey
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "通用"
        case .launcher: return "快捷启动"
        case .keyboard: return "按键映射"
        case .screenKey: return "按键显示"
        case .about: return "关于"
        }
    }

    var subtitle: String {
        switch self {
        case .general: return "管理开机启动与系统权限"
        case .launcher: return "为常用应用绑定全局快捷键，部分聊天应用支持自动聚焦输入框"
        case .keyboard: return "配置 Caps Lock、右 Option 修饰键与 Vim 方向导航"
        case .screenKey: return "在屏幕浮层短暂显示按下的组合键与点击，纯内存运行不记录输入"
        case .about: return "版本信息、项目说明与软件更新"
        }
    }

    var symbolName: String {
        switch self {
        case .general: return "gearshape.fill"
        case .launcher: return "square.grid.2x2.fill"
        case .keyboard: return "keyboard.fill"
        case .screenKey: return "command"
        case .about: return "info.circle.fill"
        }
    }

    var badgeColor: Color {
        switch self {
        case .general: return Color(.systemGray)
        case .launcher: return Color(.systemBlue)
        case .keyboard: return Color(.systemIndigo)
        case .screenKey: return Color(.systemTeal)
        case .about: return Color(.systemGray)
        }
    }

    var searchKeywords: [String] {
        switch self {
        case .general:
            return ["通用", "开机", "启动", "登录", "权限", "辅助功能", "输入监控", "隐私", "general", "login", "accessibility", "privacy"]
        case .launcher:
            return ["快捷启动", "应用", "热键", "快捷键", "聚焦", "输入框", "添加应用", "ChatGPT", "豆包", "微信", "launcher", "shortcut", "focus"]
        case .keyboard:
            return ["按键映射", "键盘增强", "改键", "Caps Lock", "Hyper", "Meh", "Esc", "Option", "Vim", "方向键", "修饰键", "keyboard", "navigation", "remap"]
        case .screenKey:
            return ["按键显示", "屏幕", "浮层", "输入监控", "鼠标点击", "字体", "颜色", "停留", "淡出", "样式", "Default", "Minimal", "Svelte", "screen", "overlay"]
        case .about:
            return ["关于", "版本", "构建", "更新", "软件更新", "开源", "协议", "GitHub", "MIT", "FocusKey", "about", "version", "update", "license", "release"]
        }
    }

    func matches(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if title.localizedCaseInsensitiveContains(trimmed) { return true }
        return searchKeywords.contains { $0.localizedCaseInsensitiveContains(trimmed) }
    }
}

// --- macOS System Settings 风格彩色连续圆角图标徽章 ---
struct SettingsSidebarIcon: View {
    let symbolName: String
    let tint: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(tint.gradient)
            Image(systemName: symbolName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }
}

// --- 分组表单行内的双行语义标题 ---
struct SettingsRowLabel: View {
    let title: String
    let subtitle: String?
    var icon: String? = nil
    var iconTint: Color = .secondary

    var body: some View {
        HStack(spacing: 10) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(iconTint)
                    .frame(width: 20, alignment: .center)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

// --- 权限状态语义指示 ---
struct StatusBadgeView: View {
    let text: String
    let color: Color
    var showsDot: Bool = true

    var body: some View {
        HStack(spacing: 5) {
            if showsDot {
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.callout)
                .foregroundStyle(color)
        }
    }
}

// --- macOS 26 原生 Liquid Glass 按钮样式封装，旧版系统平滑回退原生样式 ---
extension View {
    @ViewBuilder
    func adaptiveGlassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
            } else {
                self.buttonStyle(.glass)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
            } else {
                self.buttonStyle(.bordered)
            }
        }
    }
}

// --- macOS 26 原生 GlassEffectContainer 分组封装，用于协调邻近玻璃控件 ---
struct AdaptiveGlassGroup<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    init(spacing: CGFloat = 8, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                HStack(spacing: spacing) {
                    content()
                }
            }
        } else {
            HStack(spacing: spacing) {
                content()
            }
        }
    }
}

// --- 共享 Hyper/Meh 键帽绘制与录制点击交互（供快捷启动与按键显示全局热键复用） ---
struct ShortcutCapsRepresentable: NSViewRepresentable {
    let appName: String
    let title: String
    let tooltip: String
    let onClick: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onClick: onClick)
    }

    func makeNSView(context: Context) -> ShortcutCaps {
        let button = ShortcutCaps(frame: NSRect(x: 0, y: 0, width: 126, height: 32))
        button.isBordered = false
        button.target = context.coordinator
        button.action = #selector(Coordinator.clicked)
        return button
    }

    func updateNSView(_ button: ShortcutCaps, context: Context) {
        context.coordinator.onClick = onClick
        if button.title != title {
            button.title = title
            button.needsDisplay = true
        }
        button.toolTip = tooltip
        button.setAccessibilityLabel(appName + " 快捷键 " + title)
    }

    final class Coordinator: NSObject {
        var onClick: () -> Void
        init(onClick: @escaping () -> Void) { self.onClick = onClick }
        @objc func clicked() { onClick() }
    }
}

final class ShortcutCaps: NSButton {
    override func draw(_ dirtyRect: NSRect) {
        let recording = title.hasPrefix("按下")
        let prompt = recording || title == "录制快捷键"
        let parts: [String]
        if prompt { parts = [title] }
        else if title.hasPrefix("⌃⌥⇧⌘") { parts = ["Hyper", String(title.dropFirst(4))] }
        else if title.hasPrefix("⌃⌥⇧") { parts = ["Meh", String(title.dropFirst(3))] }
        else { parts = title.map(String.init) }
        let widths: [CGFloat] = parts.map { prompt ? 120 : ($0 == "Hyper" ? 54 : ($0 == "Meh" ? 42 : 22)) }
        var x = round((bounds.width - widths.reduce(0, +) - CGFloat(parts.count - 1) * 3) / 2)
        let ink = recording ? NSColor.controlAccentColor : NSColor.labelColor
        let font = NSFont.systemFont(ofSize: prompt ? 12 : 13, weight: .medium)
        let fill = ink.withAlphaComponent(isHighlighted || recording ? 0.14 : 0.065)
        let stroke = ink.withAlphaComponent(0.14)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
        for (part, width) in zip(parts, widths) {
            let rect = NSRect(x: x, y: 3, width: width, height: 25)
            x += width + 3
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
            fill.setFill()
            path.fill()
            stroke.setStroke()
            path.lineWidth = 0.6
            path.stroke()
            let text = NSAttributedString(string: part, attributes: attrs)
            let size = text.size()
            text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
        }
    }
}
