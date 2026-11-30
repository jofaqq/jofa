import AppKit

/// 快捷键的集中管理：菜单项的默认快捷键 + 用户自定义覆盖（存在 UserDefaults）。
/// 另外管理几个不在菜单里、只在文件列表中生效的按键（重命名、空格预览等）。
final class ShortcutStore {
    static let shared = ShortcutStore()
    static let didChange = Notification.Name("ShortcutStoreDidChange")

    struct Binding: Codable, Equatable {
        var key: String
        var mods: UInt

        static let none = Binding(key: "", flags: [])
        static let mask: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

        init(key: String, flags: NSEvent.ModifierFlags) {
            self.key = key
            self.mods = key.isEmpty ? 0 : flags.intersection(Self.mask).rawValue
        }

        var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: mods) }
        var isEmpty: Bool { key.isEmpty }

        private static let unshifted: [String: String] = [
            "{": "[", "}": "]", "<": ",", ">": ".", "?": "/", ":": ";", "\"": "'", "|": "\\",
            "~": "`", "_": "-", "+": "=", "!": "1", "@": "2", "#": "3", "$": "4", "%": "5",
            "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        ]

        static func from(_ event: NSEvent) -> Binding {
            var key = (event.charactersIgnoringModifiers ?? "").lowercased()
            if key == "\u{7F}" { key = "\u{8}" }   // 退格键，与菜单约定一致
            if key == "\u{3}" { key = "\r" }       // 小键盘回车
            if let base = Self.unshifted[key] { key = base }   // ⇧ + 符号键统一记成键本身
            return Binding(key: key, flags: event.modifierFlags)
        }

        /// 菜单快捷键必须带 ⌘/⌃/⌥，或是功能键，否则会抢走文本框里的普通输入
        var isValidForMenu: Bool {
            if isEmpty { return true }
            if !flags.intersection([.command, .control, .option]).isEmpty { return true }
            let code = key.unicodeScalars.first?.value ?? 0
            return (0xF704...0xF70F).contains(code)
        }
    }

    struct Entry {
        let id: String
        let group: String
        let title: String
        let isLocal: Bool
        let defaultBinding: Binding
    }

    /// 不在菜单里的按键（只在文件列表获得焦点时生效）
    static let localCommands: [(id: String, title: String, binding: Binding)] = [
        ("local.rename", "重命名", Binding(key: "\r", flags: [])),
        ("local.preview", "快速查看", Binding(key: " ", flags: [])),
        ("local.switchPane", "切换活动窗格", Binding(key: "\t", flags: [])),
        ("local.exitSearch", "退出搜索", Binding(key: "\u{1b}", flags: [])),
    ]

    private(set) var entries: [Entry] = []
    private var menuItems: [String: NSMenuItem] = [:]
    private var overrides: [String: Binding]
    private static let defaultsKey = "shortcutOverrides.v1"

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([String: Binding].self, from: data) {
            overrides = decoded
        } else {
            overrides = [:]
        }
    }

    // MARK: - 安装到菜单

    /// 登记主菜单里所有命令的默认快捷键，并套用用户的自定义设置。只在启动时调用一次。
    func install(on main: NSMenu) {
        entries = []
        menuItems = [:]
        for top in main.items {
            guard let sub = top.submenu else { continue }
            walk(sub, group: sub.title, prefix: "")
        }
        for local in Self.localCommands {
            entries.append(Entry(id: local.id, group: "文件列表（获得焦点时）", title: local.title,
                                 isLocal: true, defaultBinding: local.binding))
        }
        applyToMenus()
    }

    private func walk(_ menu: NSMenu, group: String, prefix: String) {
        for item in menu.items where !item.isSeparatorItem {
            if let sub = item.submenu {
                walk(sub, group: group, prefix: prefix + item.title + " ▸ ")
                continue
            }
            guard item.action != nil, !ShortcutFormatter.isSystemItem(item) else { continue }
            let title = prefix + item.title
            let id = group + "/" + title
            let binding = Binding(key: item.keyEquivalent, flags: item.keyEquivalentModifierMask)
            menuItems[id] = item
            entries.append(Entry(id: id, group: group, title: title, isLocal: false, defaultBinding: binding))
        }
    }

    private func applyToMenus() {
        for (id, item) in menuItems {
            let binding = self.binding(for: id)
            item.keyEquivalent = binding.key
            item.keyEquivalentModifierMask = binding.flags
        }
    }

    // MARK: - 查询

    func entry(_ id: String) -> Entry? { entries.first { $0.id == id } }

    func binding(for id: String) -> Binding {
        overrides[id] ?? entry(id)?.defaultBinding ?? Self.localCommands.first { $0.id == id }?.binding ?? .none
    }

    func isCustomized(_ id: String) -> Bool { overrides[id] != nil }
    var hasAnyCustomization: Bool { !overrides.isEmpty }

    func matches(_ id: String, event: NSEvent) -> Bool {
        let binding = binding(for: id)
        return !binding.isEmpty && binding == Binding.from(event)
    }

    /// 已经在使用该组合键的其他命令
    func conflict(for binding: Binding, excluding id: String) -> Entry? {
        guard !binding.isEmpty else { return nil }
        return entries.first { $0.id != id && self.binding(for: $0.id) == binding }
    }

    // MARK: - 修改

    func set(_ binding: Binding, for id: String) {
        if let entry = entry(id), entry.defaultBinding == binding {
            overrides[id] = nil
        } else {
            overrides[id] = binding
        }
        commit()
    }

    func clear(_ id: String) { set(.none, for: id) }

    func reset(_ id: String) {
        overrides[id] = nil
        commit()
    }

    func resetAll() {
        overrides = [:]
        commit()
    }

    private func commit() {
        if let data = try? JSONEncoder().encode(overrides) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
        applyToMenus()
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}
