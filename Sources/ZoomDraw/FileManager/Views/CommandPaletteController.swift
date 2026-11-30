import AppKit

/// 命令面板（⌘K）：输入关键字，列出并执行菜单里的所有命令，用来代替右键菜单
final class CommandPaletteController: NSObject, NSWindowDelegate, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {

    private struct Command {
        let group: String
        let title: String
        let shortcut: String
        let item: NSMenuItem
        let enabled: Bool
    }

    private var all: [Command] = []
    private var shown: [Command] = []
    private weak var returnWindow: NSWindow?

    private let panel: NSPanel
    private let field = NSSearchField()
    private let table = NSTableView()

    override init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 380),
                        styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()

        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.delegate = self
        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].forEach {
            panel.standardWindowButton($0)?.isHidden = true
        }

        field.placeholderString = "输入命令，例如：新建、复制、双窗格…"
        field.font = .systemFont(ofSize: 16)
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("cmd"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 28
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(runSelected)
        table.style = .plain

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(field)
        content.addSubview(scroll)
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: content.topAnchor, constant: 34),
            field.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            field.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        panel.contentView = content
    }

    func present(over window: NSWindow?) {
        // 必须在主窗口还是 key window 时统计命令是否可用
        returnWindow = window
        all = collectCommands()
        field.stringValue = ""
        applyFilter()

        if let window {
            let frame = window.frame
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.maxY - panel.frame.height - 80))
        } else {
            panel.center()
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    private func collectCommands() -> [Command] {
        var result: [Command] = []
        for top in NSApp.mainMenu?.items ?? [] {
            guard let menu = top.submenu else { continue }
            menu.update()
            for item in menu.items where !item.isSeparatorItem && item.action != nil && !ShortcutFormatter.isSystemItem(item) {
                // 跳过“关于”“隐藏”这类对文件管理没有意义的命令
                if item.action == #selector(NSApplication.hide(_:)) || item.action == #selector(NSApplication.hideOtherApplications(_:)) { continue }
                result.append(Command(group: menu.title, title: item.title,
                                      shortcut: ShortcutFormatter.text(for: item), item: item, enabled: item.isEnabled))
            }
        }
        return result
    }

    private func applyFilter() {
        let query = field.stringValue.trimmingCharacters(in: .whitespaces)
        shown = all.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.group.localizedCaseInsensitiveContains(query) }
        // 可用的命令排在前面
        shown.sort { $0.enabled && !$1.enabled }
        table.reloadData()
        if !shown.isEmpty { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
    }

    @objc private func runSelected() {
        let row = table.selectedRow
        guard shown.indices.contains(row), shown[row].enabled else { NSSound.beep(); return }
        let command = shown[row]
        panel.orderOut(nil)
        returnWindow?.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async {
            if let action = command.item.action {
                NSApp.sendAction(action, to: command.item.target, from: command.item)
            }
        }
    }

    // MARK: - 输入

    func controlTextDidChange(_ obj: Notification) { applyFilter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            move(1); return true
        case #selector(NSResponder.moveUp(_:)):
            move(-1); return true
        case #selector(NSResponder.insertNewline(_:)):
            runSelected(); return true
        case #selector(NSResponder.cancelOperation(_:)):
            panel.orderOut(nil)
            returnWindow?.makeKeyAndOrderFront(nil)
            return true
        default:
            return false
        }
    }

    private func move(_ delta: Int) {
        guard !shown.isEmpty else { return }
        let next = max(0, min(shown.count - 1, table.selectedRow + delta))
        table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        table.scrollRowToVisible(next)
    }

    func windowDidResignKey(_ notification: Notification) {
        if panel.isVisible { panel.orderOut(nil) }
    }

    // MARK: - 表格

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let command = shown[row]
        let cell = NSTableCellView()

        let group = NSTextField(labelWithString: command.group)
        group.font = .systemFont(ofSize: 11)
        group.textColor = .tertiaryLabelColor
        let title = NSTextField(labelWithString: command.title)
        title.font = .systemFont(ofSize: 13)
        title.textColor = command.enabled ? .labelColor : .tertiaryLabelColor
        let key = NSTextField(labelWithString: command.shortcut)
        key.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        key.textColor = .secondaryLabelColor
        key.alignment = .right

        [group, title, key].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview($0)
        }
        NSLayoutConstraint.activate([
            group.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 14),
            group.widthAnchor.constraint(equalToConstant: 56),
            group.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            title.leadingAnchor.constraint(equalTo: group.trailingAnchor, constant: 8),
            title.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            key.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -14),
            key.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: key.leadingAnchor, constant: -8),
        ])
        return cell
    }
}
