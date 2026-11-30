import AppKit

extension Notification.Name {
    /// 最近使用列表刷新完成（正在看这个目录的窗格需要重新载入）
    static let recentsUpdated = Notification.Name("Jofa.recentsUpdated")
}

/// 不是真实文件夹、由应用自己给出内容的目录
enum VirtualFolder {
    /// 用一个不会与真实路径冲突的位置作为「最近使用」的地址
    static let recentsPath = "/.jofa/recents"
    static var recents: URL { URL(fileURLWithPath: recentsPath) }

    static func isVirtual(_ url: URL) -> Bool {
        url.standardizedFileURL.path == recentsPath
    }

    static func title(for url: URL) -> String? {
        isVirtual(url) ? "最近使用" : nil
    }
}

/// 废纸篓位置
enum TrashLocation {
    static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
    }

    /// 这个路径是否已经在废纸篓里（在里面再删就是永久删除）
    static func contains(_ url: URL) -> Bool {
        let root = url.deletingLastPathComponent().standardizedFileURL.path
        let trash = self.url.standardizedFileURL.path
        return root == trash || root.hasPrefix(trash + "/")
    }
}

/// 「放回原处」：记住本应用移进废纸篓的文件原来在哪；记录里没有的（别的程序删的）交给访达的「放回原处」
enum TrashRestore {
    private static let key = "trashOrigins"
    private static let limit = 2000

    private static var pairs: [[String]] {
        get { UserDefaults.standard.array(forKey: key) as? [[String]] ?? [] }
        set { UserDefaults.standard.set(Array(newValue.suffix(limit)), forKey: key) }
    }

    static func record(_ moved: [(original: URL, trashed: URL)]) {
        guard !moved.isEmpty else { return }
        var list = pairs
        for m in moved {
            let t = m.trashed.standardizedFileURL.path
            list.removeAll { $0.first == t }
            list.append([t, m.original.standardizedFileURL.path])
        }
        pairs = list
    }

    static func origin(of trashed: URL) -> URL? {
        let t = trashed.standardizedFileURL.path
        guard let pair = pairs.last(where: { $0.first == t }), pair.count == 2 else { return nil }
        return URL(fileURLWithPath: pair[1])
    }

    /// 只有废纸篓最上层的项目才有「原位置」
    static func isTopLevel(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL.path == TrashLocation.url.standardizedFileURL.path
    }

    static func putBack(_ urls: [URL]) -> (restored: [(from: URL, to: URL)], errors: [String]) {
        let fm = FileManager.default
        var restored: [(from: URL, to: URL)] = []
        var errors: [String] = []
        for url in urls {
            guard isTopLevel(url) else {
                errors.append("「\(url.lastPathComponent)」在废纸篓的文件夹里面，只能放回废纸篓最外层的项目")
                continue
            }
            guard fm.fileExists(atPath: url.path) else { continue }
            if let origin = origin(of: url) {
                let dir = origin.deletingLastPathComponent()
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue {
                    let dst = FileOperations.uniqueURL(in: dir, name: origin.lastPathComponent)
                    do {
                        try FileOps.moveItem(from: url, to: dst)
                        restored.append((url, dst))
                        continue
                    } catch {
                        errors.append("「\(url.lastPathComponent)」：\(FileOps.describe(error, from: url, to: dst))")
                        continue
                    }
                }
            }
            // 记录里没有（别的程序删的）或原文件夹已不在：让访达按它自己的记录放回
            if finderPutBack(url) { continue }
            errors.append("找不到「\(url.lastPathComponent)」原来的位置，没有放回")
        }
        return (restored, errors)
    }

    private static func finderPutBack(_ url: URL) -> Bool {
        let script = "tell application \"Finder\" to put back (POSIX file \"\(FileOps.appleScriptEscaped(url.path))\" as alias)"
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        return err == nil && !FileManager.default.fileExists(atPath: url.path)
    }
}

/// 「最近使用」：和访达一样取系统的「上次使用时间」，最近 30 天，最多 300 项
final class RecentsStore {
    static let shared = RecentsStore()

    private let lock = NSLock()
    private var cache: [FileItem] = []
    private var loadedAt = Date.distantPast
    private var running = false
    private var query: NSMetadataQuery?

