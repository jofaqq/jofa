import AppKit
import UniformTypeIdentifiers

// MARK: - 菜单项的回调包装

private final class MenuAction: NSObject {
    let block: (Bool) -> Void   // 参数：选中时是否按住了 ⌥
    init(_ block: @escaping (Bool) -> Void) { self.block = block }

    @objc func fire(_ sender: Any?) {
        let option = NSEvent.modifierFlags.contains(.option)
        let b = block
        // 等菜单完全收起后再执行（有的动作会弹窗）
        DispatchQueue.main.async { b(option) }
    }
}

private func menuItem(_ title: String, symbol: String? = nil, key: Int? = nil, enabled: Bool = true,
                      icon: NSImage? = nil, block: ((Bool) -> Void)? = nil) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    if let block = block {
        let a = MenuAction(block)
        item.target = a
        item.action = #selector(MenuAction.fire(_:))
        item.representedObject = a   // 菜单项只弱引用 target，这里持有它
    }
    item.isEnabled = enabled && block != nil
    if let k = key, k >= 1, k <= 9 {
        // 数字键只是显示用：真正的选择由 ContextMenuSession 按「当前展开的子菜单」处理，避免不同子菜单的 1–9 互相抢键
        item.keyEquivalent = String(k)
        item.keyEquivalentModifierMask = []
        item.tag = k
    }
    if let icon = icon {
        icon.size = NSSize(width: 16, height: 16)
        item.image = icon
    } else if let s = symbol, let img = NSImage(systemSymbolName: s, accessibilityDescription: nil) {
        item.image = img
    }
    return item
}

private func headerItem(_ title: String) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    item.isEnabled = false
    return item
}

// MARK: - 菜单构建

enum ContextMenuBuilder {
    /// 返回菜单，以及顶层字母快捷键（键码 → 菜单项）
    static func build(info: ContextInfo, native: @escaping () -> Void) -> (menu: NSMenu, keys: [UInt32: NSMenuItem]) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        var keys: [UInt32: NSMenuItem] = [:]

        menu.addItem(headerItem(header(for: info)))
        if let note = info.note { menu.addItem(headerItem("⚠️ " + note)) }
        if info.needAutomation {
            menu.addItem(menuItem("去授权控制访达…", symbol: "lock.open") { _ in Permissions.requestAutomation() })
        }
        menu.addItem(.separator())

