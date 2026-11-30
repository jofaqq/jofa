import AppKit

private extension NSToolbarItem.Identifier {
    static let back = NSToolbarItem.Identifier("mm.back")
    static let forward = NSToolbarItem.Identifier("mm.forward")
    static let up = NSToolbarItem.Identifier("mm.up")
    static let layoutGroup = NSToolbarItem.Identifier("mm.layout")
    static let dualPane = NSToolbarItem.Identifier("mm.dual")
    static let search = NSToolbarItem.Identifier("mm.search")
}

final class MainWindowController: NSWindowController, NSToolbarDelegate, NSSearchFieldDelegate, NSMenuItemValidation {
    private enum Side { case left, right }

    private let sidebar = SidebarViewController()
    private let left: PaneViewController
    private let right: PaneViewController
    private let panesSplit = NSSplitViewController()
    private let rightItem: NSSplitViewItem
    private let palette = CommandPaletteController()

    private var dual: Bool
    private var rightInitialized: Bool
    private var activeSide: Side
    private var responderObservation: NSKeyValueObservation?

    private var backItem: NSToolbarItem?
    private var forwardItem: NSToolbarItem?
    private var upItem: NSToolbarItem?
    private var layoutGroup: NSToolbarItemGroup?
    private var searchItem: NSSearchToolbarItem?

    // MARK: - 初始化

    /// startURL 不为空时（命令行参数）忽略已保存的会话
    init(session: SessionState?, startURL: URL?) {
        func urls(_ state: PaneState?) -> [URL] {
            (state?.tabs ?? []).map { URL(fileURLWithPath: $0) }.filter {
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDir) && isDir.boolValue
            }
        }

        let session = startURL == nil ? session : nil
        let home = FileManager.default.homeDirectoryForCurrentUser
        let leftURLs = startURL.map { [$0] } ?? urls(session?.left)
        let rightURLs = urls(session?.right)

