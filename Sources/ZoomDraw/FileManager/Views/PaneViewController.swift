import AppKit

/// 窗格顶部的标签栏：点击切换、点 × 关闭、拖动排序、双击空白或点 + 新建
final class TabBarView: NSView {
    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    var onNew: (() -> Void)?
    var onMove: ((Int, Int) -> Void)?

    var isActive = false { didSet { needsDisplay = true } }

    private var titles: [String] = []
    private var selectedIndex = 0
    private var dragIndex: Int?
    private let plusButton = NSButton()

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        plusButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "新建标签页")
        plusButton.isBordered = false
        plusButton.target = self
        plusButton.action = #selector(newTab)
        plusButton.toolTip = "新建标签页 (⌘T)"
        addSubview(plusButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(titles: [String], selected: Int) {
        self.titles = titles
        selectedIndex = selected
        needsLayout = true
        needsDisplay = true
    }

    private var tabWidth: CGFloat {
        guard !titles.isEmpty else { return 0 }
        return min(200, max(70, (bounds.width - 30) / CGFloat(titles.count)))
    }

    override func layout() {
        super.layout()
        let x = min(bounds.width - 26, tabWidth * CGFloat(titles.count) + 4)
        plusButton.frame = NSRect(x: x, y: 2, width: 22, height: bounds.height - 4)
    }

    private func closeRect(_ index: Int) -> NSRect {
        NSRect(x: CGFloat(index + 1) * tabWidth - 22, y: (bounds.height - 14) / 2, width: 14, height: 14)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()

        let width = tabWidth
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = .center

        for (index, title) in titles.enumerated() {
            let rect = NSRect(x: CGFloat(index) * width, y: 0, width: width, height: bounds.height)
            if index == selectedIndex {
                NSColor.controlBackgroundColor.setFill()
                rect.fill()
            }
            NSColor.separatorColor.setFill()
            NSRect(x: rect.maxX - 0.5, y: 4, width: 0.5, height: bounds.height - 8).fill()

            let showClose = titles.count > 1
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: index == selectedIndex ? .medium : .regular),
                .foregroundColor: index == selectedIndex ? NSColor.labelColor : NSColor.secondaryLabelColor,
                .paragraphStyle: style,
            ]
            let textRect = NSRect(x: rect.minX + (showClose ? 22 : 8), y: (bounds.height - 15) / 2,
                                  width: rect.width - (showClose ? 44 : 16), height: 16)
            (title as NSString).draw(in: textRect, withAttributes: attributes)

            if showClose {
                let r = closeRect(index)
                let cross = NSBezierPath()
                cross.move(to: NSPoint(x: r.minX + 4, y: r.minY + 4))
                cross.line(to: NSPoint(x: r.maxX - 4, y: r.maxY - 4))
                cross.move(to: NSPoint(x: r.maxX - 4, y: r.minY + 4))
                cross.line(to: NSPoint(x: r.minX + 4, y: r.maxY - 4))
                cross.lineWidth = 1.2
                NSColor.tertiaryLabelColor.setStroke()
                cross.stroke()
            }
        }

        // 底部线：活动窗格用强调色，否则用分隔线颜色
        if isActive {
            NSColor.controlAccentColor.setFill()
            NSRect(x: 0, y: bounds.height - 2, width: bounds.width, height: 2).fill()
        } else {
            NSColor.separatorColor.setFill()
            NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
        }
    }

    private func index(at point: NSPoint) -> Int? {
        guard tabWidth > 0 else { return nil }
        let index = Int(point.x / tabWidth)
        return titles.indices.contains(index) ? index : nil
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = index(at: point) else {
            if event.clickCount == 2 { onNew?() }
            return
        }
        if titles.count > 1, closeRect(index).insetBy(dx: -3, dy: -3).contains(point) {
            onClose?(index)
            return
        }
        dragIndex = index
        onSelect?(index)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let from = dragIndex, tabWidth > 0 else { return }
        let point = convert(event.locationInWindow, from: nil)
        let target = max(0, min(titles.count - 1, Int(point.x / tabWidth)))
        if target != from {
            onMove?(from, target)
            dragIndex = target
        }
    }

    override func mouseUp(with event: NSEvent) { dragIndex = nil }

    @objc private func newTab() { onNew?() }
}

/// 一个窗格：标签栏 + 当前标签页的内容。每个窗格有自己的标签页、目录、布局和排序。
final class PaneViewController: NSViewController {
    var onStateChange: (() -> Void)?
    var onSwitchPane: (() -> Void)?

