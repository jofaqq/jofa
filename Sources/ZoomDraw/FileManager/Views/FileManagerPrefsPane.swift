import AppKit

/// 偏好设置 →「文件管理器」：总开关、设为默认文件管理器、功能清单、可自定义的快捷键表
final class FileManagerPrefsPane: NSView {
    private let shortcuts = FileManagerShortcutsViewController()
    private let enableCheck = NSButton(checkboxWithTitle: "启用文件管理器", target: nil, action: nil)
    private let enableHint = NSTextField(wrappingLabelWithString: "")
    private let defaultStatus = NSTextField(labelWithString: "")
    private let defaultButton = NSButton(title: "", target: nil, action: nil)
    private let defaultHint = NSTextField(wrappingLabelWithString: "")
    private var observer: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        build()
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit { if let o = observer { NotificationCenter.default.removeObserver(o) } }

    private func build() {
        func small(_ field: NSTextField) {
            field.font = .systemFont(ofSize: 11)
            field.textColor = .secondaryLabelColor
            field.translatesAutoresizingMaskIntoConstraints = false
        }

        enableCheck.target = self
        enableCheck.action = #selector(toggleEnabled(_:))
        enableCheck.translatesAutoresizingMaskIntoConstraints = false
        small(enableHint)
        enableHint.stringValue = "关闭后菜单栏不再有「文件管理器」入口、已打开的窗口会关闭，访达或其他文件管理软件完全不受影响；随时可以再打开。"

        let defaultTitle = NSTextField(labelWithString: "系统默认文件管理器")
        defaultTitle.font = .systemFont(ofSize: 13)
        defaultTitle.translatesAutoresizingMaskIntoConstraints = false
        defaultStatus.font = .systemFont(ofSize: 12)
        defaultStatus.translatesAutoresizingMaskIntoConstraints = false
        defaultButton.bezelStyle = .rounded
        defaultButton.target = self
        defaultButton.action = #selector(toggleDefault)
        defaultButton.translatesAutoresizingMaskIntoConstraints = false
        small(defaultHint)
        defaultHint.stringValue = "设为默认后，其他应用里的「在访达中显示」和打开文件夹都会用 Jofa 的文件管理器打开。正在运行的第三方应用需要重启后生效，仍未生效时注销重新登录一次，或把「拷贝设置命令」粘贴到终端执行。随时可以点「恢复为访达」还原；关闭上面的开关时也会自动还原。"

        let copySet = NSButton(title: "拷贝设置命令", target: self, action: #selector(copySetCommand))
        let copyRestore = NSButton(title: "拷贝恢复命令", target: self, action: #selector(copyRestoreCommand))
        for b in [copySet, copyRestore] {
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.translatesAutoresizingMaskIntoConstraints = false
        }
        let defaultRow = NSStackView(views: [defaultTitle, defaultStatus, defaultButton, copySet, copyRestore])
        defaultRow.orientation = .horizontal
        defaultRow.spacing = 10
        defaultRow.alignment = .centerY
        defaultRow.translatesAutoresizingMaskIntoConstraints = false

        let tabs = NSTabView()
        tabs.translatesAutoresizingMaskIntoConstraints = false

        let features = FileManagerFeaturesViewController()
        let a = NSTabViewItem(identifier: "features")
        a.label = "功能"
        a.view = features.view
        tabs.addTabViewItem(a)
        featuresVC = features

        let b = NSTabViewItem(identifier: "shortcuts")
        b.label = "快捷键"
        b.view = shortcuts.view
        tabs.addTabViewItem(b)

        [enableCheck, enableHint, defaultRow, defaultHint, tabs].forEach(addSubview)
        let pad: CGFloat = 20
        NSLayoutConstraint.activate([
            enableCheck.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            enableCheck.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            enableHint.topAnchor.constraint(equalTo: enableCheck.bottomAnchor, constant: 2),
            enableHint.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad + 18),
            enableHint.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            defaultRow.topAnchor.constraint(equalTo: enableHint.bottomAnchor, constant: 10),
            defaultRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            defaultHint.topAnchor.constraint(equalTo: defaultRow.bottomAnchor, constant: 4),
            defaultHint.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
            defaultHint.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
            tabs.topAnchor.constraint(equalTo: defaultHint.bottomAnchor, constant: 8),
            tabs.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            tabs.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            tabs.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
    }

    private var featuresVC: FileManagerFeaturesViewController?

    private func refresh() {
        let enabled = FileManagerSettings.enabled
        enableCheck.state = enabled ? .on : .off
        let isDefault = DefaultFileManager.isDefault
        if isDefault {
            defaultStatus.stringValue = "● 当前是 Jofa"
            defaultStatus.textColor = .systemGreen
            defaultButton.title = "恢复为访达"
            defaultButton.isEnabled = true
        } else {
            let other = DefaultFileManager.viewerID
            defaultStatus.stringValue = (other == nil || other == DefaultFileManager.finderID) ? "当前是访达" : "当前是其他软件"
            defaultStatus.textColor = .secondaryLabelColor
            defaultButton.title = "设为默认文件管理器"
            defaultButton.isEnabled = enabled
        }
    }

    @objc private func toggleEnabled(_ sender: NSButton) {
        FileManagerSettings.enabled = (sender.state == .on)
        refresh()
    }

    @objc private func copySetCommand() { copy(DefaultFileManager.setCommand) }
    @objc private func copyRestoreCommand() { copy(DefaultFileManager.restoreCommand) }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        ScreenshotToast.show("已拷贝命令，粘贴到终端执行即可")
    }

    @objc private func toggleDefault() {
        let ok = DefaultFileManager.isDefault ? DefaultFileManager.restoreFinder() : DefaultFileManager.makeDefault()
        if !ok {
            let alert = NSAlert()
            alert.messageText = "设置没有生效"
            alert.informativeText = "系统没有接受这项更改。可以稍后重试，或在访达的「显示简介」里为文件夹手动选择打开方式。"
            alert.runModal()
        }
        refresh()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let o = observer { NotificationCenter.default.removeObserver(o); observer = nil }
        guard let w = newWindow else { return }
        shortcuts.viewWillAppear()
        refresh()
        // 回到偏好设置窗口时重新读一遍（可能在别处改过默认文件管理器）
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: w, queue: .main) { [weak self] _ in
            self?.refresh()
        }
    }
}

/// 功能清单（只读表格）
final class FileManagerFeaturesViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private static let rows: [[String]] = [
        ["列表视图", "名称 / 修改日期 / 大小 / 种类，点表头排序，文件夹可展开，列宽可拖动"],
        ["图标视图", "⌘1，真实缩略图，状态栏滑块调图标大小"],
        ["分栏视图", "⌘3，Miller 分栏，最右侧预览"],
        ["双窗格", "⌘U 左右分屏（⌥⌘U 改为上下）；F5 / F6 复制 / 移动到对侧"],
        ["标签页", "每个窗格独立标签；⌘T 新建、⌘W 关闭，可拖动排序；退出后恢复"],
        ["视图记忆", "每个文件夹单独记住布局、排序、列、图标大小"],
        ["搜索与筛选", "⌘F 递归搜索，可按类型 / 大小 / 时间筛选"],
        ["撤销 / 进度", "⌘Z 撤销移动、重命名、复制、删除、新建；大文件操作有进度并可取消"],
        ["命令面板", "⌘K 输入关键字执行菜单中的任意操作"],
        ["右键菜单", "与「右键菜单」页同一套：按字母或数字键直接选择；选中被点的项再弹出"],
        ["拖拽", "窗格内拖到文件夹；应用内默认移动，⌥ 复制；从其他应用拖入为复制"],
        ["自定义快捷键", "切到「快捷键」标签，点击快捷键后按新组合即可修改"],
    ]
    private let table = NSTableView()

    override func loadView() {
        for (i, (title, w)) in [("功能", CGFloat(130)), ("说明", CGFloat(480))].enumerated() {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("\(i)"))
            col.title = title
            col.width = w
            table.addTableColumn(col)
        }
        table.usesAlternatingRowBackgroundColors = true
        table.selectionHighlightStyle = .none
        table.rowHeight = 24
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autoresizingMask = [.width, .height]
        view = scroll
    }

    func numberOfRows(in tableView: NSTableView) -> Int { Self.rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier.rawValue, let index = Int(id) else { return nil }
        let label = NSTextField(labelWithString: Self.rows[row][index])
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        let cell = NSTableCellView()
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}
