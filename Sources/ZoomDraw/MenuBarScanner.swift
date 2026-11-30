import AppKit

enum MenuBarSection: String, CaseIterable {
    case visible, hidden, alwaysHidden

    var title: String {
        switch self {
        case .visible: return "常显"
        case .hidden: return "隐藏"
        case .alwaysHidden: return "始终隐藏"
        }
    }

    var subtitle: String {
        switch self {
        case .visible: return "始终显示在菜单栏"
        case .hidden: return "点击箭头后显示"
        case .alwaysHidden: return "仅在 ⌥点击箭头时显示"
        }
    }
}

struct MenuBarIcon: Hashable {
    let windowID: CGWindowID
    let pid: pid_t
    let ownerName: String
    let title: String?
    /// CoreGraphics 全局坐标（左上角为原点）
    let frame: CGRect
    var displayName: String
    var isOnscreen: Bool = true
    var section: MenuBarSection = .visible

    var icon: NSImage? { NSRunningApplication(processIdentifier: pid)?.icon }

    /// 时钟、控制中心由系统锁定，无法移动
    var isMovable: Bool {
        guard ownerName == "Control Center" || ownerName == "控制中心" else { return true }
        return !(title == "Clock" || title == "BentoBox")
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.windowID == rhs.windowID && lhs.frame == rhs.frame }
    func hash(into hasher: inout Hasher) { hasher.combine(windowID) }
}

/// 两个在屏幕上的菜单栏图标互相盖住了
struct MenuBarOverlap {
    let first: String
    let second: String
    /// 涉及 ZoomDraw 自己的图标（这种能通过重新布局自己修好）
    let involvesOwn: Bool
    /// 涉及的系统进程（聚焦、控制中心等），必要时可以重启它们
    let systemPIDs: [pid_t]
}

struct MenuBarSnapshot {
    var items: [MenuBarIcon]
    /// 控制项在 CG 坐标中的 frame
    var controlFrames: [MenuBarControlItem.Kind: CGRect]
    var overlaps: [MenuBarOverlap] = []

    func items(in section: MenuBarSection) -> [MenuBarIcon] {
        items.filter { $0.section == section }
    }
}

/// 通过 CGWindowList 枚举菜单栏图标：每个 NSStatusItem 在 macOS 15 及以前都是一个独立的窗口（层级 25）
enum MenuBarScanner {
    private static let systemTitleNames: [String: String] = [
        "Clock": "时钟", "BentoBox": "控制中心", "WiFi": "Wi-Fi", "Battery": "电池",
        "Sound": "声音", "Bluetooth": "蓝牙", "FocusModes": "专注模式", "NowPlaying": "正在播放",
        "Display": "显示器", "KeyboardBrightness": "键盘亮度", "UserSwitcher": "快速用户切换",
        "AirDrop": "隔空投送", "ScreenMirroring": "屏幕镜像", "Siri": "Siri", "Spotlight": "聚焦",
        "TimeMachine": "时间机器", "AccessibilityShortcuts": "辅助功能快捷键", "Hearing": "听觉",
        "VPN": "VPN", "TextInputMenuAgent": "输入法",
    ]

