import AppKit

/// 配置的导入 / 导出：把偏好设置和配置文件打包成一个 `.jofaconfig` 文件，换电脑或重装后导入即可恢复。
///
/// 文件是一个属性列表（plist）：
/// - `meta`：格式标识、版本、导出时间、来源电脑、来源的用户目录
/// - `defaults`：偏好设置里的全部配置项（系统自己写的窗口位置等不算）
/// - `files`：数据目录里的文件（相对路径 → 内容）。默认只有视图记忆；勾选「包含历史与内容」才带上
///   剪贴板历史、暂存板、AI 对话历史、文件搜索使用记录
///
/// 文件里**包含 AI 的 API 密钥（明文）**，请妥善保管。
enum ConfigBackup {
    static let formatID = "jofa-settings"
    static let schema = 1
    static let fileExtension = "jofaconfig"

    /// 测试时可以换成别的偏好设置域和数据目录
    static var store: UserDefaults = .standard
    static var domain: String = Bundle.main.bundleIdentifier ?? "com.zoomdraw.app"
    static var supportDir: URL = {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ZoomDraw", isDirectory: true)
    }()
    static var homeDir: String = NSHomeDirectory()

    /// 「导出时包含历史与内容」的开关
    static let includeDataKey = "config.includeData"
    static var includeData: Bool {
        get { UserDefaults.standard.bool(forKey: includeDataKey) }
        set { UserDefaults.standard.set(newValue, forKey: includeDataKey) }
    }

    // MARK: - 数据模型

    struct Package {
        var meta: [String: Any]
        var defaults: [String: Any]
        var files: [String: Data]

        var appVersion: String { meta["appVersion"] as? String ?? "未知" }
        var build: String { meta["build"] as? String ?? "" }
        var exportedAt: Date? { meta["exportedAt"] as? Date }
        var host: String { meta["host"] as? String ?? "" }
        var home: String { meta["home"] as? String ?? "" }
        var includesData: Bool { meta["includesData"] as? Bool ?? false }
        var hasAIKey: Bool { !((defaults["ai.apiKey"] as? String) ?? "").isEmpty }
    }

    enum Failure: LocalizedError {
        case notAConfig
        case tooNew(Int)
        case unsafePath(String)

        var errorDescription: String? {
            switch self {
            case .notAConfig: return "这不是 Jofa 的配置文件（或文件已损坏）"
            case .tooNew(let v): return "这个配置文件来自更新的 Jofa（格式 \(v)），请先把 Jofa 升级到最新版再导入"
            case .unsafePath(let p): return "配置文件里有不安全的路径「\(p)」，已拒绝导入"
            }
        }
    }

    // MARK: - 哪些配置项参与导出

    /// 系统自己维护的、运行状态类的键不导出
    static func isExportable(_ key: String) -> Bool {
        if key.isEmpty || key.contains(" ") { return false }          // 「NSWindow Frame …」「NSStatusItem …」
        for prefix in ["NS", "Apple", "com.apple.", "AK", "WebKit", "_", "config."] where key.hasPrefix(prefix) { return false }
        if key.hasPrefix("perm.") || key.hasPrefix("fm.migrated.") { return false }   // 授权提示状态、迁移标记
        if key.hasSuffix(".axPrompted") { return false }
        if key == "session.v1" || key == "trashOrigins" { return false }              // 会话和这台电脑的废纸篓记录
        if key.hasSuffix(".windowFrame") { return false }                              // 窗口位置与屏幕有关
        return true
    }

    /// 当前这台电脑上会被导出的配置项
    static func currentSettings() -> [String: Any] {
        let all = store.persistentDomain(forName: domain) ?? [:]
        return all.filter { isExportable($0.key) }
    }

