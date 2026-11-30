import AppKit

extension Notification.Name {
    static let contextMenuChanged = Notification.Name("ZoomDraw.contextMenuChanged")
}

// MARK: - 菜单项

/// 右键菜单能出现的场景
enum ContextKind: String {
    case blank   // 空白处（访达窗口 / 桌面）
    case files   // 选中了文件或文件夹
    case text    // 选中了文字
    case image   // 选中了图片
    case none    // 什么也没检测到

    var title: String {
        switch self {
        case .blank: return "空白处"
        case .files: return "文件 / 文件夹"
        case .text: return "文字"
        case .image: return "图片"
        case .none: return ""
        }
    }
}

enum ContextItemID: String, Codable, CaseIterable {
    case newFile, newFolder, gotoFolder, terminal
    case addToShelf, sendTo, saveToFolder, compress, extract
    case openWith, copyAbsPath, copyPath, reveal, copyText
    case rename, trash
    /// 只在废纸篓里的文件上出现
    case putBack
    /// 只在 ZoomDraw 自带的文件管理器里出现：访达等其他应用的右键菜单里本来就有拷贝 / 剪切 / 粘贴
    case fmCopy, fmCut, fmPaste

    var title: String {
        switch self {
        case .newFile: return "新建文件"
        case .newFolder: return "新建文件夹"
        case .gotoFolder: return "常用目录"
        case .terminal: return "在 Shell 中打开当前路径"
        case .addToShelf: return "加入暂存板"
        case .sendTo: return "发送到"
        case .saveToFolder: return "保存到文件夹"
        case .compress: return "压缩为"
        case .extract: return "解压"
        case .openWith: return "打开方式"
        case .copyAbsPath: return "复制绝对路径"
        case .copyPath: return "复制路径"
        case .reveal: return "在访达中显示"
        case .copyText: return "复制为纯文本"
        case .rename: return "重命名…"
        case .trash: return "移到废纸篓"
        case .putBack: return "放回原处"
        case .fmCopy: return "拷贝"
        case .fmCut: return "剪切"
        case .fmPaste: return "粘贴"
        }
    }

    var symbol: String {
        switch self {
        case .newFile: return "doc.badge.plus"
        case .newFolder: return "folder.badge.plus"
        case .gotoFolder: return "star"
        case .terminal: return "terminal"
        case .addToShelf: return "tray.and.arrow.down"
        case .sendTo: return "paperplane"
        case .saveToFolder: return "square.and.arrow.down"
        case .compress: return "doc.zipper"
        case .extract: return "archivebox"
        case .openWith: return "square.grid.2x2"
        case .copyAbsPath: return "doc.on.doc"
        case .copyPath: return "link"
        case .reveal: return "folder"
        case .copyText: return "textformat"
        case .rename: return "pencil"
        case .trash: return "trash"
        case .putBack: return "arrow.uturn.backward"
        case .fmCopy: return "doc.on.doc"
        case .fmCut: return "scissors"
        case .fmPaste: return "doc.on.clipboard"
        }
    }

    /// 只在文件管理器里出现的项
    var fileManagerOnly: Bool {
        switch self {
        case .fmCopy, .fmCut, .fmPaste: return true
        default: return false
        }
    }

    /// 出现在哪些场景
    var contexts: [ContextKind] {
        switch self {
        case .newFile, .newFolder, .gotoFolder: return [.blank]
        case .terminal: return [.blank, .files]
        case .addToShelf: return [.files, .text, .image]
        case .copyAbsPath: return [.blank, .files]
        case .sendTo, .compress, .extract, .openWith, .copyPath, .reveal, .rename, .trash, .putBack: return [.files]
        case .saveToFolder: return [.text, .image]
        case .copyText: return [.text]
        case .fmCopy, .fmCut: return [.files]
        case .fmPaste: return [.blank, .files]
        }
    }

    /// 相邻的菜单项分组不同时，中间插入分隔线
    var group: Int {
        switch self {
        case .newFile, .newFolder: return 0
        case .gotoFolder, .terminal: return 1
        case .addToShelf, .sendTo, .saveToFolder, .compress, .extract: return 2
        case .openWith, .copyAbsPath, .copyPath, .reveal, .copyText: return 3
        case .fmCopy, .fmCut, .fmPaste: return 5
        case .rename, .trash, .putBack: return 4
        }
    }

