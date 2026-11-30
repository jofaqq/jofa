import AppKit

final class ColumnTableView: NSTableView {
    var onKey: ((NSEvent) -> Bool)?
    var onContextMenu: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        onContextMenu?(row(at: convert(event.locationInWindow, from: nil)))
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }
}

/// 分栏里的单元格：图标 + 名称 + 文件夹箭头
private final class ColumnCellView: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let chevron = NSImageView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        icon.translatesAutoresizingMaskIntoConstraints = false
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        chevron.contentTintColor = .tertiaryLabelColor
        chevron.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)

        addSubview(icon)
        addSubview(label)
        addSubview(chevron)
        imageView = icon
        textField = label

        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: chevron.leadingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 10),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(_ item: FileItem) {
        label.stringValue = item.name
        let image = NSWorkspace.shared.icon(forFile: item.url.path)
        image.size = NSSize(width: 16, height: 16)
        icon.image = image
        chevron.isHidden = !item.isNavigable
        toolTip = item.url.path
    }
}

/// 分栏中的一列：显示一个文件夹的内容
final class ColumnPane: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    static let width: CGFloat = 240

    let url: URL
    let container = NSView()
    let table = ColumnTableView()
    private(set) var items: [FileItem] = []

    private unowned let layout: ColumnLayoutController
    private var watcher: DirectoryWatcher?
    private var generation = 0
    private var isRestoring = false

    init(url: URL, layout: ColumnLayoutController, watch: Bool) {
        self.url = url
        self.layout = layout
        super.init()

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 24
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: true)
        table.setDraggingSourceOperationMask([.copy], forLocal: false)
        table.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        table.onContextMenu = { [weak self] row in
            guard let self, let host = self.layout.host else { return nil }
            let url = self.items.indices.contains(row) ? self.items[row].url : nil
            if let url {
                if !self.selectedItems.contains(where: { samePath($0.url, url) }) { self.select(url) }
            }
            return ContextMenuRouter.menu(for: host, clicked: url)
        }

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false

        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scroll)
        container.addSubview(line)
        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: Self.width),
            scroll.topAnchor.constraint(equalTo: container.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: line.leadingAnchor),
            line.topAnchor.constraint(equalTo: container.topAnchor),
            line.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            line.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            line.widthAnchor.constraint(equalToConstant: 1),
        ])

        if watch {
            watcher = DirectoryWatcher(url: url) { [weak self] in self?.load() }
        }
    }

    func teardown() {
        watcher = nil
        generation += 1
    }

    var selectedItems: [FileItem] {
        table.selectedRowIndexes.compactMap { items.indices.contains($0) ? items[$0] : nil }
    }

    // MARK: - 载入

    func load() {
        guard let host = layout.host, table.currentEditor() == nil else { return }
        generation += 1
        let current = generation
        let target = url
        let hidden = host.settings.showHidden
        let keep = selectedItems.map(\.url)

        DispatchQueue.global(qos: .userInitiated).async {
            let list = (try? FileSystemService.loadItems(at: target, showHidden: hidden)) ?? []
            DispatchQueue.main.async { [weak self] in
                guard let self, current == self.generation, let host = self.layout.host else { return }
                self.items = host.sorted(list)
                self.isRestoring = true
                self.table.reloadData()
                self.restore(keep)
                self.isRestoring = false
                self.layout.paneDidLoad(self)
            }
        }
    }

    private func restore(_ urls: [URL]) {
        let rows = IndexSet(items.enumerated().filter { entry in urls.contains { samePath($0, entry.element.url) } }.map(\.offset))
        table.selectRowIndexes(rows, byExtendingSelection: false)
    }

    func select(_ target: URL) {
        guard let row = items.firstIndex(where: { samePath($0.url, target) }) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    // MARK: - 键盘

    private func handleKey(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
        if mods.isEmpty {
            switch event.keyCode {
            case 124: layout.moveRight(from: self); return true
            case 123: layout.moveLeft(from: self); return true
            default: break
            }
        }
        return layout.host?.handleKeyDown(event) ?? false
    }

    @objc private func doubleClicked() {
        guard items.indices.contains(table.clickedRow) else { return }
        layout.host?.open(items[table.clickedRow])
    }

    // MARK: - 数据源

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let id = NSUserInterfaceItemIdentifier("columnCell")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? ColumnCellView ?? {
            let created = ColumnCellView(frame: .zero)
            created.identifier = id
            return created
        }()
        cell.set(items[row])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isRestoring else { return }
        layout.paneSelectionChanged(self)
    }

    // MARK: - 重命名

    func beginRename(_ target: URL) {
        guard let row = items.firstIndex(where: { samePath($0.url, target) }) else { return }
        table.scrollRowToVisible(row)
        table.window?.makeFirstResponder(table)
        guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView,
              let field = cell.textField else { return }
        field.isEditable = true
        field.delegate = self
        table.editColumn(0, row: row, with: nil, select: true)
        if let editor = field.currentEditor() {
            let base = (items[row].name as NSString).deletingPathExtension as NSString
            editor.selectedRange = NSRange(location: 0, length: base.length)
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        field.isEditable = false
        let row = table.row(for: field)
        table.window?.makeFirstResponder(table)
        guard items.indices.contains(row) else { return }

        let item = items[row]
        let newName = field.stringValue
        field.stringValue = item.name
        if (obj.userInfo?["NSTextMovement"] as? Int) == NSTextMovement.cancel.rawValue {
            layout.host?.editingDidEnd()
            return
        }
        layout.host?.finishRename(url: item.url, newName: newName)
    }

    // MARK: - 拖拽

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        items.indices.contains(row) ? items[row].url as NSURL : nil
    }

    private func dropDestination(row: Int, operation: NSTableView.DropOperation) -> URL {
        if operation == .on, items.indices.contains(row), items[row].isNavigable { return items[row].url }
        return url
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo,
                   proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard let host = layout.host else { return [] }
        let onFolder = dropOperation == .on && items.indices.contains(row) && items[row].isNavigable
        if !onFolder { tableView.setDropRow(-1, dropOperation: .on) }
        return host.dragOperation(for: info, destination: dropDestination(row: row, operation: dropOperation))
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
                   row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        layout.host?.performDrop(info, destination: dropDestination(row: row, operation: dropOperation)) ?? false
    }
}

