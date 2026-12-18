/**
 * [INPUT]: 应用配置、用户触发、NSWorkspace 的目标进程与前台状态
 * [OUTPUT]: ChatGPT、豆包、微信的应用清单、按目标切换与聚焦取消
 * [POS]: 一次呼出只保留一个聚焦任务，隐藏、离开或再次触发即取消
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit

enum ChatApp: String, CaseIterable {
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
    let target: ChatApp
    init(_ target: ChatApp) { self.target = target }
    private var pending: Task<Void, Never>?

    func cancel() {
        pending?.cancel()
    }

    func toggle() {
        pending?.cancel()
        let ws = NSWorkspace.shared
        if let front = ws.frontmostApplication, front.bundleIdentifier == target.rawValue {
            front.hide()
            return
        }
        guard let url = ws.urlForApplication(withBundleIdentifier: target.rawValue) else { return }
        pending = Task { @MainActor in
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            config.createsNewApplicationInstance = false
            guard let app = try? await ws.openApplication(at: url, configuration: config),
                  app.bundleIdentifier == target.rawValue else { return }
            for _ in 0..<100 {
                if Task.isCancelled { return }
                if app.isActive { break }
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
            guard !Task.isCancelled, app.isActive, AXIsProcessTrusted() else { return }
            _ = await Composer.focus(pid: app.processIdentifier, profile: target)
        }
    }
}