    var contextsText: String {
        contexts.map(\.title).joined(separator: "、")
            + (fileManagerOnly ? "（仅文件管理器）" : "")
            + (self == .putBack ? "（仅废纸篓里）" : "")
    }

    /// 默认的字母快捷键（弹出菜单后直接按这个键）；同一场景里的菜单项不能重复
    var defaultKey: String {
        switch self {
        case .newFile: return "N"
        case .newFolder: return "F"
        case .gotoFolder: return "G"
        case .terminal: return "T"
        case .addToShelf: return "S"
        case .sendTo: return "M"
        case .saveToFolder: return "V"
        case .compress: return "Z"
        case .extract: return "U"
        case .openWith: return "O"
        case .copyAbsPath: return "P"
        case .copyPath: return "L"
        case .reveal: return "H"
        case .copyText: return "C"
        case .rename: return "R"
        case .trash: return "D"
        case .putBack: return "B"
        case .fmCopy: return "C"
        case .fmCut: return "X"
        case .fmPaste: return "V"
        }
    }
}

struct ContextItemConfig: Codable, Equatable {
    var id: ContextItemID
    var enabled: Bool
    /// 自定义快捷键：nil 表示用默认键，空字符串表示不设快捷键
    var key: String?
}

// MARK: - 新建文件模板

struct ContextTemplate: Codable, Equatable, Identifiable {
    enum Source: String, Codable {
        case builtin   // 应用自带的空白 Office 文件
        case text      // 直接写入初始文本
        case file      // 复制用户指定的模板文件
    }

    var id = UUID()
    var name: String
    var ext: String
    var baseName: String
    var enabled: Bool
    var source: Source
    var builtinKey = ""
    var path = ""
    var text = ""

    init(name: String, ext: String, baseName: String, enabled: Bool = true, source: Source,
         builtinKey: String = "", path: String = "", text: String = "") {
        self.name = name; self.ext = ext; self.baseName = baseName; self.enabled = enabled
        self.source = source; self.builtinKey = builtinKey; self.path = path; self.text = text
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        ext = try c.decodeIfPresent(String.self, forKey: .ext) ?? ""
        baseName = try c.decodeIfPresent(String.self, forKey: .baseName) ?? "未命名"
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        source = (try? c.decodeIfPresent(Source.self, forKey: .source)) ?? .text
        builtinKey = try c.decodeIfPresent(String.self, forKey: .builtinKey) ?? ""
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
    }

    /// 生成的完整文件名（不含重名处理）
    var fileName: String {
        let b = baseName.trimmingCharacters(in: .whitespaces).isEmpty ? "未命名" : baseName
        let e = ext.trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespaces))
        return e.isEmpty ? b : "\(b).\(e)"
    }

    var sourceText: String {
        switch source {
        case .builtin: return "内置模板文件"
        case .text: return text.isEmpty ? "空白文件" : "初始文本"
        case .file: return path.isEmpty ? "未选择文件" : (path as NSString).lastPathComponent
        }
    }

    var validationError: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "名称不能为空" }
        if baseName.contains("/") || ext.contains("/") { return "文件名不能包含 /" }
        if source == .file {
            if path.isEmpty { return "还没有选择模板文件" }
            if !FileManager.default.fileExists(atPath: path) { return "模板文件不存在" }
        }
        return nil
    }

    static let presets: [ContextTemplate] = [
        ContextTemplate(name: "Word 文档", ext: "docx", baseName: "未命名文档", source: .builtin, builtinKey: "docx"),
        ContextTemplate(name: "Excel 表格", ext: "xlsx", baseName: "未命名表格", source: .builtin, builtinKey: "xlsx"),
        ContextTemplate(name: "PowerPoint 演示文稿", ext: "pptx", baseName: "未命名演示文稿", source: .builtin, builtinKey: "pptx"),
        ContextTemplate(name: "文本文档", ext: "txt", baseName: "未命名文本", source: .text),
        ContextTemplate(name: "Markdown 文档", ext: "md", baseName: "未命名文档", source: .text, text: "# \n"),
        ContextTemplate(name: "HTML 网页", ext: "html", baseName: "index", enabled: false, source: .text,
                        text: "<!DOCTYPE html>\n<html lang=\"zh-CN\">\n<head>\n<meta charset=\"utf-8\">\n<title></title>\n</head>\n<body>\n\n</body>\n</html>\n"),
        ContextTemplate(name: "Python 脚本", ext: "py", baseName: "script", enabled: false, source: .text,
                        text: "#!/usr/bin/env python3\n\n"),
        ContextTemplate(name: "Shell 脚本", ext: "sh", baseName: "script", enabled: false, source: .text,
                        text: "#!/bin/bash\n\n"),
        ContextTemplate(name: "JSON 文件", ext: "json", baseName: "data", enabled: false, source: .text, text: "{\n  \n}\n"),
        ContextTemplate(name: "空白文件（无扩展名）", ext: "", baseName: "未命名", enabled: false, source: .text),
    ]
}