    private static let maxItems = 300
    private static let days = 30.0
    /// 缓存多久内不再重新查询
    private static let staleAfter: TimeInterval = 20

    /// 立刻可用（可能还是上一次的结果）；需要时会自动在后台刷新
    func items() -> [FileItem] {
        lock.lock()
        var list = cache
        lock.unlock()
        // 缓存可能比磁盘旧：删掉 / 移走的文件不再显示
        let fm = FileManager.default
        let alive = list.filter { fm.fileExists(atPath: $0.url.path) && !TrashLocation.contains($0.url) }
        if alive.count != list.count {
            list = alive
            lock.lock(); cache = alive; lock.unlock()
        }
        refreshIfNeeded()
        return list
    }

    /// 这些文件已经被删除 / 移走：立刻从列表里去掉，并让下一次读取重新查询
    func forget(_ urls: [URL]) {
        let gone = Set(urls.map { $0.standardizedFileURL.path })
        lock.lock()
        cache.removeAll { gone.contains($0.url.standardizedFileURL.path) }
        loadedAt = .distantPast
        lock.unlock()
        DispatchQueue.main.async { NotificationCenter.default.post(name: .recentsUpdated, object: nil) }
    }

    func refreshIfNeeded(force: Bool = false) {
        lock.lock()
        let fresh = Date().timeIntervalSince(loadedAt) < Self.staleAfter
        if running || (!force && fresh) { lock.unlock(); return }
        running = true
        lock.unlock()
        DispatchQueue.main.async { self.startQuery() }
    }

    // MARK: 查询

    private func startQuery() {
        stopQuery()
        let q = NSMetadataQuery()
        q.searchScopes = [NSMetadataQueryUserHomeScope]
        let since = Date().addingTimeInterval(-Self.days * 86400)
        q.predicate = NSPredicate(format: "kMDItemLastUsedDate >= %@", since as NSDate)
        q.sortDescriptors = [NSSortDescriptor(key: "kMDItemLastUsedDate", ascending: false)]
        q.valueListAttributes = [NSMetadataItemPathKey, "kMDItemLastUsedDate"]

        NotificationCenter.default.addObserver(self, selector: #selector(queryFinished(_:)),
                                               name: .NSMetadataQueryDidFinishGathering, object: q)
        NotificationCenter.default.addObserver(self, selector: #selector(queryFinished(_:)),
                                               name: .NSMetadataQueryDidUpdate, object: q)
        query = q
        q.start()

        // 索引没开或迟迟不返回时，别让 running 一直卡住
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self, weak q] in
            guard let self, let q, q === self.query, self.running else { return }
            self.finish(q)
        }
    }

    private func stopQuery() {
        if let q = query {
            q.stop()
            NotificationCenter.default.removeObserver(self, name: .NSMetadataQueryDidFinishGathering, object: q)
            NotificationCenter.default.removeObserver(self, name: .NSMetadataQueryDidUpdate, object: q)
        }
        query = nil
    }

    @objc private func queryFinished(_ note: Notification) {
        guard let q = note.object as? NSMetadataQuery, q === query else { return }
        finish(q)
    }

    private func finish(_ q: NSMetadataQuery) {
        q.disableUpdates()
        var found: [(date: Date, item: FileItem)] = []
        for case let result as NSMetadataItem in q.results {
            guard let path = result.value(forAttribute: NSMetadataItemPathKey) as? String else { continue }
            let url = URL(fileURLWithPath: path)
            guard !TrashLocation.contains(url) else { continue }
            let item = FileItem(url: url)
            guard !item.isDirectory, FileManager.default.fileExists(atPath: path) else { continue }
            let date = result.value(forAttribute: "kMDItemLastUsedDate") as? Date ?? .distantPast
            found.append((date, item))
        }
        found.sort { $0.date > $1.date }
        var seen = Set<String>()
        let list = found.compactMap { entry -> FileItem? in
            let path = entry.item.url.standardizedFileURL.path
            return seen.insert(path).inserted ? entry.item : nil
        }
        q.enableUpdates()

        lock.lock()
        cache = Array(list.prefix(Self.maxItems))
        loadedAt = Date()
        running = false
        lock.unlock()

        stopQuery()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .recentsUpdated, object: nil)
        }
    }
}
