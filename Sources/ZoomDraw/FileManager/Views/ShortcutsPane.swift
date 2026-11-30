import AppKit

/// 偏好设置里的“快捷键”页：点击快捷键后按下新的组合即可修改
final class FileManagerShortcutsViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let hint = NSTextField(labelWithString: "")
    private var rows: [ShortcutStore.Entry] = []
    private var recordingID: String?
    private var monitor: Any?

    private static let helpText = "点击右侧的快捷键，然后按下新的组合键；按 ⎋ 取消，按 ⌫ 清除。菜单命令必须包含 ⌘、⌃ 或 ⌥（F 键除外）。"

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 580))

        hint.stringValue = Self.helpText
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        hint.translatesAutoresizingMaskIntoConstraints = false

        let specs: [(String, String, CGFloat)] = [("group", "分组", 140), ("title", "操作", 330), ("key", "快捷键（点击修改）", 260), ("reset", "", 100)]
        for spec in specs {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(spec.0))
            col.title = spec.1
            col.width = spec.2
            col.minWidth = 50
            table.addTableColumn(col)
        }
        table.usesAlternatingRowBackgroundColors = true
        table.selectionHighlightStyle = .none
        table.rowHeight = 26
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let resetAll = NSButton(title: "全部恢复默认", target: self, action: #selector(resetAll))
        resetAll.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(hint)
        root.addSubview(scroll)
        root.addSubview(resetAll)
        NSLayoutConstraint.activate([
            hint.topAnchor.constraint(equalTo: root.topAnchor, constant: 10),
            hint.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            hint.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: hint.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: resetAll.topAnchor, constant: -10),
            resetAll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            resetAll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            root.widthAnchor.constraint(equalToConstant: 900),
            root.heightAnchor.constraint(equalToConstant: 580),
        ])
        view = root
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reloadRows()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        stopRecording()
    }

    private func reloadRows() {
        rows = ShortcutStore.shared.entries
        table.reloadData()
    }

    // MARK: - 表格

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row), let id = tableColumn?.identifier.rawValue else { return nil }
        let entry = rows[row]
        let store = ShortcutStore.shared

        switch id {
        case "key":
            let recording = recordingID == entry.id
            let text = recording ? "请按下新的快捷键…" : (store.binding(for: entry.id).isEmpty ? "未设置" : ShortcutFormatter.text(for: store.binding(for: entry.id)))
            let button = NSButton(title: text, target: self, action: #selector(beginRecording(_:)))
            button.tag = row
            button.bezelStyle = .recessed
            button.setButtonType(.momentaryPushIn)
            button.font = .monospacedSystemFont(ofSize: 12, weight: store.isCustomized(entry.id) ? .semibold : .regular)
            if recording { button.contentTintColor = .controlAccentColor }
            return button
        case "reset":
            guard store.isCustomized(entry.id) else { return NSView() }
            let button = NSButton(title: "恢复默认", target: self, action: #selector(resetOne(_:)))
            button.tag = row
            button.bezelStyle = .inline
            button.controlSize = .small
            return button
        default:
            let label = NSTextField(labelWithString: id == "group" ? entry.group : entry.title)
            label.font = .systemFont(ofSize: 12)
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            let cell = NSTableCellView()
            cell.addSubview(label)
            cell.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }
    }

    // MARK: - 录制

    @objc private func beginRecording(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        stopRecording()
        recordingID = rows[sender.tag].id
        table.reloadData()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            self?.handle(event) ?? event
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recordingID != nil {
            recordingID = nil
            table.reloadData()
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let id = recordingID, let entry = ShortcutStore.shared.entry(id) else { return event }
        let pure = event.modifierFlags.intersection(ShortcutStore.Binding.mask)

        if event.keyCode == 53 && pure.isEmpty { stopRecording(); return nil }
        if (event.keyCode == 51 || event.keyCode == 117) && pure.isEmpty {
            ShortcutStore.shared.clear(id)
            stopRecording()
            return nil
        }

        let binding = ShortcutStore.Binding.from(event)
        guard !binding.key.isEmpty else { return nil }

        if !entry.isLocal && !binding.isValidForMenu {
            NSSound.beep()
            hint.stringValue = "菜单命令的快捷键必须包含 ⌘、⌃ 或 ⌥（F 键除外），请重新按。"
            hint.textColor = .systemOrange
            return nil
        }
        hint.stringValue = Self.helpText
        hint.textColor = .secondaryLabelColor

        if let other = ShortcutStore.shared.conflict(for: binding, excluding: id) {
            // 文件列表专用键与菜单命令作用范围不同，但仍按冲突处理，避免行为不明确
            let alert = NSAlert()
            alert.messageText = "快捷键 \(ShortcutFormatter.text(for: binding)) 已被占用"
            alert.informativeText = "当前由「\(other.title)」使用。要改给「\(entry.title)」吗？「\(other.title)」会变为未设置。"
            alert.addButton(withTitle: "替换")
            alert.addButton(withTitle: "取消")
            stopRecording()
            if alert.runModal() == .alertFirstButtonReturn {
                ShortcutStore.shared.clear(other.id)
                ShortcutStore.shared.set(binding, for: id)
            }
            reloadRows()
            return nil
        }

        ShortcutStore.shared.set(binding, for: id)
        stopRecording()
        reloadRows()
        return nil
    }

    @objc private func resetOne(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        let id = rows[sender.tag].id
        if let conflict = ShortcutStore.shared.conflict(for: ShortcutStore.shared.entry(id)?.defaultBinding ?? .none, excluding: id) {
            ShortcutStore.shared.clear(conflict.id)
        }
        ShortcutStore.shared.reset(id)
        reloadRows()
    }

    @objc private func resetAll() {
        stopRecording()
        let alert = NSAlert()
        alert.messageText = "全部恢复默认快捷键？"
        alert.informativeText = "你自定义的所有快捷键都会被还原。"
        alert.addButton(withTitle: "恢复默认")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        ShortcutStore.shared.resetAll()
        reloadRows()
    }
}
