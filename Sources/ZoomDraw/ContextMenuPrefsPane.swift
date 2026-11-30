import AppKit

/// 简单的可编辑列表：复选框列 / 文本列（可编辑），行数据由回调提供
final class ListTable: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    struct Column {
        var id: String
        var title: String
        var width: CGFloat
        var editable = false
        var checkbox = false
        var button = false
        var flexible = false
    }

    let scroll: NSScrollView
    let table = NSTableView()
    private let columns: [Column]

    var rowCount: () -> Int = { 0 }
    var text: (Int, String) -> String = { _, _ in "" }
    var textColor: (Int, String) -> NSColor = { _, _ in .labelColor }
    var checked: (Int) -> Bool = { _ in false }
    var onCheck: (Int, Bool) -> Void = { _, _ in }
    var onEdit: (Int, String, String) -> Void = { _, _, _ in }
    var onSelect: () -> Void = {}
    var onButton: (Int, String) -> Void = { _, _ in }

    var selectedRow: Int { table.selectedRow }

    init(frame: NSRect, columns: [Column]) {
        self.columns = columns
        scroll = NSScrollView(frame: frame)
        super.init()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let fixed = columns.filter { !$0.flexible }.reduce(CGFloat(0)) { $0 + $1.width + 3 }
        for c in columns {
            let col = NSTableColumn(identifier: .init(c.id))
            col.title = c.title
            col.width = c.flexible ? max(60, frame.width - fixed - 20) : c.width
            col.minWidth = c.flexible ? 60 : c.width
            col.resizingMask = c.flexible ? .autoresizingMask : []
            table.addTableColumn(col)
        }
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.rowHeight = 24
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = false
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
    }

    func reload(select row: Int? = nil) {
        let keep = row ?? table.selectedRow
        table.reloadData()
        let n = rowCount()
        if keep >= 0 && keep < n {
            table.selectRowIndexes(IndexSet(integer: keep), byExtendingSelection: false)
            table.scrollRowToVisible(keep)
        }
        onSelect()
    }

    // MARK: 数据源
    func numberOfRows(in tableView: NSTableView) -> Int { rowCount() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier.rawValue,
              let c = columns.first(where: { $0.id == id }) else { return nil }
        let w = tableColumn?.width ?? 100
        let cell = NSTableCellView(frame: NSRect(x: 0, y: 0, width: w, height: 24))
        if c.checkbox {
            let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(checkToggled(_:)))
            b.state = checked(row) ? .on : .off
            b.frame = NSRect(x: 4, y: 3, width: 18, height: 18)
            cell.addSubview(b)
            return cell
        }
        if c.button {
            let b = NSButton(title: text(row, id), target: self, action: #selector(buttonClicked(_:)))
            b.identifier = .init(id)
            b.bezelStyle = .recessed
            b.setButtonType(.momentaryPushIn)
            b.controlSize = .small
            b.font = NSFont.systemFont(ofSize: 11, weight: .medium)
            b.frame = NSRect(x: 2, y: 2, width: min(w - 4, 66), height: 20)
            cell.addSubview(b)
            return cell
        }
        let tf = NSTextField(string: text(row, id))
        tf.identifier = .init(id)
        tf.isEditable = c.editable
        tf.isSelectable = c.editable
        tf.isBordered = false
        tf.drawsBackground = false
        tf.focusRingType = .none
        tf.font = NSFont.systemFont(ofSize: 12)
        tf.textColor = textColor(row, id)
        tf.lineBreakMode = .byTruncatingTail
        tf.cell?.usesSingleLineMode = true
        tf.delegate = self
        tf.frame = NSRect(x: 2, y: 3, width: w - 4, height: 18)
        tf.autoresizingMask = [.width]
        tf.toolTip = text(row, id)
        cell.addSubview(tf)
        cell.textField = tf
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { onSelect() }

    @objc private func buttonClicked(_ sender: NSButton) {
        let row = table.row(for: sender)
        guard row >= 0, let id = sender.identifier?.rawValue else { return }
        onButton(row, id)
    }

    @objc private func checkToggled(_ sender: NSButton) {
        let row = table.row(for: sender)
        guard row >= 0 else { return }
        onCheck(row, sender.state == .on)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let tf = obj.object as? NSTextField, let id = tf.identifier?.rawValue else { return }
        let row = table.row(for: tf)
        guard row >= 0 else { return }
        let v = tf.stringValue
        // 结束编辑的通知里直接刷新表格会打断下一个单元格的编辑，放到下一轮
        DispatchQueue.main.async { [weak self] in self?.onEdit(row, id, v) }
    }
}

/// 偏好设置 →「右键菜单」标签页
final class ContextMenuPrefsPane: NSView {
    private typealias S = ContextMenuSettings