        var lastGroup: Int?
        var added = 0
        var addedItems: [NSMenuItem] = []
        var submenuHints: [(NSMenuItem, String)] = []
        for cfg in ContextMenuSettings.items where cfg.enabled && cfg.id.contexts.contains(info.kind) {
            if cfg.id.fileManagerOnly && info.fileManager == nil { continue }
            guard let item = makeItem(cfg.id, info) else { continue }
            if let g = lastGroup, g != cfg.id.group { menu.addItem(.separator()) }
            lastGroup = cfg.id.group
            let letter = ContextMenuSettings.effectiveKey(cfg)
            if let code = ContextMenuSettings.letterCodes[letter], keys[code] == nil {
                item.keyEquivalent = letter.lowercased()
                item.keyEquivalentModifierMask = []
                keys[code] = item
                // 带子菜单的项，系统不会显示它的 keyEquivalent，只能自己把字母画在右侧
                if item.submenu != nil { submenuHints.append((item, letter)) }
            }
            menu.addItem(item)
            addedItems.append(item)
            added += 1
        }
        showHints(submenuHints, among: addedItems)
        if added == 0 {
            let text = info.kind == .blank ? "此位置无法确定目录，无可用操作" : "没有可用的操作"
            menu.addItem(headerItem(text))
        }
        menu.addItem(.separator())
        menu.addItem(menuItem("显示原生右键菜单", symbol: "cursorarrow.click") { _ in native() })
        return (menu, keys)
    }

    /// 在带子菜单的项右侧显示字母快捷键，位置对齐到其他项的快捷键那一列
    private static func showHints(_ hints: [(NSMenuItem, String)], among items: [NSMenuItem]) {
        guard !hints.isEmpty else { return }
        let font = NSFont.menuFont(ofSize: 0)
        let widest = items.map { ($0.title as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let ps = NSMutableParagraphStyle()
        ps.tabStops = [NSTextTab(textAlignment: .right, location: widest + 34)]
        ps.defaultTabInterval = 0
        for (item, letter) in hints {
            item.attributedTitle = NSAttributedString(string: item.title + "\t" + letter,
                                                       attributes: [.font: font, .paragraphStyle: ps])
        }
    }

    private static func header(for info: ContextInfo) -> String {
        switch info.kind {
        case .files:
            return info.urls.count == 1 ? "「\(info.urls[0].lastPathComponent)」" : "已选 \(info.urls.count) 个项目"
        case .text: return "选中的文字"
        case .image: return "选中的图片"
        case .blank: return info.dir.map { "在「\($0.lastPathComponent)」中" } ?? "空白处"
        case .none: return "未检测到选中内容"
        }
    }

    private static func makeItem(_ id: ContextItemID, _ info: ContextInfo) -> NSMenuItem? {
        switch id {
        case .newFile:
            guard let dir = info.dir else { return nil }
            let templates = ContextMenuSettings.templates.filter { $0.enabled && $0.validationError == nil }
            guard !templates.isEmpty else { return nil }
            let sub = NSMenu(); sub.autoenablesItems = false
            for (i, t) in templates.enumerated() {
                sub.addItem(menuItem(t.name, key: i + 1, icon: icon(forExt: t.ext)) { _ in
                    ContextActions.createFile(t, in: dir, info: info)
                })
            }
            return submenuItem(id, sub)

        case .newFolder:
            guard let dir = info.dir else { return nil }
            return menuItem(id.title, symbol: id.symbol) { _ in ContextActions.createFolder(in: dir, info: info) }

        case .gotoFolder:
            let folders = ContextMenuSettings.folders
            guard !folders.isEmpty else { return nil }
            let sub = NSMenu(); sub.autoenablesItems = false
            for (i, f) in folders.enumerated() {
                sub.addItem(menuItem(f.name, key: i + 1, enabled: f.exists, icon: folderIcon(f.path)) { _ in
                    ContextActions.goto(f, info: info)
                })
            }
            return submenuItem(id, sub)

        case .terminal:
            let target: URL? = info.kind == .blank ? info.dir : info.urls.first
            guard let url = target else { return nil }
            return menuItem(id.title, symbol: id.symbol) { _ in FileOps.openInTerminal(url) }

        case .addToShelf:
            return menuItem(id.title, symbol: id.symbol) { _ in ContextActions.addToShelf(info) }

        case .sendTo:
            let folders = ContextMenuSettings.folders
            let moveDefault = ContextMenuSettings.sendToMove
            let sub = NSMenu(); sub.autoenablesItems = false
            sub.addItem(headerItem(moveDefault ? "移动到…（按住 ⌥ 改为复制）" : "复制到…（按住 ⌥ 改为移动）"))

            var number = 1
            func addTarget(_ f: ContextFolder) {
                let key = number <= 9 ? number : nil
                number += 1
                sub.addItem(menuItem(f.name, key: key, enabled: f.exists, icon: folderIcon(f.path)) { opt in
                    ContextActions.sendTo(info.urls, folder: f.url, move: moveDefault != opt, via: info.fileManager)
                })
            }

            let recents = ContextMenuSettings.recentSendTargets(excluding: folders.map(\.path))
            if !recents.isEmpty {
                sub.addItem(headerItem("最近使用"))
                recents.forEach(addTarget)
                sub.addItem(headerItem("常用目录"))
            }
            folders.forEach(addTarget)

            sub.addItem(.separator())
            sub.addItem(menuItem("选择其他文件夹…", symbol: "folder.badge.questionmark") { opt in
                ContextActions.chooseFolder(message: moveDefault ? "移动到" : "复制到") { url in
                    ContextActions.sendTo(info.urls, folder: url, move: moveDefault != opt, via: info.fileManager)
                }
            })
            sub.addItem(menuItem("管理常用目录…", symbol: "gearshape") { _ in
                ContextActions.editFolders()
            })
            return submenuItem(id, sub)

        case .saveToFolder:
            let folders = ContextMenuSettings.folders
            let sub = NSMenu(); sub.autoenablesItems = false
            for (i, f) in folders.enumerated() {
                sub.addItem(menuItem(f.name, key: i + 1, enabled: f.exists, icon: folderIcon(f.path)) { _ in
                    ContextActions.saveToFolder(info, folder: f.url)
                })
            }
            if !folders.isEmpty { sub.addItem(.separator()) }
            sub.addItem(menuItem("选择其他文件夹…", symbol: "folder.badge.questionmark") { _ in
                ContextActions.chooseFolder(message: "保存到") { url in ContextActions.saveToFolder(info, folder: url) }
            })
            return submenuItem(id, sub)

        case .compress:
            let urls = info.urls
            guard !urls.isEmpty else { return nil }
            let sub = NSMenu(); sub.autoenablesItems = false
            for (i, f) in ArchiveFormat.allCases.enumerated() {
                sub.addItem(menuItem(f.title, key: i + 1) { _ in ContextActions.compress(urls, format: f) })
            }
            return submenuItem(id, sub)

        case .extract:
            let archives = info.urls.filter { ArchiveCore.isArchive($0) }
            guard !archives.isEmpty else { return nil }
            let sub = NSMenu(); sub.autoenablesItems = false
            sub.addItem(menuItem("解压到同名文件夹", key: 1) { _ in ContextActions.extract(archives, mode: .intoFolder) })
            sub.addItem(menuItem("解压到当前目录", key: 2) { _ in ContextActions.extract(archives, mode: .here) })
            return submenuItem(id, sub)

        case .openWith:
            guard info.urls.count == 1, let url = info.urls.first else { return nil }
            let apps = Array(FileOps.openWithApps(for: url).prefix(12))
            guard !apps.isEmpty else { return nil }
            let sub = NSMenu(); sub.autoenablesItems = false
            for (i, app) in apps.enumerated() {
                let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
                let ic = NSWorkspace.shared.icon(forFile: app.path)
                sub.addItem(menuItem(i == 0 ? "\(name)（默认）" : name, key: i + 1, icon: ic) { _ in
                    FileOps.open(url, with: app)
                })
            }
            return submenuItem(id, sub)

        case .copyAbsPath:
            let urls: [URL] = info.kind == .blank ? (info.dir.map { [$0] } ?? []) : info.urls
            guard !urls.isEmpty else { return nil }
            return menuItem(id.title, symbol: id.symbol) { _ in ContextActions.copyPath(urls, style: .full) }

        case .copyPath:
            let urls = info.urls
            let sub = NSMenu(); sub.autoenablesItems = false
            let styles: [(String, ContextActions.PathStyle)] = [
                ("~ 开头的路径", .tilde), ("文件名", .name), ("Markdown 链接", .markdown)]
            for (i, s) in styles.enumerated() {
                sub.addItem(menuItem(s.0, key: i + 1) { _ in ContextActions.copyPath(urls, style: s.1) })
            }
            return submenuItem(id, sub)

        case .reveal:
            let urls = info.urls
            return menuItem(id.title, symbol: id.symbol) { _ in FileOps.reveal(urls) }

        case .copyText:
            return menuItem(id.title, symbol: id.symbol) { _ in ContextActions.copyPlainText(info) }

        case .rename:
            guard info.urls.count == 1, let url = info.urls.first else { return nil }
            return menuItem(id.title, symbol: id.symbol) { _ in ContextActions.rename(url, via: info.fileManager) }

        case .trash:
            let urls = info.urls
            guard !urls.isEmpty else { return nil }
            // 已经在废纸篓里：再「移到废纸篓」没有意义，这一项变成「立即删除」
            if urls.allSatisfy(TrashLocation.contains) {
                return menuItem("立即删除…", symbol: "trash.slash") { _ in
                    ContextActions.deleteForever(urls, via: info.fileManager)
                }
            }
            return menuItem(id.title, symbol: id.symbol) { _ in ContextActions.trash(urls, via: info.fileManager) }

        case .putBack:
            let urls = info.urls
            guard !urls.isEmpty, urls.allSatisfy(TrashLocation.contains) else { return nil }
            return menuItem(id.title, symbol: id.symbol) { _ in ContextActions.putBack(urls, via: info.fileManager) }

        case .fmCopy:
            guard let manager = info.fileManager else { return nil }
            return menuItem(id.title, symbol: id.symbol) { _ in manager.copyFromContextMenu() }
        case .fmCut:
            guard let manager = info.fileManager else { return nil }
            return menuItem(id.title, symbol: id.symbol) { _ in manager.cutFromContextMenu() }
        case .fmPaste:
            guard let manager = info.fileManager else { return nil }
            let canPaste = FileOperations.fileURLs(from: NSPasteboard.general)?.isEmpty == false
            return menuItem(id.title, symbol: id.symbol, enabled: canPaste) { _ in manager.pasteFromContextMenu() }
        }
    }

    private static func submenuItem(_ id: ContextItemID, _ sub: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: id.title, action: nil, keyEquivalent: "")
        if let img = NSImage(systemSymbolName: id.symbol, accessibilityDescription: nil) { item.image = img }
        item.submenu = sub
        return item
    }

    private static func folderIcon(_ path: String) -> NSImage {
        NSWorkspace.shared.icon(forFile: path)
    }

    private static func icon(forExt ext: String) -> NSImage {
        let e = ext.isEmpty ? "txt" : ext
        if let type = UTType(filenameExtension: e) {
            return NSWorkspace.shared.icon(for: type)
        }
        return NSWorkspace.shared.icon(for: .data)
    }
}

