import AppKit

private final class SidebarNode: NSObject {
    let title: String
    let symbol: String?
    let url: URL?
    let isCustom: Bool
    let isVolume: Bool
    let canEject: Bool
    let isVirtual: Bool
    /// 在「位置」里排序用的标识：内置项 `b:xxx`，自定义项 `p:路径`
    let id: String
    var children: [SidebarNode]

    var isSection: Bool { url == nil }

    init(title: String, symbol: String? = nil, url: URL? = nil, isCustom: Bool = false,
         isVolume: Bool = false, canEject: Bool = false, isVirtual: Bool = false,
         id: String = "", children: [SidebarNode] = []) {
        self.title = title
        self.symbol = symbol
        self.url = url
        self.isCustom = isCustom
        self.isVolume = isVolume
        self.canEject = canEject
        self.isVirtual = isVirtual
        self.id = id
        self.children = children
    }
}

/// 用户自定义的“位置”，以路径数组保存在 UserDefaults
enum CustomPlaces {
    private static let key = "customPlaces"
    private static let orderKey = "sidebarOrder"

    static var paths: [String] {
        get { UserDefaults.standard.stringArray(forKey: key) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// 「位置」里所有项（内置 + 自定义）的显示顺序
    static var order: [String] {
        get { UserDefaults.standard.stringArray(forKey: orderKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: orderKey) }
    }

    static func id(forPath path: String) -> String {
        "p:" + URL(fileURLWithPath: path).standardizedFileURL.path
    }
}

/// 侧边栏「位置」的排序计算：内置项（个人、最近使用……）和自定义位置可以任意互换位置
enum SidebarOrder {
    private static let trashID = "b:trash"

    /// 把保存的顺序和当前实际存在的项合并：
    /// 保存里没有的新项，自定义项放在废纸篓前面，其余放最后；已经不存在的项丢掉
    static func arrange(defaults: [String], saved: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for id in saved where defaults.contains(id) && seen.insert(id).inserted { result.append(id) }
        for id in defaults where seen.insert(id).inserted {
            if id.hasPrefix("p:"), let t = result.firstIndex(of: trashID) {
                result.insert(id, at: t)
            } else {
                result.append(id)
            }
        }
        return result
    }

    /// 把 moving 里的项移到 index（按放下前的显示位置计，-1 表示最后），保持它们原有的先后
    static func move(_ order: [String], moving: [String], insertAt index: Int) -> [String] {
        let movingSet = Set(moving)
        guard order.contains(where: { movingSet.contains($0) }) else { return order }
        let target = index < 0 ? order.count : min(index, order.count)

        var kept: [String] = []
        var ordered: [String] = []
        var removedBefore = 0
        for (i, id) in order.enumerated() {
            if movingSet.contains(id) {
                if i < target { removedBefore += 1 }
                ordered.append(id)
            } else {
                kept.append(id)
            }
        }
        kept.insert(contentsOf: ordered, at: max(0, min(target - removedBefore, kept.count)))
        return kept
    }

    /// 在 index 处插入新项（已存在的忽略）
    static func insert(_ order: [String], new: [String], at index: Int) -> [String] {
        var result = order
        var at = index < 0 ? result.count : min(index, result.count)
        for id in new where !result.contains(id) {
            result.insert(id, at: at)
            at += 1
        }
        return result
    }
}

private final class SidebarOutlineView: NSOutlineView {
    var onDeleteKey: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        // 51 = Delete(⌫)，117 = Forward Delete
        if event.keyCode == 51 || event.keyCode == 117 {
            onDeleteKey?()
        } else {
            super.keyDown(with: event)
        }
    }
}

final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate {
    var onSelect: ((URL) -> Void)?
    /// 磁盘成功弹出后回调（让还停在这块盘里的标签页退出来）
    var onEject: ((URL) -> Void)?

    private let outlineView = SidebarOutlineView()
    private var sections: [SidebarNode] = []
    private var currentURL: URL?
    private var suppressSelection = false

    override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.indentationPerLevel = 0
        outlineView.floatsGroupRows = false
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.registerForDraggedTypes([.fileURL, Self.placeDragType])
        outlineView.draggingDestinationFeedbackStyle = .sourceList
        outlineView.onDeleteKey = { [weak self] in self?.removeSelectedCustomPlace() }

        let scroll = NSScrollView()
        scroll.documentView = outlineView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        view = scroll

        rebuild()

        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(self, selector: #selector(volumesChanged), name: name, object: nil)
        }
    }

