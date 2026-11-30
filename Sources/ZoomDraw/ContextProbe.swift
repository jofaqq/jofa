import AppKit
import ApplicationServices

/// 右键那一刻的上下文：选中了什么、在哪个目录
struct ContextInfo {
    var kind: ContextKind = .none
    var urls: [URL] = []
    var dir: URL?              // 空白处：当前目录
    var text: String?
    var image: NSImage?
    var inFinder = false       // 点的是访达窗口或桌面
    /// 点的是 ZoomDraw 自带的文件管理器：选中项、当前目录由它直接给出，动作也直接交给它执行
    weak var fileManager: FolderViewController?
    var finderWindow = false   // 点的是访达窗口（而不是桌面）
    var note: String?          // 菜单顶部的提示（例如缺少权限）
    var needAutomation = false // 需要「控制访达」授权，菜单里会给出授权入口
}

/// 右键菜单的调试日志：~/Library/Application Support/ZoomDraw/contextmenu.log（只保留最近一部分）
enum ContextLog {
    private static let url: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("ZoomDraw", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("contextmenu.log")
    }()
    private static let fmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f
    }()

    static func write(_ s: String) {
        let line = "\(fmt.string(from: Date())) \(s)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 60_000 {
            try? FileManager.default.removeItem(at: url)
        }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}

/// 鼠标下面最上层的窗口属于谁
struct HitInfo {
    var pid: pid_t
    var bundleID: String
    var layer: Int

    var isFinder: Bool { bundleID == "com.apple.finder" }
    /// 访达的桌面图标层（层级为负数）
    var isDesktop: Bool { isFinder && layer < 0 }
}

enum ContextProbe {
    // MARK: 命中测试

    private static func windowList() -> [[String: Any]] {
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
    }

