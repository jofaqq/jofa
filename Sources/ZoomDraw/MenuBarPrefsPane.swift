import AppKit

/// 偏好设置 →「菜单栏」标签页：隐藏 / 展开菜单栏图标，并一键调整每个图标所在的分区
final class MenuBarPrefsPane: NSView {
    private typealias S = MenuBarSettings

    private let axStatus = NSTextField(labelWithString: "")
    private let axButton = NSButton(title: "去授权…", target: nil, action: nil)
    private let srStatus = NSTextField(labelWithString: "")
    private let srButton = NSButton(title: "去授权…", target: nil, action: nil)
    private let conflictLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(labelWithString: "")
    private let refreshButton = NSButton(title: "刷新", target: nil, action: nil)
    private let fixOverlapButton = NSButton(title: "修复重叠", target: nil, action: nil)
    private let hotkeyLabel = NSTextField(labelWithString: "")
    private var intervalPopup: NSPopUpButton?
    private var alwaysHiddenBox: NSButton?
    private var optionBoxes: [NSButton] = []
    private var listTable: ListTable!

    private var snapshot = MenuBarSnapshot(items: [], controlFrames: [:])
    private var sessionActive = false
    private var movingID: CGWindowID?
    private var observers: [NSObjectProtocol] = []

    /// 收起间隔（秒）；0.5 秒这种用毫秒做菜单项的 tag
    private static let intervals: [Double] = [0.5, 1, 2, 3, 5, 10, 15, 30, 60]

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        if sessionActive { MenuBarManager.shared.endLayoutSession() }
    }

    // MARK: 生命周期

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        guard let w = window else { endSession(); return }
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: w, queue: .main) { [weak self] _ in
            self?.refreshStatus()
            self?.startSession()
        })
        observers.append(nc.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
            self?.endSession()
        })
        observers.append(nc.addObserver(forName: .permissionsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refreshStatus()
        })
        observers.append(nc.addObserver(forName: .hotkeysChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refreshStatus()
        })
        refreshStatus()
        startSession()
    }

    /// 打开布局列表时临时「显示全部」：被挤出屏幕的图标坐标不可靠，必须让所有图标回到屏幕上再扫描
    private func startSession() {
        guard S.enabled, !sessionActive else { return }
        sessionActive = true
        MenuBarManager.shared.beginLayoutSession()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.refresh() }
    }

    private func endSession() {
        guard sessionActive else { return }
        sessionActive = false
        MenuBarManager.shared.endLayoutSession()
    }

    // MARK: 构建

    private func build() {
        let W = bounds.width
        let pad: CGFloat = 20
        var y = bounds.height - 30

        func label(_ s: String, x: CGFloat, y: CGFloat, w: CGFloat, size: CGFloat = 13, secondary: Bool = false) -> NSTextField {
            let l = NSTextField(labelWithString: s)
            l.font = NSFont.systemFont(ofSize: size)
            if secondary { l.textColor = .secondaryLabelColor }
            l.frame = NSRect(x: x, y: y, width: w, height: size + 5)
            l.lineBreakMode = .byTruncatingTail
            l.autoresizingMask = [.minYMargin]
            addSubview(l)
            return l
        }
        func checkbox(_ s: String, on: Bool, x: CGFloat, y: CGFloat, w: CGFloat, action: Selector) -> NSButton {
            let b = NSButton(checkboxWithTitle: s, target: self, action: action)
            b.state = on ? .on : .off
            b.frame = NSRect(x: x, y: y, width: w, height: 20)
            b.autoresizingMask = [.minYMargin]
            addSubview(b)
            return b
        }

        _ = checkbox("启用菜单栏管理", on: S.enabled, x: pad, y: y, w: 300, action: #selector(toggleEnabled(_:)))
        let hint = label("在菜单栏放一个箭头和分隔条，把不常用的图标藏起来，需要时点箭头展开。首次启用时，现有图标都会落在分隔条左侧（被隐藏），按住 ⌘ 把常用的拖到分隔条右侧，或在下方列表里一键移动",
                         x: pad + 18, y: y - 36, w: W - pad * 2 - 18, size: 11, secondary: true)
        hint.maximumNumberOfLines = 2
        hint.cell?.wraps = true
        hint.lineBreakMode = .byWordWrapping
        hint.frame.size.height = 32
        y -= 62

        let rehide = checkbox("展开后自动收起", on: S.autoRehide, x: pad, y: y, w: 130, action: #selector(toggleAutoRehide(_:)))
        optionBoxes.append(rehide)
        let popup = NSPopUpButton(frame: NSRect(x: pad + 134, y: y - 4, width: 90, height: 26), pullsDown: false)
        for s in Self.intervals {
            popup.addItem(withTitle: s < 1 ? String(format: "%.1f 秒", s) : "\(Int(s)) 秒")
            popup.lastItem?.tag = Int((s * 1000).rounded())
        }
        popup.selectItem(withTag: Int((S.rehideInterval * 1000).rounded()))
        if popup.selectedItem == nil { popup.selectItem(withTag: 10_000) }
        popup.target = self
        popup.action = #selector(changeInterval(_:))
        popup.autoresizingMask = [.minYMargin]
        addSubview(popup)
        intervalPopup = popup
        _ = label("鼠标停在菜单栏时不会收起", x: pad + 236, y: y, w: 220, size: 11, secondary: true)
        y -= 26

        optionBoxes.append(checkbox("鼠标悬停在箭头上时展开", on: S.showOnHover, x: pad, y: y, w: 200, action: #selector(toggleHover(_:))))
        optionBoxes.append(checkbox("启动后自动收起", on: S.collapseOnLaunch, x: pad + 220, y: y, w: 150, action: #selector(toggleCollapseOnLaunch(_:))))
        y -= 26

        let ah = checkbox("启用「始终隐藏」区（⌥点击箭头才显示）", on: S.alwaysHidden, x: pad, y: y, w: 330, action: #selector(toggleAlwaysHidden(_:)))
        optionBoxes.append(ah)
        alwaysHiddenBox = ah
        y -= 22

        hotkeyLabel.font = NSFont.systemFont(ofSize: 11)
        hotkeyLabel.textColor = .secondaryLabelColor
        hotkeyLabel.frame = NSRect(x: pad + 2, y: y, width: W - pad * 2, height: 16)
        hotkeyLabel.autoresizingMask = [.minYMargin, .width]
        addSubview(hotkeyLabel)
        y -= 28

        for (status, button, action, row) in [(axStatus, axButton, #selector(requestAX), 0),
                                              (srStatus, srButton, #selector(requestSR), 1)] {
            let ry = y - CGFloat(row) * 24
            status.font = NSFont.systemFont(ofSize: 11)
            status.frame = NSRect(x: pad, y: ry, width: 400, height: 16)
            status.autoresizingMask = [.minYMargin]
            addSubview(status)
            button.bezelStyle = .rounded
            button.controlSize = .small
            button.target = self
            button.action = action
            button.frame = NSRect(x: pad + 410, y: ry - 4, width: 90, height: 24)
            button.autoresizingMask = [.minYMargin]
            addSubview(button)
        }
        y -= 46

        conflictLabel.font = NSFont.systemFont(ofSize: 11)
        conflictLabel.textColor = .systemRed
        conflictLabel.frame = NSRect(x: pad, y: y + 8, width: W - pad * 2, height: 16)
        conflictLabel.autoresizingMask = [.minYMargin, .width]
        addSubview(conflictLabel)
        y -= 16

        countLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        countLabel.frame = NSRect(x: pad, y: y, width: 240, height: 18)
        countLabel.autoresizingMask = [.minYMargin]
        addSubview(countLabel)
        refreshButton.bezelStyle = .rounded
        refreshButton.controlSize = .small
        refreshButton.target = self
        refreshButton.action = #selector(refreshTapped)
        refreshButton.frame = NSRect(x: W - pad - 58, y: y - 3, width: 58, height: 24)
        refreshButton.autoresizingMask = [.minYMargin, .minXMargin]
        addSubview(refreshButton)
        fixOverlapButton.bezelStyle = .rounded
        fixOverlapButton.controlSize = .small
        fixOverlapButton.target = self
        fixOverlapButton.action = #selector(fixOverlapTapped)
        fixOverlapButton.frame = NSRect(x: W - pad - 58 - 8 - 78, y: y - 3, width: 78, height: 24)
        fixOverlapButton.autoresizingMask = [.minYMargin, .minXMargin]
        fixOverlapButton.isHidden = true
        addSubview(fixOverlapButton)
        y -= 8

        let listH = max(90, y - 34)
        listTable = ListTable(frame: NSRect(x: pad, y: y - listH, width: W - pad * 2, height: listH), columns: [
            .init(id: "name", title: "图标", width: 200, flexible: true),
            .init(id: "section", title: "所在分区", width: 72),
            .init(id: "move", title: "", width: 76, button: true),
        ])
        listTable.scroll.autoresizingMask = [.width, .height]
        listTable.rowCount = { [weak self] in self?.snapshot.items.count ?? 0 }
        listTable.text = { [weak self] row, col in
            guard let self = self, row < self.snapshot.items.count else { return "" }
            let it = self.snapshot.items[row]
            switch col {
            case "name": return it.displayName == it.ownerName ? it.displayName : "\(it.displayName)（\(it.ownerName)）"
            case "section": return it.section.title
            default: return !it.isMovable ? "系统锁定" : (self.movingID == it.windowID ? "移动中…" : "移到…")
            }
        }
        listTable.textColor = { [weak self] row, col in
            guard let self = self, row < self.snapshot.items.count else { return .labelColor }
            return col == "section" ? .secondaryLabelColor : .labelColor
        }
        listTable.onButton = { [weak self] row, _ in self?.showMoveMenu(row: row) }
        addSubview(listTable.scroll)

        messageLabel.font = NSFont.systemFont(ofSize: 11)
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.frame = NSRect(x: pad, y: 10, width: W - pad * 2, height: 16)
        messageLabel.autoresizingMask = [.maxYMargin, .width]
        addSubview(messageLabel)
        updateEnabledState()
    }

    // MARK: 状态

    private func refreshStatus() {
        if AXIsProcessTrusted() {
            axStatus.stringValue = "✓ 辅助功能：已授权（可在下方列表一键移动图标）"
            axStatus.textColor = .systemGreen
            axButton.isHidden = true
        } else {
            axStatus.stringValue = "✗ 辅助功能：未授权（隐藏功能不受影响，只是不能一键移动，仍可按住 ⌘ 手动拖）"
            axStatus.textColor = .systemOrange
            axButton.isHidden = false
        }
        if CGPreflightScreenCaptureAccess() {
            srStatus.stringValue = "✓ 屏幕录制：已授权（显示 Wi-Fi、电池等系统图标的名称）"
            srStatus.textColor = .systemGreen
            srButton.isHidden = true
        } else {
            srStatus.stringValue = "可选：屏幕录制未授权，系统图标会显示为「控制中心 项目 N」"
            srStatus.textColor = .secondaryLabelColor
            srButton.isHidden = false
        }
        let conflicts = MenuBarScanner.conflictingManagers()
        let overlaps = snapshot.overlaps
        fixOverlapButton.isHidden = overlaps.isEmpty
        if !conflicts.isEmpty {
            conflictLabel.stringValue = "检测到 \(conflicts.joined(separator: "、")) 正在运行，多个菜单栏管理工具会互相抢位置，请先退出它们"
        } else if !overlaps.isEmpty {
            conflictLabel.stringValue = "菜单栏图标重叠：" + overlaps.prefix(3).map { "「\($0.first)」与「\($0.second)」" }.joined(separator: "、") + "，可点「修复重叠」"
        } else {
            conflictLabel.stringValue = ""
        }
        let key = HotkeyConfig.shared.binding(for: .menuBar)
        hotkeyLabel.stringValue = key.isNone
            ? "快捷键：未设置，可在「快捷键」页设置"
            : "显示 / 收起快捷键：\(key.displayString)（可在「快捷键」页修改）· 点箭头展开 · ⌥点击显示全部 · 右键箭头打开菜单"
    }

    private func updateEnabledState() {
        let on = S.enabled
        optionBoxes.forEach { $0.isEnabled = on }
        intervalPopup?.isEnabled = on && S.autoRehide
        refreshButton.isEnabled = on
        if !on {
            snapshot = MenuBarSnapshot(items: [], controlFrames: [:])
            countLabel.stringValue = "启用后在这里管理图标"
            listTable?.reload()
        }
    }

    private func refresh() {
        guard S.enabled else { return }
        snapshot = MenuBarScanner.scan()
        countLabel.stringValue = "共 \(snapshot.items.count) 个菜单栏图标"
        if snapshot.items.isEmpty { messageLabel.stringValue = "没有扫描到图标，请稍后点「刷新」" }
        listTable.reload()
        refreshStatus()
    }

    // MARK: 动作

    @objc private func toggleEnabled(_ s: NSButton) {
        S.enabled = s.state == .on
        updateEnabledState()
        messageLabel.stringValue = ""
        if S.enabled {
            // 等控制项创建出来
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.startSession()
            }
        } else {
            sessionActive = false
        }
    }
    @objc private func toggleAutoRehide(_ s: NSButton) { S.autoRehide = s.state == .on; updateEnabledState() }
    @objc private func changeInterval(_ s: NSPopUpButton) { S.rehideInterval = Double(s.selectedTag()) / 1000 }
    @objc private func toggleHover(_ s: NSButton) { S.showOnHover = s.state == .on }
    @objc private func toggleCollapseOnLaunch(_ s: NSButton) { S.collapseOnLaunch = s.state == .on }
    @objc private func toggleAlwaysHidden(_ s: NSButton) {
        S.alwaysHidden = s.state == .on
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.refresh() }
    }
    /// 先让 ZoomDraw 自己的图标重新布局；还重叠且涉及系统进程（聚焦、控制中心…）时，询问是否重启它们
    @objc private func fixOverlapTapped() {
        fixOverlapButton.isEnabled = false
        messageLabel.stringValue = "正在重新布局…"
        MenuBarManager.shared.relayoutOwnItems { [weak self] in
            guard let self else { return }
            self.fixOverlapButton.isEnabled = true
            self.refresh()
            let remaining = self.snapshot.overlaps
            if remaining.isEmpty {
                self.messageLabel.stringValue = "已修复，图标不再重叠"
                return
            }
            let pids = Set(remaining.flatMap { $0.systemPIDs })
            guard !pids.isEmpty else {
                self.messageLabel.stringValue = "仍有图标重叠，来自其他应用，可退出并重新打开它们"
                return
            }
            let names = pids.compactMap { NSRunningApplication(processIdentifier: $0)?.localizedName }.joined(separator: "、")
            let alert = NSAlert()
            alert.messageText = "重启 \(names)？"
            alert.informativeText = "重叠的图标来自系统进程。重启它们会让菜单栏图标闪一下，系统会自动重新拉起。"
            alert.addButton(withTitle: "重启")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            for pid in pids { NSRunningApplication(processIdentifier: pid)?.forceTerminate() }
            self.messageLabel.stringValue = "已重启，稍候点「刷新」确认"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.refresh() }
        }
    }

    @objc private func refreshTapped() { messageLabel.stringValue = ""; refresh() }
    @objc private func requestAX() { ClipboardController.requestAccessibility() }
    @objc private func requestSR() { Permissions.requestScreenRecording() }

    private func showMoveMenu(row: Int) {
        guard row < snapshot.items.count, movingID == nil else { return }
        let item = snapshot.items[row]
        guard item.isMovable else { return }
        guard AXIsProcessTrusted() else {
            messageLabel.stringValue = "需要先授予「辅助功能」权限才能一键移动"
            return
        }
        let menu = NSMenu()
        let targets: [MenuBarSection] = S.alwaysHidden ? MenuBarSection.allCases : [.visible, .hidden]
        for t in targets where t != item.section {
            let mi = NSMenuItem(title: "移到「\(t.title)」区", action: #selector(moveChosen(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = [item.windowID, t.rawValue] as [Any]
            menu.addItem(mi)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func moveChosen(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [Any], pair.count == 2,
              let wid = pair[0] as? CGWindowID, let raw = pair[1] as? String,
              let target = MenuBarSection(rawValue: raw),
              let item = snapshot.items.first(where: { $0.windowID == wid }) else { return }
        movingID = wid
        messageLabel.stringValue = ""
        listTable.reload()
        Task { @MainActor [weak self] in
            var msg: String
            do {
                try await MenuBarMover.move(item, to: target)
                msg = "已将「\(item.displayName)」移到\(target.title)区"
            } catch {
                msg = error.localizedDescription
            }
            guard let self = self else { return }
            self.movingID = nil
            self.messageLabel.stringValue = msg
            try? await Task.sleep(nanoseconds: 300_000_000)
            self.refresh()
        }
    }
}
