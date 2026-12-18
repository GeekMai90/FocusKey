/**
 * [INPUT]: ChatApp 配置、前台进程 ID、AX 窗口、微信聊天框标识与控件元数据
 * [OUTPUT]: 主输入框聚焦结果，失败时给出扫描信息
 * [POS]: 后台执行有界查找和焦点写入，只读控件描述，不读取 AXValue
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import AppKit
import ApplicationServices

enum Composer {
    private static func read(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func element(_ node: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = read(node,key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func frame(_ node: AXUIElement) -> CGRect? {
        guard let p = read(node,"AXPosition"), let s = read(node,"AXSize"),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue,.cgPoint,&origin),
              AXValueGetValue(s as! AXValue,.cgSize,&size) else { return nil }
        return CGRect(origin:origin,size:size)
    }

    private static func rank(_ node: AXUIElement, role: String, profile: ChatApp, window: CGRect) -> Int? {
        guard read(node,"AXEnabled") as? Bool != false,
              read(node,"AXProtectedContent") as? Bool != true,
              read(node,"AXSubrole") as? String != "AXSecureTextField",
              read(node,"AXReadOnly") as? Bool != true,
              let rect = frame(node), rect.width >= 100, rect.height > 4,
              window.contains(CGPoint(x:rect.midX,y:rect.midY)) else { return nil }
        if profile == .weChat {
            // 微信搜索框和聊天框都可能没有占位文字，只信任聊天编辑器自身的标识。
            guard read(node, "AXSubrole") as? String != "AXSearchField",
                  read(node, "AXIdentifier") as? String == "chat_input_field" else { return nil }
            return 300
        }
        let labels = ["AXPlaceholderValue","AXDescription","AXTitle","AXHelp","AXIdentifier","AXDOMIdentifier"]
            .compactMap { read(node,$0) as? String }.joined(separator:" ").lowercased()
        let classes = (read(node,"AXDOMClassList") as? [String] ?? []).joined(separator:" ").lowercased()
        let evidence = labels + " " + classes
        let exclude = ["search","find in","password","token","terminal","rename","monaco","cm-content",
                       "side chat","side-chat","搜索","查找","密码","重命名","终端","侧边聊天","侧聊","密钥"]
        guard !exclude.contains(where:evidence.contains) else { return nil }
        if profile == .doubao {
            let hints = ["发消息", "按住空格说话", "给豆包", "问豆包", "发送消息", "输入消息", "chat-input", "chat_input"]
            if hints.contains(where: evidence.contains) { return 200 }
            // 草稿可能覆盖占位提示，兼容分屏时较窄的聊天栏。
            guard role == "AXTextArea", rect.midY > window.midY,
                  rect.height < window.height * 0.45, rect.width >= 160 else { return nil }
            return 40
        }
        let hints = ["composer","chat-input","prompt-editor","prompt-textarea","ask anything","message chatgpt",
                     "work with chatgpt","ask chatgpt","do anything","follow-up","follow up","send a message",
                     "询问","输入消息","发送消息","后续","追加要求","提问","接下来","想做什么","描述任务","追问"]
        let explicit = hints.contains(where:evidence.contains)
        let rich = classes.contains("prosemirror")
        let y = (rect.midY - window.minY) / window.height
        let multiline = role == "AXTextArea" || read(node,"AXMultiline") as? Bool == true
        // 无标签时只接受宽且靠下的多行编辑器，排除整页代码区和窄侧栏。
        guard explicit || (multiline && y > 0.38 && rect.width > window.width * 0.32 &&
              rect.height < window.height * 0.46 && (rich || y > 0.65)) else { return nil }
        return (explicit ? 100 : 0) + (rich ? 30 : 0) + (multiline ? 15 : 0)
            + (y > 0.65 ? 10 : 0) + (rect.width > window.width * 0.5 ? 10 : 0)
    }

    private static func locate(_ window: AXUIElement, bounds: CGRect, profile: ChatApp, until: Date,
                               note: inout String) -> AXUIElement? {
        var stack = [window]
        var best: AXUIElement?
        var score = -1, count = 0, fields = 0
        let leaves = ["AXStaticText","AXImage","AXButton","AXLink","AXMenu","AXToolbar","AXCheckBox"]
        while let node = stack.popLast(), count < 1800, Date() < until, !Task.isCancelled {
            count += 1
            let role = read(node,"AXRole") as? String ?? ""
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
                if let value = rank(node,role:role,profile:profile,window:bounds) {
                    if value > score { best = node; score = value }
                    else if value == score { best = nil }
                }
                continue
            }
            if leaves.contains(role) { continue }
            if let children = read(node,"AXChildren") as? [AXUIElement] {
                stack.append(contentsOf:children.suffix(1800))
            }
        }
        note = score >= 0 && best == nil ? "多个输入框匹配，已跳过" : "未识别主输入框 · \(fields) 个文本框 / \(count) 个控件"
        return best
    }

    static func focus(pid: pid_t, profile: ChatApp) async -> String {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.18)
        func active() -> Bool {
            !Task.isCancelled && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }
        guard active() else { return "已取消聚焦" }
        if profile != .weChat, AXUIElementSetAttributeValue(app,"AXManualAccessibility" as CFString,kCFBooleanTrue) == .attributeUnsupported {
            AXUIElementSetAttributeValue(app,"AXEnhancedUserInterface" as CFString,kCFBooleanTrue)
        }
        let end = Date().addingTimeInterval(4)
        var note = "未获取到主窗口"
        var original: AXUIElement?
        for attempt in 0..<17 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: attempt < 5 ? 85_000_000 : 260_000_000) }
            guard active() else { return "已切换应用，取消聚焦" }
            if Date() >= end { break }
            guard let win = element(app,"AXFocusedWindow"), let bounds = frame(win), !bounds.isEmpty else { continue }
            if let original, !CFEqual(original,win) { return "窗口已切换" }
            original = win
            guard let target = locate(win,bounds:bounds,profile:profile,until:min(end,Date().addingTimeInterval(0.4)),note:&note) else {
                if note.hasPrefix("多个") || note.hasPrefix("对话框") { return note }
                continue
            }
            func sameWindow() -> Bool { active() && element(app,"AXFocusedWindow").map { CFEqual($0,win) } == true }
            func confirmed() -> Bool { element(app,"AXFocusedUIElement").map { CFEqual($0,target) } == true }
            guard sameWindow() else { return "已取消聚焦" }
            if confirmed() { return "输入框已有焦点" }
            for (node,key,value) in [(target,"AXFocused",kCFBooleanTrue as CFTypeRef),(app,"AXFocusedUIElement",target as CFTypeRef)] {
                guard sameWindow() else { return "已取消聚焦" }
                let status = AXUIElementSetAttributeValue(node,key as CFString,value)
                for _ in 0..<4 {
                    if confirmed() { return "已确认输入框获得焦点" }
                    try? await Task.sleep(nanoseconds: 8_000_000)
                }
                note = "找到输入框，未确认焦点（\(status.rawValue)）"
            }
            // 原生微信控件可能只响应辅助功能的按下动作，限定到已确认的聊天框。
            if profile == .weChat, sameWindow(), !confirmed(),
               read(target, "AXIdentifier") as? String == "chat_input_field",
               AXUIElementPerformAction(target, kAXPressAction as CFString) == .success {
                try? await Task.sleep(nanoseconds: 25_000_000)
                if confirmed() { return "已确认输入框获得焦点" }
                break
            }
            if attempt >= 3 { break }
        }
        return note
    }
}