    deinit { NSWorkspace.shared.notificationCenter.removeObserver(self) }

    @objc private func volumesChanged() { rebuild() }

    @objc private func ejectClicked(_ sender: NSButton) {
        let row = outlineView.row(for: sender)
        guard row >= 0, let node = outlineView.item(atRow: row) as? SidebarNode,
              node.canEject, let url = node.url else { return }
        sender.isEnabled = false
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var failure: Error?
            do { try NSWorkspace.shared.unmountAndEjectDevice(at: url) } catch { failure = error }
            DispatchQueue.main.async {
                guard let self else { return }
                if let failure {
                    sender.isEnabled = true
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "无法弹出“\(node.title)”"
                    alert.informativeText = failure.localizedDescription + "\n\n可能还有程序正在使用这块磁盘里的文件，关闭后再试。"
                    if let window = self.view.window { alert.beginSheetModal(for: window) } else { alert.runModal() }
                } else {
                    self.onEject?(url)
                    self.rebuild()
                }
            }
        }
    }

    private func rebuild() {
        let fm = FileManager.default
        func dir(_ d: FileManager.SearchPathDirectory) -> URL? { fm.urls(for: d, in: .userDomainMask).first }

        var nodes: [SidebarNode] = [
            SidebarNode(title: "个人", symbol: "house", url: fm.homeDirectoryForCurrentUser, id: "b:home"),
            SidebarNode(title: "最近使用", symbol: "clock", url: VirtualFolder.recents, isVirtual: true, id: "b:recents"),
        ]
        let candidates: [(String, String, String, URL?)] = [
            ("b:desktop", "桌面", "menubar.dock.rectangle", dir(.desktopDirectory)),
            ("b:documents", "文稿", "doc", dir(.documentDirectory)),
            ("b:downloads", "下载", "arrow.down.circle", dir(.downloadsDirectory)),
            ("b:applications", "应用程序", "square.grid.2x2", URL(fileURLWithPath: "/Applications")),
        ]
        for (id, title, symbol, url) in candidates {
            if let url { nodes.append(SidebarNode(title: title, symbol: symbol, url: url, id: id)) }
        }
        for path in CustomPlaces.paths {
            guard FileManager.default.fileExists(atPath: path) else { continue }
            nodes.append(SidebarNode(title: FileManager.default.displayName(atPath: path),
                                     symbol: "folder", url: URL(fileURLWithPath: path), isCustom: true,
                                     id: CustomPlaces.id(forPath: path)))
        }
        nodes.append(SidebarNode(title: "废纸篓", symbol: "trash", url: TrashLocation.url, id: "b:trash"))

        // 按保存的顺序排列；没保存过的用默认顺序
        var byID: [String: SidebarNode] = [:]
        for n in nodes where byID[n.id] == nil { byID[n.id] = n }
        let arranged = SidebarOrder.arrange(defaults: nodes.map(\.id), saved: CustomPlaces.order)
        let places = arranged.compactMap { byID[$0] }

        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsEjectableKey, .volumeIsRemovableKey,
                                      .volumeIsLocalKey, .volumeIsInternalKey]
        let volumeURLs = fm.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        let volumes = volumeURLs.map { url -> SidebarNode in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let name = values?.volumeName ?? url.lastPathComponent
            // 启动盘不能弹出；其余的外接盘 / 可移除盘 / 磁盘映像 / 网络卷都带弹出按钮
            let canEject = url.path != "/"
                && (values?.volumeIsEjectable == true || values?.volumeIsRemovable == true
                    || values?.volumeIsLocal == false || values?.volumeIsInternal == false)
            return SidebarNode(title: name, symbol: "externaldrive", url: url, isVolume: true, canEject: canEject)
        }

        sections = [SidebarNode(title: "位置", children: places)]
        if !volumes.isEmpty { sections.append(SidebarNode(title: "磁盘", children: volumes)) }
        outlineView.reloadData()
        for section in sections { outlineView.expandItem(section) }
        if let currentURL { select(url: currentURL) }
    }

    /// 与当前窗格同步选中项（不触发导航）
    func select(url: URL) {
        currentURL = url
        suppressSelection = true
        defer { suppressSelection = false }
        for section in sections {
            for node in section.children where node.url?.standardizedFileURL == url.standardizedFileURL {
                let row = outlineView.row(forItem: node)
                if row >= 0 {
                    outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    return
                }
            }
        }
        outlineView.deselectAll(nil)
    }

    private func removeSelectedCustomPlace() {
        let row = outlineView.selectedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? SidebarNode,
              node.isCustom, let url = node.url else {
            NSSound.beep()
            return
        }
        let target = url.standardizedFileURL.path
        CustomPlaces.paths.removeAll { URL(fileURLWithPath: $0).standardizedFileURL.path == target }
        CustomPlaces.order.removeAll { $0 == node.id }
        rebuild()
    }

    // MARK: - Drag & Drop（把文件夹拖进“位置”，或拖动自定义位置调整顺序）

    /// 侧边栏内部拖动自定义位置时用的类型
    private static let placeDragType = NSPasteboard.PasteboardType("com.jofa.sidebar.place")

    private func directories(from info: NSDraggingInfo) -> [URL] {
        (FileOperations.fileURLs(from: info.draggingPasteboard) ?? [])
            .filter { FileItem(url: $0.resolvingSymlinksInPath()).isNavigable }
    }

    /// 内部拖动携带的路径（按原顺序）
    private func draggedPlaces(from info: NSDraggingInfo) -> [String] {
        guard let types = info.draggingPasteboard.types, types.contains(Self.placeDragType),
              let list = info.draggingPasteboard.propertyList(forType: Self.placeDragType) as? [String] else { return [] }
        return list
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let node = item as? SidebarNode, !node.isSection, !node.isVolume, !node.id.isEmpty else { return nil }
        let pb = NSPasteboardItem()
        pb.setPropertyList([node.id], forType: Self.placeDragType)
        return pb
    }

    /// 放下位置（在「位置」里的下标）：落在某一项上算放到它后面，落在分组空白处算放到最后
    private func dropIndex(places: SidebarNode, item: Any?, index: Int) -> Int {
        if index >= 0, item as? SidebarNode === places { return min(index, places.children.count) }
        if let node = item as? SidebarNode, let i = places.children.firstIndex(of: node) { return i + 1 }
        return places.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
                     proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard let places = sections.first else { return [] }
        let isInternal = !draggedPlaces(from: info).isEmpty
        guard isInternal || !directories(from: info).isEmpty else { return [] }

        // 磁盘分组里不能放
        if let node = item as? SidebarNode, node.isSection, node !== places { return [] }
        if let node = item as? SidebarNode, node.isVolume { return [] }

        outlineView.setDropItem(places, dropChildIndex: dropIndex(places: places, item: item, index: index))
        if isInternal { return .move }
        return info.draggingSourceOperationMask.contains(.link) ? .link : .copy
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo,
                     item: Any?, childIndex index: Int) -> Bool {
        guard let places = sections.first else { return false }
        let at = dropIndex(places: places, item: item, index: index)
        let current = places.children.map(\.id)

        // 侧边栏内部拖动：任意两项（内置、自定义、废纸篓）可以互换位置
        let moving = draggedPlaces(from: info)
        if !moving.isEmpty {
            let result = SidebarOrder.move(current, moving: moving, insertAt: at)
            if result != current {
                CustomPlaces.order = result
                rebuild()
            }
            return true
        }

        // 从文件区拖进来的文件夹：新增为自定义位置
        let dirs = directories(from: info)
        guard !dirs.isEmpty else { return false }
        var paths = CustomPlaces.paths
        var known = Set(places.children.compactMap { $0.url?.standardizedFileURL.path })
        known.formUnion(paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })

        var newIDs: [String] = []
        for url in dirs {
            let path = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard known.insert(path).inserted else { continue }
            paths.append(path)
            newIDs.append(CustomPlaces.id(forPath: path))
        }
        guard !newIDs.isEmpty else { return false }
        CustomPlaces.paths = paths
        CustomPlaces.order = SidebarOrder.insert(current, new: newIDs, at: at)
        rebuild()
        return true
    }

    // MARK: - NSOutlineViewDataSource

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? SidebarNode else { return sections.count }
        return node.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? SidebarNode else { return sections[index] }
        return node.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? SidebarNode)?.isSection ?? false
    }

    // MARK: - NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        (item as? SidebarNode)?.isSection ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        !((item as? SidebarNode)?.isSection ?? true)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNode else { return nil }
        let id = NSUserInterfaceItemIdentifier(node.isSection ? "section" : (node.isVolume ? "volume" : "item"))
        let cell = outlineView.makeView(withIdentifier: id, owner: self) as? NSTableCellView
            ?? makeCell(id: id, isSection: node.isSection, isVolume: node.isVolume)
        cell.textField?.stringValue = node.title
        if node.isVolume, let button = cell.viewWithTag(Self.ejectTag) as? NSButton {
            button.isHidden = !node.canEject
            button.isEnabled = true
        }
        cell.toolTip = node.isSection ? nil : node.url?.path
        if let symbol = node.symbol {
            cell.imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        return cell
    }

    private static let ejectTag = 7001

    private func makeCell(id: NSUserInterfaceItemIdentifier, isSection: Bool, isVolume: Bool = false) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let text = NSTextField(labelWithString: "")
        text.translatesAutoresizingMaskIntoConstraints = false
        text.lineBreakMode = .byTruncatingTail
        cell.addSubview(text)
        cell.textField = text

        if isSection {
            text.font = .systemFont(ofSize: 11, weight: .semibold)
            text.textColor = .secondaryLabelColor
            NSLayoutConstraint.activate([
                text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        } else {
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            image.contentTintColor = .controlAccentColor
            cell.addSubview(image)
            cell.imageView = image
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 18),
                text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            if isVolume {
                // 名称后面的「弹出」按钮
                let eject = NSButton()
                eject.tag = Self.ejectTag
                eject.translatesAutoresizingMaskIntoConstraints = false
                eject.isBordered = false
                eject.imagePosition = .imageOnly
                eject.image = NSImage(systemSymbolName: "eject.fill", accessibilityDescription: "弹出")
                eject.contentTintColor = .secondaryLabelColor
                eject.toolTip = "弹出"
                eject.target = self
                eject.action = #selector(ejectClicked(_:))
                cell.addSubview(eject)
                NSLayoutConstraint.activate([
                    eject.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                    eject.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                    eject.widthAnchor.constraint(equalToConstant: 18),
                    eject.heightAnchor.constraint(equalToConstant: 18),
                    text.trailingAnchor.constraint(equalTo: eject.leadingAnchor, constant: -2),
                ])
            } else {
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4).isActive = true
            }
        }
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !suppressSelection else { return }
        let row = outlineView.selectedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? SidebarNode, let url = node.url else { return }
        onSelect?(url)
    }
}
