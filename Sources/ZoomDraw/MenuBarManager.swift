import AppKit

extension Notification.Name {
    static let menuBarSettingsChanged = Notification.Name("ZoomDraw.menuBarSettingsChanged")
    static let menuBarStateChanged = Notification.Name("ZoomDraw.menuBarStateChanged")
}

/// 菜单栏管理的设置（UserDefaults）
enum MenuBarSettings {
    private static let d = UserDefaults.standard

    static func registerDefaults() {
        d.register(defaults: [
            "menubar.enabled": false,
            "menubar.autoRehide": true,
            "menubar.rehideInterval": 10.0,
            "menubar.showOnHover": false,
            "menubar.collapseOnLaunch": true,
            // 默认关闭：首次启用时所有已有图标都在分隔条左侧，若开启会全部落入「始终隐藏」区
            "menubar.alwaysHidden": false,
        ])
    }

    private static func post() { NotificationCenter.default.post(name: .menuBarSettingsChanged, object: nil) }

    static var enabled: Bool {
        get { d.bool(forKey: "menubar.enabled") }
        set { d.set(newValue, forKey: "menubar.enabled"); post() }
    }
    static var autoRehide: Bool {
        get { d.bool(forKey: "menubar.autoRehide") }
        set { d.set(newValue, forKey: "menubar.autoRehide"); post() }
    }
    static var rehideInterval: Double {
        get { max(0.5, d.double(forKey: "menubar.rehideInterval")) }
        set { d.set(newValue, forKey: "menubar.rehideInterval"); post() }
    }
    static var showOnHover: Bool {
        get { d.bool(forKey: "menubar.showOnHover") }
        set { d.set(newValue, forKey: "menubar.showOnHover"); post() }
    }
    static var collapseOnLaunch: Bool {
        get { d.bool(forKey: "menubar.collapseOnLaunch") }
        set { d.set(newValue, forKey: "menubar.collapseOnLaunch"); post() }
    }
    static var alwaysHidden: Bool {
        get { d.bool(forKey: "menubar.alwaysHidden") }
        set { d.set(newValue, forKey: "menubar.alwaysHidden"); post() }
    }

    /// ZoomDraw 自己的菜单栏图标和三个控制项的初始位置（越小越靠右），只在从没保存过时写入。
    /// 让 ZoomDraw 图标始终在分隔条右侧，收起时不会被一起藏起来。
    static func seedPosition(_ autosaveName: String, _ position: Int) {
        let key = "NSStatusItem Preferred Position \(autosaveName)"
        if d.object(forKey: key) == nil { d.set(position, forKey: key) }
    }
}

/// 放进菜单栏的控制项：
/// - toggle：箭头按钮，永远可见，点击展开 / 收起
/// - hidden：「隐藏区」分隔条，收起时把 length 撑到 10000pt，把左侧图标挤出屏幕
/// - alwaysHidden：「始终隐藏区」分隔条，只在「显示全部」时收缩
///
/// 菜单栏从右往左排：[始终隐藏的图标] [alwaysHidden] [隐藏的图标] [hidden] [toggle] [ZoomDraw] [常显图标] [系统图标]
final class MenuBarControlItem {
    enum Kind: String, CaseIterable {
        case toggle, hidden, alwaysHidden

        var autosaveName: String { "ZoomDraw.menubar.\(rawValue)" }

        /// 首次创建时的位置（0 留给 ZoomDraw 自己的图标）
        var defaultPosition: Int {
            switch self {
            case .toggle: return 1
            case .hidden: return 2
            case .alwaysHidden: return 3
            }
        }
    }

    /// macOS 对 NSStatusItem.length 的硬上限
    static let collapsedLength: CGFloat = 10_000

    let kind: Kind
    let statusItem: NSStatusItem

    init(kind: Kind, target: AnyObject, action: Selector) {
        self.kind = kind
        MenuBarSettings.seedPosition(kind.autosaveName, kind.defaultPosition)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = kind.autosaveName
        // 不允许被 ⌘拖出菜单栏移除，否则失去入口
        statusItem.behavior = []
        statusItem.isVisible = true
        if let button = statusItem.button {
            button.target = target
            button.action = action
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
        }
    }

    func remove() { NSStatusBar.system.removeStatusItem(statusItem) }

    var button: NSStatusBarButton? { statusItem.button }

    var windowID: CGWindowID? {
        guard let number = statusItem.button?.window?.windowNumber, number > 0 else { return nil }
        return CGWindowID(number)
    }

    /// Cocoa 坐标下的窗口 frame（只比较 x，两套坐标系 x 一致）
    var frame: NSRect? { statusItem.button?.window?.frame }

