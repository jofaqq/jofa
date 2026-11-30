import AppKit

private final class SidebarNode: NSObject {
    let title: String
    let symbol: String?
    let url: URL?
    let isCustom: Bool
    let isVolume: Bool
    let canEject: Bool
    var children: [SidebarNode]

    var isSection: Bool { url == nil }

    init(title: String, symbol: String? = nil, url: URL? = nil, isCustom: Bool = false,
         isVolume: Bool = false, canEject: Bool = false, children: [SidebarNode] = []) {
        self.title = title
        self.symbol = symbol
        self.url = url
        self.isCustom = isCustom
        self.isVolume = isVolume
        self.canEject = canEject
        self.children = children
    }
}

/// 用户自定义的“位置”，以路径数组保存在 UserDefaults
enum CustomPlaces {
    private static let key = "customPlaces"

    static var paths: [String] {
        get { UserDefaults.standard.stringArray(forKey: key) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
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
    private var builtinCount = 0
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
        outlineView.registerForDraggedTypes([.fileURL])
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

        var places: [SidebarNode] = [
            SidebarNode(title: "个人", symbol: "house", url: fm.homeDirectoryForCurrentUser)
        ]
        let candidates: [(String, String, URL?)] = [
            ("桌面", "menubar.dock.rectangle", dir(.desktopDirectory)),
            ("文稿", "doc", dir(.documentDirectory)),
            ("下载", "arrow.down.circle", dir(.downloadsDirectory)),
            ("应用程序", "square.grid.2x2", URL(fileURLWithPath: "/Applications")),
        ]
        for (title, symbol, url) in candidates {
            if let url { places.append(SidebarNode(title: title, symbol: symbol, url: url)) }
        }
        builtinCount = places.count

        for path in CustomPlaces.paths {
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: path) else { continue }
            places.append(SidebarNode(title: FileManager.default.displayName(atPath: path),
                                      symbol: "folder", url: url, isCustom: true))
        }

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
        rebuild()
    }

    // MARK: - Drag & Drop（把文件夹拖进“位置”）

    private func directories(from info: NSDraggingInfo) -> [URL] {
        (FileOperations.fileURLs(from: info.draggingPasteboard) ?? [])
            .filter { FileItem(url: $0.resolvingSymlinksInPath()).isNavigable }
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
                     proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard !directories(from: info).isEmpty, let places = sections.first else { return [] }

        var target = places.children.count
        if let node = item as? SidebarNode {
            if node === places, index >= 0 {
                target = index
            } else if let i = places.children.firstIndex(of: node) {
                target = i + 1
            }
        }
        // 只能插在自定义项之间（内置项固定在最前面）
        outlineView.setDropItem(places, dropChildIndex: max(target, builtinCount))
        return info.draggingSourceOperationMask.contains(.link) ? .link : .copy
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo,
                     item: Any?, childIndex index: Int) -> Bool {
        let dirs = directories(from: info)
        guard !dirs.isEmpty, let places = sections.first else { return false }

        var paths = CustomPlaces.paths
        var known = Set(places.children.compactMap { $0.url?.standardizedFileURL.path })
        known.formUnion(paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path })

        var insertAt = index < 0 ? paths.count : max(0, index - builtinCount)
        var added = false
        for url in dirs {
            let path = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard known.insert(path).inserted else { continue }
            paths.insert(path, at: min(insertAt, paths.count))
            insertAt += 1
            added = true
        }
        guard added else { return false }
        CustomPlaces.paths = paths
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