// MARK: - 触发

/// 右键菜单：在事件到达应用之前拦截右键，直接弹出 ZoomDraw 自己的菜单（应用自带的菜单不会出现）
///
/// 三种触发方式：
/// - ⌥ + 右键：按下右键时按住 ⌥
/// - 长按右键：按下后不松手超过设定时间。为了能区分「点一下」和「长按」，这种模式下右键事件先被扣下，
///   如果很快松开，就补发一次完整的右键，应用的原生菜单会在松开时出现
/// - 替换右键：对指定应用，每次右键都接管
///
/// 应用没有收到右键，鼠标下的文件也就没被选中：访达里会先判断鼠标下是不是文件，必要时替用户点一下
final class ContextMenuController {
    static let shared = ContextMenuController()

    private enum Phase { case idle, pending, taken, replayed }

    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var retryTimer: Timer?

    private var phase = Phase.idle
    private var pendingHit: HitInfo?
    private var pendingLocation = CGPoint.zero
    private var pendingFlags = CGEventFlags()
    private var holdTimer: Timer?

    private var busy = false
    private var lastCursor = CGPoint.zero

    private init() {}

    func startup() {
        NotificationCenter.default.addObserver(forName: .contextMenuChanged, object: nil, queue: .main) { [weak self] _ in
            self?.install()
        }
        NotificationCenter.default.addObserver(forName: .permissionsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.install()
        }
        install()
    }

