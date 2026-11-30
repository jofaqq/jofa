import AppKit

final class FileCollectionView: NSCollectionView {
    weak var host: FolderViewController?
    var onDoubleClick: ((IndexPath) -> Void)?
    /// 双击空白处（没有图标的位置）
    var onDoubleClickBackground: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if host?.handleKeyDown(event) == true { return }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let host else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        var url: URL?
        if let indexPath = indexPathForItem(at: point), host.items.indices.contains(indexPath.item) {
            url = host.items[indexPath.item].url
        }
        return ContextMenuRouter.menu(for: host, clicked: url)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard event.clickCount == 2 else { return }
        let point = convert(event.locationInWindow, from: nil)
        if let indexPath = indexPathForItem(at: point) {
            onDoubleClick?(indexPath)
        } else {
            onDoubleClickBackground?()
        }
    }
}

/// 单个图标项：缩略图 + 名称（最多两行）
final class IconItem: NSCollectionViewItem, NSTextFieldDelegate {
    static let identifier = NSUserInterfaceItemIdentifier("IconItem")

    private let picture = NSImageView()
    private let nameField = NSTextField(labelWithString: "")
    private var sizeConstraint: NSLayoutConstraint!
    private(set) var representedPath: String?
    private var originalName = ""
    var onRename: ((String) -> Void)?
    var onEditingEnd: (() -> Void)?

    override func loadView() {
        let root = IconItemView()
        view = root

        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.translatesAutoresizingMaskIntoConstraints = false

        nameField.alignment = .center
        nameField.maximumNumberOfLines = 2
        nameField.lineBreakMode = .byTruncatingMiddle
        nameField.font = .systemFont(ofSize: 11)
        nameField.cell?.wraps = true
        nameField.cell?.truncatesLastVisibleLine = true
        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.delegate = self

        root.addSubview(picture)
        root.addSubview(nameField)
        sizeConstraint = picture.widthAnchor.constraint(equalToConstant: 80)
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: root.topAnchor, constant: 6),
            picture.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            sizeConstraint,
            picture.heightAnchor.constraint(equalTo: picture.widthAnchor),
            nameField.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 5),
            nameField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 4),
            nameField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -4),
        ])
    }

    override var isSelected: Bool {
        didSet { (view as? IconItemView)?.selected = isSelected }
    }

    func configure(_ item: FileItem, iconSize: CGFloat) {
        representedPath = item.url.path
        originalName = item.name
        nameField.stringValue = item.name
        sizeConstraint.constant = iconSize

        let fallback = NSWorkspace.shared.icon(forFile: item.url.path)
        picture.image = fallback
        picture.shadow = nil
        guard !item.isNavigable else { return }

        let path = item.url.path
        ThumbnailLoader.shared.thumbnail(for: item, size: iconSize) { [weak self] image in
            guard let self, self.representedPath == path else { return }
            self.picture.image = image
            // 文档缩略图是白底纸张，在白色背景上加一点阴影才看得出边界
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            shadow.shadowBlurRadius = 3
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            self.picture.shadow = shadow
        }
    }

    // MARK: - 重命名

    func beginEditing() {
        nameField.isEditable = true
        nameField.isSelectable = true
        nameField.maximumNumberOfLines = 1
        view.window?.makeFirstResponder(nameField)
        if let editor = nameField.currentEditor() {
            let base = (originalName as NSString).deletingPathExtension as NSString
            editor.selectedRange = NSRange(location: 0, length: base.length)
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        nameField.isEditable = false
        nameField.maximumNumberOfLines = 2
        let newName = nameField.stringValue
        nameField.stringValue = originalName
        let movement = obj.userInfo?["NSTextMovement"] as? Int
        if movement == NSTextMovement.cancel.rawValue {
            onEditingEnd?()
        } else {
            onRename?(newName)
        }
    }
}

private final class IconItemView: NSView {
    var selected = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        guard selected else { return }
        NSColor.selectedContentBackgroundColor.withAlphaComponent(0.35).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 8, yRadius: 8).fill()
    }
}

/// 图标/缩略图布局
final class IconLayoutController: NSViewController, FileLayout, NSCollectionViewDataSource, NSCollectionViewDelegate {
    weak var host: FolderViewController?

    private let collection = FileCollectionView()
    private let flow = NSCollectionViewFlowLayout()
    private var indexByPath: [String: Int] = [:]
    private var lastIconSize: Double = 0