    /// 数据目录里算「配置」的文件（总是导出）
    static let configFiles = ["viewstate.json"]
    /// 数据目录里算「历史与内容」的文件和文件夹（勾选后才导出）
    static let dataFiles = ["clipboard.json", "shelf.json", "AIHistory.json", "filesearch-usage.json"]
    static let dataFolders = ["Clipboard", "Shelf"]

    // MARK: - 导出

    static func makePackage(includeData: Bool) throws -> Data {
        let info = Bundle.main.infoDictionary
        let meta: [String: Any] = [
            "format": formatID,
            "schema": schema,
            "appVersion": info?["CFBundleShortVersionString"] as? String ?? "dev",
            "build": info?["CFBundleVersion"] as? String ?? "",
            "exportedAt": Date(),
            "host": Host.current().localizedName ?? ProcessInfo.processInfo.hostName,
            "home": homeDir,
            "includesData": includeData,
        ]
        var files: [String: Data] = [:]
        func add(_ rel: String) {
            let url = supportDir.appendingPathComponent(rel)
            if let d = try? Data(contentsOf: url) { files[rel] = d }
        }
        configFiles.forEach(add)
        if includeData {
            dataFiles.forEach(add)
            for folder in dataFolders {
                // 先解析符号链接（/tmp → /private/tmp 之类），免得枚举出的路径和根路径前缀对不上
                let root = supportDir.appendingPathComponent(folder, isDirectory: true).resolvingSymlinksInPath()
                guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else { continue }
                for case let item as URL in en {
                    let url = item.resolvingSymlinksInPath()
                    guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                          url.path.hasPrefix(root.path + "/") else { continue }
                    let rel = folder + "/" + String(url.path.dropFirst(root.path.count + 1))
                    if let d = try? Data(contentsOf: url) { files[rel] = d }
                }
            }
        }
        let root: [String: Any] = ["meta": meta, "defaults": currentSettings(), "files": files]
        let format: PropertyListSerialization.PropertyListFormat = includeData ? .binary : .xml
        return try PropertyListSerialization.data(fromPropertyList: root, format: format, options: 0)
    }

    // MARK: - 读取与校验

    static func read(_ data: Data) throws -> Package {
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let root = obj as? [String: Any],
              let meta = root["meta"] as? [String: Any],
              meta["format"] as? String == formatID,
              let defaults = root["defaults"] as? [String: Any] else { throw Failure.notAConfig }
        let version = meta["schema"] as? Int ?? 0
        if version > schema { throw Failure.tooNew(version) }
        if version < 1 { throw Failure.notAConfig }
        let files = root["files"] as? [String: Data] ?? [:]
        for rel in files.keys where !isSafeRelativePath(rel) { throw Failure.unsafePath(rel) }
        return Package(meta: meta, defaults: defaults, files: files)
    }

