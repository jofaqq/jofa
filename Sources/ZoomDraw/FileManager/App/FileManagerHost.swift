import AppKit

/// ZoomDraw 内置的文件管理器：负责窗口的开关、运行方式的切换和主菜单。
///
/// ZoomDraw 平时是菜单栏应用（没有 Dock 图标、没有主菜单）。打开文件管理器窗口时临时切成普通应用，
/// 有 Dock 图标、能用 ⌘Tab、有完整的主菜单；窗口全部关闭后切回菜单栏应用。
final class FileManagerHost: NSObject, NSWindowDelegate {
    static let shared = FileManagerHost()

    private var controller: MainWindowController?
    private var savedMenu: NSMenu?
    private var fileMenu: NSMenu?

    /// 文件管理器窗口的窗口号（右键监听据此判断鼠标是否落在文件管理器上）
    var windowNumber: Int? {
        guard let window = controller?.window, window.isVisible else { return nil }
        return window.windowNumber
    }

    var isOpen: Bool { controller?.window?.isVisible == true }

    // MARK: 开 / 关

    /// 打开文件管理器；startURL 不为空时在该目录新开一个标签页
    func show(startURL: URL? = nil) {
        guard FileManagerSettings.enabled else { return }
        FileManagerMigration.runOnce()

        if controller == nil {
            let c = MainWindowController(session: SessionStore.load(), startURL: nil)
            c.window?.delegate = self
            controller = c
        }
        guard let c = controller else { return }

        NSApp.setActivationPolicy(.regular)
        installMainMenu(for: c)
        c.show()
        if let startURL { c.openInNewTab(startURL) }
        NSApp.activate(ignoringOtherApps: true)
        c.window?.makeKeyAndOrderFront(nil)
    }

    /// 系统把文件夹 / 文件交给 ZoomDraw 打开（设为默认文件管理器后，「在访达中显示」、打开文件夹都会走到这里）。
    /// 文件夹在新标签页里打开；文件（含 .app 等包）打开它所在的文件夹并选中它
    func handleOpen(urls: [URL]) {
        guard FileManagerSettings.enabled else {
            DefaultFileManager.forwardToFinder(urls)
            return
        }
        show()
        guard let c = controller else { return }
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue, !NSWorkspace.shared.isFilePackage(atPath: url.path) {
                c.openInNewTab(url)
            } else {
                c.openInNewTab(url.deletingLastPathComponent(), selecting: url)
            }
        }
    }

    /// 在偏好设置里关掉文件管理器：关闭窗口并释放，之后菜单栏里不再有入口
    func shutDown() {
        guard let c = controller else { return }
        c.saveSession()
        ViewStateStore.shared.flush()
        c.window?.performClose(nil)
        c.window?.close()
        controller = nil
        restoreAccessoryIfNeeded()
    }

    func toggle() {
        if isOpen, NSApp.isActive { controller?.window?.performClose(nil) } else { show() }
    }

    func windowWillClose(_ notification: Notification) {
        controller?.saveSession()
        ViewStateStore.shared.flush()
        // 等窗口真正关掉再切回菜单栏模式
        DispatchQueue.main.async { [weak self] in self?.restoreAccessoryIfNeeded() }
    }

    private func restoreAccessoryIfNeeded() {
        let anyVisible = NSApp.windows.contains { $0.isVisible && $0.level == .normal && !($0 is NSPanel) }
        guard !anyVisible else { return }
        NSApp.mainMenu = savedMenu
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationWillTerminate() {
        controller?.saveSession()
        ViewStateStore.shared.flush()
    }

    // MARK: 主菜单

    private func installMainMenu(for c: MainWindowController) {
        if savedMenu == nil { savedMenu = NSApp.mainMenu }
        let menu = FileManagerMenu.build(target: c, host: self)
        ShortcutStore.shared.install(on: menu)
        NSApp.mainMenu = menu
    }

    @objc func showPreferences(_ sender: Any?) {
        PreferencesWindowController.shared.show(tab: "filemanager")
    }

    @objc func quitZoomDraw(_ sender: Any?) {
        NSApp.terminate(nil)
    }

    @objc func closeManager(_ sender: Any?) {
        controller?.window?.performClose(nil)
    }
}

extension Notification.Name {
    static let fileManagerSettingsChanged = Notification.Name("ZoomDraw.fileManagerSettingsChanged")
}

/// 文件管理器功能的总开关（默认开启）。关闭后菜单栏没有入口，也不再接管文件夹的打开
enum FileManagerSettings {
    private static let key = "fm.enabled"

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set {
            guard newValue != enabled else { return }
            UserDefaults.standard.set(newValue, forKey: key)
            if !newValue {
                // 不能让系统继续把文件夹交给一个已经关闭的功能
                if DefaultFileManager.isDefault { DefaultFileManager.restoreFinder() }
                FileManagerHost.shared.shutDown()
            }
            NotificationCenter.default.post(name: .fileManagerSettingsChanged, object: nil)
        }
    }
}