    // MARK: 事件监听

    private func removeTap() {
        retryTimer?.invalidate(); retryTimer = nil
        cancelHold()
        phase = .idle
        if let t = tap {
            CGEvent.tapEnable(tap: t, enable: false)
            CFMachPortInvalidate(t)
        }
        if let src = tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes) }
        tap = nil
        tapSource = nil
    }

    private func install() {
        removeTap()
        let s = ContextMenuSettings.self
        guard s.enabled, s.optionClick || s.longPress || s.replace else { return }

        // 拦截右键需要「辅助功能」权限；还没授权时每 2 秒再试一次，授权后自动生效
        guard AXIsProcessTrusted() else {
            ContextLog.write("辅助功能未授权，暂不监听右键")
            retryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
                if AXIsProcessTrusted() { t.invalidate(); self?.install() }
            }
            return
        }

        let types: [CGEventType] = [.rightMouseDown, .rightMouseUp, .rightMouseDragged, .leftMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<ContextMenuController>.fromOpaque(refcon).takeUnretainedValue()
            return me.handleTap(type, event)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: callback,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            ContextLog.write("创建右键监听失败")
            ScreenshotToast.show("右键菜单无法启动：请检查「辅助功能」授权", duration: 3)
            return
        }
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        tap = t
        tapSource = src
        ContextLog.write("右键监听已启动")
    }

    /// 事件回调（在主线程）：返回 nil 表示吞掉这个事件，应用收不到
    fileprivate func handleTap(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            ContextLog.write("右键监听被系统暂停，已重新启用")
            return pass
        }
        if event.getIntegerValueField(.eventSourceUserData) == ContextProbe.marker { return pass }

        switch type {
        case .rightMouseDown:
            return rightDown(event) ? nil : pass

        case .rightMouseUp:
            switch phase {
            case .idle:
                return pass
            case .pending:
                // 没到长按时间就松开了：补发一次完整的右键，让应用弹出原生菜单
                cancelHold()
                phase = .idle
                ContextProbe.replayRightClick(at: pendingLocation, flags: pendingFlags)
                return nil
            case .taken:
                phase = .idle
                return nil
            case .replayed:
                phase = .idle
                return pass
            }

        case .rightMouseDragged:
            switch phase {
            case .pending:
                let p = event.location
                if hypot(p.x - pendingLocation.x, p.y - pendingLocation.y) > 6 { releaseHoldToApp() }
                return pass
            case .taken:
                return nil
            default:
                return pass
            }

        case .leftMouseDown:
            if phase == .pending { releaseHoldToApp() }
            return pass

        default:
            return pass
        }
    }

    /// 返回 true 表示吞掉这次右键按下
    private func rightDown(_ event: CGEvent) -> Bool {
        phase = .idle   // 清掉上一次可能遗留的状态
        let s = ContextMenuSettings.self
        guard s.enabled, !busy else { return false }
        let cg = event.location
        if ContextProbe.isOverDock(at: cg) { return false }   // 程序坞维持系统默认
        if ContextProbe.isOverFileManager(at: cg) { return false }   // 自带文件管理器：窗口自己弹菜单
        guard let hit = ContextProbe.hit(at: cg), !s.isBlocked(bundleID: hit.bundleID) else { return false }

        let flags = event.flags
        let byOption = s.optionClick && flags.contains(.maskAlternate)
        let byReplace = s.replace && s.replaceApps.contains(hit.bundleID)
        if byOption || byReplace {
            phase = .taken
            DispatchQueue.main.async { [weak self] in self?.takeOver(hit, at: cg) }
            return true
        }
        if s.longPress {
            phase = .pending
            pendingHit = hit
            pendingLocation = cg
            pendingFlags = flags
            let t = Timer(timeInterval: max(0.2, s.longPressDelay), repeats: false) { [weak self] _ in self?.holdFired() }
            RunLoop.main.add(t, forMode: .common)
            holdTimer = t
            return true
        }
        return false
    }

    private func cancelHold() {
        holdTimer?.invalidate()
        holdTimer = nil
    }

    /// 拖动等情况：不再当作长按，把扣下的右键按下补发给应用，之后的事件正常放行
    private func releaseHoldToApp() {
        cancelHold()
        phase = .replayed
        ContextProbe.postMouse(.rightMouseDown, at: pendingLocation, button: .right, flags: pendingFlags)
    }

    private func holdFired() {
        cancelHold()
        guard phase == .pending, let hit = pendingHit else { return }
        phase = .taken
        takeOver(hit, at: pendingLocation)
    }

    // MARK: 接管

    private func takeOver(_ hit: HitInfo, at cg: CGPoint) {
        guard !busy else { return }
        busy = true
        lastCursor = cg
        ContextLog.write("触发：\(hit.bundleID) layer=\(hit.layer)")

        let finish: (ContextInfo?) -> Void = { [weak self] info in
            guard let self = self else { return }
            guard let info = info, info.kind != .none else {
                // 没读到可操作的内容：把右键还给应用
                ContextLog.write("没有可用内容，交还原生右键菜单")
                self.busy = false
                ContextProbe.replayRightClick(at: cg)
                return
            }
            ContextLog.write("探测完成：kind=\(info.kind.rawValue) urls=\(info.urls.count) dir=\(info.dir?.path ?? "-")")
            self.present(info)
        }

        if hit.isFinder {
            ContextProbe.probeFinder(hit: hit, at: cg, completion: finish)
            return
        }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == hit.pid {
            ContextProbe.probeByCopy(completion: finish)
        } else {
            // 点的是后台应用：先切过去，再读选中内容
            NSRunningApplication(processIdentifier: hit.pid)?.activate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                ContextProbe.probeByCopy(completion: finish)
            }
        }
    }

    private func present(_ info: ContextInfo) {
        let built = ContextMenuBuilder.build(info: info) { [weak self] in self?.showNativeMenu() }
        let p = NSEvent.mouseLocation
        ContextLog.write("弹出菜单")
        runMenu(built.menu, keys: built.keys, at: NSPoint(x: p.x + 2, y: p.y - 2))
    }

    /// 弹出菜单并处理键盘：数字键只作用于当前展开的子菜单，字母键选顶层菜单项
    private func runMenu(_ menu: NSMenu, keys: [UInt32: NSMenuItem], at point: NSPoint) {
        let session = ContextMenuSession(root: menu, keys: keys)
        let keyTap = MenuKeyTap { code, flags in session.handleKey(code, flags: flags) }
        keyTap.start()
        menu.popUp(positioning: nil, at: point, in: nil)
        keyTap.stop()
        busy = false

        guard let chosen = session.chosen else { return }
        DispatchQueue.main.async {
            if let a = chosen.item.representedObject as? MenuAction {
                a.block(chosen.option)
            }
        }
    }

    /// 自带文件管理器的右键：选中项和目录由窗口直接给出，不需要任何探测，菜单直接在鼠标处弹出
    func presentFromFileManager(_ info: ContextInfo, standardMenu: @escaping (NSPoint) -> Void) {
        guard !busy else { return }
        busy = true
        let point = NSEvent.mouseLocation
        let origin = NSPoint(x: point.x + 2, y: point.y - 2)
        let built = ContextMenuBuilder.build(info: info) { standardMenu(origin) }
        ContextLog.write("文件管理器右键：kind=\(info.kind.rawValue) urls=\(info.urls.count)")
        runMenu(built.menu, keys: built.keys, at: origin)
    }

    /// 菜单里的「显示原生右键菜单」：在原位置补发一次右键
    private func showNativeMenu() {
        ContextProbe.replayRightClick(at: lastCursor)
    }
}


