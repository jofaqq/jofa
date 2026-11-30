import AppKit

final class FileOutlineView: NSOutlineView {
    weak var host: FolderViewController?

    override func keyDown(with event: NSEvent) {
        if host?.handleKeyDown(event) == true { return }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let host else { return nil }
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        let url = row >= 0 ? (item(atRow: row) as? ListLayoutController.Node)?.item.url : nil
        return ContextMenuRouter.menu(for: host, clicked: url)
    }
}

/// 列表布局：多列、可排序、文件夹可展开（树形）
final class ListLayoutController: NSViewController, FileLayout, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate {

    final class Node: NSObject {
        let item: FileItem
        weak var parent: Node?
        var children: [Node]?
        init(_ item: FileItem, parent: Node?) {
            self.item = item
            self.parent = parent
        }
    }

    weak var host: FolderViewController?

    private let outline = FileOutlineView()
    private var roots: [Node] = []
    private var nodes: [String: Node] = [:]
    private var expanded = Set<String>()
    private var watchers: [String: DirectoryWatcher] = [:]
    private var isRebuilding = false
    private var isApplyingSettings = false

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    private static let columnDefs: [(id: String, title: String, width: CGFloat, min: CGFloat, key: SortKey)] = [
        ("name", "名称", 320, 160, .name),
        ("date", "修改日期", 160, 110, .date),
        ("size", "大小", 90, 60, .size),
        ("kind", "种类", 150, 80, .kind),
    ]

    // MARK: - FileLayout

    var focusView: NSView { outline }
    var visibleCount: Int { host?.items.count ?? 0 }
    var activeDirectory: URL? { nil }