    var isVisible: Bool {
        get { statusItem.isVisible }
        set { statusItem.isVisible = newValue }
    }

    func showAsToggle(expanded: Bool) {
        let name = expanded ? "chevron.compact.right" : "chevron.compact.left"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: expanded ? "收起" : "展开")
        image?.isTemplate = true
        button?.image = image
        button?.toolTip = expanded ? "点击收起（⌥点击显示全部）" : "点击显示隐藏的图标（⌥点击显示全部）"
        statusItem.length = NSStatusItem.variableLength
    }

    /// 分隔条：可见状态
    func showAsDivider() {
        button?.image = Self.dividerImage
        button?.toolTip = kind == .alwaysHidden ? "左侧为「始终隐藏」区" : "左侧为「隐藏」区"
        statusItem.length = NSStatusItem.variableLength
    }

    /// 分隔条：撑开状态（把左侧图标挤出屏幕）
    func expandToHide() {
        button?.image = nil
        button?.toolTip = nil
        statusItem.length = Self.collapsedLength
    }

    private static let dividerImage: NSImage = {
        let image = NSImage(size: NSSize(width: 8, height: 16), flipped: false) { _ in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: 3.25, y: 2, width: 1.5, height: 12), xRadius: 0.75, yRadius: 0.75).fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
}

/// 隐藏引擎：管理三个控制项与「收起 / 展开 / 显示全部」三种状态
final class MenuBarManager: NSObject {
    static let shared = MenuBarManager()

    enum State: String {
        case collapsed   // 隐藏区 + 始终隐藏区都不可见
        case expanded    // 显示隐藏区，始终隐藏区仍不可见
        case showAll     // 全部可见
    }

    private(set) var state: State = .expanded
    private(set) var isRunning = false

    private var toggleItem: MenuBarControlItem?
    private var hiddenItem: MenuBarControlItem?
    private var alwaysHiddenItem: MenuBarControlItem?

    /// ZoomDraw 自己的菜单栏图标：必须留在分隔条右侧，否则收起后会连同入口一起被藏起来
    var mainStatusItem: NSStatusItem?

    private var rehideTimer: Timer?
    private var hoverMonitors: [Any] = []
    private var hoverWorkItem: DispatchWorkItem?
    private var settingsObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    /// 正在执行图标移动等操作时暂停自动收起
    var isBusy = false

    private override init() { super.init() }

    // MARK: 启动 / 停用