    static func hit(at p: CGPoint) -> HitInfo? {
        let me = ProcessInfo.processInfo.processIdentifier
        let screenSizes = NSScreen.screens.map { $0.frame.size }
        for w in windowList() {
            guard let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid != me,
                  let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue, layer < 100,
                  (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0.01,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  rect.contains(p) else { continue }
            guard let app = NSRunningApplication(processIdentifier: pid),
                  let bid = app.bundleIdentifier else { continue }
            // 程序坞有一个盖住整个屏幕的透明窗口（layer 20），它不是鼠标下真正的窗口
            if bid == "com.apple.dock",
               screenSizes.contains(where: { rect.width >= $0.width - 1 && rect.height >= $0.height - 1 }) {
                continue
            }
            return HitInfo(pid: pid, bundleID: bid, layer: layer)
        }
        return nil
    }

    /// 鼠标是否落在程序坞的图标条上。程序坞只有一个盖住整屏的透明窗口，
    /// 窗口列表分辨不出，所以问程序坞自己：这个坐标下有没有它的界面元素。
    static func isOverDock(at p: CGPoint) -> Bool {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return false }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var found: AXUIElement?
        return AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &found) == .success && found != nil
    }

    // MARK: 合成鼠标事件（带标记，ZoomDraw 自己的事件监听会放行它们）

    static let marker: Int64 = 0x5A44_5258

    static func postMouse(_ type: CGEventType, at p: CGPoint, button: CGMouseButton, flags: CGEventFlags = []) {
        guard let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: button) else { return }
        e.flags = flags
        e.setIntegerValueField(.mouseEventClickState, value: 1)
        e.setIntegerValueField(.eventSourceUserData, value: marker)
        e.post(tap: .cghidEventTap)
    }

    static func leftClick(at p: CGPoint) {
        postMouse(.leftMouseDown, at: p, button: .left)
        postMouse(.leftMouseUp, at: p, button: .left)
    }

    /// 补发一次完整的右键（让应用弹出它自己的菜单）
    static func replayRightClick(at p: CGPoint, flags: CGEventFlags = []) {
        postMouse(.rightMouseDown, at: p, button: .right, flags: flags)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            postMouse(.rightMouseUp, at: p, button: .right, flags: flags)
        }
    }

    // MARK: 辅助功能：鼠标下是不是访达里的一个文件

    enum FinderTarget {
        case item(selected: Bool?)   // 鼠标下是一个文件；selected 为 nil 表示不确定
        case blank                   // 空白处
        case unknown                 // 读不到界面信息
        case native                  // 侧边栏、工具栏、标题栏：交还给系统自己的右键菜单
    }

    private static func axAttr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
    }

    static func classifyFinder(pid: pid_t, at p: CGPoint, isDesktop: Bool) -> FinderTarget {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(p.x), Float(p.y), &found) == .success,
              var cur = found else {
            ContextLog.write("AX：取不到鼠标下的元素")
            return .unknown
        }
        let contentRoles: Set<String> = ["AXList", "AXOutline", "AXBrowser", "AXTable", "AXGrid"]
        let itemRoles: Set<String> = ["AXImage", "AXStaticText", "AXTextField", "AXCell", "AXRow"]
        var chain = ""
        var firstRole = ""
        var selected: Bool?
        var inContent = false
        var chrome = false
        for depth in 0..<12 {
            let role = axAttr(cur, kAXRoleAttribute as String) as? String ?? "?"
            let sub = axAttr(cur, kAXSubroleAttribute as String) as? String ?? ""
            let sel = axAttr(cur, kAXSelectedAttribute as String) as? Bool
            if depth == 0 { firstRole = role }
            chain += "[\(role)\(sub.isEmpty ? "" : "/" + sub)\(sel.map { " sel=\($0)" } ?? "")] "
            if selected == nil, let s = sel { selected = s }
            if contentRoles.contains(role) { inContent = true }
            if role == "AXToolbar" || sub == "AXSourceList" || role == "AXMenuBar" || role == "AXMenuBarItem" { chrome = true }
            if role == "AXWindow" || role == "AXApplication" { break }
            guard let parent = axAttr(cur, kAXParentAttribute as String),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            cur = parent as! AXUIElement
        }
        var result: FinderTarget
        if chrome {
            result = .native
        } else if inContent || isDesktop {
            if selected != nil || itemRoles.contains(firstRole) {
                result = .item(selected: selected)
            } else {
                result = .blank
            }
        } else {
            result = .native   // 标题栏、工具栏之类
        }
        ContextLog.write("AX：\(chain)→ \(result)")
        return result
    }

    static func postKey(_ code: CGKeyCode, flags: CGEventFlags = []) {
        let src = CGEventSource(stateID: .combinedSessionState)
        src?.setLocalEventsFilterDuringSuppressionState(
            [.permitLocalMouseEvents, .permitSystemDefinedEvents],
            state: .eventSuppressionStateSuppressionInterval)
        let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cgSessionEventTap)
        up?.post(tap: .cgSessionEventTap)
    }

    /// 发给正在弹出的菜单的方向键。
    /// 菜单跟踪期间主队列的 async 不会执行，所以必须同步投进应用自己的事件队列（不需要任何系统权限）
    static func postMenuKey(_ arrow: MenuArrow) {
        for down in [true, false] {
            guard let e = NSEvent.keyEvent(
                with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [.numericPad, .function],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
                characters: arrow.character, charactersIgnoringModifiers: arrow.character,
                isARepeat: false, keyCode: arrow.keyCode) else { continue }
            NSApp.postEvent(e, atStart: false)
        }
    }

    enum MenuArrow {
        case up, down, left, right
        var keyCode: UInt16 {
            switch self { case .left: return 123; case .right: return 124; case .down: return 125; case .up: return 126 }
        }
        var character: String {
            let f: Int
            switch self {
            case .left: f = NSLeftArrowFunctionKey
            case .right: f = NSRightArrowFunctionKey
            case .down: f = NSDownArrowFunctionKey
            case .up: f = NSUpArrowFunctionKey
            }
            return String(UnicodeScalar(UInt32(f))!)
        }
    }

    // MARK: 访达

    private static let finderScript = """
    with timeout of 3 seconds
        tell application "Finder"
            set outText to ""
            try
                repeat with f in (get selection)
                    set outText to outText & (POSIX path of (f as alias)) & linefeed
                end repeat
            end try
            set dirPath to ""
            try
                set dirPath to POSIX path of (target of front Finder window as alias)
            end try
            return dirPath & linefeed & "---" & linefeed & outText
        end tell
    end timeout
    """

    /// 判断鼠标下是什么 → 必要时替用户选中它 → 读取访达的选中项和当前目录。
    /// 回调给 nil 表示这里应该交还给系统自己的右键菜单
    static func probeFinder(hit: HitInfo, at p: CGPoint, completion: @escaping (ContextInfo?) -> Void) {
        let target = classifyFinder(pid: hit.pid, at: p, isDesktop: hit.isDesktop)
        var delay = 0.0
        var ignoreSelection = false
        switch target {
        case .native:
            completion(nil)
            return
        case .item(let selected):
            if selected != true {
                // 应用没有收到右键，所以鼠标下的文件还没被选中：替它点一下（和系统右键的选中规则一致）
                ContextLog.write("鼠标下的文件未选中，补一次左键点击")
                leftClick(at: p)
                delay = 0.08
            }
        case .blank:
            ignoreSelection = true
        case .unknown:
            break
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            runFinderScript(hit: hit, ignoreSelection: ignoreSelection, completion: completion)
        }
    }

    private static func runFinderScript(hit: HitInfo, ignoreSelection: Bool, completion: @escaping (ContextInfo?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var err: NSDictionary?
            let result = NSAppleScript(source: finderScript)?.executeAndReturnError(&err)
            var info = ContextInfo()
            info.inFinder = true
            info.finderWindow = !hit.isDesktop

            if let err = err {
                let code = err[NSAppleScript.errorNumber] as? Int ?? 0
                ContextLog.write("读取访达失败 code=\(code)")
                if code == -1743 {
                    info.needAutomation = true
                    info.note = "Jofa 还没有控制访达的权限"
                } else {
                    info.note = "无法读取访达的选中项（错误 \(code)）"
                }
                if hit.isDesktop {
                    info.dir = URL(fileURLWithPath: NSHomeDirectory() + "/Desktop", isDirectory: true)
                }
            } else if let text = result?.stringValue {
                let lines = text.components(separatedBy: "\n")
                let dirLine = lines.first ?? ""
                var paths: [String] = []
                var afterSep = false
                for l in lines.dropFirst() {
                    if l == "---" { afterSep = true; continue }
                    if afterSep && !l.isEmpty { paths.append(l) }
                }
                if !ignoreSelection { info.urls = paths.map { URL(fileURLWithPath: $0) } }
                if hit.isDesktop {
                    info.dir = URL(fileURLWithPath: NSHomeDirectory() + "/Desktop", isDirectory: true)
                } else if !dirLine.isEmpty {
                    info.dir = URL(fileURLWithPath: dirLine, isDirectory: true)
                }
            }
            info.kind = info.urls.isEmpty ? .blank : .files
            DispatchQueue.main.async { completion(info) }
        }
    }

    // MARK: 自带的文件管理器

    /// 鼠标下最上层的窗口是不是 ZoomDraw 自带文件管理器的窗口。是的话右键由窗口自己处理，这里放行
    static func isOverFileManager(at p: CGPoint) -> Bool {
        guard let number = FileManagerHost.shared.windowNumber else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        for w in windowList() {
            guard let layer = (w[kCGWindowLayer as String] as? NSNumber)?.intValue, layer < 100,
                  (w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0.01,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  rect.contains(p) else { continue }
            let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            let id = (w[kCGWindowNumber as String] as? NSNumber)?.intValue ?? 0
            // 自己的其他窗口（偏好设置等）不算，和以前一样跳过去找下面的窗口
            if pid == me && id != number { continue }
            return pid == me && id == number
        }
        return false
    }

    // MARK: 其他应用：模拟 ⌘C 读取选中内容

    private typealias PasteboardSnapshot = [[(NSPasteboard.PasteboardType, Data)]]

    private static func snapshot(_ pb: NSPasteboard) -> PasteboardSnapshot {
        (pb.pasteboardItems ?? []).map { item in
            item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }
        }
    }

    private static func restore(_ snap: PasteboardSnapshot, to pb: NSPasteboard) {
        pb.clearContents()
        guard !snap.isEmpty else { return }
        var items: [NSPasteboardItem] = []
        for entry in snap {
            let item = NSPasteboardItem()
            for (t, data) in entry { item.setData(data, forType: t) }
            items.append(item)
        }
        // 让剪贴板历史忽略这次写入
        items.first?.setData(Data(), forType: ClipboardStore.ownMarker)
        pb.writeObjects(items)
    }

    /// 暂存剪贴板 → 模拟 ⌘C → 读取 → 还原剪贴板
    static func probeByCopy(completion: @escaping (ContextInfo) -> Void) {
        let pb = NSPasteboard.general
        let saved = snapshot(pb)
        let before = pb.changeCount
        ClipboardStore.shared.beginSuppress()

        func finish(_ info: ContextInfo, changed: Bool) {
            if changed { restore(saved, to: pb) }
            ClipboardStore.shared.endSuppress()
            completion(info)
        }

        var tries = 0
        func poll() {
            tries += 1
            if pb.changeCount != before {
                finish(read(pb), changed: true)
            } else if tries > 16 {
                finish(ContextInfo(), changed: false)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { poll() }
            }
        }
        postKey(8, flags: .maskCommand)   // ⌘C
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { poll() }
    }

    private static func read(_ pb: NSPasteboard) -> ContextInfo {
        var info = ContextInfo()
        if let urls = pb.readObjects(forClasses: [NSURL.self],
                                     options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            info.kind = .files
            info.urls = urls
        } else if let s = pb.string(forType: .string),
                  !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            info.kind = .text
            info.text = s
        } else if pb.canReadObject(forClasses: [NSImage.self], options: nil), let img = NSImage(pasteboard: pb) {
            info.kind = .image
            info.image = img
        }
        return info
    }
}
