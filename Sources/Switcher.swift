/**
 * [INPUT]: 应用 bundle ID、用户逐项聚焦偏好与 NSWorkspace 前台状态
 * [OUTPUT]: 应用启动和隐藏，按标识暴露可选的输入框聚焦能力
 * [POS]: 仅匹配 ChatApp 且用户启用时等待激活并调用 Composer，关闭聚焦即取消待处理任务
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit

enum ChatApp: String {
    case chatGPT = "com.openai.codex"
    case doubao = "com.bot.pc.doubao"
    case weChat = "com.tencent.xinWeChat"

    var name: String {
        switch self {
        case .chatGPT: return "ChatGPT"
        case .doubao: return "豆包"
        case .weChat: return "微信"
        }
    }
}

final class Switcher {
    let bundleID: String
    let focusProfile: ChatApp?
    var focusEnabled: Bool {
        didSet { if !focusEnabled { cancel() } }
    }
    init(bundleID: String, focus: Bool) {
        self.bundleID = bundleID
        focusProfile = ChatApp(rawValue: bundleID)
        focusEnabled = focusProfile != nil && focus
    }
    private var pending: Task<Void, Never>?

    func cancel() {
        pending?.cancel()
    }

    func toggle() {
        pending?.cancel()
        let ws = NSWorkspace.shared
        if let front = ws.frontmostApplication, front.bundleIdentifier == bundleID {
            front.hide()
            return
        }
        guard let url = ws.urlForApplication(withBundleIdentifier: bundleID) else { return }
        pending = Task { @MainActor in
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.createsNewApplicationInstance = false
            guard let app = try? await ws.openApplication(at: url, configuration: config),
                  app.bundleIdentifier == bundleID, !Task.isCancelled,
                  focusEnabled, let focusProfile else { return }
            if !app.isActive {
                await waitUntilActive(app, timeoutNanoseconds: 3_000_000_000)
            }
            guard !Task.isCancelled, app.isActive, AXIsProcessTrusted() else { return }
            _ = await Composer.focus(pid: app.processIdentifier, profile: focusProfile)
        }
    }

    @MainActor
    private func waitUntilActive(_ app: NSRunningApplication, timeoutNanoseconds: UInt64) async {
        if app.isActive || Task.isCancelled { return }
        let pid = app.processIdentifier
        var observer: NSObjectProtocol?
        var timeout: Task<Void, Never>?
        var resumed = false
        var continuationBox: CheckedContinuation<Void, Never>?

        func finish() {
            guard !resumed else { return }
            resumed = true
            if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
            observer = nil
            timeout?.cancel()
            timeout = nil
            continuationBox?.resume()
            continuationBox = nil
        }

        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                continuationBox = continuation
                observer = NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification,
                    object: nil,
                    queue: .main
                ) { note in
                    let active = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    if active?.processIdentifier == pid || app.isActive {
                        MainActor.assumeIsolated { finish() }
                    }
                }
                timeout = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                    finish()
                }
                if app.isActive || Task.isCancelled { finish() }
            }
        } onCancel: {
            Task { @MainActor in finish() }
        }
    }
}
