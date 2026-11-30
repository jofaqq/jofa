import AppKit

/// 粘贴、拖拽、跨窗格共用的传输入口：处理同名冲突，然后在后台执行并显示进度
enum FileTransfer {
    static func run(urls: [URL], to destination: URL, move: Bool) {
        let dest = destination.standardizedFileURL
        let fm = FileManager.default
        var jobs: [TransferJob] = []
        var errors: [String] = []
        var applyAll: ConflictResolution?

        for url in urls {
            let src = url.standardizedFileURL
            let name = src.lastPathComponent

            if dest.path == src.path || dest.path.hasPrefix(src.path + "/") {
                errors.append("\(name)：不能把文件夹放进它自己里面")
                continue
            }

            if src.deletingLastPathComponent().path == dest.path {
                if move { continue }
                let copy = FileOperations.uniqueURL(in: dest, name: name, copySuffix: "副本")
                jobs.append(TransferJob(source: src, destination: copy, replaceExisting: false))
                continue
            }

            var target = dest.appendingPathComponent(name)
            var replace = false
            if fm.fileExists(atPath: target.path) {
                let resolution = applyAll ?? askConflict(name: name, multiple: urls.count > 1, applyAll: &applyAll)
                switch resolution {
                case .skip: continue
                case .keepBoth: target = FileOperations.uniqueURL(in: dest, name: name)
                case .replace: replace = true
                }
            }
            jobs.append(TransferJob(source: src, destination: target, replaceExisting: replace))
        }

        guard !jobs.isEmpty else {
            presentErrors(errors)
            return
        }

        let verb = move ? "移动" : "复制"
        let task = FileTask(title: jobs.count == 1 ? "\(verb)“\(jobs[0].source.lastPathComponent)”" : "\(verb) \(jobs.count) 项")
        TaskCenter.shared.add(task)

        DispatchQueue.global(qos: .userInitiated).async {
            let result = TransferEngine.perform(jobs, move: move, task: task)
            DispatchQueue.main.async {
                TaskCenter.shared.finish(task)
                registerUndo(result, move: move)
                presentErrors(errors + result.errors)
            }
        }
    }

    private static func registerUndo(_ result: TransferResult, move: Bool) {
        if move, !result.moved.isEmpty {
            let moved = result.moved
            let replaced = result.replaced
            UndoStack.shared.push("移动 \(moved.count) 项") {
                var errors = UndoStack.moveBack(moved)
                errors += UndoStack.restore(replaced)
                return errors
            }
        } else if !move, !result.copied.isEmpty {
            let copied = result.copied
            let replaced = result.replaced
            UndoStack.shared.push("复制 \(copied.count) 项") {
                var errors = FileOperations.trash(copied).errors
                errors += UndoStack.restore(replaced)
                return errors
            }
        }
    }

    /// 移到废纸篓（可撤销）
    static func trash(_ urls: [URL]) {
        let missing = urls.filter { !FileManager.default.fileExists(atPath: $0.path) }
        if missing.count == urls.count {
            ScreenshotToast.show(urls.count == 1 ? "「\(urls[0].lastPathComponent)」已经不存在，已从列表移除" : "这些文件已经不存在，已从列表移除", duration: 2.4)
        }
        let result = FileOperations.trash(urls)
        if !result.moved.isEmpty {
            let moved = result.moved
            UndoStack.shared.push("移到废纸篓") { UndoStack.restore(moved) }
        }
        presentErrors(result.errors)
    }

    /// 立即删除（后台执行，可取消）
    static func delete(_ urls: [URL]) {
        let task = FileTask(title: urls.count == 1 ? "删除“\(urls[0].lastPathComponent)”" : "删除 \(urls.count) 项")
        task.setTotals(items: urls.count, bytes: 0)
        TaskCenter.shared.add(task)

        DispatchQueue.global(qos: .userInitiated).async {
            var errors: [String] = []
            for url in urls {
                if task.isCancelled { break }
                task.setCurrent(url.lastPathComponent)
                guard FileManager.default.fileExists(atPath: url.path) else { task.itemDone(); continue }
                do { try FileManager.default.removeItem(at: url) }
                catch { errors.append("\(url.lastPathComponent)：\(error.localizedDescription)") }
                task.itemDone()
            }
            DispatchQueue.main.async {
                TaskCenter.shared.finish(task)
                RecentsStore.shared.forget(urls)
                presentErrors(errors)
            }
        }
    }

    private static func askConflict(name: String, multiple: Bool, applyAll: inout ConflictResolution?) -> ConflictResolution {
        let alert = NSAlert()
        alert.messageText = "“\(name)”已存在于目标位置"
        alert.informativeText = "要替换它吗？替换的文件会被移到废纸篓。"
        alert.addButton(withTitle: "替换")
        alert.addButton(withTitle: "保留两者")
        alert.addButton(withTitle: "跳过")
        if multiple {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "对剩余项目都这样处理"
        }
        let result: ConflictResolution
        switch alert.runModal() {
        case .alertFirstButtonReturn: result = .replace
        case .alertSecondButtonReturn: result = .keepBoth
        default: result = .skip
        }
        if alert.suppressionButton?.state == .on { applyAll = result }
        return result
    }

    static func presentErrors(_ errors: [String]) {
        guard !errors.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "部分操作失败"
        alert.informativeText = errors.prefix(8).joined(separator: "\n") + (errors.count > 8 ? "\n…… 共 \(errors.count) 项" : "")
        // 用 sheet，别用应用级模态：弹框期间截图 / 放大 / 画笔仍然可用
        Alerts.show(alert)
    }
}