    static func scan() -> MenuBarSnapshot {
        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let controlIDs = MenuBarManager.shared.controlWindowIDs
        let idToKind = Dictionary(uniqueKeysWithValues: controlIDs.map { ($0.value, $0.key) })
        let screenRects = cgScreenRects()
        let target = targetDisplayRect(screenRects)
        // 「显示全部」时所有真实图标都在屏幕上：此时不在屏幕上的一定是系统残留的窗口
        let strict = MenuBarManager.shared.isRunning && MenuBarManager.shared.state == .showAll

        let list = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []

        var items: [MenuBarIcon] = []
        var controlFrames: [MenuBarControlItem.Kind: CGRect] = [:]
        var ownFrames: [CGRect] = []
        var unnamedCounter: [String: Int] = [:]

        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == statusLevel,
                  let windowNumber = info[kCGWindowNumber as String] as? Int,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  frame.width > 0, frame.height > 0, frame.height < 60
            else { continue }

            let windowID = CGWindowID(windowNumber)
            let isOnscreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? false
            // 多块显示器时，每个图标在每块屏幕上各有一份窗口，只认 ZoomDraw 所在的那块屏幕
            if isOnscreen, !target.insetBy(dx: -1, dy: -1).contains(CGPoint(x: frame.midX, y: frame.midY)) { continue }

            if let kind = idToKind[windowID] {
                controlFrames[kind] = frame
                continue
            }

            // 必须贴着某块屏幕的顶部，排除其他 App 放在状态层级的普通浮窗
            guard screenRects.contains(where: { abs($0.minY - frame.minY) < 2 }) else { continue }

            let pid = pid_t((info[kCGWindowOwnerPID as String] as? Int) ?? 0)
            if pid == ownPID {
                // 记下自己在屏幕上的图标，用来检测和别人重叠（分隔条撑开时很宽，不算）
                if isOnscreen, frame.width < 120 { ownFrames.append(frame) }
                continue
            }

            // 不在屏幕上的窗口有两种：
            // 1. 被分隔条挤出屏幕左侧的真实图标：整体落在所有屏幕之外
            // 2. 被系统「停放」的窗口（用户在系统设置里关掉了该图标，或另一块屏幕上的残留副本）：
            //    位置仍在某块屏幕的水平范围内，只是没显示。它们不是真实图标，不能列出来
            if !isOnscreen {
                if strict { continue }
                if screenRects.contains(where: { frame.midX >= $0.minX && frame.midX <= $0.maxX }) { continue }
            }

            let owner = (info[kCGWindowOwnerName as String] as? String) ?? "未知"
            let title = (info[kCGWindowName as String] as? String).flatMap { $0.isEmpty ? nil : $0 }

            // 完全透明的窗口、以及用户在系统设置里已经关掉的系统图标（聚焦、控制中心各项）：进程里窗口还在，但并不显示
            if (info[kCGWindowAlpha as String] as? Double ?? 1) < 0.01 { continue }
            if isDisabledInSystemSettings(owner: owner, title: title) { continue }

            var name: String
            if let title, let mapped = systemTitleNames[title] {
                name = mapped
            } else if let title, isSystemOwner(owner) {
                name = title
            } else if let mapped = systemTitleNames[owner] {
                name = mapped
            } else {
                name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? owner
            }
            if title == nil, isSystemOwner(owner) {
                unnamedCounter[owner, default: 0] += 1
                name = "\(name) 项目 \(unnamedCounter[owner]!)"
            }

            items.append(MenuBarIcon(windowID: windowID, pid: pid, ownerName: owner, title: title,
                                     frame: frame, displayName: name, isOnscreen: isOnscreen))
        }

        // 从左到右排序（与菜单栏视觉顺序一致）
        items.sort { $0.frame.maxX < $1.frame.maxX }

        let hiddenMaxX = controlFrames[.hidden]?.maxX
        let alwaysMaxX = controlFrames[.alwaysHidden]?.maxX
        for index in items.indices {
            let maxX = items[index].frame.maxX
            if let alwaysMaxX, maxX < alwaysMaxX {
                items[index].section = .alwaysHidden
            } else if let hiddenMaxX, maxX < hiddenMaxX {
                items[index].section = .hidden
            } else {
                items[index].section = .visible
            }
        }
        // 位于「常显」区却不在屏幕上的，或与在屏图标重叠的离屏项，也是系统残留的窗口
        let onscreenFrames = items.filter(\.isOnscreen).map(\.frame)
        items.removeAll { item in
            guard !item.isOnscreen else { return false }
            if item.section == .visible { return true }
            return onscreenFrames.contains { $0.insetBy(dx: 1, dy: 0).intersects(item.frame) }
        }