    func startup() {
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .menuBarSettingsChanged, object: nil, queue: .main) { [weak self] _ in self?.settingsChanged() }
        settingsChanged(launching: true)
    }

    func shutdown() {
        // 退出前全部展开（退出后控制项会随进程消失，图标自然回来）
        if isRunning { apply(.showAll) }
    }

    private func settingsChanged(launching: Bool = false) {
        if MenuBarSettings.enabled {
            if !isRunning { start(launching: launching) }
            alwaysHiddenItem?.isVisible = MenuBarSettings.alwaysHidden
            apply(state)
            updateHoverMonitor(enabled: MenuBarSettings.showOnHover)
            if !MenuBarSettings.autoRehide { cancelRehide() } else { scheduleRehideIfNeeded() }
        } else if isRunning {
            stop()
        }
    }

    private func start(launching: Bool) {
        isRunning = true
        // 创建顺序决定初始从右到左的排列：toggle → hidden → alwaysHidden
        toggleItem = MenuBarControlItem(kind: .toggle, target: self, action: #selector(controlItemClicked(_:)))
        hiddenItem = MenuBarControlItem(kind: .hidden, target: self, action: #selector(controlItemClicked(_:)))
        alwaysHiddenItem = MenuBarControlItem(kind: .alwaysHidden, target: self, action: #selector(controlItemClicked(_:)))
        alwaysHiddenItem?.isVisible = MenuBarSettings.alwaysHidden
        state = .expanded
        apply(.expanded)

        if launching && MenuBarSettings.collapseOnLaunch {
            // 等菜单栏布局稳定后再收起，确保能读到正确的位置
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self = self, self.isRunning, !self.isBusy else { return }
                if self.layoutSessionDepth == 0 { self.collapse() }
            }
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self = self, self.isRunning else { return }
                self.apply(self.state)
            }
    }

    private func stop() {
        isRunning = false
        cancelRehide()
        updateHoverMonitor(enabled: false)
        if let o = screenObserver { NotificationCenter.default.removeObserver(o); screenObserver = nil }
        // 先把分隔条收回，再移除，避免图标闪一下
        hiddenItem?.showAsDivider()
        alwaysHiddenItem?.showAsDivider()
        [toggleItem, hiddenItem, alwaysHiddenItem].compactMap { $0 }.forEach { $0.remove() }
        toggleItem = nil; hiddenItem = nil; alwaysHiddenItem = nil
        layoutSessionDepth = 0
        stateBeforeLayout = nil
        notifyStateChanged()
    }

    // MARK: 状态切换

    func toggle() { state == .collapsed ? expand() : collapse() }
    func toggleShowAll() { state == .showAll ? collapse() : showAll() }
    func expand() { apply(.expanded) }
    func showAll() { apply(.showAll) }

    func collapse() {
        if let problem = orderProblem() {
            ScreenshotToast.show(problem)
            apply(.expanded)
            return
        }
        apply(.collapsed)
    }

    func apply(_ newState: State) {
        guard isRunning, let toggleItem = toggleItem, let hiddenItem = hiddenItem,
              let alwaysHiddenItem = alwaysHiddenItem else { return }
        state = newState
        let alwaysHiddenEnabled = MenuBarSettings.alwaysHidden
        switch newState {
        case .collapsed:
            toggleItem.showAsToggle(expanded: false)
            hiddenItem.expandToHide()
            if alwaysHiddenEnabled { alwaysHiddenItem.expandToHide() }
        case .expanded:
            toggleItem.showAsToggle(expanded: true)
            hiddenItem.showAsDivider()
            if alwaysHiddenEnabled {
                if alwaysHiddenOrderIsValid() { alwaysHiddenItem.expandToHide() } else { alwaysHiddenItem.showAsDivider() }
            }
        case .showAll:
            toggleItem.showAsToggle(expanded: true)
            hiddenItem.showAsDivider()
            if alwaysHiddenEnabled { alwaysHiddenItem.showAsDivider() }
        }
        if newState == .collapsed { cancelRehide() } else { scheduleRehideIfNeeded() }
        notifyStateChanged()
    }

    private func notifyStateChanged() {
        NotificationCenter.default.post(name: .menuBarStateChanged, object: nil)
    }

    /// 隐藏分隔条必须在箭头左侧，ZoomDraw 自己的图标必须在分隔条右侧；否则收起后入口会被一起挤出屏幕
    private func orderProblem() -> String? {
        if let t = toggleItem?.frame, let h = hiddenItem?.frame, h.maxX >= t.maxX {
            return "分隔条位于箭头右侧，已取消收起。请按住 ⌘ 把分隔条拖回箭头左边"
        }
        if let h = hiddenItem?.frame, let m = mainStatusItem?.button?.window?.frame, m.maxX <= h.maxX {
            return "Jofa 图标在分隔条左侧，已取消收起。请按住 ⌘ 把它拖到分隔条右边"
        }
        return nil
    }

    private func alwaysHiddenOrderIsValid() -> Bool {
        guard let h = hiddenItem?.frame, let a = alwaysHiddenItem?.frame else { return true }
        return a.maxX < h.maxX
    }

    // MARK: 点击

    @objc private func controlItemClicked(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { toggle(); return }
        let isRightClick = event.type == .rightMouseUp || event.modifierFlags.contains(.control)
        if isRightClick {
            showMenu(from: sender)
        } else if event.modifierFlags.contains(.option) {
            toggleShowAll()
        } else {
            toggle()
        }
    }

    private func showMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        add(state == .collapsed ? "显示隐藏的图标" : "收起隐藏的图标", #selector(menuToggle))
        if MenuBarSettings.alwaysHidden {
            add(state == .showAll ? "收起全部" : "显示全部图标（含始终隐藏）", #selector(menuShowAll))
        }
        menu.addItem(.separator())
        add("管理图标布局…", #selector(menuLayout))
        add("偏好设置…", #selector(menuPrefs))
        add("停用菜单栏管理", #selector(menuDisable))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 6), in: button)
    }

    @objc private func menuToggle() { toggle() }
    @objc private func menuShowAll() { toggleShowAll() }
    @objc private func menuLayout() { PreferencesWindowController.shared.show(tab: "menubar") }
    @objc private func menuPrefs() { PreferencesWindowController.shared.show(tab: "menubar") }
    @objc private func menuDisable() { MenuBarSettings.enabled = false }

    /// 全局快捷键
    func hotkeyPressed() {
        guard isRunning else {
            ScreenshotToast.show("菜单栏管理未启用，可在「偏好设置 → 菜单栏」里开启")
            return
        }
        toggle()
    }

    // MARK: 自动收起

    private func scheduleRehideIfNeeded() {
        cancelRehide()
        guard isRunning, MenuBarSettings.autoRehide, state != .collapsed else { return }
        rehideTimer = Timer.scheduledTimer(withTimeInterval: MenuBarSettings.rehideInterval, repeats: false) { [weak self] _ in
            self?.rehideTimerFired()
        }
    }

    private func rehideTimerFired() {
        // 鼠标还停留在菜单栏 / 正在操作 / 正在编辑布局时，顺延
        if isBusy || layoutSessionDepth > 0 || Self.isMouseInMenuBar() {
            scheduleRehideIfNeeded()
            return
        }
        collapse()
    }

    private func cancelRehide() {
        rehideTimer?.invalidate()
        rehideTimer = nil
    }

    static func isMouseInMenuBar() -> Bool {
        let location = NSEvent.mouseLocation
        for screen in NSScreen.screens where screen.frame.contains(location) || location.y >= screen.frame.maxY - 1 {
            var barHeight = screen.frame.maxY - screen.visibleFrame.maxY
            if barHeight < 1 { barHeight = NSStatusBar.system.thickness + 2 }
            if location.x >= screen.frame.minX, location.x <= screen.frame.maxX,
               location.y >= screen.frame.maxY - barHeight - 2 {
                return true
            }
        }
        return false
    }

    // MARK: 悬停展开（悬停在箭头上 0.3 秒）

    private func updateHoverMonitor(enabled: Bool) {
        hoverMonitors.forEach { NSEvent.removeMonitor($0) }
        hoverMonitors.removeAll()
        hoverWorkItem?.cancel()
        hoverWorkItem = nil
        guard enabled, isRunning else { return }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] _ in
            self?.handleMouseMoved()
        }) { hoverMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { [weak self] event in
            self?.handleMouseMoved()
            return event
        }) { hoverMonitors.append(local) }
    }

    private func handleMouseMoved() {
        guard state == .collapsed, let frame = toggleItem?.frame else {
            hoverWorkItem?.cancel()
            hoverWorkItem = nil
            return
        }
        if frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation) {
            guard hoverWorkItem == nil else { return }
            let work = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                self.hoverWorkItem = nil
                if let f = self.toggleItem?.frame, f.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation) {
                    self.expand()
                }
            }
            hoverWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        } else {
            hoverWorkItem?.cancel()
            hoverWorkItem = nil
        }
    }

    // MARK: 布局编辑会话（偏好设置里打开「图标布局」时临时显示全部，让所有图标回到屏幕上才能读到准确坐标）

    private var stateBeforeLayout: State?
    private(set) var layoutSessionDepth = 0

    func beginLayoutSession() {
        guard isRunning else { return }
        layoutSessionDepth = 1
        if stateBeforeLayout == nil { stateBeforeLayout = state }
        apply(.showAll)
    }

    func endLayoutSession() {
        layoutSessionDepth = 0
        guard isRunning, let previous = stateBeforeLayout else { return }
        stateBeforeLayout = nil
        previous == .collapsed ? collapse() : apply(previous)
    }

    // MARK: 重叠修复

    /// 把 ZoomDraw 自己的图标（主图标、箭头、分隔条）先隐藏再显示一次，让系统按保存的位置重新排布，
    /// 用来化解与别的图标重叠的情况
    func relayoutOwnItems(completion: (() -> Void)? = nil) {
        let items = [mainStatusItem, toggleItem?.statusItem, hiddenItem?.statusItem, alwaysHiddenItem?.statusItem]
            .compactMap { $0 }.filter { $0.isVisible }
        items.forEach { $0.isVisible = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            items.forEach { $0.isVisible = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { completion?() }
        }
    }

    /// 启动后检查一次：自己的图标和别人重叠了就自动重新布局（只处理一次，避免反复闪动）
    func healOverlapsOnLaunch() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, !self.isBusy, MenuBarScanner.scan().overlaps.contains(where: { $0.involvesOwn }) else { return }
            self.relayoutOwnItems()
        }
    }

    // MARK: 给扫描器用的控制项信息

    var controlWindowIDs: [MenuBarControlItem.Kind: CGWindowID] {
        var result: [MenuBarControlItem.Kind: CGWindowID] = [:]
        if let id = toggleItem?.windowID { result[.toggle] = id }
        if let id = hiddenItem?.windowID { result[.hidden] = id }
        if MenuBarSettings.alwaysHidden, let id = alwaysHiddenItem?.windowID { result[.alwaysHidden] = id }
        return result
    }
}
