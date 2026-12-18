/**
 * [INPUT]: FocusMark、ChatApp 和 SettingsController
 * [OUTPUT]: 常驻菜单栏与热键，按需装配含系统选项的应用列表
 * [POS]: 菜单栏进程与临时设置进程互斥持有热键，设置关闭后系统回收界面缓存
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit

@main
struct FocusKey {
    static func main() {
        let app = NSApplication.shared
        let delegate = Delegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let settingsOnly = CommandLine.arguments.contains("--settings-window")
    private var apps = [AppEntry]()
    private var panel: Process?
    private var control: FileHandle?
    var item: NSStatusItem!
    private var window: NSWindow?
    let menu = NSMenu()

    func applicationDidFinishLaunching(_ notification: Notification) {
        apps = ChatApp.allCases.map(AppEntry.init)
        if settingsOnly {
            FileHandle.standardInput.readabilityHandler = { [weak self] handle in
                let closed = handle.availableData.isEmpty
                if closed { handle.readabilityHandler = nil }
                DispatchQueue.main.async {
                    if closed { NSApp.terminate(nil) } else { self?.presentWindow() }
                }
            }
            presentWindow()
            return
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = FocusMark.image
        item.button?.toolTip = "FocusKey"
        item.button?.target = self
        item.button?.action = #selector(statusClick)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        menu.addItem(withTitle:"FocusKey 设置…",action:#selector(show),keyEquivalent:",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle:"退出 FocusKey",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        if !AXIsProcessTrusted() || !UserDefaults.standard.bool(forKey: "introducedFocusMark") {
            show()
            UserDefaults.standard.set(true, forKey: "introducedFocusMark")
        }
    }

    @objc private func statusClick() {
        guard let button = item.button else { return }
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
        } else {
            show()
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { show(); return true }
    func windowDidBecomeKey(_ notification: Notification) { (window?.contentViewController as? SettingsController)?.refresh() }
    func windowDidResignKey(_ notification: Notification) { apps.forEach { $0.shortcut.stop() } }
    func windowWillClose(_ notification: Notification) {
        apps.forEach { $0.shortcut.stop() }
        window = nil
        if settingsOnly { NSApp.terminate(nil) }
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentViewController:SettingsController(apps: apps))
        window.styleMask = [.titled,.closable,.miniaturizable]
        window.title = "FocusKey"
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }

    func applicationWillTerminate(_ notification: Notification) {
        try? control?.close()
        if settingsOnly { UserDefaults.standard.synchronize() }
    }

    // --- 设置窗口只在用户打开期间占用图形资源 ---
    @objc func show() {
        if settingsOnly { presentWindow(); return }
        if let panel {
            if panel.isRunning { try? control?.write(contentsOf: Data([1])) }
            return
        }
        guard let executable = Bundle.main.executableURL else { return }
        let child = Process()
        child.executableURL = executable
        child.arguments = ["--settings-window"]
        let pipe = Pipe()
        child.standardInput = pipe
        child.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.resumeShortcuts() }
        }
        // 在设置期间由同一可执行文件负责录制和响应快捷键，避免重复注册。
        apps.forEach { $0.shortcut.detach() }
        panel = child
        control = pipe.fileHandleForWriting
        do {
            try child.run()
        } catch {
            child.terminationHandler = nil
            resumeShortcuts()
            NSAlert(error: error).runModal()
        }
    }

    private func resumeShortcuts() {
        control = nil
        panel = nil
        UserDefaults.standard.synchronize()
        apps = ChatApp.allCases.map(AppEntry.init)
    }

    private func presentWindow() {
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.activate(ignoringOtherApps:true)
        (window.contentViewController as? SettingsController)?.refresh()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
}

struct AppEntry: Identifiable {
    let id: String
    let name: String
    let shortcut: Shortcut
    let switcher: Switcher

    init(_ target: ChatApp) {
        id = target.rawValue
        name = target.name
        switcher = Switcher(target)
        shortcut = Shortcut(target)
        shortcut.trigger = { [weak switcher] in switcher?.toggle() }
    }
}
