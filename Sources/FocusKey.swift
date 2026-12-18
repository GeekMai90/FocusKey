/**
 * [INPUT]: FocusMark、用户应用清单、ChatApp 聚焦能力、KeyboardEngine、ScreenKeyDisplay、Updater、UpdateSwapper 和 SettingsController
 * [OUTPUT]: 菜单栏控制启动器与按键浮层，右键直达设置和更新；全尺寸内容透明标题栏与 unified 样式承载 SwiftUI 液态玻璃设置窗口；按需启动安全更新 helper
 * [POS]: 按键显示与按键映射由菜单栏进程分别持有；设置子进程通过共享偏好、启动参数、双向管道（含正常退出 FKB 帧）及 SIGUSR1 fail-closed 回退信号交接分区切换和屏幕键同步状态
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import Carbon
import Darwin
import OSLog

@main
struct FocusKey {
    static func main() {
        if CommandLine.arguments.contains("--update-helper") {
            exit(UpdateSwapper.runCLI(arguments: CommandLine.arguments))
        }
        let app = NSApplication.shared
        let delegate = Delegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation {
    private let settingsOnly = CommandLine.arguments.contains("--settings-window")
    private var keyboard: KeyboardEngine?
    private var apps = [AppEntry]()
    private var panel: Process?
    private var control: FileHandle?
    private var updateMenuItem: NSMenuItem?
    private var screenKeyMenuItem: NSMenuItem?
    private var screenKey: ScreenKeyDisplay?
    private var failClosedSignalSource: DispatchSourceSignal?
    var item: NSStatusItem!
    private var window: NSWindow?
    let menu = NSMenu()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let trusted = AXIsProcessTrusted()
        Logger(subsystem: "com.geekmai.focuskey", category: "Accessibility")
            .notice("Window process=\(self.settingsOnly), AX trusted=\(trusted)")
        apps = AppEntry.loadAll()
        if settingsOnly {
            FileHandle.standardInput.readabilityHandler = { [weak self] handle in
                let page = handle.availableData.last
                if page == nil { handle.readabilityHandler = nil }
                DispatchQueue.main.async {
                    guard let page else { NSApp.terminate(nil); return }
                    self?.presentWindow(settings: page == 2 || page == 3, checkUpdates: page == 3, about: page == 4)
                }
            }
            let check = CommandLine.arguments.contains("--check-updates")
            let about = CommandLine.arguments.contains("--about")
            let requestedSection = Self.parseSectionArgument()
            presentWindow(
                settings: check || CommandLine.arguments.contains("--system-options"),
                checkUpdates: check,
                about: about,
                section: requestedSection
            )
            return
        }
        keyboard = KeyboardEngine()
        keyboard?.start()
        screenKey = ScreenKeyDisplay()
        screenKey?.onStatusChange = { [weak self] in self?.refreshScreenKeyMenu() }
        screenKey?.start()
        signal(SIGUSR1, SIG_IGN)
        let signalSource = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        signalSource.setEventHandler { [weak self] in
            self?.screenKey?.failClosedFromExternalFallback()
        }
        signalSource.resume()
        failClosedSignalSource = signalSource
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = FocusMark.image
        item.button?.toolTip = "FocusKey"
        item.button?.target = self
        item.button?.action = #selector(statusClick)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        menu.delegate = self
        let settingsItem = menu.addItem(withTitle: "设置", action: #selector(openGeneralPanel), keyEquivalent: "")
        settingsItem.target = self
        settingsItem.image = nil
        let screenKeyItem = menu.addItem(withTitle: "屏幕按键显示", action: #selector(toggleScreenKey), keyEquivalent: "")
        screenKeyItem.target = self
        screenKeyItem.image = nil
        screenKeyMenuItem = screenKeyItem
        refreshScreenKeyMenu()
        let updateItem = menu.addItem(withTitle: "检查更新", action: #selector(checkUpdates), keyEquivalent: "")
        updateItem.target = self
        updateItem.image = nil
        updateMenuItem = updateItem
        menu.addItem(.separator())
        let quitItem = menu.addItem(withTitle: "退出", action: #selector(quitApp), keyEquivalent: "")
        quitItem.target = self
        quitItem.image = nil
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(refreshUpdateMenu),
            name: Updater.availableNotification, object: nil)
        Updater.startBackgroundChecks { [weak self] release in
            self?.applyUpdateMenu(release)
        }
        UpdateSwapper.writeLaunchConfirmationIfRequested()
        if let swapFailure = Updater.consumeSwapFailure() {
            DispatchQueue.main.async { [weak self] in
                self?.presentSwapFailureAlert(swapFailure)
            }
        }
        if let requestedSection = Self.parseSectionArgument() {
            openWindow(settings: requestedSection == .general, about: requestedSection == .about, section: requestedSection)
        } else if CommandLine.arguments.contains("--about") {
            openAbout()
        } else if CommandLine.arguments.contains("--system-options") {
            openGeneralPanel()
        } else if !UserDefaults.standard.bool(forKey: "introducedFocusMark") {
            show()
            UserDefaults.standard.set(true, forKey: "introducedFocusMark")
        }
    }

    private func presentSwapFailureAlert(_ reason: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "自动更新未完成"
        alert.informativeText = "\(reason)\n你可以稍后重试，或前往 GitHub 官方发布页手动下载安装。"
        alert.addButton(withTitle: "前往 GitHub 下载")
        alert.addButton(withTitle: "好").keyEquivalent = "\u{1b}"
        if alert.runModal() == .alertFirstButtonReturn {
            if !NSWorkspace.shared.open(Updater.releasesPage) {
                let fallback = NSAlert()
                fallback.messageText = "无法打开浏览器"
                fallback.informativeText = "请手动访问：\n\(Updater.releasesPage.absoluteString)"
                fallback.addButton(withTitle: "好")
                fallback.runModal()
            }
        }
    }

    @objc private func refreshUpdateMenu() {
        applyUpdateMenu(Updater.cachedRelease)
    }

    @objc private func toggleScreenKey() {
        screenKey?.toggle()
        refreshScreenKeyMenu()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem === screenKeyMenuItem {
            return ScreenKeyPreferences.hasToggleShortcut
        }
        return true
    }

    private func refreshScreenKeyMenu() {
        guard let screenKeyMenuItem else { return }
        screenKeyMenuItem.title = "屏幕按键显示"
        guard ScreenKeyPreferences.hasToggleShortcut else {
            screenKeyMenuItem.state = .off
            screenKeyMenuItem.isEnabled = false
            return
        }
        screenKeyMenuItem.isEnabled = true
        screenKeyMenuItem.state = (screenKey?.isEnabled ?? ScreenKeyPreferences.enabled) ? .on : .off
    }

    private func applyUpdateMenu(_ release: UpdateRelease?) {
        updateMenuItem?.title = "检查更新"
        if let release {
            item?.button?.toolTip = "FocusKey（有新版本 v\(release.version)）"
        } else {
            item?.button?.toolTip = "FocusKey"
        }
    }

    @objc private func statusClick() {
        guard let button = item.button else { return }
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            refreshScreenKeyMenu()
            item.menu = menu
            button.performClick(nil)
        } else {
            show()
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === self.menu {
            item.menu = nil
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { show(); return true }
    func windowDidBecomeKey(_ notification: Notification) { (window?.contentViewController as? SettingsController)?.refresh() }
    func windowDidResignKey(_ notification: Notification) { (window?.contentViewController as? SettingsController)?.stopRecording() }
    func windowWillClose(_ notification: Notification) {
        (window?.contentViewController as? SettingsController)?.cancelUpdate()
        apps.forEach { $0.shortcut.stop() }
        window = nil
        if settingsOnly {
            ScreenKeySyncWriter.notifyGracefulClose()
            NSApp.terminate(nil)
        }
    }

    private func resolveParentPID() -> pid_t {
        guard let index = CommandLine.arguments.firstIndex(of: "--parent-pid"),
              index + 1 < CommandLine.arguments.count,
              let pid = pid_t(CommandLine.arguments[index + 1]),
              ProcessIdentity.verifyParentMenuBarProcess(claimedParentPID: pid) else {
            return 0
        }
        return pid
    }

    private func makeWindow() -> NSWindow {
        let controller = SettingsController(
            apps: apps,
            parentPID: settingsOnly ? resolveParentPID() : 0,
            requiresVerifiedParent: settingsOnly
        )
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.title = "FocusKey"
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.toolbarStyle = .unified
        window.minSize = NSSize(width: 740, height: 520)
        window.setContentSize(NSSize(width: 830, height: 600))
        controller.attachWindow(window)
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()
        return window
    }

    func applicationWillTerminate(_ notification: Notification) {
        if settingsOnly {
            ScreenKeySyncWriter.notifyGracefulClose()
        }
        failClosedSignalSource?.cancel()
        failClosedSignalSource = nil
        Updater.stopBackgroundChecks()
        screenKey?.stop()
        keyboard?.stop()
        try? control?.close()
    }

    // --- 设置窗口只在用户打开期间占用图形资源 ---
    @objc func show() { openWindow(settings: false) }
    @objc private func openGeneralPanel() { openWindow(settings: true) }
    @objc private func openAbout() { openWindow(settings: false, about: true) }
    @objc private func checkUpdates() { openWindow(settings: true, checkUpdates: true) }

    private static func parseSectionArgument() -> SettingsSection? {
        guard let index = CommandLine.arguments.firstIndex(of: "--section"),
              index + 1 < CommandLine.arguments.count else { return nil }
        return SettingsSection(rawValue: CommandLine.arguments[index + 1])
    }

    private func openWindow(settings: Bool, checkUpdates: Bool = false, about: Bool = false, section: SettingsSection? = nil) {
        if settingsOnly { presentWindow(settings: settings, checkUpdates: checkUpdates, about: about, section: section); return }
        if let panel {
            let code: UInt8 = about ? 4 : (checkUpdates ? 3 : (settings ? 2 : 1))
            if panel.isRunning { try? control?.write(contentsOf: Data([code])) }
            return
        }
        guard let executable = Bundle.main.executableURL else { return }
        let child = Process()
        child.executableURL = executable
        child.arguments = [
            "--settings-window",
            "--parent-pid", String(ProcessInfo.processInfo.processIdentifier),
            "--screen-key-ipc"
        ]
        if let section {
            child.arguments?.append(contentsOf: ["--section", section.rawValue])
        } else if about {
            child.arguments?.append("--about")
        } else {
            if settings || checkUpdates { child.arguments?.append("--system-options") }
            if checkUpdates { child.arguments?.append("--check-updates") }
        }
        let pipe = Pipe()
        let syncPipe = Pipe()
        child.standardInput = pipe
        child.standardOutput = syncPipe
        child.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.resumeShortcuts() }
        }
        // 在设置期间由同一可执行文件负责录制和响应快捷键，避免重复注册。
        apps.forEach { $0.shortcut.detach() }
        panel = child
        control = pipe.fileHandleForWriting
        do {
            try child.run()
            try? syncPipe.fileHandleForWriting.close()
            screenKey?.attachSettingsChannel(syncPipe.fileHandleForReading)
        } catch {
            try? syncPipe.fileHandleForWriting.close()
            try? syncPipe.fileHandleForReading.close()
            child.terminationHandler = nil
            resumeShortcuts()
            NSAlert(error: error).runModal()
        }
    }

    private func resumeShortcuts() {
        control = nil
        panel = nil
        screenKey?.detachSettingsChannel()
        apps = AppEntry.loadAll()
        keyboard?.reload(forceMapping: false)
        screenKey?.reload()
    }

    private func presentWindow(settings: Bool, checkUpdates: Bool = false, about: Bool = false, section: SettingsSection? = nil) {
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        if let controller = window.contentViewController as? SettingsController {
            if let section {
                controller.showSection(section)
            } else if about {
                controller.showAbout()
            } else if checkUpdates {
                controller.showUpdateCheck()
            } else if settings {
                controller.showSettings()
            } else {
                controller.showLauncher()
            }
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
}

struct AppEntry: Identifiable {
    let id: String
    let name: String
    let shortcut: Shortcut
    let switcher: Switcher

    init(bundleID: String, name: String, focus: Bool = false) {
        id = bundleID
        self.name = name
        switcher = Switcher(bundleID: bundleID, focus: focus)
        shortcut = Shortcut(id: bundleID)
        shortcut.trigger = { [weak switcher] in switcher?.toggle() }
    }

    static func loadAll() -> [AppEntry] {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "applications") == nil { migrate(defaults) }
        var seen = Set<String>()
        return (defaults.array(forKey: "applications") as? [[String: Any]] ?? []).compactMap { item in
            guard let id = item["id"] as? String, let name = item["name"] as? String,
                  seen.insert(id).inserted else { return nil }
            return AppEntry(bundleID: id, name: name, focus: item["focus"] as? Bool ?? false)
        }
    }

    static func save(_ apps: [AppEntry]) {
        let values: [[String: Any]] = apps.map { ["id": $0.id, "name": $0.name, "focus": $0.switcher.focusEnabled] }
        UserDefaults.standard.set(values, forKey: "applications")
    }

    // --- 仅升级时补齐旧版隐含的三行。空数组也是用户的有效选择。 ---
    private static func migrate(_ defaults: UserDefaults) {
        let old = defaults.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
        var items: [[String: Any]] = []
        if old["introducedFocusMark"] != nil || old["binding"] != nil || old["customApplications"] != nil ||
            old.keys.contains(where: { $0.hasPrefix("shortcut.") }) {
            let legacy: [(ChatApp, Int, String)] = [(.chatGPT,kVK_ANSI_J,"⌃⌥⌘J"),(.doubao,kVK_ANSI_G,"⌃⌥⌘G"),(.weChat,kVK_ANSI_W,"⌃⌥⌘W")]
            for (app, key, label) in legacy {
                let storage = "shortcut." + app.rawValue
                if old[storage] == nil {
                    let binding = app == .chatGPT ? old["binding"] : nil
                    defaults.set(binding ?? ["key":key, "mods":controlKey | optionKey | cmdKey, "label":label], forKey:storage)
                }
                items.append(["id":app.rawValue, "name":app.name, "focus":true])
            }
            items += old["customApplications"] as? [[String: Any]] ?? []
        }
        defaults.set(items, forKey: "applications")
    }
}