// MARK: - 常用目录

struct ContextFolder: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var path: String

    var url: URL { URL(fileURLWithPath: path) }
    var exists: Bool { FileManager.default.fileExists(atPath: path) }

    init(name: String, path: String) { self.name = name; self.path = path }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
    }

    static var presets: [ContextFolder] {
        let home = NSHomeDirectory()
        return [
            ContextFolder(name: "桌面", path: home + "/Desktop"),
            ContextFolder(name: "下载", path: home + "/Downloads"),
            ContextFolder(name: "文稿", path: home + "/Documents"),
        ]
    }
}

// MARK: - 设置

enum ContextMenuSettings {
    enum AfterCreate: String, CaseIterable {
        case rename, open, none
        var title: String {
            switch self {
            case .rename: return "选中并进入重命名"
            case .open: return "用默认应用打开"
            case .none: return "只创建，不做其他事"
            }
        }
    }

    private static let d = UserDefaults.standard

    private static func bool(_ key: String, _ def: Bool) -> Bool {
        d.object(forKey: key) == nil ? def : d.bool(forKey: key)
    }

    private static func post() { NotificationCenter.default.post(name: .contextMenuChanged, object: nil) }

    // 触发方式
    static var enabled: Bool {
        get { bool("ctx.enabled", true) }
        set { d.set(newValue, forKey: "ctx.enabled"); post() }
    }
    static var optionClick: Bool {
        get { bool("ctx.optionClick", true) }
        set { d.set(newValue, forKey: "ctx.optionClick"); post() }
    }
    static var longPress: Bool {
        get { bool("ctx.longPressOn", false) }
        set { d.set(newValue, forKey: "ctx.longPressOn"); post() }
    }
    static var longPressDelay: Double {
        get { d.object(forKey: "ctx.longPressDelay") == nil ? 0.4 : d.double(forKey: "ctx.longPressDelay") }
        set { d.set(newValue, forKey: "ctx.longPressDelay"); post() }
    }
    static var replace: Bool {
        get { bool("ctx.replace", false) }
        set { d.set(newValue, forKey: "ctx.replace"); post() }
    }
    static var replaceApps: [String] {
        get { d.stringArray(forKey: "ctx.replaceApps") ?? ["com.apple.finder"] }
        set { d.set(newValue, forKey: "ctx.replaceApps"); post() }
    }
    static var blockedApps: [String] {
        get { d.stringArray(forKey: "ctx.blockedApps") ?? [] }
        set { d.set(newValue, forKey: "ctx.blockedApps"); post() }
    }

    // 行为
    static var sendToMove: Bool {
        get { bool("ctx.sendToMove", true) }
        set { d.set(newValue, forKey: "ctx.sendToMove"); post() }
    }
    static var afterCreate: AfterCreate {
        get { AfterCreate(rawValue: d.string(forKey: "ctx.afterCreate") ?? "") ?? .rename }
        set { d.set(newValue.rawValue, forKey: "ctx.afterCreate"); post() }
    }

    /// 永远不触发的应用：系统界面、本应用，以及自带右键菜单设置的文件管理器（QSpace）
    private static let builtInBlocked: Set<String> = [
        "com.apple.dock", "com.apple.systemuiserver", "com.apple.controlcenter",
        "com.apple.notificationcenterui", "com.apple.loginwindow", "com.apple.Spotlight",
    ]

