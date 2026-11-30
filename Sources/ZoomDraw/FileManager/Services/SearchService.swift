import Foundation
import UniformTypeIdentifiers

// MARK: - 筛选条件

enum KindFilter: Int, CaseIterable {
    case all, folder, image, video, audio, document, archive

    var title: String { ["全部类型", "文件夹", "图片", "视频", "音频", "文档", "压缩包"][rawValue] }

    private static let documentExtensions: Set<String> = [
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "txt", "md", "rtf", "csv",
    ]
    private static let archiveExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "dmg", "iso",
    ]

    func matches(_ item: FileItem) -> Bool {
        let ext = item.url.pathExtension.lowercased()
        switch self {
        case .all: return true
        case .folder: return item.isNavigable
        case .image: return item.conforms(to: .image)
        case .video: return item.conforms(to: .movie)
        case .audio: return item.conforms(to: .audio)
        case .document:
            return !item.isNavigable && (item.conforms(to: .pdf) || item.conforms(to: .text)
                || item.conforms(to: .presentation) || item.conforms(to: .spreadsheet)
                || Self.documentExtensions.contains(ext))
        case .archive:
            return item.conforms(to: .archive) || Self.archiveExtensions.contains(ext)
        }
    }
}

enum SizeFilter: Int, CaseIterable {
    case all, over1M, over10M, over100M, over1G

    var title: String { ["任意大小", "大于 1 MB", "大于 10 MB", "大于 100 MB", "大于 1 GB"][rawValue] }

    var minBytes: Int64 {
        [0, 1_000_000, 10_000_000, 100_000_000, 1_000_000_000][rawValue]
    }
}

enum DateFilter: Int, CaseIterable {
    case all, today, week, month, year

    var title: String { ["任意时间", "今天", "最近 7 天", "最近 30 天", "今年"][rawValue] }

    var cutoff: Date? {
        let cal = Calendar.current
        let now = Date()
        switch self {
        case .all: return nil
        case .today: return cal.startOfDay(for: now)
        case .week: return cal.date(byAdding: .day, value: -7, to: now)
        case .month: return cal.date(byAdding: .day, value: -30, to: now)
        case .year: return cal.date(from: cal.dateComponents([.year], from: now))
        }
    }
}

struct SearchFilters: Equatable {
    var kind: KindFilter = .all
    var size: SizeFilter = .all
    var date: DateFilter = .all

    func matches(_ item: FileItem) -> Bool {
        guard kind.matches(item) else { return false }
        if size != .all {
            guard !item.isDirectory, (item.size ?? 0) >= size.minBytes else { return false }
        }
        if let cutoff = date.cutoff {
            guard let modified = item.modificationDate, modified >= cutoff else { return false }
        }
        return true
    }
}

// MARK: - 递归搜索

final class SearchSession {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }
}

enum SearchService {
    /// 递归遍历子目录按文件名匹配。onBatch / onFinish 均在主线程回调。
    @discardableResult
    static func start(root: URL, query: String, showHidden: Bool, limit: Int = 5000,
                      onBatch: @escaping ([FileItem]) -> Void,
                      onFinish: @escaping (_ truncated: Bool) -> Void) -> SearchSession {
        let session = SearchSession()

        DispatchQueue.global(qos: .userInitiated).async {
            var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
            if !showHidden { options.insert(.skipsHiddenFiles) }

            guard let enumerator = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: nil, options: options, errorHandler: { _, _ in true }
            ) else {
                DispatchQueue.main.async { if !session.isCancelled { onFinish(false) } }
                return
            }

            var batch: [FileItem] = []
            var total = 0
            var lastFlush = Date()

            func flush() {
                guard !batch.isEmpty else { return }
                let out = batch
                batch.removeAll()
                lastFlush = Date()
                DispatchQueue.main.async { if !session.isCancelled { onBatch(out) } }
            }

            while let object = enumerator.nextObject() {
                if session.isCancelled { return }
                guard let url = object as? URL else { continue }
                if url.lastPathComponent.localizedCaseInsensitiveContains(query) {
                    batch.append(FileItem(url: url))
                    total += 1
                    if total >= limit { break }
                }
                if batch.count >= 100 || (!batch.isEmpty && Date().timeIntervalSince(lastFlush) > 0.3) {
                    flush()
                }
            }
            flush()
            let truncated = total >= limit
            DispatchQueue.main.async { if !session.isCancelled { onFinish(truncated) } }
        }
        return session
    }
}

// MARK: - 文件夹大小

enum FolderSize {
    /// 后台计算若干文件/文件夹的总大小，shouldCancel 为 true 时中止
    static func compute(_ urls: [URL], shouldCancel: @escaping () -> Bool, completion: @escaping (Int64) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            var total: Int64 = 0
            for url in urls {
                if shouldCancel() { return }
                total += sizeOf(url, shouldCancel: shouldCancel)
            }
            if shouldCancel() { return }
            DispatchQueue.main.async { completion(total) }
        }
    }

    private static func sizeOf(_ url: URL, shouldCancel: () -> Bool) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        var total: Int64 = 0
        guard let en = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
                                     options: [], errorHandler: { _, _ in true }) else { return 0 }
        var count = 0
        while let object = en.nextObject() {
            count += 1
            if count % 512 == 0, shouldCancel() { return total }
            guard let file = object as? URL else { continue }
            let v = try? file.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            if v?.isDirectory != true { total += Int64(v?.fileSize ?? 0) }
        }
        return total
    }
}
