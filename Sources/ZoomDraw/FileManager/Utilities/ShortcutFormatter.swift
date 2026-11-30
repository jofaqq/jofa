import AppKit

enum ShortcutFormatter {
    /// 菜单项的快捷键显示文本，如 ⇧⌘N
    static func text(for item: NSMenuItem) -> String {
        text(key: item.keyEquivalent, mods: item.keyEquivalentModifierMask)
    }

    static func text(for binding: ShortcutStore.Binding) -> String {
        text(key: binding.key, mods: binding.flags)
    }

    static func text(key: String, mods: NSEvent.ModifierFlags) -> String {
        var text = ""
        if mods.contains(.control) { text += "⌃" }
        if mods.contains(.option) { text += "⌥" }
        if mods.contains(.shift) { text += "⇧" }
        if mods.contains(.command) { text += "⌘" }

        let code = key.unicodeScalars.first?.value ?? 0
        switch code {
        case 0: return ""
        case 0xF700: text += "↑"
        case 0xF701: text += "↓"
        case 0xF702: text += "←"
        case 0xF703: text += "→"
        case 0xF704...0xF70F: text += "F\(code - 0xF704 + 1)"
        case 0xF728: text += "⌦"
        case 0x08: text += "⌫"
        case 0x7F: text += "⌦"
        case 0x0D: text += "↩"
        case 0x09: text += "⇥"
        case 0x1B: text += "⎋"
        case 0x20: text += "空格"
        default: text += key.uppercased()
        }
        return text
    }

    /// 系统会自动往菜单里加入听写、表情等条目，它们不属于本软件
    static let systemActions: Set<String> = ["startDictation:", "orderFrontCharacterPalette:"]

    static func isSystemItem(_ item: NSMenuItem) -> Bool {
        guard let action = item.action else { return false }
        return systemActions.contains(NSStringFromSelector(action))
    }
}
