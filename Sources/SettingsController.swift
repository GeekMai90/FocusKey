/**
 * [INPUT]: AppEntry 的热键、NSWorkspace 图标、SettingsShell、SystemOptionsStore、ScreenKeySettingsStore，依赖 NSOpenPanel 选择应用
 * [OUTPUT]: 基于 NSHostingController + SwiftUI NavigationSplitView 的 macOS 26 Tahoe 液态玻璃四分区设置窗口（通用、快捷启动、键盘增强、按键显示）
 * [POS]: 保持与 FocusKey 菜单栏/子进程 IPC 兼容，以原生浮动液态玻璃侧边栏、浮动工具栏与 Grouped Form 呈现全部既有功能，不复制偏好状态
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import SwiftUI
import UniformTypeIdentifiers

// --- 从系统图标预缩放到实际显示像素并缓存，避免滚动时重复高质量重采样 ---
private enum ApplicationIconCache {
    private static var cache = [String: NSImage]()

    static func removeCached(_ bundleID: String) {
        cache.removeValue(forKey: bundleID)
    }

    static func icon(for bundleID: String, size: NSSize = NSSize(width: 34, height: 34)) -> NSImage? {
        if let cached = cache[bundleID] { return cached }
        let workspace = NSWorkspace.shared
        guard let url = workspace.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let source = workspace.icon(forFile: url.path)
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let px = max(Int(ceil(size.width * scale)), 68)
        let target = NSRect(x: 0, y: 0, width: px, height: px)
        var proposed = target
        let rendered: NSImage
        if let pixels = source.cgImage(forProposedRect: &proposed, context: nil, hints: nil),
           let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            ctx.interpolationQuality = .high
            ctx.draw(pixels, in: target)
            if let scaled = ctx.makeImage() {
                rendered = NSImage(cgImage: scaled, size: size)
            } else {
                rendered = NSImage(cgImage: pixels, size: size)
            }
        } else {
            rendered = source
        }
        cache[bundleID] = rendered
        return rendered
    }
}

// --- 桥接单个 AppEntry 的实时录制、冲突提示、启用与聚焦状态 ---
final class AppRowModel: ObservableObject, Identifiable {
    let app: AppEntry
    var id: String { app.id }

    @Published var label: String = ""
    @Published var recording: Bool = false
    @Published var error: String = ""
    @Published var enabled: Bool = false
    @Published var focusEnabled: Bool = false

    var supportsFocus: Bool { app.switcher.focusProfile != nil }

    init(app: AppEntry) {
        self.app = app
        self.focusEnabled = app.switcher.focusEnabled
        syncFromShortcut()
        app.shortcut.changed = { [weak self] in
            self?.syncFromShortcut()
        }
    }

    func syncFromShortcut() {
        let apply = { [weak self] in
            guard let self else { return }
            self.label = self.app.shortcut.label
            self.recording = self.app.shortcut.recording
            self.error = self.app.shortcut.error
            self.enabled = self.app.shortcut.enabled
            self.focusEnabled = self.app.switcher.focusEnabled
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    func setEnabled(_ value: Bool) {
        app.shortcut.setEnabled(value)
        if !app.shortcut.enabled {
            app.switcher.cancel()
        }
        syncFromShortcut()
    }

    func setFocusEnabled(_ value: Bool, onSave: () -> Void) {
        app.switcher.focusEnabled = value
        focusEnabled = value
        onSave()
    }

    func tryLaunch() {
        app.shortcut.stop()
        app.switcher.toggle()
    }
}

// --- 统一协调四分区导航、应用清单与各子模块生命周期 ---
final class SettingsAppStore: ObservableObject {
    @Published var selection: SettingsSection = .general
    @Published var rows: [AppRowModel]

    let system: SystemOptionsStore
    let screenKey: ScreenKeySettingsStore

    weak var hostWindow: NSWindow? {
        didSet { system.hostWindow = hostWindow }
    }

    private var apps: [AppEntry]

    init(apps: [AppEntry], parentPID: pid_t, requiresVerifiedParent: Bool) {
        self.apps = apps
        self.rows = apps.map(AppRowModel.init(app:))
        self.system = SystemOptionsStore(parentPID: parentPID, requiresVerifiedParent: requiresVerifiedParent)
        self.screenKey = ScreenKeySettingsStore()
    }

    func select(_ section: SettingsSection) {
        stopRecording()
        if selection != section {
            selection = section
        }
        refresh()
    }

    func refresh() {
        _ = system.refresh(notifyKeyboard: false)
        if selection == .screenKey {
            screenKey.refresh()
        }
    }

    func stopRecording(except bundleID: String? = nil) {
        for app in apps where app.id != bundleID {
            app.shortcut.stop()
        }
    }

    func cancelUpdate() {
        system.cancelUpdate()
    }

    func showUpdateCheck() {
        select(.general)
        system.checkForUpdates(presentIfAvailable: true)
    }

    func saveApps() {
        AppEntry.save(apps)
    }

    func addApplication() {
        stopRecording()
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "添加"
        guard panel.runModal() == .OK, let url = panel.url,
              let bundleID = Bundle(url: url)?.bundleIdentifier,
              !apps.contains(where: { $0.id == bundleID }) else { return }
        let entry = AppEntry(bundleID: bundleID, name: FileManager.default.displayName(atPath: url.path))
        apps.append(entry)
        AppEntry.save(apps)
        rows.append(AppRowModel(app: entry))
        selection = .launcher
    }

    func confirmRemove(_ row: AppRowModel) {
        stopRecording()
        let app = row.app
        let alert = NSAlert()
        alert.messageText = "从启动器移除“\(app.name)”？"
        alert.informativeText = "将清除这项快捷键和聚焦设置，应用仍保留在 Mac 上。"
        alert.addButton(withTitle: "移除").hasDestructiveAction = true
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        let handleResult: (NSApplication.ModalResponse) -> Void = { [weak self] result in
            guard let self, result == .alertFirstButtonReturn else { return }
            app.switcher.cancel()
            app.shortcut.remove()
            self.apps.removeAll { $0.id == app.id }
            self.rows.removeAll { $0.id == app.id }
            ApplicationIconCache.removeCached(app.id)
            AppEntry.save(self.apps)
        }
        if let window = hostWindow {
            alert.beginSheetModal(for: window, completionHandler: handleResult)
        } else {
            handleResult(alert.runModal())
        }
    }
}

// --- 供 FocusKey.swift 持有和调用的宿主控制器 ---
final class SettingsController: NSHostingController<SettingsRootView> {
    private let store: SettingsAppStore

    init(apps: [AppEntry], parentPID: pid_t = 0, requiresVerifiedParent: Bool = false) {
        let appStore = SettingsAppStore(apps: apps, parentPID: parentPID, requiresVerifiedParent: requiresVerifiedParent)
        self.store = appStore
        super.init(rootView: SettingsRootView(store: appStore))
        sizingOptions = []
    }

    @MainActor @preconcurrency required dynamic init?(coder: NSCoder) { nil }

    func attachWindow(_ window: NSWindow) {
        store.hostWindow = window
    }

    func refresh() {
        store.refresh()
    }

    func stopRecording() {
        store.stopRecording()
    }

    func cancelUpdate() {
        store.cancelUpdate()
    }

    @objc func showSettings() {
        store.select(.general)
    }

    func showUpdateCheck() {
        store.showUpdateCheck()
    }

    @objc func showLauncher() {
        store.select(.launcher)
    }
}

// MARK: - 主导航视图（macOS 26 Tahoe Floating Inset Sidebar + Floating Toolbar + Grouped Form）

struct SettingsRootView: View {
    @ObservedObject var store: SettingsAppStore
    @State private var searchText = ""

    private var filteredSections: [SettingsSection] {
        SettingsSection.allCases.filter { $0.matches(searchText) }
    }

    private var selectionBinding: Binding<SettingsSection?> {
        Binding(
            get: { store.selection },
            set: { newValue in
                if let section = newValue {
                    store.select(section)
                }
            }
        )
    }

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            List(selection: selectionBinding) {
                SidebarAppIdentityRow()
                    .listRowSeparator(.hidden)
                    .padding(.bottom, 6)

                ForEach(filteredSections) { section in
                    HStack(spacing: 9) {
                        SettingsSidebarIcon(symbolName: section.symbolName, tint: section.badgeColor)
                        Text(section.title)
                            .font(.body)
                            .lineLimit(1)
                    }
                    .padding(.vertical, 2)
                    .tag(section)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 216, ideal: 224, max: 256)
            .searchable(text: $searchText, placement: .sidebar, prompt: "搜索")
            .toolbar(removing: .sidebarToggle)
            .onChange(of: searchText) { _, _ in
                if let first = filteredSections.first, !filteredSections.contains(store.selection) {
                    store.select(first)
                }
            }
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(store.selection.title)
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        toolbarActions
                    }
                }
        }
        .navigationSplitViewStyle(.balanced)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch store.selection {
        case .general:
            GeneralSettingsPage(store: store.system)
        case .launcher:
            LauncherSettingsPage(store: store)
        case .keyboard:
            KeyboardSettingsPage(store: store.system)
        case .screenKey:
            ScreenKeySettingsFormView(store: store.screenKey)
        }
    }

    @ViewBuilder
    private var toolbarActions: some View {
        switch store.selection {
        case .launcher:
            Button {
                store.addApplication()
            } label: {
                Label("添加应用", systemImage: "plus")
                    .labelStyle(.titleAndIcon)
            }
            .help("添加应用到快捷启动器")

        case .general:
            if store.system.isUpdateAvailable {
                Button {
                    store.system.performUpdateAction()
                } label: {
                    Label("查看更新", systemImage: "arrow.down.circle")
                        .labelStyle(.titleAndIcon)
                }
                .help("查看可用的新版本")
            }
            Button {
                store.refresh()
            } label: {
                Label("刷新状态", systemImage: "arrow.clockwise")
            }
            .help("刷新权限、登录项与更新状态")

        case .keyboard:
            Button {
                store.system.retryKeyboardRefresh()
            } label: {
                Label("刷新状态", systemImage: "arrow.clockwise")
            }
            .help("向菜单栏进程重新同步键盘增强状态")

        case .screenKey:
            Button {
                store.screenKey.refresh()
            } label: {
                Label("刷新权限", systemImage: "arrow.clockwise")
            }
            .help("刷新输入监控授权与偏好状态")
        }
    }
}

private struct SidebarAppIdentityRow: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "FocusKey")
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Text(verbatim: "版本 \(AppVersion.current)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 快捷启动页（原生 Grouped Form + Inset List + 原生键帽录制器）

struct LauncherSettingsPage: View {
    @ObservedObject var store: SettingsAppStore

    var body: some View {
        Form {
            Section {
                if store.rows.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 26))
                            .foregroundStyle(.secondary)
                        Text("尚未配置快捷启动应用")
                            .font(.headline)
                        Text("点击右上角「添加应用」为常用软件绑定全局快捷键")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button {
                            store.addApplication()
                        } label: {
                            Label("添加应用", systemImage: "plus")
                        }
                        .adaptiveGlassButton(prominent: true)
                        .padding(.top, 2)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                } else {
                    ForEach(store.rows) { row in
                        LauncherAppRowView(
                            row: row,
                            beforeRecord: { store.stopRecording(except: row.id) },
                            onSaveFocus: { store.saveApps() },
                            onRemove: { store.confirmRemove(row) }
                        )
                    }
                }
            } header: {
                HStack {
                    Text("已配置应用")
                    Spacer()
                    if !store.rows.isEmpty {
                        Text("\(store.rows.count) 项")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("点击快捷键胶囊录制全局组合键，按 Esc 取消录制。ChatGPT、豆包与微信可单独开启呼出后自动聚焦输入框。")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

private struct LauncherAppRowView: View {
    @ObservedObject var row: AppRowModel
    let beforeRecord: () -> Void
    let onSaveFocus: () -> Void
    let onRemove: () -> Void

    private var titleDimmed: Bool {
        !row.enabled && !row.label.isEmpty
    }

    var body: some View {
        HStack(spacing: 12) {
            if let icon = ApplicationIconCache.icon(for: row.app.id) {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)
            } else {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.secondary.opacity(0.15))
                    .frame(width: 32, height: 32)
                    .overlay(
                        Image(systemName: "app")
                            .foregroundStyle(.secondary)
                    )
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(row.app.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(titleDimmed ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(row.app.name)
                if !row.error.isEmpty {
                    Text(row.error)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(row.error)
                } else if row.supportsFocus {
                    Text(row.focusEnabled ? "呼出时自动聚焦输入框" : "支持输入框自动聚焦")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 100, alignment: .leading)

            Spacer(minLength: 8)

            ShortcutCapsRepresentable(
                appName: row.app.name,
                title: row.recording ? "按下组合键…" : (row.label.isEmpty ? "录制快捷键" : row.label),
                tooltip: row.label.isEmpty ? "点击录制快捷键，按 Esc 取消" : row.label + " · 点击重新录制",
                onClick: {
                    beforeRecord()
                    row.app.shortcut.record()
                }
            )
            .frame(width: 126, height: 32)

            Group {
                if row.supportsFocus {
                    HStack(spacing: 5) {
                        Text("聚焦")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { row.focusEnabled },
                                set: { row.setFocusEnabled($0, onSave: onSaveFocus) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .accessibilityLabel(row.app.name + " 自动聚焦输入框")
                    }
                    .help("呼出时自动聚焦主聊天框，需要在通用中授权辅助功能")
                } else {
                    Color.clear
                        .frame(height: 1)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 80, alignment: .trailing)

            Toggle(
                "",
                isOn: Binding(
                    get: { row.enabled },
                    set: { row.setEnabled($0) }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(row.label.isEmpty)
            .accessibilityLabel("启用" + row.app.name)
            .help(row.label.isEmpty ? "请先录制快捷键" : "启用或暂停该应用快捷键")

            Menu {
                Button("试用呼出") {
                    row.tryLaunch()
                }
                .disabled(!(row.enabled || row.label.isEmpty))
                Divider()
                Button("从启动器移除…", role: .destructive) {
                    onRemove()
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(row.app.name + " 更多操作")
            .help("试用呼出或移除应用")
        }
        .padding(.vertical, 3)
    }
}

// --- 复用既有 Hyper/Meh 键帽绘制与录制点击交互 ---
private struct ShortcutCapsRepresentable: NSViewRepresentable {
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

private final class ShortcutCaps: NSButton {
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
