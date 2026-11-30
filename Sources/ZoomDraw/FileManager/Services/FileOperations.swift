import AppKit

struct TransferJob {
    let source: URL
    let destination: URL
    let replaceExisting: Bool
}

enum ConflictResolution {
    case replace, keepBoth, skip
}

/// “剪切”状态：只有当系统剪贴板内容没有再变化时，粘贴才视为移动
enum FileClipboard {
    static var cutChangeCount: Int?
}

enum FileOperations {
    /// 生成不与现有文件冲突的 URL。copySuffix 不为空时形如“名称 副本.ext”，否则“名称 2.ext”
    static func uniqueURL(in directory: URL, name: String, copySuffix: String? = nil) -> URL {
        let fm = FileManager.default
        let first = directory.appendingPathComponent(name)
        guard fm.fileExists(atPath: first.path) else { return first }

        let ns = name as NSString
        let ext = ns.pathExtension
        let base = ns.deletingPathExtension
        var n = copySuffix == nil ? 2 : 1
        while true {
            var stem = base
            if let suffix = copySuffix {
                stem += " \(suffix)"
                if n > 1 { stem += " \(n)" }
            } else {
                stem += " \(n)"
            }
            let candidate = directory.appendingPathComponent(ext.isEmpty ? stem : "\(stem).\(ext)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    /// 移到废纸篓，返回错误与成功项（用于撤销）
    static func trash(_ urls: [URL]) -> (errors: [String], moved: [(original: URL, trashed: URL)]) {
        var errors: [String] = []
        var moved: [(original: URL, trashed: URL)] = []
        for url in urls {
            // 已经不在了（比如「最近使用」里的旧记录）：没什么可删的，不算失败
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            do {
                var result: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &result)
                if let result { moved.append((url, result as URL)) }
            } catch {
                errors.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        TrashRestore.record(moved)
        RecentsStore.shared.forget(urls)
        return (errors, moved)
    }

    // MARK: - 拖拽辅助

    static func fileURLs(from pasteboard: NSPasteboard) -> [URL]? {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
    }

    /// 应用内拖拽默认移动，按住 ⌥ 复制；来自其他应用的拖拽一律复制
    static func dropOperation(urls: [URL], destination: URL, info: NSDraggingInfo) -> NSDragOperation {
        let dest = destination.standardizedFileURL
        for url in urls {
            let src = url.standardizedFileURL
            if dest.path == src.path || dest.path.hasPrefix(src.path + "/") { return [] }
        }
        let isLocal = info.draggingSource != nil
        let copy = !isLocal || NSEvent.modifierFlags.contains(.option)
        if !copy, urls.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL.path == dest.path }) {
            return []
        }
        return copy ? .copy : .move
    }
}
