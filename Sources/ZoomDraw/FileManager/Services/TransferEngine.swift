import Foundation
import Darwin

struct CancelledError: Error {}

struct TransferResult {
    var moved: [(from: URL, to: URL)] = []
    var copied: [URL] = []
    var replaced: [(original: URL, trashed: URL)] = []
    var errors: [String] = []
}

private final class CopyContext {
    let task: FileTask
    var accounted: Int64 = 0
    init(_ task: FileTask) { self.task = task }
}

/// copyfile 进度回调：累计已复制字节，并支持取消
private let copyProgressCallback: copyfile_callback_t = { what, stage, state, _, _, context in
    guard let context else { return COPYFILE_CONTINUE }
    let ctx = Unmanaged<CopyContext>.fromOpaque(context).takeUnretainedValue()
    if ctx.task.isCancelled { return COPYFILE_QUIT }
    if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS {
        var copied: off_t = 0
        copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
        let delta = Int64(copied) - ctx.accounted
        if delta > 0 {
            ctx.task.add(bytes: delta)
            ctx.accounted = Int64(copied)
        }
    }
    return COPYFILE_CONTINUE
}

/// 带进度、可取消的复制/移动实现
enum TransferEngine {
    static func perform(_ jobs: [TransferJob], move: Bool, task: FileTask) -> TransferResult {
        let fm = FileManager.default
        var result = TransferResult()

        // 只有需要逐字节复制的才统计总量（同卷移动是瞬间完成的）
        var bytes: Int64 = 0
        for job in jobs where !move || !sameVolume(job.source, job.destination.deletingLastPathComponent()) {
            bytes += totalSize(of: job.source)
        }
        task.setTotals(items: jobs.count, bytes: bytes)

        for job in jobs {
            if task.isCancelled { break }
            task.setCurrent(job.source.lastPathComponent)
            var trashedExisting: (original: URL, trashed: URL)?

            do {
                if job.replaceExisting, fm.fileExists(atPath: job.destination.path) {
                    var trashed: NSURL?
                    try fm.trashItem(at: job.destination, resultingItemURL: &trashed)
                    if let trashed { trashedExisting = (job.destination, trashed as URL) }
                }

                if move {
                    if sameVolume(job.source, job.destination.deletingLastPathComponent()) {
                        try FileOps.moveItem(from: job.source, to: job.destination)
                    } else {
                        try copyTree(job.source, to: job.destination, task: task)
                        try fm.removeItem(at: job.source)
                    }
                    result.moved.append((job.source, job.destination))
                } else {
                    try copyTree(job.source, to: job.destination, task: task)
                    result.copied.append(job.destination)
                }
                if let trashedExisting { result.replaced.append(trashedExisting) }
            } catch is CancelledError {
                try? fm.removeItem(at: job.destination)
                if let trashedExisting { _ = UndoStack.restore([trashedExisting]) }
                break
            } catch {
                result.errors.append("\(job.source.lastPathComponent)：\(FileOps.describe(error, from: job.source, to: job.destination))")
                if let trashedExisting { _ = UndoStack.restore([trashedExisting]) }
            }
            task.itemDone()
        }
        return result
    }

    // MARK: - 复制

    private static func copyTree(_ src: URL, to dst: URL, task: FileTask) throws {
        if task.isCancelled { throw CancelledError() }
        let fm = FileManager.default
        let values = try src.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])

        if values.isSymbolicLink == true {
            try fm.copyItem(at: src, to: dst)
        } else if values.isDirectory == true {
            try fm.createDirectory(at: dst, withIntermediateDirectories: false)
            for child in try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil, options: []) {
                try copyTree(child, to: dst.appendingPathComponent(child.lastPathComponent), task: task)
            }
            // 文件夹自身的权限、时间、扩展属性（在子项写入之后再复制，避免修改时间被覆盖）
            _ = src.path.withCString { s in dst.path.withCString { d in copyfile(s, d, nil, copyfile_flags_t(COPYFILE_METADATA)) } }
        } else {
            try copyFile(src, to: dst, task: task)
        }
    }

    private static func copyFile(_ src: URL, to dst: URL, task: FileTask) throws {
        let size = Int64((try? src.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let ctx = CopyContext(task)
        guard let state = copyfile_state_alloc() else { throw CocoaError(.fileWriteUnknown) }
        defer { copyfile_state_free(state) }

        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(copyProgressCallback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(ctx).toOpaque())

        // 优先 APFS 克隆（瞬间完成、不占额外空间），失败自动回退为普通复制
        let flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_CLONE)
        let status = src.path.withCString { s in dst.path.withCString { d in copyfile(s, d, state, flags) } }
        if status != 0 {
            let code = errno
            if task.isCancelled { throw CancelledError() }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                          userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(code))])
        }
        let remaining = size - ctx.accounted
        if remaining > 0 { task.add(bytes: remaining) }
    }

    // MARK: - 工具

    static func totalSize(of url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        var total: Int64 = 0
        guard let en = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey], options: [], errorHandler: { _, _ in true }) else { return 0 }
        while let obj = en.nextObject() {
            guard let file = obj as? URL else { continue }
            let v = try? file.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            if v?.isDirectory != true { total += Int64(v?.fileSize ?? 0) }
        }
        return total
    }

    private static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        guard let ia = try? a.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier,
              let ib = try? b.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier else { return false }
        return ia.isEqual(ib)
    }
}