    var focusView: NSView { collection }
    var visibleCount: Int { host?.items.count ?? 0 }
    var activeDirectory: URL? { nil }

    var selectedURLs: [URL] {
        guard let items = host?.items else { return [] }
        return collection.selectionIndexPaths.map(\.item).sorted().compactMap { items.indices.contains($0) ? items[$0].url : nil }
    }

    override func loadView() {
        flow.minimumInteritemSpacing = 8
        flow.minimumLineSpacing = 10
        flow.sectionInset = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)

        collection.collectionViewLayout = flow
        collection.dataSource = self
        collection.delegate = self
        collection.isSelectable = true
        collection.allowsMultipleSelection = true
        collection.backgroundColors = [.controlBackgroundColor]
        collection.host = host
        collection.register(IconItem.self, forItemWithIdentifier: IconItem.identifier)
        collection.registerForDraggedTypes([.fileURL])
        collection.setDraggingSourceOperationMask([.copy, .move, .link], forLocal: true)
        collection.setDraggingSourceOperationMask([.copy], forLocal: false)
        collection.onDoubleClick = { [weak self] indexPath in
            guard let items = self?.host?.items, items.indices.contains(indexPath.item) else { return }
            self?.host?.open(items[indexPath.item])
        }
        collection.onDoubleClickBackground = { [weak self] in self?.host?.goUp() }

        let scroll = NSScrollView()
        scroll.documentView = collection
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .controlBackgroundColor
        view = scroll
    }

    func applySettings() {
        guard isViewLoaded, let host else { return }
        collection.host = host
        let size = host.settings.iconSize
        flow.itemSize = NSSize(width: size + 28, height: size + 52)
        if lastIconSize != size {
            lastIconSize = size
            flow.invalidateLayout()
            collection.reloadData()
        }
    }

    func reload() {
        guard isViewLoaded, let host else { return }
        let selected = selectedURLs
        indexByPath = [:]
        for (index, item) in host.items.enumerated() { indexByPath[item.url.standardizedFileURL.path] = index }
        collection.reloadData()
        select(selected)
    }

    func select(_ urls: [URL]) {
        let paths = Set(urls.compactMap { indexByPath[$0.standardizedFileURL.path] }.map { IndexPath(item: $0, section: 0) })
        collection.selectionIndexPaths = paths
        if let first = paths.min(by: { $0.item < $1.item }) {
            collection.scrollToItems(at: [first], scrollPosition: .nearestHorizontalEdge)
        }
    }

    func beginRename(_ url: URL) {
        guard let index = indexByPath[url.standardizedFileURL.path] else { return }
        let indexPath = IndexPath(item: index, section: 0)
        collection.scrollToItems(at: [indexPath], scrollPosition: .centeredVertically)
        collection.layoutSubtreeIfNeeded()
        guard let item = collection.item(at: indexPath) as? IconItem else { return }
        item.onRename = { [weak self] name in self?.host?.finishRename(url: url, newName: name) }
        item.onEditingEnd = { [weak self] in self?.host?.editingDidEnd() }
        item.beginEditing()
    }

    // MARK: - 数据源

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        host?.items.count ?? 0
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: IconItem.identifier, for: indexPath)
        if let icon = item as? IconItem, let host, host.items.indices.contains(indexPath.item) {
            icon.configure(host.items[indexPath.item], iconSize: CGFloat(host.settings.iconSize))
        }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        host?.selectionChanged()
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        host?.selectionChanged()
    }

    // MARK: - 拖拽

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool { true }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        guard let items = host?.items, items.indices.contains(indexPath.item) else { return nil }
        return items[indexPath.item].url as NSURL
    }

    private func dropDestination(indexPath: IndexPath, operation: NSCollectionView.DropOperation) -> URL {
        if operation == .on, let items = host?.items, items.indices.contains(indexPath.item), items[indexPath.item].isNavigable {
            return items[indexPath.item].url
        }
        return host?.currentURL ?? URL(fileURLWithPath: "/")
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo,
                        proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        guard let host else { return [] }
        let indexPath = proposedDropIndexPath.pointee as IndexPath
        let destination = dropDestination(indexPath: indexPath, operation: proposedDropOperation.pointee)
        return host.dragOperation(for: draggingInfo, destination: destination)
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo,
                        indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        host?.performDrop(draggingInfo, destination: dropDestination(indexPath: indexPath, operation: dropOperation)) ?? false
    }
}