// MARK: - 菜单键盘处理

/// 一次弹出的菜单：记录「现在展开的是哪个（子）菜单」，把按键派给它
final class ContextMenuSession: NSObject, NSMenuDelegate {
    let root: NSMenu
    private let keys: [UInt32: NSMenuItem]
    private(set) var active: NSMenu
    private(set) var chosen: (item: NSMenuItem, option: Bool)?

    init(root: NSMenu, keys: [UInt32: NSMenuItem]) {
        self.root = root
        self.keys = keys
        self.active = root
        super.init()
        install(root)
    }

    private func install(_ m: NSMenu) {
        m.delegate = self
        for i in m.items { if let s = i.submenu { install(s) } }
    }

    func menuWillOpen(_ menu: NSMenu) {
        active = menu
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        if item != nil { active = menu }
    }

    func menuDidClose(_ menu: NSMenu) {
        if active === menu { active = menu.supermenu ?? root }
    }

    /// 返回 true 表示这个按键已处理（不再交给系统菜单）
    func handleKey(_ code: UInt32, flags: CGEventFlags) -> Bool {
        if flags.contains(.maskCommand) || flags.contains(.maskControl) { return false }
        let option = flags.contains(.maskAlternate)

        // Esc：子菜单展开时只退回父菜单（系统默认会把整棵菜单一起收掉）；在最外层才真正关闭
        if code == 53 {
            guard active !== root else { return false }
            ContextLog.write("Esc：退回上一层菜单")
            ContextProbe.postMenuKey(.left)
            return true
        }

        if let digit = ContextMenuSettings.digitCodes[code] {
            // 数字一律由我们处理（即使这一层没有对应项），否则系统会在所有子菜单里找第一个同名快捷键
            if let item = active.items.first(where: { $0.tag == digit && $0.isEnabled }) {
                choose(item, option: option)
            } else {
                ContextLog.write("数字键 \(digit)：当前菜单没有对应项")
            }
            return true
        }
        if let item = keys[code], item.isEnabled || item.submenu != nil {
            // 子菜单展开时，字母键只对它自己那层有效（否则会误开另一个子菜单）
            guard item.menu === active else { return false }
            // 带子菜单的项：让系统像鼠标悬停那样展开，父菜单保持显示
            if let sub = item.submenu, item.isEnabled, sub.items.contains(where: { $0.isEnabled }) {
                openSubmenu(of: item, in: active)
            } else {
                choose(item, option: option)
            }
            return true
        }
        return false
    }