    static func isSafeRelativePath(_ rel: String) -> Bool {
        if rel.isEmpty || rel.hasPrefix("/") || rel.contains("\0") { return false }
        return !rel.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == ".." || $0.isEmpty }
    }

    // MARK: - 用户目录换了（换电脑 / 换账号）时，配置里的路径跟着换

    /// 把文本里的 `oldHome`（含 JSON 里 `\/` 转义的写法）换成 `newHome`。
    /// 只换完整的路径前缀：`/Users/tom` 不会误伤 `/Users/tommy`
    static func remapHome(_ text: String, from old: String, to new: String) -> String {
        guard !old.isEmpty, old != new else { return text }
        var out = text
        let pairs = [(old, new),
                     (old.replacingOccurrences(of: "/", with: "\\/"), new.replacingOccurrences(of: "/", with: "\\/"))]
        for (o, n) in pairs {
            let pattern = NSRegularExpression.escapedPattern(for: o) + "(?=$|[\"/\\\\\\s])"
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out),
                                              withTemplate: NSRegularExpression.escapedTemplate(for: n))
        }
        return out
    }

    static func remap(_ value: Any, from old: String, to new: String) -> Any {
        switch value {
        case let s as String:
            return remapHome(s, from: old, to: new)
        case let a as [Any]:
            return a.map { remap($0, from: old, to: new) }
        case let d as [String: Any]:
            return d.mapValues { remap($0, from: old, to: new) }
        case let data as Data:
            return remapJSONData(data, from: old, to: new)
        default:
            return value
        }
    }

    /// 偏好设置里很多是 JSON 编码后的 Data；只处理看起来是 JSON 文本的
    static func remapJSONData(_ data: Data, from old: String, to new: String) -> Data {
        guard old != new, let text = String(data: data, encoding: .utf8),
              let first = text.first(where: { !$0.isWhitespace }), first == "{" || first == "[" else { return data }
        return remapHome(text, from: old, to: new).data(using: .utf8) ?? data
    }

    // MARK: - 导入

    struct ApplyResult {
        var settingsCount = 0
        var fileCount = 0
        var backup: URL?
    }

    /// 写入配置。先自动备份当前配置；之后需要重启应用才会完全生效
    @discardableResult
    static func apply(_ pkg: Package) throws -> ApplyResult {
        var result = ApplyResult()
        result.backup = try? backupCurrent()

        let oldHome = pkg.home
        let newHome = homeDir

        // 1. 偏好设置：文件里没有的配置项恢复为默认，有的写入
        var incoming: [String: Any] = [:]
        for (k, v) in pkg.defaults where isExportable(k) { incoming[k] = remap(v, from: oldHome, to: newHome) }
        for key in currentSettings().keys where incoming[key] == nil { store.removeObject(forKey: key) }
        for (k, v) in incoming { store.set(v, forKey: k) }
        store.synchronize()
        result.settingsCount = incoming.count

        // 2. 数据目录里的文件
        let fm = FileManager.default
        try fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
        // 包里带了整个文件夹的，先清掉本机的旧内容，免得新旧混在一起
        for folder in dataFolders where pkg.files.keys.contains(where: { $0.hasPrefix(folder + "/") }) {
            try? fm.removeItem(at: supportDir.appendingPathComponent(folder, isDirectory: true))
        }
        for (rel, data) in pkg.files {
            let dst = supportDir.appendingPathComponent(rel)
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            var out = data
            if rel.hasSuffix(".json") { out = remapJSONData(data, from: oldHome, to: newHome) }
            try out.write(to: dst, options: .atomic)
            if rel.hasPrefix("Clipboard/") || rel == "clipboard.json" {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dst.path)
            }
            result.fileCount += 1
        }
        return result
    }

    // MARK: - 自动备份

    static var backupDir: URL { supportDir.appendingPathComponent("Backups", isDirectory: true) }
    static let backupLimit = 10

    /// 把当前配置存成备份（只含设置，不含历史），保留最近几份
    @discardableResult
    static func backupCurrent() throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let url = backupDir.appendingPathComponent("导入前备份-\(f.string(from: Date())).\(fileExtension)")
        try makePackage(includeData: false).write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)

        let all = (try? fm.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let sorted = all.filter { $0.pathExtension == fileExtension }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for old in sorted.dropFirst(backupLimit) { try? fm.removeItem(at: old) }
        return url
    }

    // MARK: - 概要文字

    static func summary(of pkg: Package) -> String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        var lines: [String] = []
        let version = pkg.build.isEmpty ? pkg.appVersion : "\(pkg.appVersion)（build \(pkg.build)）"
        lines.append("来源：Jofa \(version)" + (pkg.host.isEmpty ? "" : "，\(pkg.host)"))
        if let d = pkg.exportedAt { lines.append("导出时间：\(f.string(from: d))") }
        lines.append("包含 \(pkg.defaults.filter { isExportable($0.key) }.count) 项设置"
                     + (pkg.files.isEmpty ? "" : "、\(pkg.files.count) 个文件")
                     + (pkg.includesData ? "（含剪贴板、暂存板、AI 对话等历史与内容）" : ""))
        if pkg.hasAIKey { lines.append("包含 AI 的 API 密钥") }
        if !pkg.home.isEmpty, pkg.home != homeDir { lines.append("用户目录不同（\(pkg.home) → \(homeDir)），配置里的路径会自动换成当前用户的") }
        return lines.joined(separator: "\n")
    }
}