    private var items = S.items
    private var templates = S.templates
    private var folders = S.folders

    private let tabs = NSTabView()

    // 触发
    private let masterCheck = NSButton(checkboxWithTitle: "启用右键菜单", target: nil, action: nil)
    private let optionCheck = NSButton(checkboxWithTitle: "⌥ + 右键：按住 ⌥ 点右键时弹出", target: nil, action: nil)
    private let longCheck = NSButton(checkboxWithTitle: "长按右键：按住右键超过", target: nil, action: nil)
    private let delayPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let replaceCheck = NSButton(checkboxWithTitle: "替换右键：下方列出的应用里，每次右键都弹出", target: nil, action: nil)
    private let axLabel = NSTextField(labelWithString: "")
    private let autoLabel = NSTextField(labelWithString: "")
    private let axButton = NSButton(title: "去授权…", target: nil, action: nil)
    private let autoButton = NSButton(title: "去授权…", target: nil, action: nil)
    private var replaceTable: ListTable!
    private var blockTable: ListTable!
    private var replaceRemove = NSButton(title: "移除", target: nil, action: nil)
    private var blockRemove = NSButton(title: "移除", target: nil, action: nil)

    // 菜单项
    private var itemTable: ListTable!
    private let itemUp = NSButton(title: "上移", target: nil, action: nil)
    private let itemDown = NSButton(title: "下移", target: nil, action: nil)
    private let sendPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let afterPopup = NSPopUpButton(frame: .zero, pullsDown: false)

    // 模板
    private var tplTable: ListTable!
    private let tplStatus = NSTextField(labelWithString: "")
    private let tplRemove = NSButton(title: "删除", target: nil, action: nil)
    private let tplUp = NSButton(title: "上移", target: nil, action: nil)
    private let tplDown = NSButton(title: "下移", target: nil, action: nil)
    private let tplEdit = NSButton(title: "编辑初始文本…", target: nil, action: nil)

    // 目录
    private var folderTable: ListTable!
    private let folderRemove = NSButton(title: "删除", target: nil, action: nil)
    private let folderUp = NSButton(title: "上移", target: nil, action: nil)
    private let folderDown = NSButton(title: "下移", target: nil, action: nil)

    private static let delays: [Double] = [0.3, 0.4, 0.5, 0.7, 1.0]

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        build()
        NotificationCenter.default.addObserver(self, selector: #selector(refreshAX),
                                               name: .permissionsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshAX),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: 构建

    private func build() {
        tabs.frame = bounds.insetBy(dx: 4, dy: 4)
        tabs.autoresizingMask = [.width, .height]
        tabs.controlSize = .small
        let size = tabs.contentRect.size
        for (id, title, view) in [
            ("trigger", "触发方式", buildTrigger(size)),
            ("items", "菜单项", buildItems(size)),
            ("templates", "新建模板", buildTemplates(size)),
            ("folders", "常用目录", buildFolders(size)),
        ] as [(String, String, NSView)] {
            Self.pinToTop(view)
            let t = NSTabViewItem(identifier: id)
            t.label = title
            t.view = view
            tabs.addTabViewItem(t)
        }
        addSubview(tabs)
    }

    /// 偏好设置窗口的高度会随屏幕变化（换显示器、重新打开时重新适配）。
    /// 这些页面是自上而下排版的：说明文字、按钮贴顶，列表却贴底，窗口一变高低就会互相压住。
    /// 这里让上半部分的所有控件统一贴顶，相对位置就不会变；只有页面底部的提示（如「已启用 N 个模板」）贴底。
    private static func pinToTop(_ page: NSView) {
        for sub in page.subviews where sub.frame.minY > 40 && !sub.autoresizingMask.contains(.height) {
            var mask = sub.autoresizingMask
            mask.insert(.minYMargin)
            mask.remove(.maxYMargin)
            sub.autoresizingMask = mask
        }
    }

    private func pane(_ size: NSSize) -> NSView {
        let v = NSView(frame: NSRect(origin: .zero, size: size))
        v.autoresizingMask = [.width, .height]
        return v
    }

    private func label(_ s: String, in v: NSView, y: CGFloat, x: CGFloat = 12, width: CGFloat? = nil,
                       secondary: Bool = false, lines: Int = 1, height: CGFloat = 16) {
        let tf = lines > 1 ? NSTextField(wrappingLabelWithString: s) : NSTextField(labelWithString: s)
        tf.font = NSFont.systemFont(ofSize: secondary ? 11 : 12)
        tf.textColor = secondary ? .secondaryLabelColor : .labelColor
        tf.frame = NSRect(x: x, y: y, width: width ?? v.bounds.width - x - 12, height: height)
        tf.autoresizingMask = [.minYMargin, .width]
        v.addSubview(tf)
    }

