import AppKit
import UniformTypeIdentifiers

/// 偏好设置窗口：按模块分页。标签排成两行（页数多时一行放不下会点不开），窗口大小按当前屏幕适配
final class PreferencesWindowController: NSWindowController {
    static let shared = PreferencesWindowController()

    private var rows: [HotkeyAction: HotkeyRecorderField] = [:]

    /// 设计尺寸；屏幕放不下时按可用区域缩小
    private static let designSize = NSSize(width: 680, height: 610)

    private static func fittedSize() -> NSSize {
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.size ?? designSize
        return NSSize(width: min(designSize.width, visible.width - 40),
                      height: min(designSize.height, visible.height - 60))
    }

    private convenience init() {
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: PreferencesWindowController.fittedSize()),
                           styleMask: [.titled, .closable],
                           backing: .buffered, defer: false)
        win.title = "Jofa（九法）偏好设置"
        win.isReleasedWhenClosed = false
        self.init(window: win)
        buildUI()
    }

    func show() {
        if let w = window {
            if !w.isVisible {
                // 换了屏幕 / 分辨率后重新适配
                w.setContentSize(Self.fittedSize())
                w.center()
            }
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            // 不要让第一个快捷键输入框自动进入录制状态
            w.makeFirstResponder(nil)
        }
    }

    /// 旧版本里单独成页、现在并入别的页的标签
    private static let tabAliases = ["shelf": "hotkeys"]

    /// 打开并切换到指定标签页(hotkeys / shelf / clipboard / filesearch / dock / contextmenu / filemanager / menubar / websearch / ai / permissions / config)
    func show(tab: String) {
        selectTab(Self.tabAliases[tab] ?? tab)
        show()
    }

    private var tabView: NSTabView?
    private var tabControls: [NSSegmentedControl] = []
    /// 每个分段控件里各标签的标识
    private var tabIDs: [[String]] = []

    private func buildUI() {
        guard let content = window?.contentView else { return }

        let margin: CGFloat = 12
        let barRowH: CGFloat = 26
        let barGap: CGFloat = 6
        let barH = barRowH * 2 + barGap

        let tabs = NSTabView(frame: NSRect(x: margin, y: margin,
                                           width: content.bounds.width - margin * 2,
                                           height: content.bounds.height - margin * 2 - barH - 8))
        tabs.tabViewType = .noTabsNoBorder
        tabs.autoresizingMask = [.width, .height]
        tabView = tabs
        let paneSize = tabs.contentRect.size

        // (标识, 标题, 页面)
        let pages: [(String, String, NSView)] = [
            ("hotkeys", "快捷键 · 暂存板", buildHotkeyPane(size: paneSize)),
            ("clipboard", "剪贴板", ClipboardPrefsPane(frame: NSRect(origin: .zero, size: paneSize))),
            ("filesearch", "文件搜索", FileSearchPrefsPane(frame: NSRect(origin: .zero, size: paneSize))),
            ("dock", "程序坞", DockPrefsPane(frame: NSRect(origin: .zero, size: paneSize))),
            ("contextmenu", "右键菜单", ContextMenuPrefsPane(frame: NSRect(origin: .zero, size: paneSize))),
            ("filemanager", "文件管理器", FileManagerPrefsPane(frame: NSRect(origin: .zero, size: paneSize))),
            ("menubar", "菜单栏", MenuBarPrefsPane(frame: NSRect(origin: .zero, size: paneSize))),
            ("websearch", "快捷搜索", WebSearchPrefsPane(frame: NSRect(origin: .zero, size: paneSize))),
            ("ai", "AI", AIPrefsPane(frame: NSRect(origin: .zero, size: paneSize))),
            ("permissions", "权限", PermissionsPrefsPane(frame: NSRect(origin: .zero, size: paneSize))),
            ("config", "配置", ConfigPrefsPane(frame: NSRect(origin: .zero, size: paneSize))),
        ]
        for (id, title, view) in pages {
            let item = NSTabViewItem(identifier: id)
            item.label = title
            item.view = view
            tabs.addTabViewItem(item)
        }
        content.addSubview(tabs)

        // 标签分两行排布
        let perRow = (pages.count + 1) / 2
        let chunks = [Array(pages.prefix(perRow)), Array(pages.dropFirst(perRow))]
        for (i, chunk) in chunks.enumerated() where !chunk.isEmpty {
            let seg = NSSegmentedControl(labels: chunk.map { $0.1 }, trackingMode: .selectOne,
                                         target: self, action: #selector(tabChosen(_:)))
            seg.segmentStyle = .rounded
            seg.segmentDistribution = .fillEqually
            seg.font = .systemFont(ofSize: 12)
            let top = content.bounds.height - margin - barRowH - CGFloat(i) * (barRowH + barGap)
            seg.frame = NSRect(x: margin, y: top, width: content.bounds.width - margin * 2, height: barRowH)
            seg.autoresizingMask = [.width, .minYMargin]
            content.addSubview(seg)
            tabControls.append(seg)
            tabIDs.append(chunk.map { $0.0 })
        }
        selectTab("hotkeys")
    }

    @objc private func tabChosen(_ sender: NSSegmentedControl) {
        guard let row = tabControls.firstIndex(of: sender), sender.selectedSegment >= 0 else { return }
        selectTab(tabIDs[row][sender.selectedSegment])
        window?.makeFirstResponder(nil)
    }

    private func selectTab(_ id: String) {
        guard tabIDs.contains(where: { $0.contains(id) }) else { return }
        tabView?.selectTabViewItem(withIdentifier: id)
        for (row, ids) in tabIDs.enumerated() {
            let seg = tabControls[row]
            if let i = ids.firstIndex(of: id) {
                seg.selectedSegment = i
            } else {
                seg.selectedSegment = -1
            }
        }
    }

    // MARK: - 快捷键 · 暂存板面板
    private func buildHotkeyPane(size: NSSize) -> NSView {
        let pane = NSView(frame: NSRect(origin: .zero, size: size))
        pane.autoresizingMask = [.width, .height]

        let leftPad: CGFloat = 20
        let rowH: CGFloat = 30

        let reset = NSButton(title: "恢复默认快捷键", target: self, action: #selector(resetAll))
        reset.bezelStyle = .rounded
        reset.frame = NSRect(x: size.width - 20 - 140, y: size.height - 38, width: 140, height: 28)
        reset.autoresizingMask = [.minXMargin, .minYMargin]
        pane.addSubview(reset)

        let hint = NSTextField(labelWithString: "点击输入框，按下想要的组合键；录制时按 ⌫ 可清除")
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.frame = NSRect(x: leftPad, y: size.height - 30, width: size.width - leftPad * 2 - 150, height: 16)
        hint.autoresizingMask = [.minYMargin]
        pane.addSubview(hint)

        var lastRowY = hint.frame.minY
        for (i, action) in HotkeyAction.allCases.enumerated() {
            let yTop = hint.frame.minY - 28 - CGFloat(i) * rowH
            lastRowY = yTop

            let label = NSTextField(labelWithString: action.title)
            label.font = NSFont.systemFont(ofSize: 13)
            label.frame = NSRect(x: leftPad, y: yTop, width: 150, height: 22)
            label.autoresizingMask = [.minYMargin]
            pane.addSubview(label)

            let recorder = HotkeyRecorderField(frame: NSRect(x: leftPad + 160, y: yTop - 3,
                                                             width: 190, height: 26))
            recorder.action = action
            recorder.onChange = { [weak self] new in
                guard let self = self else { return }
                if let conflict = self.findConflict(new: new, except: action) {
                    let alert = NSAlert()
                    alert.messageText = "快捷键冲突"
                    alert.informativeText = "\(new.displayString) 已被「\(conflict.title)」占用。"
                    alert.runModal()
                    recorder.binding = HotkeyConfig.shared.binding(for: action) // 还原
                } else {
                    HotkeyConfig.shared.setBinding(new, for: action)
                }
            }
            recorder.binding = HotkeyConfig.shared.binding(for: action)
            recorder.autoresizingMask = [.minYMargin]
            pane.addSubview(recorder)
            rows[action] = recorder
        }

        // 分隔线 + 暂存板设置（功能少，并在同一页）
        let sepY = lastRowY - 18
        let sep = NSBox(frame: NSRect(x: leftPad, y: sepY, width: size.width - leftPad * 2, height: 1))
        sep.boxType = .separator
        sep.autoresizingMask = [.minYMargin]
        pane.addSubview(sep)
        addShelfSection(to: pane, width: size.width, top: sepY - 12)

        return pane
    }

    private func addShelfSection(to pane: NSView, width: CGFloat, top: CGFloat) {
        let leftPad: CGFloat = 20
        var y = top - 18

        let title = NSTextField(labelWithString: "暂存板")
        title.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        title.frame = NSRect(x: leftPad, y: y, width: 200, height: 18)
        title.autoresizingMask = [.minYMargin]
        pane.addSubview(title)
        y -= 30

        func addCheckbox(_ title: String, _ hint: String, on: Bool, action: Selector) {
            let cb = NSButton(checkboxWithTitle: title, target: self, action: action)
            cb.state = on ? .on : .off
            cb.frame = NSRect(x: leftPad, y: y, width: width - leftPad * 2, height: 20)
            cb.autoresizingMask = [.minYMargin]
            pane.addSubview(cb)

            let h = NSTextField(labelWithString: hint)
            h.font = NSFont.systemFont(ofSize: 11)
            h.textColor = .secondaryLabelColor
            h.frame = NSRect(x: leftPad + 18, y: y - 17, width: width - leftPad * 2 - 18, height: 16)
            h.autoresizingMask = [.minYMargin]
            pane.addSubview(h)

            y -= 44
        }

        addCheckbox("拖动文件时自动浮现",
                    "关闭后仅通过快捷键或菜单栏唤出",
                    on: ShelfController.autoShowOnDrag,
                    action: #selector(toggleAutoShow(_:)))

        addCheckbox("拖到屏幕边缘时自动收起",
                    "收起后点击露出的细条即可拉回",
                    on: ShelfController.edgeHideEnabled,
                    action: #selector(toggleEdgeHide(_:)))

        // 自动收回延时
        let label = NSTextField(labelWithString: "召唤后自动收回")
        label.font = NSFont.systemFont(ofSize: 13)
        label.frame = NSRect(x: leftPad, y: y, width: 130, height: 22)
        label.autoresizingMask = [.minYMargin]
        pane.addSubview(label)

        let popup = NSPopUpButton(frame: NSRect(x: leftPad + 140, y: y - 4, width: 140, height: 26),
                                  pullsDown: false)
        for sec in ShelfController.autoCollapseOptions {
            let title = sec <= 0 ? "不自动收回" : "\(Int(sec)) 秒后"
            popup.addItem(withTitle: title)
            popup.lastItem?.tag = Int(sec)
        }
        popup.selectItem(withTag: Int(ShelfController.autoCollapseDelay))
        popup.target = self
        popup.action = #selector(changeAutoCollapse(_:))
        popup.autoresizingMask = [.minYMargin]
        pane.addSubview(popup)

        let delayHint = NSTextField(labelWithString: "仅在停靠于屏幕边缘时生效；鼠标停留在板子上不会收回")
        delayHint.font = NSFont.systemFont(ofSize: 11)
        delayHint.textColor = .secondaryLabelColor
        delayHint.frame = NSRect(x: leftPad + 18, y: y - 24, width: width - leftPad * 2 - 18, height: 16)
        delayHint.autoresizingMask = [.minYMargin]
        pane.addSubview(delayHint)
    }

    // MARK: - 动作
    @objc private func toggleAutoShow(_ sender: NSButton) {
        ShelfController.autoShowOnDrag = (sender.state == .on)
    }

    @objc private func toggleEdgeHide(_ sender: NSButton) {
        ShelfController.edgeHideEnabled = (sender.state == .on)
    }

    @objc private func changeAutoCollapse(_ sender: NSPopUpButton) {
        ShelfController.autoCollapseDelay = TimeInterval(sender.selectedTag())
    }

    private func findConflict(new: HotkeyBinding, except: HotkeyAction) -> HotkeyAction? {
        guard !new.isNone else { return nil }
        for a in HotkeyAction.allCases where a != except {
            if HotkeyConfig.shared.binding(for: a) == new { return a }
        }
        return nil
    }

    @objc private func resetAll() {
        HotkeyConfig.shared.resetAll()
        for (a, r) in rows { r.binding = HotkeyConfig.shared.binding(for: a) }
    }
}

/// 快捷键录制输入框
final class HotkeyRecorderField: NSView {
    var action: HotkeyAction = .zoom
    var binding: HotkeyBinding = HotkeyBinding(keyCode: 0, modifiers: 0) {
        didSet { needsDisplay = true }
    }
    var onChange: ((HotkeyBinding) -> Void)?
    /// 允许不带修饰键，但只限 PageUp / 方向键 / F 键这类功能键（普通字母键仍需要修饰键，避免影响打字）
    var allowsFunctionKeyAlone = false

    private var recording = false {
        didSet {
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
            if recording != oldValue { HotkeyRecorderField.setRecording(recording) }
        }
    }

    /// 录制期间暂停 ZoomDraw 自己的全局快捷键，否则已占用的组合（如 ⌘1）会被直接触发，录不进来
    static private(set) var isRecordingAny = false
    private static func setRecording(_ on: Bool) {
        guard isRecordingAny != on else { return }
        isRecordingAny = on
        NotificationCenter.default.post(name: .hotkeyRecordingChanged, object: nil)
    }

    private var resignObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let o = resignObserver { NotificationCenter.default.removeObserver(o) }
    }

    /// 窗口失去焦点 / 关闭时结束录制，避免全局快捷键一直处于暂停状态
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let o = resignObserver { NotificationCenter.default.removeObserver(o); resignObserver = nil }
        guard let w = window else { recording = false; return }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: w, queue: .main) { [weak self] _ in
                guard let self = self, self.recording else { return }
                self.window?.makeFirstResponder(nil)
            }
    }

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        recording = true; return true
    }
    override func resignFirstResponder() -> Bool {
        recording = false; return true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    override func draw(_ dirtyRect: NSRect) {
        let bg = recording ? NSColor.controlAccentColor.withAlphaComponent(0.15) : NSColor.textBackgroundColor
        bg.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        layer?.borderColor = (recording ? NSColor.controlAccentColor : NSColor.separatorColor).cgColor

        let text = recording ? "请按下组合键…" : binding.displayString
        let dim = recording || binding.isNone
        let attrs: [NSAttributedString.Key: Any] = [
            .font: binding.isNone && !recording ? NSFont.systemFont(ofSize: 13)
                                                : NSFont.monospacedSystemFont(ofSize: 13, weight: .medium),
            .foregroundColor: dim ? NSColor.tertiaryLabelColor : NSColor.labelColor
        ]
        let s = (text as NSString)
        let size = s.size(withAttributes: attrs)
        s.draw(at: NSPoint(x: 10, y: (bounds.height - size.height) / 2), withAttributes: attrs)
    }

    /// 带 ⌘ 等修饰键的按键先走这里。放在标签页（NSTabView）里时，⌘Space 会在这一步之后被吞掉、
    /// 到不了 keyDown，所以录制状态下直接在这里处理
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording, event.type == .keyDown, window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        record(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        record(event)
    }

    private func record(_ event: NSEvent) {
        // 仅允许常见修饰键
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods.isEmpty, allowsFunctionKeyAlone, Self.isFunctionKey(event) {
            let new = HotkeyBinding(keyCode: UInt32(event.keyCode), modifiers: 0)
            binding = new
            onChange?(new)
            window?.makeFirstResponder(nil)
            return
        }
        if mods.isEmpty {
            switch event.keyCode {
            case 51, 117:   // ⌫ / ⌦：清除快捷键
                binding = .none
                onChange?(.none)
                window?.makeFirstResponder(nil)
            case 53:        // Esc：取消录制
                window?.makeFirstResponder(nil)
            default:        // 至少要一个修饰键，避免误触
                NSSound.beep()
            }
            return
        }
        let new = HotkeyBinding(keyCode: UInt32(event.keyCode), modifiers: mods.rawValue)
        binding = new
        onChange?(new)
        window?.makeFirstResponder(nil)
    }

    /// 功能键（PageUp / PageDown / Home / End / 方向键 / F1–F20）的字符落在 Unicode 私有区 0xF700–0xF8FF
    private static func isFunctionKey(_ e: NSEvent) -> Bool {
        guard let u = e.charactersIgnoringModifiers?.unicodeScalars.first else { return false }
        return (0xF700...0xF8FF).contains(u.value)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

/// 偏好设置里「忽略的应用」列表（剪贴板、程序坞预览共用）：左边列表，右边「添加…」「移除」，每次改动立即回调保存
final class AppIgnoreListView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private var apps: [String]
    private let onChange: ([String]) -> Void

    init(frame: NSRect, apps: [String], onChange: @escaping ([String]) -> Void) {
        self.apps = apps
        self.onChange = onChange
        super.init(frame: frame)

        let H = frame.height
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: frame.width - 64, height: H))
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autoresizingMask = [.width]
        let col = NSTableColumn(identifier: .init("app"))
        col.width = scroll.contentSize.width
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = 22
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
        addSubview(scroll)

        for (i, (title, action)) in [("添加…", #selector(addApp)), ("移除", #selector(removeApp))].enumerated() {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.frame = NSRect(x: frame.width - 58, y: H - 24 - CGFloat(i) * 28, width: 58, height: 24)
            b.autoresizingMask = [.minXMargin]
            addSubview(b)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "添加"
        guard let w = window else { return }
        panel.beginSheetModal(for: w) { [weak self] resp in
            guard resp == .OK, let self = self else { return }
            for url in panel.urls {
                if let bid = Bundle(url: url)?.bundleIdentifier, !self.apps.contains(bid) { self.apps.append(bid) }
            }
            self.onChange(self.apps)
            self.table.reloadData()
        }
    }

    @objc private func removeApp() {
        let rows = table.selectedRowIndexes
        guard !rows.isEmpty else { NSSound.beep(); return }
        apps = apps.enumerated().filter { !rows.contains($0.offset) }.map(\.element)
        onChange(apps)
        table.reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { apps.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let bid = apps[row]
        let cell = NSTableCellView(frame: NSRect(x: 0, y: 0, width: tableView.bounds.width, height: 22))
        let iv = NSImageView(frame: NSRect(x: 4, y: 3, width: 16, height: 16))
        let tf = NSTextField(labelWithString: "")
        tf.frame = NSRect(x: 26, y: 3, width: tableView.bounds.width - 30, height: 16)
        tf.lineBreakMode = .byTruncatingTail
        tf.autoresizingMask = [.width]
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
            iv.image = NSWorkspace.shared.icon(forFile: url.path)
            tf.stringValue = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            tf.toolTip = bid
        } else {
            iv.image = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
            tf.stringValue = "\(bid)（未安装）"
            tf.textColor = .secondaryLabelColor
        }
        cell.addSubview(iv)
        cell.addSubview(tf)
        return cell
    }
}