    /// 用方向键把高亮移到这一项，再按 →：由菜单自己展开子菜单（父菜单不消失，Esc 自然回退）
    private func openSubmenu(of item: NSMenuItem, in menu: NSMenu) {
        guard let target = menu.items.firstIndex(of: item) else { return }
        let enabled = menu.items.enumerated()
            .filter { !$0.element.isSeparatorItem && $0.element.isEnabled }
            .map(\.offset)
        guard let targetPos = enabled.firstIndex(of: target) else { return }

        let currentPos: Int
        if let hi = menu.highlightedItem, let idx = menu.items.firstIndex(of: hi),
           let pos = enabled.firstIndex(of: idx) {
            currentPos = pos
        } else {
            currentPos = -1
        }

        var downs = 0, ups = 0
        if currentPos < 0 {
            downs = targetPos + 1      // 第一次 ↓ 选中第一项
        } else if targetPos > currentPos {
            downs = targetPos - currentPos
        } else {
            ups = currentPos - targetPos
        }

        ContextLog.write("展开子菜单：\(item.title)")
        for _ in 0..<ups { ContextProbe.postMenuKey(.up) }
        for _ in 0..<downs { ContextProbe.postMenuKey(.down) }
        ContextProbe.postMenuKey(.right)
    }

    private func choose(_ item: NSMenuItem, option: Bool) {
        guard chosen == nil else { return }
        ContextLog.write("键盘选择：\(item.title)")
        chosen = (item, option)
        // 子菜单展开时先从里往外收，再收根菜单，确保整棵菜单都关掉
        active.cancelTracking()
        root.cancelTracking()
    }
}