        left = PaneViewController(urls: leftURLs.isEmpty ? [home] : leftURLs, selected: session?.left.selected ?? 0)
        right = PaneViewController(urls: rightURLs.isEmpty ? (leftURLs.isEmpty ? [home] : leftURLs) : rightURLs,
                                   selected: session?.right?.selected ?? 0)
        rightInitialized = !rightURLs.isEmpty
        dual = session?.dual ?? false
        activeSide = (session?.activeRight ?? false) && (session?.dual ?? false) ? .right : .left
        rightItem = NSSplitViewItem(viewController: right)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 740),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        super.init(window: window)

        buildUI(sideBySide: session?.sideBySide ?? true)
        configureWindow(window)
        wire()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func buildUI(sideBySide: Bool) {
        panesSplit.splitView.isVertical = sideBySide
        panesSplit.splitView.dividerStyle = .thin

        let leftItem = NSSplitViewItem(viewController: left)
        leftItem.minimumThickness = 260
        rightItem.minimumThickness = 260
        panesSplit.addSplitViewItem(leftItem)
        if dual { panesSplit.addSplitViewItem(rightItem) }

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 160
        sidebarItem.maximumThickness = 280

        let root = NSSplitViewController()
        root.addSplitViewItem(sidebarItem)
        root.addSplitViewItem(NSSplitViewItem(viewController: panesSplit))
        window?.contentViewController = root
    }

    private func configureWindow(_ window: NSWindow) {
        window.minSize = NSSize(width: 720, height: 380)
        window.setContentSize(NSSize(width: 1200, height: 740))
        let hasSavedFrame = UserDefaults.standard.string(forKey: "NSWindow Frame MainWindow.v2") != nil
        if !hasSavedFrame { window.center() }
        window.setFrameAutosaveName("MainWindow.v2")

        // 保存的位置不在任何屏幕内（例如外接显示器已拔掉）时恢复默认
        let frame = window.frame
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) || frame.width < 700 {
            window.setContentSize(NSSize(width: 1200, height: 740))
            window.center()
        }

        let toolbar = NSToolbar(identifier: "MainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
    }

    private func wire() {
        for pane in [left, right] {
            pane.onStateChange = { [weak self, weak pane] in self?.paneChanged(pane) }
            pane.onSwitchPane = { [weak self] in self?.switchPane(nil) }
        }
        sidebar.onSelect = { [weak self] url in self?.activeFolder.navigate(to: url) }
        sidebar.onEject = { [weak self] url in self?.volumeEjected(url) }

        responderObservation = window?.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.responderChanged() }
        }
    }

    // MARK: - 状态

    private var activePane: PaneViewController { dual && activeSide == .right ? right : left }
    private var otherPane: PaneViewController? { dual ? (activePane === left ? right : left) : nil }
    private var activeFolder: FolderViewController { activePane.current }

    private var isEditingText: Bool {
        (window?.firstResponder as? NSTextView)?.isFieldEditor == true
    }

    func show() {
        showWindow(nil)
        syncAll()
        activeFolder.focus()
    }

    /// 在活动窗格里新开一个标签页并切过去（从 ZoomDraw 菜单栏打开某个目录时用）
    func openInNewTab(_ url: URL, selecting target: URL? = nil) {
        activePane.addTab(url: url)
        if let target { activeFolder.select(afterLoading: target) }
        syncAll()
    }

    /// 磁盘被弹出：还停在这块盘里的标签页回到个人文件夹
    func volumeEjected(_ volume: URL) {
        let prefix = volume.standardizedFileURL.path
        for pane in [left, right] {
            for tab in pane.tabs {
                let path = tab.currentURL.path
                if path == prefix || path.hasPrefix(prefix + "/") {
                    tab.navigate(to: FileManager.default.homeDirectoryForCurrentUser)
                }
            }
        }
    }

    func saveSession() {
        SessionStore.save(SessionState(
            dual: dual, sideBySide: panesSplit.splitView.isVertical,
            activeRight: dual && activeSide == .right,
            left: left.state, right: right.state))
    }

    private func paneChanged(_ pane: PaneViewController?) {
        saveSession()
        if pane === activePane { syncAll() }
    }

    private func responderChanged() {
        guard let responder = window?.firstResponder else { return }
        var target = responder as? NSView
        if let editor = responder as? NSTextView, editor.isFieldEditor, let owner = editor.delegate as? NSView {
            target = owner
        }
        guard let target else { return }

        if target.isDescendant(of: left.view) {
            setActive(.left)
        } else if dual, target.isDescendant(of: right.view) {
            setActive(.right)
        }
    }

    private func setActive(_ side: Side) {
        guard side != activeSide else { return }
        activeSide = side
        syncAll()
        saveSession()
    }

    /// 窗口标题、侧边栏选中、工具栏、搜索框、窗格高亮全部跟随活动窗格
    private func syncAll() {
        let folder = activeFolder
        window?.title = FileManager.default.displayName(atPath: folder.currentURL.path)
        window?.representedURL = folder.currentURL
        sidebar.select(url: folder.currentURL)
        left.isActive = dual && activePane === left
        right.isActive = dual && activePane === right

        backItem?.isEnabled = folder.canGoBack
        forwardItem?.isEnabled = folder.canGoForward
        upItem?.isEnabled = folder.currentURL.path != "/"
        switch folder.settings.layout {
        case .icon: layoutGroup?.selectedIndex = 0
        case .list: layoutGroup?.selectedIndex = 1
        case .column: layoutGroup?.selectedIndex = 2
        }

        if let field = searchItem?.searchField, field.currentEditor() == nil, field.stringValue != folder.searchText {
            field.stringValue = folder.searchText
        }
    }

    // MARK: - 工具栏

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.back, .forward, .up, .flexibleSpace, .layoutGroup, .dualPane, .space, .search]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        func button(_ symbol: String, _ label: String, _ action: Selector) -> NSToolbarItem {
            let item = NSToolbarItem(itemIdentifier: id)
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            item.label = label
            item.toolTip = label
            item.target = self
            item.action = action
            return item
        }

        switch id {
        case .back:
            let item = button("chevron.left", "后退", #selector(goBack(_:)))
            backItem = item
            return item
        case .forward:
            let item = button("chevron.right", "前进", #selector(goForward(_:)))
            forwardItem = item
            return item
        case .up:
            let item = button("arrow.up", "上一级文件夹", #selector(goUp(_:)))
            upItem = item
            return item
        case .dualPane:
            return button("rectangle.split.2x1", "双窗格 (⌘U)", #selector(toggleDualPane(_:)))
        case .layoutGroup:
            let images = ["square.grid.2x2", "list.bullet", "rectangle.split.3x1"].compactMap {
                NSImage(systemSymbolName: $0, accessibilityDescription: nil)
            }
            let group = NSToolbarItemGroup(itemIdentifier: id, images: images, selectionMode: .selectOne,
                                           labels: ["图标", "列表", "分栏"], target: self,
                                           action: #selector(layoutGroupChanged(_:)))
            group.label = "布局"
            group.toolTip = "切换布局 (⌘1 图标 / ⌘2 列表 / ⌘3 分栏)"
            layoutGroup = group
            return group
        case .search:
            let item = NSSearchToolbarItem(itemIdentifier: id)
            item.searchField.delegate = self
            item.searchField.target = self
            item.searchField.action = #selector(searchSubmitted(_:))
            item.searchField.sendsWholeSearchString = true
            item.searchField.placeholderString = "搜索（回车搜索子文件夹）"
            item.preferredWidthForSearchField = 220
            searchItem = item
            return item
        default:
            return nil
        }
    }

    @objc private func layoutGroupChanged(_ sender: NSToolbarItemGroup) {
        let layouts: [ViewLayout] = [.icon, .list, .column]
        guard layouts.indices.contains(sender.selectedIndex) else { return }
        activeFolder.setLayout(layouts[sender.selectedIndex])
        activeFolder.focus()
    }

    // MARK: - 搜索

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchItem?.searchField else { return }
        activeFolder.setSearch(field.stringValue, recursive: false)
    }

    @objc private func searchSubmitted(_ sender: NSSearchField) {
        activeFolder.setSearch(sender.stringValue, recursive: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === searchItem?.searchField else { return false }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            searchItem?.searchField.stringValue = ""
            activeFolder.setSearch("", recursive: false)
            activeFolder.focus()
            return true
        }
        return false
    }

    @objc func focusSearch(_ sender: Any?) { searchItem?.beginSearchInteraction() }

    // MARK: - 导航

    @objc func goBack(_ sender: Any?) { activeFolder.goBack() }
    @objc func goForward(_ sender: Any?) { activeFolder.goForward() }
    @objc func goUp(_ sender: Any?) { activeFolder.goUp() }
    @objc func openSelection(_ sender: Any?) { activeFolder.openSelection() }

    @objc func goToFolder(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "前往文件夹"
        alert.informativeText = "输入路径，例如 ~/Documents 或 /Applications"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        field.stringValue = activeFolder.currentURL.path
        alert.accessoryView = field
        alert.addButton(withTitle: "前往")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let path = (field.stringValue.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        activeFolder.navigate(to: URL(fileURLWithPath: path))
    }

    // MARK: - 视图

    @objc func setLayoutIcon(_ sender: Any?) { activeFolder.setLayout(.icon); activeFolder.focus() }
    @objc func setLayoutList(_ sender: Any?) { activeFolder.setLayout(.list); activeFolder.focus() }
    @objc func setLayoutColumn(_ sender: Any?) { activeFolder.setLayout(.column); activeFolder.focus() }
    @objc func toggleHidden(_ sender: Any?) { activeFolder.toggleHiddenFiles() }
    @objc func resetFolderView(_ sender: Any?) { activeFolder.resetViewSettings() }
    @objc func setGlobalDefaultView(_ sender: Any?) { activeFolder.setAsGlobalDefault() }

    @objc func toggleColumn(_ sender: NSMenuItem) {
        let ids = ["date", "size", "kind"]
        guard ids.indices.contains(sender.tag) else { return }
        activeFolder.toggleColumn(ids[sender.tag])
    }

    // MARK: - 标签页

    @objc func newTab(_ sender: Any?) { activePane.addTab(url: activeFolder.currentURL) }

    @objc func closeTab(_ sender: Any?) {
        if !activePane.closeCurrentTab() { window?.performClose(nil) }
    }

    @objc func previousTab(_ sender: Any?) { activePane.selectNextTab(offset: -1) }
    @objc func nextTab(_ sender: Any?) { activePane.selectNextTab(offset: 1) }

    // MARK: - 双窗格

    @objc func toggleDualPane(_ sender: Any?) {
        dual.toggle()
        if dual {
            if !rightInitialized {
                right.current.navigate(to: left.current.currentURL, recordHistory: false)
                rightInitialized = true
            }
            panesSplit.addSplitViewItem(rightItem)
            equalizePanes()
        } else {
            activeSide = .left
            panesSplit.removeSplitViewItem(rightItem)
        }
        syncAll()
        saveSession()
        activeFolder.focus()
    }

    @objc func toggleSplitOrientation(_ sender: Any?) {
        panesSplit.splitView.isVertical.toggle()
        panesSplit.splitView.adjustSubviews()
        equalizePanes()
        saveSession()
    }

    private func equalizePanes() {
        guard dual else { return }
        panesSplit.view.layoutSubtreeIfNeeded()
        let split = panesSplit.splitView
        let total = split.isVertical ? split.bounds.width : split.bounds.height
        split.setPosition((total - split.dividerThickness) / 2, ofDividerAt: 0)
    }

    @objc func switchPane(_ sender: Any?) {
        guard dual else { return }
        setActive(activeSide == .left ? .right : .left)
        activeFolder.focus()
    }

    @objc func copyToOtherPane(_ sender: Any?) {
        guard let other = otherPane else { return }
        activeFolder.transferSelection(to: other.current.operationDirectory, move: false)
    }

    @objc func moveToOtherPane(_ sender: Any?) {
        guard let other = otherPane else { return }
        activeFolder.transferSelection(to: other.current.operationDirectory, move: true)
    }

    /// 对侧窗格跳到当前窗格的目录
    @objc func sendToOtherPane(_ sender: Any?) {
        otherPane?.current.navigate(to: activeFolder.currentURL)
    }

    /// 当前窗格跳到对侧窗格的目录
    @objc func matchOtherPane(_ sender: Any?) {
        guard let other = otherPane else { return }
        activeFolder.navigate(to: other.current.currentURL)
    }

    @objc func swapPanes(_ sender: Any?) {
        guard let other = otherPane else { return }
        let mine = activeFolder.currentURL
        let theirs = other.current.currentURL
        activeFolder.navigate(to: theirs)
        other.current.navigate(to: mine)
    }

    // MARK: - 文件操作（转交给活动窗格）

    @objc func newFolder(_ sender: Any?) { activeFolder.newFolder(sender) }
    @objc func newFile(_ sender: Any?) { activeFolder.newFile(sender) }
    @objc func renameSelection(_ sender: Any?) { activeFolder.renameSelection(sender) }
    @objc func togglePreview(_ sender: Any?) { activeFolder.togglePreview(sender) }
    @objc func copyPath(_ sender: Any?) { activeFolder.copyPath(sender) }
    @objc func moveToTrash(_ sender: Any?) { activeFolder.moveToTrash(sender) }
    @objc func deleteImmediately(_ sender: Any?) { activeFolder.deleteImmediately(sender) }

    // 以下几个通过响应链发送：文本框编辑时由文本框自己处理，否则落到这里
    @objc func copy(_ sender: Any?) { activeFolder.copy(sender) }
    @objc func cut(_ sender: Any?) { activeFolder.cut(sender) }
    @objc func paste(_ sender: Any?) { activeFolder.paste(sender) }
    @objc func undo(_ sender: Any?) { UndoStack.shared.undo() }

    @objc func showCommandPalette(_ sender: Any?) { palette.present(over: window) }

    // MARK: - 菜单状态

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let action = item.action else { return true }
        let folder = activeFolder
        let hasSelection = !folder.selectedURLs.isEmpty

        // 正在编辑文字（重命名、搜索框）时，不让 ⌘⌫ 等快捷键误操作文件
        if isEditingText {
            let guarded: [Selector] = [
                #selector(newFolder(_:)), #selector(newFile(_:)), #selector(renameSelection(_:)),
                #selector(moveToTrash(_:)), #selector(deleteImmediately(_:)),
                #selector(copyToOtherPane(_:)), #selector(moveToOtherPane(_:)),
            ]
            if guarded.contains(action) { return false }
        }

        switch action {
        case #selector(goBack(_:)): return folder.canGoBack
        case #selector(goForward(_:)): return folder.canGoForward
        case #selector(goUp(_:)): return folder.currentURL.path != "/"
        case #selector(openSelection(_:)): return hasSelection
        case #selector(setLayoutIcon(_:)):
            item.state = folder.settings.layout == .icon ? .on : .off
        case #selector(setLayoutList(_:)):
            item.state = folder.settings.layout == .list ? .on : .off
        case #selector(setLayoutColumn(_:)):
            item.state = folder.settings.layout == .column ? .on : .off
        case #selector(toggleHidden(_:)):
            item.state = folder.settings.showHidden ? .on : .off
        case #selector(toggleColumn(_:)):
            let ids = ["date", "size", "kind"]
            if ids.indices.contains(item.tag) {
                item.state = folder.settings.hiddenColumns.contains(ids[item.tag]) ? .off : .on
            }
            return folder.settings.layout == .list
        case #selector(resetFolderView(_:)): return folder.hasCustomViewSettings
        case #selector(toggleDualPane(_:)):
            item.state = dual ? .on : .off
        case #selector(toggleSplitOrientation(_:)):
            item.state = panesSplit.splitView.isVertical ? .off : .on
            return dual
        case #selector(switchPane(_:)), #selector(sendToOtherPane(_:)),
             #selector(matchOtherPane(_:)), #selector(swapPanes(_:)):
            return dual
        case #selector(copyToOtherPane(_:)), #selector(moveToOtherPane(_:)):
            return dual && hasSelection
        case #selector(previousTab(_:)), #selector(nextTab(_:)):
            return activePane.tabs.count > 1
        case #selector(copy(_:)), #selector(cut(_:)), #selector(moveToTrash(_:)),
             #selector(deleteImmediately(_:)), #selector(copyPath(_:)):
            return hasSelection
        case #selector(renameSelection(_:)): return folder.selectedURLs.count == 1
        case #selector(paste(_:)): return folder.canPaste
        case #selector(togglePreview(_:)): return hasSelection
        case #selector(undo(_:)):
            if let title = UndoStack.shared.nextTitle { item.title = "撤销\(title)" } else { item.title = "撤销" }
            return UndoStack.shared.canUndo
        default:
            break
        }
        return true
    }
}