/// 分栏最右侧的预览列：选中文件时显示缩略图和详细信息
final class ColumnPreviewView: NSView {
    static let width: CGFloat = 300
    let item: FileItem

    private let picture = NSImageView()

    init(item: FileItem) {
        self.item = item
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.image = NSWorkspace.shared.icon(forFile: item.url.path)
        picture.translatesAutoresizingMaskIntoConstraints = false

        let name = NSTextField(wrappingLabelWithString: item.name)
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        name.alignment = .center

        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let sizeText = item.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "--"
        let modified = item.modificationDate.map(formatter.string(from:)) ?? "--"

        func detail(_ title: String, _ value: String) -> NSView {
            let key = NSTextField(labelWithString: title)
            key.font = .systemFont(ofSize: 11)
            key.textColor = .secondaryLabelColor
            key.setContentHuggingPriority(.required, for: .horizontal)
            key.alignment = .right
            key.widthAnchor.constraint(equalToConstant: 52).isActive = true
            let val = NSTextField(wrappingLabelWithString: value)
            val.font = .systemFont(ofSize: 11)
            val.isSelectable = true
            let row = NSStackView(views: [key, val])
            row.orientation = .horizontal
            row.alignment = .firstBaseline
            row.spacing = 8
            return row
        }

        let details = NSStackView(views: [
            detail("种类", item.kind), detail("大小", sizeText), detail("修改", modified),
            detail("位置", item.url.deletingLastPathComponent().path),
        ])
        details.orientation = .vertical
        details.alignment = .leading
        details.spacing = 6

        let stack = NSStackView(views: [picture, name, details])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.width),
            picture.widthAnchor.constraint(equalToConstant: 200),
            picture.heightAnchor.constraint(equalToConstant: 200),
            name.widthAnchor.constraint(lessThanOrEqualToConstant: Self.width - 32),
            details.widthAnchor.constraint(equalToConstant: Self.width - 32),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        ])

        let path = item.url.path
        ThumbnailLoader.shared.thumbnail(for: item, size: 256) { [weak self] image in
            guard let self, self.item.url.path == path else { return }
            self.picture.image = image
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 分栏布局（Miller 列）：逐级向右展开，最右侧是预览列
final class ColumnLayoutController: NSViewController, FileLayout {
    weak var host: FolderViewController?

    private let scroll = NSScrollView()
    private let stack = NSStackView()
    private var panes: [ColumnPane] = []
    private var preview: ColumnPreviewView?
    private var rootURL: URL?
    private var appliedKey = ""

    var focusView: NSView {
        panes.last(where: { !$0.selectedItems.isEmpty })?.table ?? panes.first?.table ?? view
    }

    var selectedURLs: [URL] {
        panes.last(where: { !$0.selectedItems.isEmpty })?.selectedItems.map(\.url) ?? []
    }

    var activeDirectory: URL? { panes.last?.url }
    var visibleCount: Int { panes.last?.items.count ?? 0 }

    override func loadView() {
        stack.orientation = .horizontal
        stack.spacing = 0
        stack.alignment = .top

        scroll.documentView = stack
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        scroll.drawsBackground = true
        scroll.backgroundColor = .controlBackgroundColor
        view = scroll
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateStackFrame()
    }

    /// 文档视图用 frame 管理：高度跟随可视区域，宽度为各列宽度之和。
    /// 不用约束把它钉在 clip view 上，否则会反过来影响窗口尺寸。
    private func updateStackFrame() {
        let width = stack.arrangedSubviews.reduce(CGFloat(0)) { $0 + $1.fittingSize.width }
        let height = scroll.contentView.bounds.height
        let size = NSSize(width: max(width, scroll.contentView.bounds.width), height: height)
        if stack.frame.size != size || stack.frame.origin != .zero {
            stack.frame = NSRect(origin: .zero, size: size)
        }
    }

    // MARK: - FileLayout

    func applySettings() {
        guard isViewLoaded, let host else { return }
        let key = "\(host.settings.sortKey.rawValue)\(host.settings.sortAscending)\(host.settings.showHidden)"
        if key != appliedKey {
            appliedKey = key
            panes.forEach { $0.load() }
        }
    }

    func reload() {
        guard isViewLoaded, let host else { return }
        if let rootURL, samePath(rootURL, host.currentURL), !panes.isEmpty {
            panes.forEach { $0.load() }
        } else {
            rebuild(root: host.currentURL)
        }
    }

    func select(_ urls: [URL]) {
        for url in urls {
            if let pane = panes.first(where: { samePath($0.url, url.deletingLastPathComponent()) }) {
                pane.select(url)
            }
        }
    }

    func beginRename(_ url: URL) {
        panes.first(where: { samePath($0.url, url.deletingLastPathComponent()) })?.beginRename(url)
    }

    // MARK: - 列管理

    private func rebuild(root: URL) {
        panes.forEach { pane in
            pane.teardown()
            stack.removeArrangedSubview(pane.container)
            pane.container.removeFromSuperview()
        }
        panes.removeAll()
        removePreview()
        rootURL = root
        appendPane(root, watch: false)
    }

    @discardableResult
    private func appendPane(_ url: URL, watch: Bool = true) -> ColumnPane {
        let pane = ColumnPane(url: url, layout: self, watch: watch)
        panes.append(pane)
        stack.addArrangedSubview(pane.container)
        pane.container.heightAnchor.constraint(equalTo: stack.heightAnchor).isActive = true
        pane.load()
        scrollToEnd()
        return pane
    }

    /// 只保留 panes[0...index]，其后的列和预览全部移除
    private func truncate(after index: Int) {
        while panes.count > index + 1 {
            let pane = panes.removeLast()
            pane.teardown()
            stack.removeArrangedSubview(pane.container)
            pane.container.removeFromSuperview()
        }
        removePreview()
        view.needsLayout = true
    }

    private func removePreview() {
        guard let preview else { return }
        stack.removeArrangedSubview(preview)
        preview.removeFromSuperview()
        self.preview = nil
    }

    private func showPreview(_ item: FileItem) {
        let view = ColumnPreviewView(item: item)
        preview = view
        stack.addArrangedSubview(view)
        view.heightAnchor.constraint(equalTo: stack.heightAnchor).isActive = true
        scrollToEnd()
    }

    private func scrollToEnd() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.updateStackFrame()
            self.stack.layoutSubtreeIfNeeded()
            let maxX = max(0, self.stack.frame.width - self.scroll.contentView.bounds.width)
            self.scroll.contentView.scroll(to: NSPoint(x: maxX, y: 0))
            self.scroll.reflectScrolledClipView(self.scroll.contentView)
        }
    }

    // MARK: - 来自各列的回调

    func paneSelectionChanged(_ pane: ColumnPane) {
        guard let index = panes.firstIndex(where: { $0 === pane }) else { return }
        let selected = pane.selectedItems

        var wantedDirectory: URL?
        var wantedFile: FileItem?
        if selected.count == 1 {
            if selected[0].isNavigable { wantedDirectory = selected[0].url } else { wantedFile = selected[0] }
        }

        let next = panes.indices.contains(index + 1) ? panes[index + 1] : nil
        if let directory = wantedDirectory, let next, samePath(next.url, directory) {
            // 后一列已经是这个文件夹，保持不变（避免刷新时闪烁、丢失更深层的选择）
        } else if let file = wantedFile, next == nil, let preview, samePath(preview.item.url, file.url) {
            // 预览已是这个文件
        } else {
            truncate(after: index)
            if let directory = wantedDirectory {
                appendPane(directory)
            } else if let file = wantedFile {
                showPreview(file)
            }
        }
        host?.selectionChanged()
    }

    func paneDidLoad(_ pane: ColumnPane) {
        paneSelectionChanged(pane)
        host?.consumePending(in: pane.url)
    }

    func moveRight(from pane: ColumnPane) {
        guard let index = panes.firstIndex(where: { $0 === pane }), panes.indices.contains(index + 1) else { return }
        let next = panes[index + 1]
        guard !next.items.isEmpty else { return }
        view.window?.makeFirstResponder(next.table)
        if next.table.selectedRow < 0 { next.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
    }

    func moveLeft(from pane: ColumnPane) {
        guard let index = panes.firstIndex(where: { $0 === pane }), index > 0 else { return }
        view.window?.makeFirstResponder(panes[index - 1].table)
        pane.table.deselectAll(nil)
    }
}