    var selectedURLs: [URL] {
        outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? Node)?.item.url }
    }

    override func loadView() {
        for def in Self.columnDefs {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(def.id))
            col.title = def.title
            col.width = def.width
            col.minWidth = def.min
            col.sortDescriptorPrototype = NSSortDescriptor(key: def.key.rawValue, ascending: true)
            outline.addTableColumn(col)
        }
        outline.outlineTableColumn = outline.tableColumns.first
        outline.autoresizesOutlineColumn = false
        outline.indentationPerLevel = 14
        outline.usesAlternatingRowBackgroundColors = true
        outline.allowsMultipleSelection = true
        outline.allowsColumnReordering = true
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.rowHeight = 22
        outline.host = host
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked)
        outline.registerForDraggedTypes([.fileURL])
        outline.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: true)
        outline.setDraggingSourceOperationMask([.copy], forLocal: false)
        outline.draggingDestinationFeedbackStyle = .regular

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        view = scroll

        NotificationCenter.default.addObserver(
            self, selector: #selector(columnResized), name: NSOutlineView.columnDidResizeNotification, object: outline)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    func applySettings() {
        guard isViewLoaded, let host else { return }
        outline.host = host
        isApplyingSettings = true
        defer { isApplyingSettings = false }

        for (index, col) in outline.tableColumns.enumerated() {
            let id = col.identifier.rawValue
            if id != "name" { col.isHidden = host.settings.hiddenColumns.contains(id) }
            if let width = host.settings.columnWidths[id] {
                col.width = CGFloat(width)
            } else {
                col.width = Self.columnDefs[index].width
            }
        }
        outline.sortDescriptors = [NSSortDescriptor(key: host.settings.sortKey.rawValue, ascending: host.settings.sortAscending)]
    }

    func reload() {
        guard isViewLoaded, let host else { return }
        let selected = selectedURLs
        isRebuilding = true
        nodes.removeAll()
        watchers.removeAll()
        roots = host.items.map { makeNode($0, parent: nil) }
        outline.reloadData()
        if !host.isSearchMode { restoreExpansion(roots) }
        isRebuilding = false
        select(selected)
    }

    func select(_ urls: [URL]) {
        guard !urls.isEmpty else {
            if outline.selectedRow >= 0 { outline.deselectAll(nil) }
            return
        }
        let rows = IndexSet(urls.compactMap { url -> Int? in
            guard let node = nodes[url.standardizedFileURL.path] else { return nil }
            let row = outline.row(forItem: node)
            return row >= 0 ? row : nil
        })
        outline.selectRowIndexes(rows, byExtendingSelection: false)
        if let first = rows.first { outline.scrollRowToVisible(first) }
    }

    // MARK: - 节点

    private func makeNode(_ item: FileItem, parent: Node?) -> Node {
        let node = Node(item, parent: parent)
        nodes[item.url.standardizedFileURL.path] = node
        return node
    }

    private func loadChildren(of node: Node) -> [Node] {
        if let children = node.children { return children }
        guard let host, node.item.isNavigable else {
            node.children = []
            return []
        }
        let loaded = (try? FileSystemService.loadItems(at: node.item.url, showHidden: host.settings.showHidden)) ?? []
        let kids = host.sorted(loaded).map { makeNode($0, parent: node) }
        node.children = kids
        return kids
    }

    private func restoreExpansion(_ list: [Node]) {
        for node in list where node.item.isNavigable && expanded.contains(node.item.url.standardizedFileURL.path) {
            outline.expandItem(node)
            addWatcher(for: node)
            restoreExpansion(node.children ?? [])
        }
    }

    private func addWatcher(for node: Node) {
        let path = node.item.url.standardizedFileURL.path
        guard watchers[path] == nil else { return }
        watchers[path] = DirectoryWatcher(url: node.item.url) { [weak self] in self?.host?.reload() }
    }

    // MARK: - 数据源

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? Node else { return roots.count }
        return loadChildren(of: node).count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? Node else { return roots[index] }
        return loadChildren(of: node)[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? Node, let host else { return false }
        return node.item.isNavigable && !host.isSearchMode
    }

    // MARK: - 展开状态

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !isRebuilding, let node = notification.userInfo?["NSObject"] as? Node else { return }
        expanded.insert(node.item.url.standardizedFileURL.path)
        addWatcher(for: node)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !isRebuilding, let node = notification.userInfo?["NSObject"] as? Node else { return }
        let path = node.item.url.standardizedFileURL.path
        expanded.remove(path)
        for key in watchers.keys where key == path || key.hasPrefix(path + "/") {
            watchers.removeValue(forKey: key)
        }
    }

    // MARK: - 单元格

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node, let column = tableColumn else { return nil }
        let entry = node.item
        let id = column.identifier
        let cell = outlineView.makeView(withIdentifier: id, owner: self) as? FileCellView ?? FileCellView(identifier: id)

        switch id.rawValue {
        case "name":
            let icon = NSWorkspace.shared.icon(forFile: entry.url.path)
            icon.size = NSSize(width: 16, height: 16)
            cell.set(text: entry.name, icon: icon)
            cell.toolTip = entry.url.path
        case "date":
            cell.set(text: entry.modificationDate.map(Self.dateFormatter.string(from:)) ?? "--", secondary: true)
        case "size":
            let text = entry.isDirectory ? "--" : entry.size.map { Self.byteFormatter.string(fromByteCount: $0) } ?? "--"
            cell.set(text: text, secondary: true, alignRight: true)
        default:
            cell.set(text: entry.kind, secondary: true)
        }
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        host?.selectionChanged()
    }

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !isApplyingSettings, let descriptor = outline.sortDescriptors.first,
              let key = descriptor.key.flatMap(SortKey.init(rawValue:)) else { return }
        host?.setSort(key, ascending: descriptor.ascending)
    }

    @objc private func columnResized(_ note: Notification) {
        guard !isApplyingSettings, let host else { return }
        var widths: [String: Double] = [:]
        for col in outline.tableColumns { widths[col.identifier.rawValue] = Double(col.width) }
        host.rememberColumnWidths(widths)
    }

    @objc private func doubleClicked() {
        // 双击空白处：回到上一级
        guard let node = outline.item(atRow: outline.clickedRow) as? Node else {
            host?.goUp()
            return
        }
        host?.open(node.item)
    }

    // MARK: - 重命名

    func beginRename(_ url: URL) {
        guard let node = nodes[url.standardizedFileURL.path] else { return }
        let row = outline.row(forItem: node)
        guard row >= 0 else { return }
        outline.scrollRowToVisible(row)
        view.window?.makeFirstResponder(outline)
        guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? FileCellView,
              let field = cell.textField else { return }
        field.isEditable = true
        field.delegate = self
        outline.editColumn(0, row: row, with: nil, select: true)

        if let editor = field.currentEditor() {
            let base = (node.item.name as NSString).deletingPathExtension as NSString
            editor.selectedRange = NSRange(location: 0, length: base.length)
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        field.isEditable = false
        let row = outline.row(for: field)
        view.window?.makeFirstResponder(outline)
        guard row >= 0, let node = outline.item(atRow: row) as? Node else { return }

        let newName = field.stringValue
        field.stringValue = node.item.name
        let movement = obj.userInfo?["NSTextMovement"] as? Int
        if movement == NSTextMovement.cancel.rawValue {
            host?.editingDidEnd()
            return
        }
        host?.finishRename(url: node.item.url, newName: newName)
    }

    // MARK: - 拖拽

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        (item as? Node)?.item.url as NSURL?
    }

    /// 放在文件夹上放入该文件夹；放在文件上放入它所在的文件夹；其他放入当前文件夹
    private func dropTarget(item: Any?) -> (url: URL, node: Node?) {
        if let node = item as? Node {
            if node.item.isNavigable { return (node.item.url, node) }
            if let parent = node.parent { return (parent.item.url, parent) }
        }
        return (host?.currentURL ?? URL(fileURLWithPath: "/"), nil)
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
                     proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard let host else { return [] }
        let target = dropTarget(item: item)
        outlineView.setDropItem(target.node, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return host.dragOperation(for: info, destination: target.url)
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo,
                     item: Any?, childIndex index: Int) -> Bool {
        host?.performDrop(info, destination: dropTarget(item: item).url) ?? false
    }
}

/// 图标 + 文本的单元格
final class FileCellView: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private var iconWidth: NSLayoutConstraint!
    private var labelLeading: NSLayoutConstraint!

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier

        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        addSubview(label)
        imageView = icon
        textField = label

        iconWidth = icon.widthAnchor.constraint(equalToConstant: 16)
        labelLeading = label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.heightAnchor.constraint(equalToConstant: 16),
            iconWidth, labelLeading,
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(text: String, icon image: NSImage? = nil, secondary: Bool = false, alignRight: Bool = false) {
        label.stringValue = text
        label.textColor = secondary ? .secondaryLabelColor : .labelColor
        label.alignment = alignRight ? .right : .left
        icon.image = image
        iconWidth.constant = image == nil ? 0 : 16
        labelLeading.constant = image == nil ? 2 : 6
    }
}