    private(set) var tabs: [FolderViewController]
    private(set) var selectedIndex: Int

    var current: FolderViewController { tabs[selectedIndex] }

    var isActive = false { didSet { tabBar.isActive = isActive } }

    private let tabBar = TabBarView()
    private let container = NSView()

    init(urls: [URL], selected: Int) {
        let list = urls.isEmpty ? [FileManager.default.homeDirectoryForCurrentUser] : urls
        tabs = list.map { FolderViewController(url: $0) }
        selectedIndex = min(max(0, selected), tabs.count - 1)
        super.init(nibName: nil, bundle: nil)
        tabs.forEach(wire)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func wire(_ folder: FolderViewController) {
        folder.onStateChange = { [weak self] in
            self?.refreshTabBar()
            self?.onStateChange?()
        }
        folder.onSwitchPane = { [weak self] in self?.onSwitchPane?() }
    }

    var state: PaneState {
        PaneState(tabs: tabs.map { $0.currentURL.path }, selected: selectedIndex)
    }

    // MARK: - 视图

    override func loadView() {
        let root = NSView()
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        container.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(tabBar)
        root.addSubview(container)
        NSLayoutConstraint.activate([
            tabBar.topAnchor.constraint(equalTo: root.topAnchor),
            tabBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            tabBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            tabBar.heightAnchor.constraint(equalToConstant: 26),
            container.topAnchor.constraint(equalTo: tabBar.bottomAnchor),
            container.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            container.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])
        view = root

        tabBar.isActive = isActive
        tabBar.onSelect = { [weak self] in self?.selectTab(at: $0) }
        tabBar.onClose = { [weak self] in self?.closeTab(at: $0) }
        tabBar.onNew = { [weak self] in self?.addTab() }
        tabBar.onMove = { [weak self] from, to in self?.moveTab(from: from, to: to) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        showCurrent()
        refreshTabBar()
    }

    private func showCurrent() {
        let folder = current
        addChild(folder)
        let folderView = folder.view
        folderView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(folderView)
        NSLayoutConstraint.activate([
            folderView.topAnchor.constraint(equalTo: container.topAnchor),
            folderView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            folderView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            folderView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
    }

    private func hideCurrent() {
        current.view.removeFromSuperview()
        current.removeFromParent()
    }

    private func refreshTabBar() {
        guard isViewLoaded else { return }
        tabBar.set(titles: tabs.map { FileManager.default.displayName(atPath: $0.currentURL.path) }, selected: selectedIndex)
    }

    // MARK: - 标签页

    func addTab(url: URL? = nil) {
        let folder = FolderViewController(url: url ?? current.currentURL)
        wire(folder)
        hideCurrent()
        tabs.insert(folder, at: selectedIndex + 1)
        selectedIndex += 1
        showCurrent()
        refreshTabBar()
        current.focus()
        onStateChange?()
    }

    func selectTab(at index: Int) {
        guard tabs.indices.contains(index), index != selectedIndex else { return }
        hideCurrent()
        selectedIndex = index
        showCurrent()
        refreshTabBar()
        current.focus()
        onStateChange?()
    }

    func selectNextTab(offset: Int) {
        guard tabs.count > 1 else { return }
        selectTab(at: (selectedIndex + offset + tabs.count) % tabs.count)
    }

    /// 只剩一个标签页时不关闭，返回 false
    @discardableResult
    func closeCurrentTab() -> Bool {
        guard tabs.count > 1 else { return false }
        closeTab(at: selectedIndex)
        return true
    }

    func closeTab(at index: Int) {
        guard tabs.count > 1, tabs.indices.contains(index) else { return }
        if index == selectedIndex {
            hideCurrent()
            tabs.remove(at: index)
            selectedIndex = min(index, tabs.count - 1)
            showCurrent()
            current.focus()
        } else {
            let selected = current
            tabs.remove(at: index)
            selectedIndex = tabs.firstIndex { $0 === selected } ?? 0
        }
        refreshTabBar()
        onStateChange?()
    }

    private func moveTab(from: Int, to: Int) {
        guard tabs.indices.contains(from), tabs.indices.contains(to) else { return }
        let selected = current
        tabs.insert(tabs.remove(at: from), at: to)
        selectedIndex = tabs.firstIndex { $0 === selected } ?? 0
        refreshTabBar()
        onStateChange?()
    }
}