/// 把 ZoomDraw 设为系统默认文件管理器（做法同 QSpace / Path Finder / ForkLift）：
/// 1. 全局偏好 NSFileViewer：「在访达中显示」之类的请求发给它
/// 2. 文件夹（public.folder）的默认打开方式
enum DefaultFileManager {
    static let finderID = "com.apple.finder"
    private static let viewerKey = "NSFileViewer" as CFString
    private static let folderType = "public.folder" as CFString

    static var bundleID: String { Bundle.main.bundleIdentifier ?? "com.zoomdraw.app" }

    static var viewerID: String? {
        CFPreferencesCopyValue(viewerKey, kCFPreferencesAnyApplication,
                               kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String
    }

    static var folderHandlerID: String? {
        LSCopyDefaultRoleHandlerForContentType(folderType, .all)?.takeRetainedValue() as String?
    }

    static var isDefault: Bool {
        viewerID?.lowercased() == bundleID.lowercased()
            && folderHandlerID?.lowercased() == bundleID.lowercased()
    }

    /// 与终端命令等价的两条设置，设置失败时作为后备，也供偏好设置里「拷贝命令」使用
    static var setCommand: String {
        "defaults write -g NSFileViewer -string \(bundleID); "
        + "defaults write com.apple.LaunchServices/com.apple.launchservices.secure LSHandlers -array-add '{LSHandlerContentType=public.folder;LSHandlerRoleAll=\(bundleID);}'"
    }

    static var restoreCommand: String {
        "defaults delete -g NSFileViewer; "
        + "defaults write com.apple.LaunchServices/com.apple.launchservices.secure LSHandlers -array-add '{LSHandlerContentType=public.folder;LSHandlerRoleAll=\(finderID);}'"
    }

    private static func runShell(_ command: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    /// 系统实际会用哪个应用打开文件夹
    private static var effectiveFolderHandler: String? {
        let probe = URL(fileURLWithPath: NSHomeDirectory())
        guard let url = NSWorkspace.shared.urlForApplication(toOpen: probe) else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }

    @discardableResult
    static func makeDefault() -> Bool {
        setViewer(bundleID)
        _ = LSSetDefaultRoleHandlerForContentType(folderType, .all, bundleID as CFString)
        if !isDefault || effectiveFolderHandler?.lowercased() != bundleID.lowercased() { runShell(setCommand) }
        return isDefault
    }

    @discardableResult
    static func restoreFinder() -> Bool {
        setViewer(nil)
        _ = LSSetDefaultRoleHandlerForContentType(folderType, .all, finderID as CFString)
        if isDefault { runShell(restoreCommand) }
        return !isDefault
    }

    private static func setViewer(_ id: String?) {
        CFPreferencesSetValue(viewerKey, id as CFString?, kCFPreferencesAnyApplication,
                              kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    /// 文件管理器已关闭却收到打开请求（系统里的默认设置还没来得及还原）：还原后交给访达
    static func forwardToFinder(_ urls: [URL]) {
        if isDefault { restoreFinder() }
        guard viewerID?.lowercased() != bundleID.lowercased() else { return }   // 没还原成功就不转发，避免循环
        var dirs: [URL] = []
        var files: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue,
               !NSWorkspace.shared.isFilePackage(atPath: url.path) { dirs.append(url) } else { files.append(url) }
        }
        if !files.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(files) }
        if !dirs.isEmpty, let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: finderID) {
            NSWorkspace.shared.open(dirs, withApplicationAt: finder, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

/// 第一次打开文件管理器时，把独立版 MManager 的设置迁移过来（视图记忆、会话、自定义位置、快捷键）
enum FileManagerMigration {
    private static let flag = "fm.migrated.v1"

    static func runOnce() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: flag) else { return }
        d.set(true, forKey: flag)

        if let old = UserDefaults(suiteName: "com.tywin.MManager") {
            for key in ["session.v1", "customPlaces", "shortcutOverrides.v1"] {
                if d.object(forKey: key) == nil, let value = old.object(forKey: key) { d.set(value, forKey: key) }
            }
        }

        // 视图记忆文件：从 MManager 目录复制到 ZoomDraw 目录
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let from = base.appendingPathComponent("MManager/viewstate.json")
        let toDir = base.appendingPathComponent("ZoomDraw", isDirectory: true)
        let to = toDir.appendingPathComponent("viewstate.json")
        if FileManager.default.fileExists(atPath: from.path), !FileManager.default.fileExists(atPath: to.path) {
            try? FileManager.default.createDirectory(at: toDir, withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: from, to: to)
        }
    }
}
