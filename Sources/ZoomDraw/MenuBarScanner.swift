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

struct MenuBarSnapshot {
    var items: [MenuBarIcon]
    /// 控制项在 CG 坐标中的 frame
    var controlFrames: [MenuBarControlItem.Kind: CGRect]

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
        let screenTops = cgScreenTops()

        let list = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []

        var items: [MenuBarIcon] = []
        var controlFrames: [MenuBarControlItem.Kind: CGRect] = [:]
        var unnamedCounter: [String: Int] = [:]

        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == statusLevel,
                  let windowNumber = info[kCGWindowNumber as String] as? Int,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  frame.width > 0, frame.height > 0, frame.height < 60
            else { continue }

            let windowID = CGWindowID(windowNumber)
            if let kind = idToKind[windowID] {
                controlFrames[kind] = frame
                continue
            }

            // 注意：被挤出屏幕的图标 isOnscreen 为 false，不能直接用它过滤
            let isOnscreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? false
            // 必须贴着某块屏幕的顶部，排除其他 App 放在状态层级的普通浮窗
            guard screenTops.contains(where: { abs($0 - frame.minY) < 2 }) else { continue }

            let pid = pid_t((info[kCGWindowOwnerPID as String] as? Int) ?? 0)
            guard pid != ownPID else { continue }
            let owner = (info[kCGWindowOwnerName as String] as? String) ?? "未知"
            let title = (info[kCGWindowName as String] as? String).flatMap { $0.isEmpty ? nil : $0 }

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
        // 位于「常显」区却不在屏幕上的，或与在屏图标重叠的离屏项，是系统残留的幽灵窗口
        let onscreenFrames = items.filter(\.isOnscreen).map(\.frame)
        items.removeAll { item in
            guard !item.isOnscreen else { return false }
            if item.section == .visible { return true }
            return onscreenFrames.contains { $0.insetBy(dx: 1, dy: 0).intersects(item.frame) }
        }
        return MenuBarSnapshot(items: items, controlFrames: controlFrames)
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

    /// 每块屏幕顶部在 CG 坐标系中的 y 值
    private static func cgScreenTops() -> [CGFloat] {
        guard let primary = NSScreen.screens.first else { return [0] }
        return NSScreen.screens.map { primary.frame.maxY - $0.frame.maxY }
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