    @discardableResult
    private func button(_ b: NSButton, _ action: Selector, in v: NSView, x: inout CGFloat, y: CGFloat) -> NSButton {
        b.bezelStyle = .rounded
        b.controlSize = .small
        b.font = NSFont.systemFont(ofSize: 11)
        b.target = self
        b.action = action
        b.sizeToFit()
        b.frame = NSRect(x: x, y: y, width: b.frame.width + 8, height: 24)
        b.autoresizingMask = [.minYMargin]
        v.addSubview(b)
        x = b.frame.maxX + 4
        return b
    }

    // MARK: 触发方式

    private func buildTrigger(_ size: NSSize) -> NSView {
        let v = pane(size)
        let pad: CGFloat = 12
        var top = size.height - 10   // 自上而下排版：每放一个控件，top 往下移

        func place(_ view: NSView, height: CGFloat, x: CGFloat = pad, width: CGFloat? = nil, gap: CGFloat = 8) {
            top -= height
            view.frame = NSRect(x: x, y: top, width: width ?? size.width - x - pad, height: height)
            view.autoresizingMask = [.minYMargin]
            v.addSubview(view)
            top -= gap
        }
        func styleCheck(_ b: NSButton, _ action: Selector) {
            b.target = self
            b.action = action
            b.font = NSFont.systemFont(ofSize: 12)
            b.sizeToFit()
        }
        func note(_ text: String, lines: CGFloat) -> NSTextField {
            let tf = NSTextField(wrappingLabelWithString: text)
            tf.font = NSFont.systemFont(ofSize: 11)
            tf.textColor = .secondaryLabelColor
            tf.autoresizingMask = [.minYMargin, .width]
            return tf
        }

        styleCheck(masterCheck, #selector(masterChanged))
        masterCheck.state = S.enabled ? .on : .off
        place(masterCheck, height: 18, width: masterCheck.frame.width + 4, gap: 6)

        let desc = note("在访达窗口、桌面，以及其他应用里选中的文字 / 图片上，直接弹出 Jofa 自己的菜单，不会出现应用自带的右键菜单。", lines: 2)
        place(desc, height: 32, gap: 10)

        styleCheck(optionCheck, #selector(triggerChanged))
        optionCheck.state = S.optionClick ? .on : .off
        place(optionCheck, height: 18, width: optionCheck.frame.width + 4, gap: 8)

        // 长按：复选框 + 时长下拉放在同一行
        styleCheck(longCheck, #selector(triggerChanged))
        longCheck.state = S.longPress ? .on : .off
        delayPopup.removeAllItems()
        for d in Self.delays { delayPopup.addItem(withTitle: String(format: "%.1f 秒", d)) }
        let cur = S.longPressDelay
        delayPopup.selectItem(at: Self.delays.enumerated().min(by: { abs($0.element - cur) < abs($1.element - cur) })?.offset ?? 1)
        delayPopup.controlSize = .small
        delayPopup.target = self
        delayPopup.action = #selector(triggerChanged)
        let rowTop = top
        place(longCheck, height: 18, width: longCheck.frame.width + 4, gap: 0)
        delayPopup.frame = NSRect(x: longCheck.frame.maxX + 6, y: rowTop - 22, width: 80, height: 24)
        delayPopup.autoresizingMask = [.minYMargin]
        v.addSubview(delayPopup)
        top = rowTop - 26
        place(note("开启后，所有应用的原生右键菜单都会延迟到松开右键时才出现", lines: 1), height: 14, x: pad + 20, gap: 8)

        styleCheck(replaceCheck, #selector(triggerChanged))
        replaceCheck.state = S.replace ? .on : .off
        place(replaceCheck, height: 18, width: replaceCheck.frame.width + 4, gap: 10)

        // 两个应用列表并排
        let gap: CGFloat = 12
        let colW = (size.width - pad * 2 - gap) / 2
        let l1 = note("替换右键生效的应用", lines: 1)
        let l2 = note("不触发的应用（系统界面与 QSpace 已内置排除）", lines: 1)
        l1.frame = NSRect(x: pad, y: top - 16, width: colW, height: 16)
        l2.frame = NSRect(x: pad + colW + gap, y: top - 16, width: colW, height: 16)
        v.addSubview(l1); v.addSubview(l2)
        top -= 20

        let listH: CGFloat = 84
        let listY = top - listH
        replaceTable = appList(frame: NSRect(x: pad, y: listY, width: colW, height: listH),
                               get: { S.replaceApps }, set: { S.replaceApps = $0 }, remove: replaceRemove)
        blockTable = appList(frame: NSRect(x: pad + colW + gap, y: listY, width: colW, height: listH),
                             get: { S.blockedApps }, set: { S.blockedApps = $0 }, remove: blockRemove)
        replaceTable.scroll.autoresizingMask = [.minYMargin]
        blockTable.scroll.autoresizingMask = [.minYMargin]
        v.addSubview(replaceTable.scroll)
        v.addSubview(blockTable.scroll)

        let btnY = listY - 28
        var x1: CGFloat = pad
        button(NSButton(title: "添加应用…", target: nil, action: nil), #selector(addReplaceApp), in: v, x: &x1, y: btnY)
        button(replaceRemove, #selector(removeReplaceApp), in: v, x: &x1, y: btnY)
        var x2: CGFloat = pad + colW + gap
        button(NSButton(title: "添加应用…", target: nil, action: nil), #selector(addBlockApp), in: v, x: &x2, y: btnY)
        button(blockRemove, #selector(removeBlockApp), in: v, x: &x2, y: btnY)
        top = btnY - 12

        // 所需权限
        let sep = NSBox(frame: NSRect(x: pad, y: top, width: size.width - pad * 2, height: 1))
        sep.boxType = .separator
        sep.autoresizingMask = [.minYMargin, .width]
        v.addSubview(sep)
        top -= 10

        let permTitle = NSTextField(labelWithString: "所需权限")
        permTitle.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        place(permTitle, height: 16, gap: 6)

        for (label, btn, action) in [
            (axLabel, axButton, #selector(grantAX)),
            (autoLabel, autoButton, #selector(grantAutomation)),
        ] as [(NSTextField, NSButton, Selector)] {
            label.font = NSFont.systemFont(ofSize: 12)
            label.stringValue = "检测中…"
            label.lineBreakMode = .byTruncatingTail
            btn.bezelStyle = .rounded
            btn.controlSize = .small
            btn.font = NSFont.systemFont(ofSize: 11)
            btn.target = self
            btn.action = action
            let rowY = top - 24
            label.frame = NSRect(x: pad, y: rowY + 4, width: size.width - pad * 2 - 100, height: 16)
            label.autoresizingMask = [.minYMargin, .width]
            btn.frame = NSRect(x: size.width - pad - 90, y: rowY, width: 90, height: 24)
            btn.autoresizingMask = [.minYMargin, .minXMargin]
            v.addSubview(label)
            v.addSubview(btn)
            top = rowY - 4
        }

        let help = note("授权方法：点「去授权」，在系统设置里找到 Jofa 并打开开关；「自动化」要展开 Jofa，勾选其下的「访达」。若开关已经打开却仍显示未授权（重新安装或升级后常见），请先选中 Jofa 点「−」删除，再点「+」重新添加并打开。",
                        lines: 3)
        top -= 4
        place(help, height: 48, gap: 0)
        replaceTable.reload()
        blockTable.reload()
        refreshAX()
        return v
    }

    private func appList(frame: NSRect, get: @escaping () -> [String], set: @escaping ([String]) -> Void,
                         remove: NSButton) -> ListTable {
        let t = ListTable(frame: frame, columns: [.init(id: "app", title: "应用", width: 100, flexible: true)])
        t.rowCount = { get().count }
        t.text = { row, _ in
            let ids = get()
            return row < ids.count ? S.appName(for: ids[row]) : ""
        }
        t.onSelect = { remove.isEnabled = t.selectedRow >= 0 }
        remove.isEnabled = false
        return t
    }

    private func pickApp() -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "添加"
        guard panel.runModal() == .OK, let url = panel.url,
              let bid = Bundle(url: url)?.bundleIdentifier else { return nil }
        return bid
    }

    @objc private func addReplaceApp() {
        guard let bid = pickApp() else { return }
        var list = S.replaceApps
        if !list.contains(bid) { list.append(bid); S.replaceApps = list }
        replaceTable.reload()
    }

    @objc private func removeReplaceApp() {
        let row = replaceTable.selectedRow
        var list = S.replaceApps
        guard row >= 0, row < list.count else { return }
        list.remove(at: row)
        S.replaceApps = list
        replaceTable.reload()
    }

    @objc private func addBlockApp() {
        guard let bid = pickApp() else { return }
        var list = S.blockedApps
        if !list.contains(bid) { list.append(bid); S.blockedApps = list }
        blockTable.reload()
    }

    @objc private func removeBlockApp() {
        let row = blockTable.selectedRow
        var list = S.blockedApps
        guard row >= 0, row < list.count else { return }
        list.remove(at: row)
        S.blockedApps = list
        blockTable.reload()
    }

    @objc private func masterChanged() { S.enabled = masterCheck.state == .on }

    @objc private func triggerChanged() {
        S.optionClick = optionCheck.state == .on
        S.longPress = longCheck.state == .on
        S.replace = replaceCheck.state == .on
        S.longPressDelay = Self.delays[max(0, min(delayPopup.indexOfSelectedItem, Self.delays.count - 1))]
    }

    @objc private func refreshAX() {
        Permissions.snapshot { [weak self] items in
            guard let self = self else { return }
            func apply(_ id: PermissionInfo.ID, _ label: NSTextField, _ btn: NSButton, _ name: String, _ why: String) {
                let granted = items.first { $0.id == id }?.status.isReady ?? false
                label.stringValue = granted ? "\(name)：✓ 已授权" : "\(name)：✗ 未授权（\(why)）"
                label.textColor = granted ? .systemGreen : .systemOrange
                btn.isHidden = granted
            }
            apply(.accessibility, self.axLabel, self.axButton, "辅助功能", "用于拦截右键、读取选中内容")
            apply(.automation, self.autoLabel, self.autoButton, "自动化（控制访达）", "用于读取访达的选中项和当前目录")
        }
    }

    @objc private func grantAX() { Permissions.requestAccessibility() }

    @objc private func grantAutomation() { Permissions.requestAutomation() }

    // MARK: 菜单项

    private func buildItems(_ size: NSSize) -> NSView {
        let v = pane(size)
        label("勾选要显示的菜单项，用「上移 / 下移」调整顺序。每个菜单项可以设一个字母快捷键：菜单弹出后直接按键即可（点「快捷键」那一格，再按想要的字母；⌫ 清除）。带 ▸ 的项按快捷键会展开它的子菜单。子菜单里的 1–9 数字键只作用于当前展开的那个子菜单。",
              in: v, y: size.height - 62, secondary: true, lines: 3, height: 48)

        let listH: CGFloat = 286
        let listY = size.height - 70 - listH
        itemTable = ListTable(frame: NSRect(x: 12, y: listY, width: size.width - 24, height: listH), columns: [
            .init(id: "on", title: "", width: 24, checkbox: true),
            .init(id: "name", title: "菜单项", width: 170),
            .init(id: "key", title: "快捷键", width: 76, button: true),
            .init(id: "ctx", title: "出现的场景", width: 100, flexible: true),
        ])
        itemTable.rowCount = { [weak self] in self?.items.count ?? 0 }
        itemTable.checked = { [weak self] r in self?.items[r].enabled ?? false }
        itemTable.text = { [weak self] r, col in
            guard let self = self else { return "" }
            switch col {
            case "name": return self.items[r].id.title
            case "key":
                if self.captureRow == r { return "按下字母…" }
                let k = S.effectiveKey(self.items[r])
                return k.isEmpty ? "无" : k
            default: return self.items[r].id.contextsText
            }
        }
        itemTable.textColor = { [weak self] r, _ in (self?.items[r].enabled ?? true) ? .labelColor : .secondaryLabelColor }
        itemTable.onCheck = { [weak self] r, on in
            guard let self = self else { return }
            self.items[r].enabled = on
            S.items = self.items
            self.itemTable.reload()
        }
        itemTable.onButton = { [weak self] r, _ in self?.startCapture(row: r) }
        itemTable.onSelect = { [weak self] in
            guard let self = self else { return }
            let r = self.itemTable.selectedRow
            self.itemUp.isEnabled = r > 0
            self.itemDown.isEnabled = r >= 0 && r < self.items.count - 1
        }
        v.addSubview(itemTable.scroll)

        var x: CGFloat = 12
        button(itemUp, #selector(itemMoveUp), in: v, x: &x, y: listY - 30)
        button(itemDown, #selector(itemMoveDown), in: v, x: &x, y: listY - 30)
        button(NSButton(title: "恢复默认顺序和快捷键", target: nil, action: nil), #selector(itemReset), in: v, x: &x, y: listY - 30)

        var y = listY - 68
        label("发送到 默认动作", in: v, y: y + 3, width: 110)
        sendPopup.removeAllItems()
        sendPopup.addItems(withTitles: ["移动（按住 ⌥ 复制）", "复制（按住 ⌥ 移动）"])
        sendPopup.selectItem(at: S.sendToMove ? 0 : 1)
        sendPopup.controlSize = .small
        sendPopup.target = self
        sendPopup.action = #selector(behaviorChanged)
        sendPopup.frame = NSRect(x: 126, y: y, width: 200, height: 24)
        sendPopup.autoresizingMask = [.minYMargin]
        v.addSubview(sendPopup)

        y -= 32
        label("新建文件之后", in: v, y: y + 3, width: 110)
        afterPopup.removeAllItems()
        for a in S.AfterCreate.allCases { afterPopup.addItem(withTitle: a.title) }
        afterPopup.selectItem(at: S.AfterCreate.allCases.firstIndex(of: S.afterCreate) ?? 0)
        afterPopup.controlSize = .small
        afterPopup.target = self
        afterPopup.action = #selector(behaviorChanged)
        afterPopup.frame = NSRect(x: 126, y: y, width: 200, height: 24)
        afterPopup.autoresizingMask = [.minYMargin]
        v.addSubview(afterPopup)

        itemTable.reload(select: 0)
        return v
    }

    // MARK: 快捷键录制

    private var captureRow: Int?
    private var captureMonitor: Any?

    private func startCapture(row: Int) {
        endCapture()
        captureRow = row
        itemTable.reload(select: row)
        captureMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] e in
            guard let self = self, let row = self.captureRow else { return e }
            if e.type == .leftMouseDown {
                // 点到别处：取消录制（点到同一个按钮时由按钮自己重新开始）
                self.endCapture()
                return e
            }
            self.captured(e, row: row)
            return nil
        }
    }

    private func endCapture() {
        if let m = captureMonitor { NSEvent.removeMonitor(m); captureMonitor = nil }
        let had = captureRow != nil
        captureRow = nil
        if had { itemTable?.reload() }
    }

    private func captured(_ e: NSEvent, row: Int) {
        guard row < items.count else { endCapture(); return }
        let code = UInt32(e.keyCode)
        let id = items[row].id
        if code == 53 { endCapture(); return }                       // ESC：取消
        var value: String?
        if code == 51 || code == 117 {
            value = ""                                                // ⌫：清除
        } else if let letter = S.lettersByCode[code], !e.modifierFlags.contains(.command), !e.modifierFlags.contains(.control) {
            value = letter
        } else if S.digitCodes[code] != nil {
            endCapture()
            alert("数字键 1–9 留给子菜单选项使用，请选一个字母。")
            return
        } else {
            NSSound.beep()
            return
        }
        endCapture()
        guard let v = value else { return }
        if let other = S.conflict(for: id, key: v, in: items) {
            alert("「\(other.title)」已经在同样的场景里使用了 \(v) 键，请先改掉它，或换一个字母。")
            return
        }
        items[row].key = v
        S.items = items
        itemTable.reload(select: row)
    }

    private func alert(_ text: String) {
        guard let w = window else { return }
        let a = NSAlert()
        a.messageText = "快捷键不能这样设置"
        a.informativeText = text
        a.addButton(withTitle: "好")
        a.beginSheetModal(for: w)
    }

    @objc private func itemMoveUp() { moveItem(-1) }
    @objc private func itemMoveDown() { moveItem(1) }

    private func moveItem(_ d: Int) {
        let r = itemTable.selectedRow, to = r + d
        guard r >= 0, to >= 0, to < items.count else { return }
        items.swapAt(r, to)
        S.items = items
        itemTable.reload(select: to)
    }

    @objc private func itemReset() {
        endCapture()
        items = S.defaultItems
        S.items = items
        itemTable.reload(select: 0)
    }

    @objc private func behaviorChanged() {
        S.sendToMove = sendPopup.indexOfSelectedItem == 0
        let all = S.AfterCreate.allCases
        S.afterCreate = all[max(0, min(afterPopup.indexOfSelectedItem, all.count - 1))]
    }

    // MARK: 新建模板

    private func buildTemplates(_ size: NSSize) -> NSView {
        let v = pane(size)
        label("右键空白处 →「新建文件」里显示的模板。名称、扩展名、默认文件名可以直接双击修改；文件模板会复制你选的文件（比如自己排好版的 Word 文档）。",
              in: v, y: size.height - 46, secondary: true, lines: 2, height: 32)

        let listH: CGFloat = 262
        let listY = size.height - 56 - listH
        tplTable = ListTable(frame: NSRect(x: 12, y: listY, width: size.width - 24, height: listH), columns: [
            .init(id: "on", title: "", width: 24, checkbox: true),
            .init(id: "name", title: "名称", width: 140, editable: true),
            .init(id: "ext", title: "扩展名", width: 60, editable: true),
            .init(id: "base", title: "默认文件名", width: 110, editable: true),
            .init(id: "src", title: "内容来源", width: 100, flexible: true),
        ])
        tplTable.rowCount = { [weak self] in self?.templates.count ?? 0 }
        tplTable.checked = { [weak self] r in self?.templates[r].enabled ?? false }
        tplTable.text = { [weak self] r, col in
            guard let self = self else { return "" }
            let t = self.templates[r]
            switch col {
            case "name": return t.name
            case "ext": return t.ext
            case "base": return t.baseName
            default: return t.sourceText
            }
        }
        tplTable.textColor = { [weak self] r, _ in
            guard let t = self?.templates[r] else { return .labelColor }
            if t.validationError != nil { return .systemOrange }
            return t.enabled ? .labelColor : .secondaryLabelColor
        }
        tplTable.onCheck = { [weak self] r, on in
            self?.templates[r].enabled = on
            self?.saveTemplates()
        }
        tplTable.onEdit = { [weak self] r, col, value in
            guard let self = self, r < self.templates.count else { return }
            let v = value.trimmingCharacters(in: .whitespaces)
            switch col {
            case "name": self.templates[r].name = v
            case "ext": self.templates[r].ext = v.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            case "base": self.templates[r].baseName = v
            default: return
            }
            self.saveTemplates()
        }
        tplTable.onSelect = { [weak self] in self?.updateTemplateState() }
        v.addSubview(tplTable.scroll)

        var x: CGFloat = 12
        let by = listY - 30
        button(NSButton(title: "添加文本模板", target: nil, action: nil), #selector(addTextTemplate), in: v, x: &x, y: by)
        button(NSButton(title: "添加文件模板…", target: nil, action: nil), #selector(addFileTemplate), in: v, x: &x, y: by)
        button(tplEdit, #selector(editTemplateText), in: v, x: &x, y: by)
        button(tplRemove, #selector(removeTemplate), in: v, x: &x, y: by)
        button(tplUp, #selector(templateUp), in: v, x: &x, y: by)
        button(tplDown, #selector(templateDown), in: v, x: &x, y: by)

        var x2: CGFloat = 12
        button(NSButton(title: "恢复内置模板", target: nil, action: nil), #selector(resetTemplates), in: v, x: &x2, y: by - 28)

        tplStatus.font = NSFont.systemFont(ofSize: 11)
        tplStatus.frame = NSRect(x: 12, y: 8, width: size.width - 24, height: 16)
        tplStatus.autoresizingMask = [.width]
        tplStatus.lineBreakMode = .byTruncatingTail
        v.addSubview(tplStatus)

        tplTable.reload(select: 0)
        return v
    }

    private func saveTemplates() {
        S.templates = templates
        tplTable.reload()
    }

    private func updateTemplateState() {
        let r = tplTable.selectedRow
        let has = r >= 0 && r < templates.count
        tplRemove.isEnabled = has
        tplUp.isEnabled = has && r > 0
        tplDown.isEnabled = has && r < templates.count - 1
        tplEdit.isEnabled = has && templates[r].source == .text
        if has, let err = templates[r].validationError {
            tplStatus.stringValue = "⚠️ 「\(templates[r].name)」：\(err)"
            tplStatus.textColor = .systemOrange
        } else {
            let n = templates.filter { $0.enabled && $0.validationError == nil }.count
            tplStatus.stringValue = "已启用 \(n) 个模板 · 共 \(templates.count) 个"
            tplStatus.textColor = .secondaryLabelColor
        }
    }

    @objc private func addTextTemplate() {
        templates.append(ContextTemplate(name: "新模板", ext: "txt", baseName: "未命名", source: .text))
        S.templates = templates
        tplTable.reload(select: templates.count - 1)
        editTemplateText()
    }

    @objc private func addFileTemplate() {
        let panel = NSOpenPanel()
        panel.message = "选择一个文件作为模板（新建时会复制它）"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "添加"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let base = url.deletingPathExtension().lastPathComponent
        templates.append(ContextTemplate(name: base, ext: url.pathExtension, baseName: base, source: .file, path: url.path))
        S.templates = templates
        tplTable.reload(select: templates.count - 1)
    }

    @objc private func editTemplateText() {
        window?.makeFirstResponder(nil)
        let row = tplTable.selectedRow
        guard row >= 0, row < templates.count, templates[row].source == .text, let w = window else { return }
        let id = templates[row].id
        let alert = NSAlert()
        alert.messageText = "「\(templates[row].name)」的初始文本"
        alert.informativeText = "新建文件时写入这些内容，留空则创建空白文件。"
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 200))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let tv = NSTextView(frame: scroll.bounds)
        tv.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        tv.isRichText = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.autoresizingMask = [.width]
        tv.string = templates[row].text
        scroll.documentView = tv
        alert.accessoryView = scroll
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = tv
        alert.beginSheetModal(for: w) { [weak self] resp in
            guard resp == .alertFirstButtonReturn, let self = self,
                  let i = self.templates.firstIndex(where: { $0.id == id }) else { return }
            self.templates[i].text = tv.string
            self.saveTemplates()
        }
    }

    @objc private func removeTemplate() {
        let r = tplTable.selectedRow
        guard r >= 0, r < templates.count else { return }
        templates.remove(at: r)
        S.templates = templates
        tplTable.reload(select: min(r, templates.count - 1))
    }

    @objc private func templateUp() { moveTemplate(-1) }
    @objc private func templateDown() { moveTemplate(1) }

    private func moveTemplate(_ d: Int) {
        let r = tplTable.selectedRow, to = r + d
        guard r >= 0, to >= 0, to < templates.count else { return }
        templates.swapAt(r, to)
        S.templates = templates
        tplTable.reload(select: to)
    }

    @objc private func resetTemplates() {
        let alert = NSAlert()
        alert.messageText = "恢复内置模板？"
        alert.informativeText = "当前的模板列表会被替换为内置的 \(ContextTemplate.presets.count) 个模板，自定义的模板将被删除。"
        alert.addButton(withTitle: "恢复")
        alert.addButton(withTitle: "取消")
        guard let w = window else { return }
        alert.beginSheetModal(for: w) { [weak self] resp in
            guard resp == .alertFirstButtonReturn, let self = self else { return }
            self.templates = ContextTemplate.presets
            S.templates = self.templates
            self.tplTable.reload(select: 0)
        }
    }

    // MARK: 常用目录

    private func buildFolders(_ size: NSSize) -> NSView {
        let v = pane(size)
        label("「常用目录」「发送到」「保存到文件夹」共用这一份列表。名称可以双击修改。",
              in: v, y: size.height - 34, secondary: true)

        let listH: CGFloat = 270
        let listY = size.height - 44 - listH
        folderTable = ListTable(frame: NSRect(x: 12, y: listY, width: size.width - 24, height: listH), columns: [
            .init(id: "name", title: "名称", width: 140, editable: true),
            .init(id: "path", title: "路径", width: 100, flexible: true),
        ])
        folderTable.rowCount = { [weak self] in self?.folders.count ?? 0 }
        folderTable.text = { [weak self] r, col in
            guard let f = self?.folders[r] else { return "" }
            return col == "name" ? f.name : (f.path as NSString).abbreviatingWithTildeInPath
        }
        folderTable.textColor = { [weak self] r, _ in (self?.folders[r].exists ?? true) ? .labelColor : .systemOrange }
        folderTable.onEdit = { [weak self] r, col, value in
            guard let self = self, r < self.folders.count, col == "name" else { return }
            let v = value.trimmingCharacters(in: .whitespaces)
            if !v.isEmpty { self.folders[r].name = v }
            S.folders = self.folders
            self.folderTable.reload()
        }
        folderTable.onSelect = { [weak self] in
            guard let self = self else { return }
            let r = self.folderTable.selectedRow
            let has = r >= 0 && r < self.folders.count
            self.folderRemove.isEnabled = has
            self.folderUp.isEnabled = has && r > 0
            self.folderDown.isEnabled = has && r < self.folders.count - 1
        }
        v.addSubview(folderTable.scroll)

        var x: CGFloat = 12
        let by = listY - 30
        button(NSButton(title: "添加目录…", target: nil, action: nil), #selector(addFolder), in: v, x: &x, y: by)
        button(folderRemove, #selector(removeFolder), in: v, x: &x, y: by)
        button(folderUp, #selector(folderMoveUp), in: v, x: &x, y: by)
        button(folderDown, #selector(folderMoveDown), in: v, x: &x, y: by)
        button(NSButton(title: "恢复默认", target: nil, action: nil), #selector(resetFolders), in: v, x: &x, y: by)

        folderTable.reload(select: 0)
        return v
    }

    @objc private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "添加"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !folders.contains(where: { $0.path == url.path }) {
            folders.append(ContextFolder(name: url.lastPathComponent, path: url.path))
        }
        S.folders = folders
        folderTable.reload(select: folders.count - 1)
    }

    @objc private func removeFolder() {
        let r = folderTable.selectedRow
        guard r >= 0, r < folders.count else { return }
        folders.remove(at: r)
        S.folders = folders
        folderTable.reload(select: min(r, folders.count - 1))
    }

    @objc private func folderMoveUp() { moveFolder(-1) }
    @objc private func folderMoveDown() { moveFolder(1) }

    private func moveFolder(_ d: Int) {
        let r = folderTable.selectedRow, to = r + d
        guard r >= 0, to >= 0, to < folders.count else { return }
        folders.swapAt(r, to)
        S.folders = folders
        folderTable.reload(select: to)
    }

    @objc private func resetFolders() {
        folders = ContextFolder.presets
        S.folders = folders
        folderTable.reload(select: 0)
    }
}