        var snapshot = MenuBarSnapshot(items: items, controlFrames: controlFrames)
        snapshot.overlaps = findOverlaps(items: items, ownFrames: ownFrames)
        return snapshot
    }

    /// 在屏幕上的图标之间、以及和 ZoomDraw 自己的图标之间，找互相盖住的
    private static func findOverlaps(items: [MenuBarIcon], ownFrames: [CGRect]) -> [MenuBarOverlap] {
        struct Entry { let name: String; let frame: CGRect; let pid: pid_t?; let own: Bool; let system: Bool }
        var entries: [Entry] = items.filter(\.isOnscreen).map {
            Entry(name: $0.displayName, frame: $0.frame, pid: $0.pid, own: false, system: isSystemOwner($0.ownerName))
        }
        entries += ownFrames.map { Entry(name: "Jofa", frame: $0, pid: nil, own: true, system: false) }

        var result: [MenuBarOverlap] = []
        for i in entries.indices {
            for j in entries.indices where j > i {
                let a = entries[i], b = entries[j]
                if a.own && b.own { continue }
                let inter = a.frame.intersection(b.frame)
                guard !inter.isNull, inter.width > 6, inter.width > min(a.frame.width, b.frame.width) * 0.3 else { continue }
                let systemPIDs: [pid_t] = [a, b].filter { $0.system }.compactMap { $0.pid }
                result.append(MenuBarOverlap(first: a.name, second: b.name, involvesOwn: a.own || b.own, systemPIDs: systemPIDs))
            }
        }
        return result
    }

    /// 系统设置里被用户关掉的系统图标。
    /// 这些图标的窗口仍然存在（被系统停放在别的图标位置上），不能当作真实图标列出来，也不该参与重叠判断
    private static func isDisabledInSystemSettings(owner: String, title: String?) -> Bool {
        switch owner {
        case "Spotlight", "聚焦":
            let value = CFPreferencesCopyValue("MenuItemHidden" as CFString, "com.apple.Spotlight" as CFString,
                                               kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
            return (value as? NSNumber)?.boolValue == true
        case "Control Center", "控制中心":
            guard let title else { return false }
            let key = "NSStatusItem Visible \(title)" as CFString
            let value = CFPreferencesCopyValue(key, "com.apple.controlcenter" as CFString,
                                               kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            return (value as? NSNumber)?.boolValue == false
        default:
            return false
        }
    }

    /// 检测是否有其他菜单栏管理工具在运行（同时运行会互相干扰）
    static func conflictingManagers() -> [String] {
        let known = ["com.surteesstudios.Bartender", "com.jordanbaird.Ice", "com.dwarvesv.minimalbar",
                     "com.mortennn.Dozer", "net.matthewpalmer.Vanilla", "com.stonerl.Thaw", "cn.better365.ibar"]
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard let id = app.bundleIdentifier,
                  known.contains(where: { id.hasPrefix($0) }) else { return nil }
            return app.localizedName ?? id
        }
    }

    private static func isSystemOwner(_ owner: String) -> Bool {
        ["Control Center", "控制中心", "SystemUIServer", "TextInputMenuAgent", "Spotlight", "Siri"].contains(owner)
    }

    /// 每块屏幕在 CG 坐标系（左上角为原点）中的范围
    private static func cgScreenRects() -> [CGRect] {
        guard let primary = NSScreen.screens.first else { return [CGRect(x: 0, y: 0, width: 1, height: 1)] }
        return NSScreen.screens.map {
            CGRect(x: $0.frame.minX, y: primary.frame.maxY - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height)
        }
    }

    /// ZoomDraw 的菜单栏图标所在的那块屏幕（分隔条、箭头都在这块屏幕上）
    private static func targetDisplayRect(_ rects: [CGRect]) -> CGRect {
        guard let primary = NSScreen.screens.first else { return rects[0] }
        let screen = MenuBarManager.shared.mainStatusItem?.button?.window?.screen ?? primary
        return CGRect(x: screen.frame.minX, y: primary.frame.maxY - screen.frame.maxY,
                      width: screen.frame.width, height: screen.frame.height)
    }
}

/// 通过合成 ⌘拖拽 CGEvent 来移动其他 App 的菜单栏图标（Bartender / Ice 的通用做法），需要「辅助功能」权限
@MainActor
enum MenuBarMover {
    enum MoveError: LocalizedError {
        case noAccessibility, itemNotFound, notMovable, controlMissing, didNotMove