    static func isBlocked(bundleID: String) -> Bool {
        if bundleID == Bundle.main.bundleIdentifier { return true }
        if builtInBlocked.contains(bundleID) { return true }
        if bundleID.lowercased().contains("qspace") { return true }
        return blockedApps.contains(bundleID)
    }

    // 菜单项
    private static let itemsKey = "ctx.items"

    static var defaultItems: [ContextItemConfig] {
        ContextItemID.allCases.map { ContextItemConfig(id: $0, enabled: true) }
    }

    static var items: [ContextItemConfig] {
        get {
            var list = load([ContextItemConfig].self, itemsKey) ?? defaultItems
            // 后续版本新增的菜单项，放在它在默认顺序里前一项的后面
            let all = ContextItemID.allCases
            for (i, id) in all.enumerated() where !list.contains(where: { $0.id == id }) {
                let prev = all[..<i].reversed().compactMap { p in list.firstIndex(where: { $0.id == p }) }.first
                list.insert(ContextItemConfig(id: id, enabled: true), at: prev.map { $0 + 1 } ?? 0)
            }
            return list
        }
        set { save(newValue, itemsKey) }
    }

    // 菜单项快捷键
    /// 实际生效的字母（大写）；空字符串表示没有
    static func effectiveKey(_ cfg: ContextItemConfig) -> String { (cfg.key ?? cfg.id.defaultKey).uppercased() }

    /// 字母 → 键码（只允许 A–Z；数字键留给子菜单选项）
    static let letterCodes: [String: UInt32] = [
        "A": 0, "S": 1, "D": 2, "F": 3, "H": 4, "G": 5, "Z": 6, "X": 7, "C": 8, "V": 9,
        "B": 11, "Q": 12, "W": 13, "E": 14, "R": 15, "Y": 16, "T": 17,
        "O": 31, "U": 32, "I": 34, "P": 35, "L": 37, "J": 38, "K": 40, "N": 45, "M": 46,
    ]
    static let lettersByCode: [UInt32: String] = Dictionary(uniqueKeysWithValues: letterCodes.map { ($0.value, $0.key) })
    /// 数字键的键码 → 数字
    static let digitCodes: [UInt32: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

    /// 在同一场景里已经占用了这个键的另一个菜单项
    static func conflict(for id: ContextItemID, key: String, in list: [ContextItemConfig]) -> ContextItemID? {
        guard !key.isEmpty else { return nil }
        for other in list where other.id != id && effectiveKey(other) == key {
            if !Set(other.id.contexts.map(\.rawValue)).isDisjoint(with: id.contexts.map(\.rawValue)) { return other.id }
        }
        return nil
    }

    // 模板
    static var templates: [ContextTemplate] {
        get { load([ContextTemplate].self, "ctx.templates") ?? ContextTemplate.presets }
        set { save(newValue, "ctx.templates") }
    }

    // 常用目录
    static var folders: [ContextFolder] {
        get { load([ContextFolder].self, "ctx.folders") ?? ContextFolder.presets }
        set { save(newValue, "ctx.folders") }
    }

    // 发送到：最近用过的目标目录（不需要额外配置空间，选过就记住）
    private static let recentSendKey = "ctx.recentSendTargets"

    static var recentSendPaths: [String] {
        get { d.stringArray(forKey: recentSendKey) ?? [] }
        set { d.set(Array(newValue.prefix(8)), forKey: recentSendKey) }
    }

    static func rememberSendTarget(_ folder: URL) {
        let path = folder.standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: path) else { return }
        var list = recentSendPaths.filter { $0 != path }
        list.insert(path, at: 0)
        recentSendPaths = list
    }

    /// 最近用过、但还不在「常用目录」里的目标
    static func recentSendTargets(excluding known: [String], limit: Int = 4) -> [ContextFolder] {
        recentSendPaths
            .filter { path in !known.contains(path) }
            .prefix(limit)
            .compactMap { path in
                guard FileManager.default.fileExists(atPath: path) else { return nil }
                return ContextFolder(name: FileManager.default.displayName(atPath: path), path: path)
            }
    }

    private static func load<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        guard let data = d.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { d.set(data, forKey: key) }
        post()
    }

    static func appName(for bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return bundleID
    }
}
