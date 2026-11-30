import AppKit
import Quartz

/// 三种布局（列表、图标、分栏）的统一接口
protocol FileLayout: NSViewController {
    var host: FolderViewController? { get set }
    /// 应获得键盘焦点的视图
    var focusView: NSView { get }
    var selectedURLs: [URL] { get }
    /// 新建项目、粘贴的目标文件夹（分栏视图中是最右侧的文件夹），nil 表示当前文件夹
    var activeDirectory: URL? { get }
    var visibleCount: Int { get }
    /// 数据变化，需要重新载入
    func reload()
    /// 视图设置变化（排序、列、图标大小等）
    func applySettings()
    func select(_ urls: [URL])
    func beginRename(_ url: URL)
}

/// 一个标签页的内容：路径栏 + 当前布局 + 状态栏
final class FolderViewController: NSViewController, NSMenuItemValidation, QLPreviewPanelDataSource, QLPreviewPanelDelegate {

    // MARK: - 状态

    private(set) var currentURL: URL
    private(set) var settings: ViewSettings
    private(set) var items: [FileItem] = []
    private(set) var searchText = ""
    var onStateChange: (() -> Void)?
    var onSwitchPane: (() -> Void)?

    private var allItems: [FileItem] = []
    private var loadError: Error?
    private var searchResults: [FileItem] = []
    private var searchRecursive = false
    private var isSearching = false
    private var searchTruncated = false
    private var searchSession: SearchSession?
    private var filters = SearchFilters()
    private var history = NavigationHistory()
    private var watcher: DirectoryWatcher?
    private var loadGeneration = 0
    private var pendingSelect: [URL] = []
    var pendingRename: URL?
    var pendingSelectIndex: Int?
    private var needsRefresh = false
    private var sizeToken = 0

    private var layouts: [ViewLayout: FileLayout] = [:]
    private var installedKind: ViewLayout?
    private(set) var layoutController: FileLayout?

