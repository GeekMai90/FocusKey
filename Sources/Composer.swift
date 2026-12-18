/**
 * [INPUT]: ChatApp 配置、前台进程 ID、AX 窗口、微信聊天框标识与控件元数据
 * [OUTPUT]: 主输入框聚焦结果，失败时给出扫描信息
 * [POS]: 后台执行有界查找和焦点写入，只读控件描述，不读取 AXValue
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import ApplicationServices
import os

enum Composer {
    private static let queue = DispatchQueue(label: "com.geekmai.focuskey.ax", qos: .userInteractive)
    private static let frameKeys: CFArray = ["AXPosition", "AXSize"] as CFArray
    private static let weChatRankKeys: CFArray = [
        "AXIdentifier", "AXEnabled", "AXProtectedContent", "AXSubrole", "AXReadOnly", "AXPosition", "AXSize"
    ] as CFArray
    private static let chatRankKeys: CFArray = [
        "AXEnabled", "AXProtectedContent", "AXSubrole", "AXReadOnly", "AXPosition", "AXSize",
        "AXPlaceholderValue", "AXDescription", "AXTitle", "AXHelp", "AXIdentifier",
        "AXDOMIdentifier", "AXDOMClassList", "AXMultiline"
    ] as CFArray
    private static let exclude = [
        "search", "find in", "password", "token", "terminal", "rename", "monaco", "cm-content",
        "side chat", "side-chat", "搜索", "查找", "密码", "重命名", "终端", "侧边聊天", "侧聊", "密钥"
    ]
    private static let doubaoHints = [
        "发消息", "按住空格说话", "给豆包", "问豆包", "发送消息", "输入消息", "chat-input", "chat_input"
    ]
    private static let chatGPTHints = [
        "composer", "chat-input", "prompt-editor", "prompt-textarea", "ask anything", "message chatgpt",
        "work with chatgpt", "ask chatgpt", "do anything", "follow-up", "follow up", "send a message",
        "询问", "输入消息", "发送消息", "后续", "追加要求", "提问", "接下来", "想做什么", "描述任务", "追问"
    ]
    private static let leaves: Set<String> = [
        "AXStaticText", "AXImage", "AXButton", "AXLink", "AXMenu", "AXToolbar", "AXCheckBox",
        "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXMenuBar", "AXScrollBar",
        "AXSlider", "AXProgressIndicator", "AXBusyIndicator", "AXSplitter", "AXRuler", "AXDisclosureTriangle"
    ]

    private static func read(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func readMany(_ node: AXUIElement, _ keys: CFArray) -> [AnyObject]? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(node, keys, [], &values) == .success,
              let array = values as? [AnyObject] else { return nil }
        return array
    }

    private static func element(_ node: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = read(node, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func decodeFrame(_ p: AnyObject, _ s: AnyObject) -> CGRect? {
        guard CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func frame(_ node: AXUIElement) -> CGRect? {
        guard let values = readMany(node, frameKeys), values.count == 2 else { return nil }
        return decodeFrame(values[0], values[1])
    }

    private static func rank(_ node: AXUIElement, role: String, profile: ChatApp, window: CGRect) -> Int? {
        if profile == .weChat {
            guard let v = readMany(node, weChatRankKeys), v.count == 7,
                  // 微信搜索框和聊天框都可能没有占位文字，只信任聊天编辑器自身的标识。
                  v[0] as? String == "chat_input_field",
                  v[1] as? Bool != false,
                  v[2] as? Bool != true,
                  v[4] as? Bool != true else { return nil }
            let subrole = v[3] as? String
            guard subrole != "AXSecureTextField", subrole != "AXSearchField",
                  let rect = decodeFrame(v[5], v[6]), rect.width >= 100, rect.height > 4,
                  window.contains(CGPoint(x: rect.midX, y: rect.midY)) else { return nil }
            return 300
        }
        guard let v = readMany(node, chatRankKeys), v.count == 14,
              v[0] as? Bool != false,
              v[1] as? Bool != true,
              v[2] as? String != "AXSecureTextField",
              v[3] as? Bool != true,
              let rect = decodeFrame(v[4], v[5]), rect.width >= 100, rect.height > 4,
              window.contains(CGPoint(x: rect.midX, y: rect.midY)) else { return nil }
        var parts = [String]()
        parts.reserveCapacity(7)
        for index in 6...11 {
            if let text = v[index] as? String, !text.isEmpty { parts.append(text) }
        }
        let classes = (v[12] as? [String] ?? []).joined(separator: " ").lowercased()
        let evidence = (parts.joined(separator: " ").lowercased()) + " " + classes
        guard !exclude.contains(where: evidence.contains) else { return nil }
        if profile == .doubao {
            if doubaoHints.contains(where: evidence.contains) { return 200 }
            // 草稿可能覆盖占位提示，兼容分屏时较窄的聊天栏。
            guard role == "AXTextArea", rect.midY > window.midY,
                  rect.height < window.height * 0.45, rect.width >= 160 else { return nil }
            return 40
        }
        let explicit = chatGPTHints.contains(where: evidence.contains)
        let rich = classes.contains("prosemirror")
        let y = (rect.midY - window.minY) / window.height
        let multiline = role == "AXTextArea" || v[13] as? Bool == true
        // 无标签时只接受宽且靠下的多行编辑器，排除整页代码区和窄侧栏。
        guard explicit || (multiline && y > 0.38 && rect.width > window.width * 0.32 &&
              rect.height < window.height * 0.46 && (rich || y > 0.65)) else { return nil }
        return (explicit ? 100 : 0) + (rich ? 30 : 0) + (multiline ? 15 : 0)
            + (y > 0.65 ? 10 : 0) + (rect.width > window.width * 0.5 ? 10 : 0)
    }

    private static func locate(_ window: AXUIElement, bounds: CGRect, profile: ChatApp, until: UInt64,
                               isCancelled: () -> Bool, note: inout String) -> AXUIElement? {
        var stack = [AXUIElement]()
        stack.reserveCapacity(256)
        stack.append(window)
        var best: AXUIElement?
        var score = -1, count = 0, fields = 0
        while let node = stack.popLast(), count < 1800,
              DispatchTime.now().uptimeNanoseconds < until, !isCancelled() {
            count += 1
            let role = read(node, "AXRole") as? String ?? ""
            if role == "AXSheet" || role == "AXDialog" { note = "对话框打开中"; return nil }
            if profile == .weChat && role == "AXWebArea" { continue }
            // 豆包内嵌浏览器与聊天区共享窗口，跳过网页中的表单。
            if profile == .doubao, role == "AXWebArea" {
                let url = read(node, "AXURL")
                let address = (url as? URL)?.absoluteString ?? (url as? String) ?? ""
                if !address.isEmpty && !address.hasPrefix("chrome://doubao-chat/") { continue }
            }
            if role == "AXTextArea" || role == "AXTextField" {
                fields += 1
                if let value = rank(node, role: role, profile: profile, window: bounds) {
                    if value > score { best = node; score = value }
                    else if value == score { best = nil }
                }
                continue
            }
            if leaves.contains(role) { continue }
            if let children = read(node, "AXChildren") as? [AXUIElement] {
                stack.append(contentsOf: children.suffix(1800))
            }
        }
        note = score >= 0 && best == nil ? "多个输入框匹配，已跳过" : "未识别主输入框 · \(fields) 个文本框 / \(count) 个控件"
        return best
    }

    private static func runOnQueue<T>(_ body: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: body()) }
        }
    }

    static func focus(pid: pid_t, profile: ChatApp) async -> String {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let isCancelled: () -> Bool = { cancelled.withLock { $0 } }
        return await withTaskCancellationHandler {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.18)
            func active() -> Bool {
                !isCancelled() && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            }
            guard active() else { return "已取消聚焦" }
            if profile != .weChat {
                await runOnQueue {
                    if AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .attributeUnsupported {
                        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                    }
                }
            }
            let end = DispatchTime.now().uptimeNanoseconds &+ 4_000_000_000
            var note = "未获取到主窗口"
            var original: AXUIElement?
            for attempt in 0..<17 {
                if attempt > 0 { try? await Task.sleep(nanoseconds: attempt < 5 ? 85_000_000 : 260_000_000) }
                guard active() else { return "已切换应用，取消聚焦" }
                let now = DispatchTime.now().uptimeNanoseconds
                if now >= end { break }
                let probeDeadline = min(end, now &+ 400_000_000)
                let probe: (win: AXUIElement?, switched: Bool, target: AXUIElement?, note: String?) = await runOnQueue {
                    guard let win = element(app, "AXFocusedWindow"), let bounds = frame(win), !bounds.isEmpty else {
                        return (nil, false, nil, nil)
                    }
                    if let original, !CFEqual(original, win) { return (win, true, nil, nil) }
                    var localNote = note
                    let target = locate(win, bounds: bounds, profile: profile, until: probeDeadline,
                                        isCancelled: isCancelled, note: &localNote)
                    return (win, false, target, localNote)
                }
                guard let win = probe.win else { continue }
                if probe.switched { return "窗口已切换" }
                original = win
                if let localNote = probe.note { note = localNote }
                guard let target = probe.target else {
                    if note.hasPrefix("多个") || note.hasPrefix("对话框") { return note }
                    continue
                }
                func sameWindow() -> Bool { active() && element(app, "AXFocusedWindow").map { CFEqual($0, win) } == true }
                func confirmed() -> Bool { element(app, "AXFocusedUIElement").map { CFEqual($0, target) } == true }
                let preCheck: Int = await runOnQueue {
                    guard sameWindow() else { return -1 }
                    return confirmed() ? 1 : 0
                }
                if preCheck < 0 { return "已取消聚焦" }
                if preCheck > 0 { return "输入框已有焦点" }
                let writes: [(AXUIElement, String, CFTypeRef)] = [
                    (target, "AXFocused", kCFBooleanTrue as CFTypeRef),
                    (app, "AXFocusedUIElement", target as CFTypeRef)
                ]
                for (node, key, value) in writes {
                    let status: AXError? = await runOnQueue {
                        guard sameWindow() else { return nil }
                        return AXUIElementSetAttributeValue(node, key as CFString, value)
                    }
                    guard let status else { return "已取消聚焦" }
                    for _ in 0..<4 {
                        if await runOnQueue({ confirmed() }) { return "已确认输入框获得焦点" }
                        try? await Task.sleep(nanoseconds: 8_000_000)
                    }
                    note = "找到输入框，未确认焦点（\(status.rawValue)）"
                }
                // 原生微信控件可能只响应辅助功能的按下动作，限定到已确认的聊天框。
                if profile == .weChat {
                    let pressed: Bool = await runOnQueue {
                        guard sameWindow(), !confirmed(),
                              read(target, "AXIdentifier") as? String == "chat_input_field" else { return false }
                        return AXUIElementPerformAction(target, kAXPressAction as CFString) == .success
                    }
                    if pressed {
                        try? await Task.sleep(nanoseconds: 25_000_000)
                        if await runOnQueue({ confirmed() }) { return "已确认输入框获得焦点" }
                        break
                    }
                }
                if attempt >= 3 { break }
            }
            return note
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }
}