/// 只在菜单显示期间存在的键盘监听：先于菜单拿到按键
private final class MenuKeyTap {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private let handler: (UInt32, CGEventFlags) -> Bool
    private var swallowed = Set<Int64>()

    init(handler: @escaping (UInt32, CGEventFlags) -> Bool) { self.handler = handler }

    func start() {
        let mask = (CGEventMask(1) << CGEventMask(CGEventType.keyDown.rawValue))
            | (CGEventMask(1) << CGEventMask(CGEventType.keyUp.rawValue))
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<MenuKeyTap>.fromOpaque(refcon).takeUnretainedValue()
            return me.handle(type, event)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: callback,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            ContextLog.write("键盘监听创建失败，菜单快捷键退回系统处理")
            return
        }
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        tap = t
        source = src
    }

    func stop() {
        if let t = tap {
            CGEvent.tapEnable(tap: t, enable: false)
            CFMachPortInvalidate(t)
        }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        tap = nil
        source = nil
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = tap { CGEvent.tapEnable(tap: t, enable: true) }
            return pass
        }
        // 自己发出的方向键：交给菜单处理，不能吞掉
        if event.getIntegerValueField(.eventSourceUserData) == ContextProbe.marker { return pass }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .keyDown {
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return swallowed.contains(code) ? nil : pass }
            if handler(UInt32(code), event.flags) { swallowed.insert(code); return nil }
            return pass
        }
        return swallowed.remove(code) != nil ? nil : pass
    }
}