// MARK: - 界面

enum ConfigBackupUI {

    /// 导出：选一个位置保存
    static func export(from window: NSWindow? = nil) {
        let panel = NSSavePanel()
        panel.title = "导出 Jofa 配置"
        panel.prompt = "导出"
        panel.canCreateDirectories = true
        panel.allowsOtherFileTypes = true
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        panel.nameFieldStringValue = "Jofa配置-\(f.string(from: Date())).\(ConfigBackup.fileExtension)"
        if !AISettings.apiKey.isEmpty {
            panel.message = "注意：配置文件里包含 AI 的 API 密钥（明文），请妥善保管，不要发给别人或放到公开位置。"
        }
        NSApp.activate(ignoringOtherApps: true)

        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, var url = panel.url else { return }
            if url.pathExtension.lowercased() != ConfigBackup.fileExtension {
                url.appendPathExtension(ConfigBackup.fileExtension)
            }
            do {
                let data = try ConfigBackup.makePackage(includeData: ConfigBackup.includeData)
                try data.write(to: url, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                ScreenshotToast.show("已导出配置：\(url.lastPathComponent)", duration: 2.4)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                showError("导出失败", error.localizedDescription)
            }
        }
        if let w = window ?? Alerts.hostWindow() { panel.beginSheetModal(for: w, completionHandler: done) }
        else { panel.begin(completionHandler: done) }
    }

    /// 导入：选文件 → 显示概要并确认 → 写入 → 重启
    static func importConfig(from window: NSWindow? = nil) {
        let panel = NSOpenPanel()
        panel.title = "导入 Jofa 配置"
        panel.prompt = "选择"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowsOtherFileTypes = true
        NSApp.activate(ignoringOtherApps: true)

        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            let pkg: ConfigBackup.Package
            do {
                pkg = try ConfigBackup.read(try Data(contentsOf: url))
            } catch {
                showError("无法导入", error.localizedDescription)
                return
            }
            // 选文件的 sheet 收起后再弹确认框
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { confirmAndApply(pkg) }
        }
        if let w = window ?? Alerts.hostWindow() { panel.beginSheetModal(for: w, completionHandler: done) }
        else { panel.begin(completionHandler: done) }
    }

    private static func confirmAndApply(_ pkg: ConfigBackup.Package) {
        Alerts.confirm(
            title: "导入这份配置？",
            message: ConfigBackup.summary(of: pkg)
                + "\n\n导入会覆盖当前的配置；导入前会自动备份当前配置（在「配置」页可以打开备份文件夹）。完成后 Jofa 会自动重启。\n\n系统授权（辅助功能、屏幕录制等）属于这台电脑，不会随配置导入，需要时请重新授权。",
            confirmTitle: "导入并重启") { ok in
            guard ok else { return }
            do {
                try ConfigBackup.apply(pkg)
            } catch {
                showError("导入失败", error.localizedDescription + "\n\n当前配置已在导入前备份，可以在备份文件夹里找回。")
                return
            }
            relaunch()
        }
    }

    /// 重启应用。直接 exit：正常退出时各模块会把内存里的旧数据写回磁盘，把刚导入的文件盖掉
    static func relaunch() {
        MenuBarManager.shared.shutdown()
        let path = Bundle.main.bundlePath.replacingOccurrences(of: "'", with: "'\\''")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open -n '\(path)'"]
        try? p.run()
        exit(0)
    }

    static func openBackupFolder() {
        let dir = ConfigBackup.backupDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    private static func showError(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        Alerts.show(alert)
    }
}