    private let pathBar = PathBarView()
    private let filterBar = FilterBarView()
    private let content = NSView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let spaceLabel = NSTextField(labelWithString: "")
    private let sizeSlider = NSSlider(value: 80, minValue: 48, maxValue: 160, target: nil, action: nil)

    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    init(url: URL) {
        currentURL = url.standardizedFileURL
        settings = ViewStateStore.shared.settings(for: url)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - 只读属性

    var canGoBack: Bool { history.canGoBack }
    var canGoForward: Bool { history.canGoForward }
    var isSearchMode: Bool { !searchText.isEmpty }
    var selectedURLs: [URL] { layoutController?.selectedURLs ?? [] }
    var hasCustomViewSettings: Bool { ViewStateStore.shared.hasCustom(for: currentURL) }
    var focusView: NSView? { layoutController?.focusView }

    /// 搜索时，分栏视图无法展示平铺的结果，临时改用列表
    var effectiveLayout: ViewLayout {
        isSearchMode && settings.layout == .column ? .list : settings.layout
    }

    /// 新建项目、粘贴的目标文件夹
    var operationDirectory: URL { layoutController?.activeDirectory ?? currentURL }

    var canPaste: Bool {
        NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    // MARK: - 视图

    override func loadView() {
        pathBar.translatesAutoresizingMaskIntoConstraints = false
        pathBar.onSelect = { [weak self] url in self?.navigate(to: url) }

        filterBar.translatesAutoresizingMaskIntoConstraints = false
        filterBar.isHidden = true
        filterBar.onChange = { [weak self] value in
            self?.filters = value
            self?.refreshItems()
        }

        content.translatesAutoresizingMaskIntoConstraints = false
        content.setContentHuggingPriority(.defaultLow, for: .vertical)
        content.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        spaceLabel.font = .systemFont(ofSize: 11)
        spaceLabel.textColor = .secondaryLabelColor
        spaceLabel.translatesAutoresizingMaskIntoConstraints = false
        spaceLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        sizeSlider.controlSize = .small
        sizeSlider.isContinuous = true
        sizeSlider.target = self
        sizeSlider.action = #selector(iconSizeChanged(_:))
        sizeSlider.isHidden = true
        sizeSlider.translatesAutoresizingMaskIntoConstraints = false
        sizeSlider.toolTip = "图标大小"

        let statusBar = NSView()
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        [statusLabel, sizeSlider, spaceLabel].forEach(statusBar.addSubview)
        NSLayoutConstraint.activate([
            statusBar.heightAnchor.constraint(equalToConstant: 22),
            statusLabel.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor, constant: 10),
            statusLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            sizeSlider.leadingAnchor.constraint(greaterThanOrEqualTo: statusLabel.trailingAnchor, constant: 12),
            sizeSlider.widthAnchor.constraint(equalToConstant: 110),
            sizeSlider.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            sizeSlider.trailingAnchor.constraint(equalTo: spaceLabel.leadingAnchor, constant: -12),
            spaceLabel.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor, constant: -10),
            spaceLabel.centerYAnchor.constraint(equalTo: statusBar.centerYAnchor),
            pathBar.heightAnchor.constraint(equalToConstant: 28),
            filterBar.heightAnchor.constraint(equalToConstant: 28),
        ])
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        func separator() -> NSBox {
            let box = NSBox()
            box.boxType = .separator
            box.translatesAutoresizingMaskIntoConstraints = false
            return box
        }

        let stack = NSStackView(views: [pathBar, separator(), filterBar, content, separator(), statusBar])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        stack.distribution = .fill
        view = stack
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        pathBar.set(url: currentURL)
        installLayout()
        updateSpace()
        reload()
        watcher = DirectoryWatcher(url: currentURL) { [weak self] in self?.reload() }
        // 「最近使用」是应用自己给的列表，系统索引刷新后重新载入
        NotificationCenter.default.addObserver(forName: .recentsUpdated, object: nil, queue: .main) { [weak self] _ in
            guard let self, VirtualFolder.isVirtual(self.currentURL) else { return }
            self.reload()
        }
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    func focus() {
        guard let target = layoutController?.focusView else { return }
        view.window?.makeFirstResponder(target)
    }

    // MARK: - 布局管理

    private func layout(for kind: ViewLayout) -> FileLayout {
        if let existing = layouts[kind] { return existing }
        let created: FileLayout
        switch kind {
        case .list: created = ListLayoutController()
        case .icon: created = IconLayoutController()
        case .column: created = ColumnLayoutController()
        }
        created.host = self
        layouts[kind] = created
        return created
    }

    /// 按当前设置安装布局；布局种类变化时替换视图
    private func installLayout() {
        guard isViewLoaded else { return }
        let kind = effectiveLayout

        if kind == installedKind, let current = layoutController {
            current.applySettings()
            sizeSlider.isHidden = kind != .icon
            sizeSlider.doubleValue = settings.iconSize
            return
        }

        let hadFocus: Bool = {
            guard let old = layoutController, let r = view.window?.firstResponder as? NSView else { return false }
            return r.isDescendant(of: old.view)
        }()

        if let old = layoutController {
            old.view.removeFromSuperview()
            old.removeFromParent()
        }

        let next = layout(for: kind)
        addChild(next)
        let nextView = next.view
        nextView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(nextView)
        NSLayoutConstraint.activate([
            nextView.topAnchor.constraint(equalTo: content.topAnchor),
            nextView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            nextView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            nextView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])

        installedKind = kind
        layoutController = next
        sizeSlider.isHidden = kind != .icon
        sizeSlider.doubleValue = settings.iconSize
        next.applySettings()
        next.reload()
        if hadFocus { focus() }
    }

    // MARK: - 视图设置（自动记忆）

    func updateSettings(_ change: (inout ViewSettings) -> Void) {
        let old = settings
        var updated = settings
        change(&updated)
        guard updated != old else { return }
        settings = updated
        ViewStateStore.shared.save(updated, for: currentURL)
        didChangeSettings(from: old)
    }

    /// 列宽变化：只保存，不触发布局刷新
    func rememberColumnWidths(_ widths: [String: Double]) {
        guard widths != settings.columnWidths else { return }
        settings.columnWidths = widths
        ViewStateStore.shared.save(settings, for: currentURL)
    }

    private func didChangeSettings(from old: ViewSettings) {
        installLayout()
        if settings.showHidden != old.showHidden {
            reload()
        } else if settings.sortKey != old.sortKey || settings.sortAscending != old.sortAscending {
            refreshItems()
        }
        onStateChange?()
    }

    func setLayout(_ layout: ViewLayout) { updateSettings { $0.layout = layout } }
    func toggleHiddenFiles() { updateSettings { $0.showHidden.toggle() } }

    func setSort(_ key: SortKey, ascending: Bool) {
        updateSettings { $0.sortKey = key; $0.sortAscending = ascending }
    }

    func toggleColumn(_ id: String) {
        updateSettings { s in
            if let index = s.hiddenColumns.firstIndex(of: id) { s.hiddenColumns.remove(at: index) }
            else { s.hiddenColumns.append(id) }
        }
    }

    /// 本文件夹恢复为全局默认
    func resetViewSettings() {
        let old = settings
        ViewStateStore.shared.reset(currentURL)
        settings = ViewStateStore.shared.settings(for: currentURL)
        didChangeSettings(from: old)
    }

    /// 把当前设置设为全局默认（列宽、列显隐也一并保存）
    func setAsGlobalDefault() {
        ViewStateStore.shared.setGlobal(settings)
    }

    @objc private func iconSizeChanged(_ sender: NSSlider) {
        updateSettings { $0.iconSize = sender.doubleValue.rounded() }
    }

    // MARK: - 导航

    func navigate(to url: URL, recordHistory: Bool = true) {
        let isVirtual = VirtualFolder.isVirtual(url)
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
        guard isVirtual || exists else {
            NSSound.beep()
            return
        }
        let target = url.standardizedFileURL
        if recordHistory, target != currentURL { history.visit(from: currentURL) }

        cancelSearch()
        currentURL = target
        settings = ViewStateStore.shared.settings(for: target)
        allItems = []
        items = []
        watcher = isVirtual ? nil : DirectoryWatcher(url: target) { [weak self] in self?.reload() }
        if isVirtual { RecentsStore.shared.refreshIfNeeded(force: true) }

        if isViewLoaded {
            pathBar.set(url: target)
            installLayout()
            layoutController?.reload()
            updateSpace()
            reload()
        }
        onStateChange?()
    }

    /// 载入完成后选中某个文件（「在访达中显示」之类的请求用）
    func select(afterLoading url: URL) {
        pendingSelect = [url]
        reload()
    }

    func goBack() {
        guard let url = history.back(from: currentURL) else { return }
        navigate(to: url, recordHistory: false)
    }

    func goForward() {
        guard let url = history.forward(from: currentURL) else { return }
        navigate(to: url, recordHistory: false)
    }

    func goUp() {
        if VirtualFolder.isVirtual(currentURL) {
            navigate(to: FileManager.default.homeDirectoryForCurrentUser)
            return
        }
        guard currentURL.path != "/" else { return }
        pendingSelect = [currentURL]
        navigate(to: currentURL.deletingLastPathComponent())
    }

    func open(_ item: FileItem) {
        if item.isNavigable {
            navigate(to: item.url)
        } else {
            NSWorkspace.shared.open(item.url)
        }
    }

    func openSelection() {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        if urls.count == 1 { open(FileItem(url: urls[0])); return }
        for url in urls where !FileItem(url: url).isNavigable { NSWorkspace.shared.open(url) }
    }

    /// 分栏视图里选中项变化时，路径栏跟随最右侧的文件夹
    func updatePathBar() {
        pathBar.set(url: layoutController?.activeDirectory ?? currentURL)
    }

    // MARK: - 载入与过滤

    func reload() {
        guard isViewLoaded else { return }
        loadGeneration += 1
        let generation = loadGeneration
        let url = currentURL
        let hidden = settings.showHidden

        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try FileSystemService.loadItems(at: url, showHidden: hidden) }
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == self.loadGeneration else { return }
                switch result {
                case .success(let list):
                    self.allItems = list
                    self.loadError = nil
                case .failure(let error):
                    self.allItems = []
                    self.loadError = error
                }
                self.updateSpace()
                self.refreshItems()
            }
        }
    }

    /// 正在重命名时不刷新，避免打断编辑
    private var isEditingName: Bool {
        guard let editor = view.window?.firstResponder as? NSTextView, editor.isFieldEditor,
              let field = editor.delegate as? NSView else { return false }
        return field.isDescendant(of: view)
    }

    func refreshItems() {
        if isEditingName {
            needsRefresh = true
            return
        }
        needsRefresh = false

        let base = searchRecursive ? searchResults : allItems
        items = sorted(filtered(base))
        layoutController?.reload()

        if let index = pendingSelectIndex, effectiveLayout != .column, !items.isEmpty {
            pendingSelectIndex = nil
            layoutController?.select([items[min(index, items.count - 1)].url])
        }
        consumePending(in: currentURL)
        updateStatus()
        refreshQuickLook()
    }

    /// 重命名结束后补一次被推迟的刷新
    func editingDidEnd() {
        if needsRefresh { reload() }
    }

    private func filtered(_ list: [FileItem]) -> [FileItem] {
        guard isSearchMode else { return list }
        return list.filter { $0.name.localizedCaseInsensitiveContains(searchText) && filters.matches($0) }
    }

    func sorted(_ list: [FileItem]) -> [FileItem] {
        func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
            a == b ? .orderedSame : (a < b ? .orderedAscending : .orderedDescending)
        }
        let key = settings.sortKey
        let ascending = settings.sortAscending
        return list.sorted { a, b in
            if a.isNavigable != b.isNavigable { return a.isNavigable }
            let result: ComparisonResult
            switch key {
            case .name: result = a.name.localizedStandardCompare(b.name)
            case .date: result = compare(a.modificationDate ?? .distantPast, b.modificationDate ?? .distantPast)
            case .size: result = compare(a.size ?? 0, b.size ?? 0)
            case .kind: result = a.kind.localizedStandardCompare(b.kind)
            }
            if result == .orderedSame { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return ascending ? result == .orderedAscending : result == .orderedDescending
        }
    }

    /// 新建、重命名、返回上级后，在目标文件夹载入完成时选中/进入重命名
    func consumePending(in directory: URL) {
        if let target = pendingRename, samePath(target.deletingLastPathComponent(), directory) {
            pendingRename = nil
            layoutController?.select([target])
            DispatchQueue.main.async { [weak self] in self?.layoutController?.beginRename(target) }
            return
        }
        let matching = pendingSelect.filter { samePath($0.deletingLastPathComponent(), directory) }
        if !matching.isEmpty {
            pendingSelect.removeAll { url in matching.contains { samePath($0, url) } }
            layoutController?.select(matching)
        }
    }

    // MARK: - 搜索

    /// recursive 为 false：只在当前文件夹内按文件名实时过滤；为 true：递归搜索所有子文件夹
    func setSearch(_ text: String, recursive: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        cancelSearch(keepText: false)
        searchText = trimmed

        if trimmed.isEmpty {
            filters = SearchFilters()
            filterBar.reset()
        } else if recursive {
            searchRecursive = true
            isSearching = true
            searchSession = SearchService.start(
                root: currentURL, query: trimmed, showHidden: settings.showHidden,
                onBatch: { [weak self] batch in
                    self?.searchResults += batch
                    self?.refreshItems()
                },
                onFinish: { [weak self] truncated in
                    self?.isSearching = false
                    self?.searchTruncated = truncated
                    self?.refreshItems()
                })
        }

        filterBar.isHidden = trimmed.isEmpty
        installLayout()
        refreshItems()
        onStateChange?()
    }

    private func cancelSearch(keepText: Bool = false) {
        searchSession?.cancel()
        searchSession = nil
        isSearching = false
        searchTruncated = false
        searchRecursive = false
        searchResults = []
        if !keepText {
            searchText = ""
            if isViewLoaded {
                filterBar.isHidden = true
                filterBar.reset()
            }
            filters = SearchFilters()
        }
    }

    // MARK: - 状态栏

    private func updateSpace() {
        guard !VirtualFolder.isVirtual(currentURL) else {
            spaceLabel.stringValue = ""
            return
        }
        let values = try? currentURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = values?.volumeAvailableCapacityForImportantUsage {
            spaceLabel.stringValue = "可用 \(Self.byteFormatter.string(fromByteCount: free))"
        } else {
            spaceLabel.stringValue = ""
        }
    }

    /// 选中项变化时，由布局调用
    func selectionChanged() {
        updateStatus()
        refreshQuickLook()
        updatePathBar()
    }

    private func updateStatus() {
        sizeToken += 1
        let token = sizeToken

        if let loadError, !isSearchMode {
            statusLabel.stringValue = "无法读取此文件夹：\(loadError.localizedDescription)"
            return
        }

        let total = isSearchMode ? items.count : (layoutController?.visibleCount ?? items.count)
        var prefix = "\(total) 项"
        if isSearchMode {
            let scope = searchRecursive ? "含子文件夹" : "当前文件夹"
            prefix = "搜索“\(searchText)”：\(total) 项（\(scope)）"
            if isSearching { prefix += " · 搜索中…" }
            else if searchTruncated { prefix += " · 结果过多，仅显示前 5000 项" }
        }

        filterBar.setStatus(isSearching ? "搜索中…" : "\(total) 项")

        let selected = selectedURLs
        guard !selected.isEmpty else {
            statusLabel.stringValue = prefix
            return
        }

        var text = "已选择 \(selected.count) 项（共 \(total) 项）"
        if isSearchMode, selected.count == 1 {
            text += " · \(selected[0].deletingLastPathComponent().path)"
        }
        guard selected.count <= 2000 else {
            statusLabel.stringValue = text
            return
        }

        let selectedItems = selected.map { FileItem(url: $0) }
        let folders = selectedItems.filter { $0.isDirectory }.map(\.url)
        let fileBytes = selectedItems.filter { !$0.isDirectory }.reduce(Int64(0)) { $0 + ($1.size ?? 0) }

        if folders.isEmpty {
            if fileBytes > 0 { text += " · \(Self.byteFormatter.string(fromByteCount: fileBytes))" }
            statusLabel.stringValue = text
        } else {
            statusLabel.stringValue = text + " · 正在计算大小…"
            FolderSize.compute(folders, shouldCancel: { [weak self] in self?.sizeToken != token }) { [weak self] bytes in
                guard let self, self.sizeToken == token else { return }
                let size = Self.byteFormatter.string(fromByteCount: bytes + fileBytes)
                self.statusLabel.stringValue = text + " · \(size)"
            }
        }
    }

    // MARK: - 文件操作

    @objc func copy(_ sender: Any?) { writeToPasteboard(cut: false) }
    @objc func cut(_ sender: Any?) { writeToPasteboard(cut: true) }

    private func writeToPasteboard(cut: Bool) {
        let urls = selectedURLs.map { $0 as NSURL }
        guard !urls.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls)
        FileClipboard.cutChangeCount = cut ? pb.changeCount : nil
    }

    @objc func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        guard let urls = FileOperations.fileURLs(from: pb), !urls.isEmpty else { return }
        let move = FileClipboard.cutChangeCount == pb.changeCount
        if move { FileClipboard.cutChangeCount = nil }
        FileTransfer.run(urls: urls, to: operationDirectory, move: move)
    }

    /// 复制/移动选中项到指定文件夹（跨窗格操作用）
    func transferSelection(to destination: URL, move: Bool) {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        FileTransfer.run(urls: urls, to: destination, move: move)
    }

    @objc func newFolder(_ sender: Any?) {
        createItem(name: "未命名文件夹") { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: false) }
    }

    @objc func newFile(_ sender: Any?) {
        createItem(name: "未命名.txt") {
            if !FileManager.default.createFile(atPath: $0.path, contents: nil) { throw CocoaError(.fileWriteUnknown) }
        }
    }

    private func createItem(name: String, create: (URL) throws -> Void) {
        let directory = operationDirectory
        let url = FileOperations.uniqueURL(in: directory, name: name)
        do {
            try create(url)
            UndoStack.shared.push("新建") { FileOperations.trash([url]).errors }
            pendingRename = url
            reload()
        } catch {
            FileTransfer.presentErrors([error.localizedDescription])
        }
    }

    @objc func moveToTrash(_ sender: Any?) {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        // 已经在废纸篓里：这一次就是永久删除
        if urls.allSatisfy(TrashLocation.contains) {
            deleteImmediately(sender)
            return
        }
        if let first = urls.first { pendingSelectIndex = items.firstIndex { samePath($0.url, first) } }
        FileTransfer.trash(urls)
        reload()
    }

    @objc func deleteImmediately(_ sender: Any?) {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        let name = urls.count == 1 ? urls[0].lastPathComponent : "这 \(urls.count) 项"
        Alerts.confirm(title: "要立即删除「\(name)」吗？",
                       message: "此操作无法撤销，文件不会进入废纸篓。",
                       confirmTitle: "删除", destructive: true) { ok in
            guard ok else { return }
            FileTransfer.delete(urls)
        }
    }

    @objc func renameSelection(_ sender: Any?) {
        let urls = selectedURLs
        guard urls.count == 1 else { return }
        layoutController?.beginRename(urls[0])
    }

    @objc func copyPath(_ sender: Any?) {
        let paths = selectedURLs.map(\.path)
        guard !paths.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(paths.joined(separator: "\n"), forType: .string)
    }

    /// 布局在用户完成重命名后调用
    func finishRename(url: URL, newName: String) {
        defer { DispatchQueue.main.async { [weak self] in self?.editingDidEnd() } }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != url.lastPathComponent else { return }

        if name.contains("/") || name.contains(":") {
            FileTransfer.presentErrors(["名称不能包含 “/” 或 “:”"])
            return
        }
        let destination = url.deletingLastPathComponent().appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: destination.path) {
            FileTransfer.presentErrors(["“\(name)”已存在，请换一个名称"])
            return
        }
        do {
            try FileManager.default.moveItem(at: url, to: destination)
            UndoStack.shared.push("重命名") { UndoStack.moveBack([(from: url, to: destination)]) }
            pendingSelect = [destination]
            reload()
        } catch {
            FileTransfer.presentErrors([error.localizedDescription])
        }
    }

    // MARK: - 拖拽

    func dragOperation(for info: NSDraggingInfo, destination: URL) -> NSDragOperation {
        guard let urls = FileOperations.fileURLs(from: info.draggingPasteboard), !urls.isEmpty else { return [] }
        return FileOperations.dropOperation(urls: urls, destination: destination, info: info)
    }

    func performDrop(_ info: NSDraggingInfo, destination: URL) -> Bool {
        guard let urls = FileOperations.fileURLs(from: info.draggingPasteboard), !urls.isEmpty else { return false }
        let operation = FileOperations.dropOperation(urls: urls, destination: destination, info: info)
        guard !operation.isEmpty else { return false }
        FileTransfer.run(urls: urls, to: destination, move: operation == .move)
        return true
    }

    // MARK: - 键盘

    func handleKeyDown(_ event: NSEvent) -> Bool {
        let store = ShortcutStore.shared
        if store.matches("local.rename", event: event) {
            renameSelection(nil)
            return true
        }
        if store.matches("local.preview", event: event) {
            togglePreview(nil)
            return true
        }
        if store.matches("local.switchPane", event: event) {
            onSwitchPane?()
            return true
        }
        if store.matches("local.exitSearch", event: event), isSearchMode {
            setSearch("", recursive: false)
            return true
        }
        return false
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)), #selector(moveToTrash(_:)),
             #selector(deleteImmediately(_:)), #selector(copyPath(_:)):
            return !selectedURLs.isEmpty
        case #selector(renameSelection(_:)):
            return selectedURLs.count == 1
        case #selector(paste(_:)):
            return canPaste
        default:
            return true
        }
    }

    // MARK: - Quick Look

    @objc func togglePreview(_ sender: Any?) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else if !selectedURLs.isEmpty {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private func refreshQuickLook() {
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible,
              panel.dataSource === self else { return }
        if selectedURLs.isEmpty { panel.orderOut(nil) } else { panel.reloadData() }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.delegate = self
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { selectedURLs.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        let list = selectedURLs
        return list.indices.contains(index) ? list[index] as NSURL : nil
    }

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        layoutController?.focusView.keyDown(with: event)
        return true
    }
}