        var errorDescription: String? {
            switch self {
            case .noAccessibility: return "需要「辅助功能」权限才能移动图标"
            case .itemNotFound: return "找不到该图标，它可能已退出"
            case .notMovable: return "该图标由系统锁定，无法移动"
            case .controlMissing: return "找不到分隔条，请确认菜单栏管理已启用"
            case .didNotMove: return "移动未生效，可再试一次，或按住 ⌘ 手动拖动"
            }
        }
    }

    static func move(_ item: MenuBarIcon, to target: MenuBarSection) async throws {
        guard AXIsProcessTrusted() else { throw MoveError.noAccessibility }
        guard item.isMovable else { throw MoveError.notMovable }

        let manager = MenuBarManager.shared
        let previousState = manager.state
        manager.isBusy = true
        defer {
            manager.apply(previousState)
            manager.isBusy = false
        }

        // 1. 全部展开，让源和目标都在屏幕上
        manager.apply(.showAll)
        try await Task.sleep(nanoseconds: 400_000_000)

        // 2. 重新扫描拿到最新坐标
        let snapshot = MenuBarScanner.scan()
        guard let current = snapshot.items.first(where: { $0.windowID == item.windowID }) else {
            throw MoveError.itemNotFound
        }
        if current.section == target { return }

        guard let hidden = snapshot.controlFrames[.hidden] else { throw MoveError.controlMissing }
        let always = snapshot.controlFrames[.alwaysHidden]

        // 3. 计算落点：越过分隔条中线后系统会交换位置，落点需落在交换后图标自己的范围内
        let dropX: CGFloat
        switch (current.section, target) {
        case (.visible, .hidden):
            dropX = hidden.minX + 2
        case (.alwaysHidden, .hidden):
            guard let always else { throw MoveError.controlMissing }
            dropX = always.maxX - 2
        case (_, .alwaysHidden):
            guard let always else { throw MoveError.controlMissing }
            dropX = always.minX + 2
        case (_, .visible):
            dropX = hidden.maxX - 2
        default:
            return
        }

        let start = CGPoint(x: current.frame.midX, y: current.frame.midY)
        let end = CGPoint(x: dropX, y: current.frame.midY)
        try await performCommandDrag(from: start, to: end)
        try await Task.sleep(nanoseconds: 350_000_000)

        // 4. 校验
        let after = MenuBarScanner.scan()
        if let moved = after.items.first(where: { $0.windowID == item.windowID }), moved.section != target {
            throw MoveError.didNotMove
        }
    }

    private static func performCommandDrag(from start: CGPoint, to end: CGPoint) async throws {
        let source = CGEventSource(stateID: .hidSystemState)
        let originalCursor = CGEvent(source: nil)?.location ?? start
        let commandKey: CGKeyCode = 0x37

        func post(_ event: CGEvent?) {
            // 打上标记：右键菜单的事件监听会放行 ZoomDraw 自己合成的事件
            event?.setIntegerValueField(.eventSourceUserData, value: ContextProbe.marker)
            event?.post(tap: .cghidEventTap)
        }

        let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: commandKey, keyDown: true)
        cmdDown?.flags = .maskCommand
        post(cmdDown)
        try await Task.sleep(nanoseconds: 30_000_000)

        let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left)
        down?.flags = .maskCommand
        post(down)
        try await Task.sleep(nanoseconds: 80_000_000)

        let steps = 24
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let point = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            let drag = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged, mouseCursorPosition: point, mouseButton: .left)
            drag?.flags = .maskCommand
            post(drag)
            try await Task.sleep(nanoseconds: 12_000_000)
        }
        try await Task.sleep(nanoseconds: 120_000_000)

        let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left)
        up?.flags = .maskCommand
        post(up)
        try await Task.sleep(nanoseconds: 30_000_000)

        let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: commandKey, keyDown: false)
        cmdUp?.flags = []
        post(cmdUp)

        // 把鼠标放回原位
        CGWarpMouseCursorPosition(originalCursor)
        CGAssociateMouseAndMouseCursorPosition(1)
    }
}
