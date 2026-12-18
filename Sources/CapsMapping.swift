/**
 * [INPUT]: 系统 hidutil 的全局 UserKeyMapping 和本机映射归属标记
 * [OUTPUT]: 在 Caps Lock 增强期间提供可区分按下与松开的菜单键事件
 * [POS]: 只由 KeyboardEngine 生命周期管理，遇到其他映射时不覆盖，退出仅撤回自己的条目
 * [PROTOCOL]: 变更时更新此头部，然后检查 AGENTS.md
 */
import Foundation

enum CapsMapping {
    private static let src = "HIDKeyboardModifierMappingSrc"
    private static let dst = "HIDKeyboardModifierMappingDst"
    private static let caps = 0x700000039
    private static let menu = 0x700000065
    private static let mapping = [src: caps, dst: menu]
    static var owned: Bool {
        get { UserDefaults.standard.bool(forKey: "ownsCapsMapping") }
        set { UserDefaults.standard.set(newValue, forKey: "ownsCapsMapping") }
    }

    static func install() -> Bool {
        guard let current = read() else { return false }
        if current.contains(mapping) { return owned }
        guard current.isEmpty else { return false }
        owned = true
        UserDefaults.standard.synchronize()
        if write([mapping]), read()?.contains(mapping) == true { return true }
        restore()
        return false
    }

    static func restore() {
        guard owned, let current = read() else { return }
        if current.contains(mapping) {
            guard write(current.filter { $0 != mapping }), let after = read(), !after.contains(mapping) else { return }
        }
        owned = false
    }

    private static func read() -> [[String: Int]]? {
        guard let data = run(["--get", "UserKeyMapping"]) else { return nil }
        if String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "(null)" { return [] }
        guard let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] else { return nil }
        var result = [[String: Int]]()
        for item in values {
            guard item.count == 2, let from = item[src], let to = item[dst],
                  let a = Int(String(describing: from)), let b = Int(String(describing: to)) else { return nil }
            result.append([src:a, dst:b])
        }
        return result
    }

    private static func write(_ mappings: [[String: Int]]) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: ["UserKeyMapping": mappings]) else { return false }
        return run(["--set", String(decoding: data, as: UTF8.self)]) != nil
    }

    private static func run(_ args: [String]) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        process.arguments = ["property"] + args
        let output = Pipe()
        process.standardOutput = output
        do { try process.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : nil
    }
}
