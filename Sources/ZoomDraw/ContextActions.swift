import AppKit

/// 右键菜单的各项动作
enum ContextActions {
    private static let fm = FileManager.default

    private static func fail(_ msg: String) {
        ScreenshotToast.show(msg, duration: 2.4)
    }

    // MARK: 新建

    static func createFile(_ t: ContextTemplate, in dir: URL, info: ContextInfo) {
        let dst = FileOps.uniqueDestination(t.fileName, in: dir)
        do {
            switch t.source {
            case .builtin:
                guard let src = Bundle.main.url(forResource: "blank", withExtension: t.builtinKey,
                                                subdirectory: "Templates") else {
                    return fail("应用里缺少「\(t.name)」的模板文件")
                }
                try fm.copyItem(at: src, to: dst)
            case .file:
                try fm.copyItem(at: URL(fileURLWithPath: t.path), to: dst)
            case .text:
                try t.text.write(to: dst, atomically: true, encoding: .utf8)
            }
            if t.source == .text, t.text.hasPrefix("#!") {
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dst.path)
            }
            afterCreate(dst, info: info)
        } catch {
            fail("无法新建：\(error.localizedDescription)")
        }
    }

    static func createFolder(in dir: URL, info: ContextInfo) {
        let dst = FileOps.uniqueDestination("新建文件夹", in: dir)
        do {
            try fm.createDirectory(at: dst, withIntermediateDirectories: false)
            afterCreate(dst, info: info)
        } catch {
            fail("无法新建：\(error.localizedDescription)")
        }
    }

    private static func afterCreate(_ url: URL, info: ContextInfo) {
        switch ContextMenuSettings.afterCreate {
        case .open:
            FileOps.open([url])
        case .none:
            ScreenshotToast.show("已新建「\(url.lastPathComponent)」")
        case .rename:
            if info.inFinder {
                selectInFinder(url, attempt: 0)
            } else if let manager = info.fileManager {
                manager.didCreateExternally(url)
            } else {
                FileOps.reveal([url])
                ScreenshotToast.show("已新建「\(url.lastPathComponent)」")
            }
        }
    }

    /// 在访达里选中新文件，再按 ⏎ 进入重命名（访达刚创建的文件可能还没被它发现，失败时稍后重试）
    private static func selectInFinder(_ url: URL, attempt: Int) {
        let src = "tell application \"Finder\" to select (POSIX file \"\(FileOps.appleScriptEscaped(url.path))\" as alias)"
        DispatchQueue.global(qos: .userInitiated).async {
            var err: NSDictionary?
            NSAppleScript(source: src)?.executeAndReturnError(&err)
            DispatchQueue.main.async {
                if err != nil {
                    if attempt < 4 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { selectInFinder(url, attempt: attempt + 1) }
                    } else {
                        ScreenshotToast.show("已新建「\(url.lastPathComponent)」")
                    }
                    return
                }
                guard AXIsProcessTrusted() else {
                    ScreenshotToast.show("已新建「\(url.lastPathComponent)」")
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" {
                        ContextProbe.postKey(36)   // ⏎：访达里等于重命名
                    }
                }
            }
        }
    }

    // MARK: 文件

    static func sendTo(_ urls: [URL], folder: URL, move: Bool, via manager: FolderViewController? = nil) {
        guard fm.fileExists(atPath: folder.path) else { return fail("目录「\(folder.lastPathComponent)」不存在") }
        ContextMenuSettings.rememberSendTarget(folder)
        if let manager {
            manager.sendFromContextMenu(urls, to: folder, move: move)
            return
        }
        let r = FileOps.transfer(urls, to: folder, move: move)
        if let first = r.errors.first {
            fail(r.done.isEmpty ? first : "\(first)（另有 \(r.done.count) 项已完成）")
        } else {
            ScreenshotToast.show("已\(move ? "移动" : "复制") \(r.done.count) 项到「\(folder.lastPathComponent)」")
        }
    }

    /// 打开偏好设置里的「常用目录」管理
    static func editFolders() {
        PreferencesWindowController.shared.show(tab: "contextmenu")
    }

    enum PathStyle { case full, tilde, name, markdown }

    static func copyPath(_ urls: [URL], style: PathStyle) {
        let lines = urls.map { u -> String in
            switch style {
            case .full: return u.path
            case .tilde: return (u.path as NSString).abbreviatingWithTildeInPath
            case .name: return u.lastPathComponent
            case .markdown: return "[\(u.lastPathComponent)](\(u.absoluteString))"
            }
        }
        FileOps.copyText(lines.joined(separator: "\n"))
        ScreenshotToast.show(urls.count > 1 ? "已复制 \(urls.count) 个路径" : "已复制路径")
    }

    static func addToShelf(_ info: ContextInfo) {
        var n = 0
        switch info.kind {
        case .files: n = ShelfStore.shared.addFiles(info.urls)
        case .text: n = ShelfStore.shared.addText(info.text ?? "") ? 1 : 0
        case .image: n = info.image.map { ShelfStore.shared.addImage($0) ? 1 : 0 } ?? 0
        default: break
        }
        ShelfController.shared.notifyAdded(n)
    }

    static func saveToFolder(_ info: ContextInfo, folder: URL) {
        guard fm.fileExists(atPath: folder.path) else { return fail("目录「\(folder.lastPathComponent)」不存在") }
        var dst: URL?
        do {
            if info.kind == .text, let text = info.text {
                let name = ShelfStore.safeFileName(from: text, fallback: "文本") + ".txt"
                dst = FileOps.uniqueDestination(name, in: folder)
                try text.write(to: dst!, atomically: true, encoding: .utf8)
            } else if info.kind == .image, let img = info.image,
                      let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) {
                dst = FileOps.uniqueDestination("图片 \(ShelfStore.timestamp()).png", in: folder)
                try png.write(to: dst!)
            }
        } catch {
            return fail("无法保存：\(error.localizedDescription)")
        }
        if let d = dst { ScreenshotToast.show("已保存「\(d.lastPathComponent)」到「\(folder.lastPathComponent)」") }
    }

    static func copyPlainText(_ info: ContextInfo) {
        guard let t = info.text else { return }
        FileOps.copyText(t)
        ScreenshotToast.show("已复制为纯文本")
    }

    // MARK: 压缩 / 解压

    /// 弹出密码输入框；confirm 为 true 时要输入两遍（设置密码）。取消返回 nil
    private static func askPassword(title: String, detail: String, confirm: Bool) -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let first = NSSecureTextField(frame: NSRect(x: 0, y: confirm ? 30 : 0, width: 260, height: 24))
        first.placeholderString = "密码"
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: confirm ? 54 : 24))
        box.addSubview(first)
        var second: NSSecureTextField?
        if confirm {
            let f = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            f.placeholderString = "再输入一遍"
            box.addSubview(f)
            second = f
        }
        alert.accessoryView = box
        alert.addButton(withTitle: "好")
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = first
        while alert.runModal() == .alertFirstButtonReturn {
            if first.stringValue.isEmpty { alert.informativeText = "密码不能为空"; continue }
            if let s = second, s.stringValue != first.stringValue { alert.informativeText = "两次输入的密码不一致"; continue }
            return first.stringValue
        }
        return nil
    }

    static func compress(_ urls: [URL], format: ArchiveFormat) {
        var password: String?
        if format == .zipEncrypted {
            let name = ArchiveCore.defaultName(for: urls, format: format)
            guard let pw = askPassword(title: "给「\(name)」设置密码", detail: "使用 AES-256 加密；忘记密码无法找回", confirm: true) else { return }
            password = pw
        }
        ScreenshotToast.show("正在压缩…", duration: 3)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try ArchiveCore.compress(urls, format: format, password: password) }
            DispatchQueue.main.async {
                switch result {
                case .success(let out):
                    let size = (try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }
                    let sizeText = size.map { "（\(ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file))）" } ?? ""
                    ScreenshotToast.show("已压缩为「\(out.lastPathComponent)」\(sizeText)", duration: 2.4)
                case .failure(let e):
                    fail(e.localizedDescription)
                }
            }
        }
    }

    static func extract(_ urls: [URL], mode: ArchiveExtractMode) {
        var queue = urls
        var results: [URL] = []
        var failures: [String] = []

        func next() {
            guard !queue.isEmpty else { return finish() }
            extractOne(queue.removeFirst(), password: nil, attempt: 0)
        }

        func finish() {
            if let f = failures.first {
                fail(results.isEmpty ? f : "\(f)（另有 \(results.count) 项已完成）")
            } else if !results.isEmpty {
                ScreenshotToast.show(results.count == 1 ? "已解压为「\(results[0].lastPathComponent)」" : "已解压 \(results.count) 项", duration: 2.4)
            }
        }

        func extractOne(_ archive: URL, password: String?, attempt: Int) {
            ScreenshotToast.show("正在解压「\(archive.lastPathComponent)」…", duration: 3)
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try ArchiveCore.extract(archive, mode: mode, password: password) }
                DispatchQueue.main.async {
                    switch result {
                    case .success(let placed):
                        results.append(contentsOf: placed)
                        next()
                    case .failure(let error):
                        let e = error as? ArchiveError
                        if let e = e, e.kind != .other, attempt < 3 {
                            let detail = e.kind == .wrongPassword ? "密码不对，请重新输入" : "这个压缩包有密码"
                            if let pw = askPassword(title: "解压「\(archive.lastPathComponent)」", detail: detail, confirm: false) {
                                return extractOne(archive, password: pw, attempt: attempt + 1)
                            }
                            return next()   // 取消：跳过这个包，不算失败
                        }
                        failures.append("「\(archive.lastPathComponent)」\(error.localizedDescription)")
                        next()
                    }
                }
            }
        }
        next()
    }

    // MARK: 目录

    static func goto(_ folder: ContextFolder, info: ContextInfo) {
        guard folder.exists else { return fail("目录「\(folder.name)」不存在") }
        if let manager = info.fileManager {
            manager.gotoFromContextMenu(folder.url)
            return
        }
        guard info.finderWindow else {
            NSWorkspace.shared.open(folder.url)
            return
        }
        let src = "tell application \"Finder\" to set target of front Finder window to (POSIX file \"\(FileOps.appleScriptEscaped(folder.path))\" as alias)"
        DispatchQueue.global(qos: .userInitiated).async {
            var err: NSDictionary?
            NSAppleScript(source: src)?.executeAndReturnError(&err)
            if err != nil { DispatchQueue.main.async { NSWorkspace.shared.open(folder.url) } }
        }
    }

    static func chooseFolder(message: String, completion: @escaping (URL) -> Void) {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.message = message
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "选择"
        if panel.runModal() == .OK, let url = panel.url { completion(url) }
    }

    // MARK: 重命名 / 废纸篓

    static func rename(_ url: URL, via manager: FolderViewController? = nil) {
        if let manager {
            manager.renameInPlace(url)
            return
        }
        Alerts.prompt(title: "重命名", message: url.deletingLastPathComponent().path,
                      value: url.lastPathComponent, button: "重命名") { name in
            guard let name else { return }
            do {
                let new = try FileOps.rename(url, to: name)
                ScreenshotToast.show("已重命名为「\(new.lastPathComponent)」")
            } catch {
                fail("重命名失败：\(error.localizedDescription)")
            }
        }
    }

    static func putBack(_ urls: [URL], via manager: FolderViewController? = nil) {
        if let manager {
            manager.putBackFromContextMenu(urls)
            return
        }
        let result = TrashRestore.putBack(urls)
        if !result.errors.isEmpty { fail(result.errors.joined(separator: "\n")) }
        else { ScreenshotToast.show("已放回原处 · \(urls.count) 项") }
    }

    /// 废纸篓里的东西：永久删除（先确认）
    static func deleteForever(_ urls: [URL], via manager: FolderViewController? = nil) {
        if let manager {
            manager.deleteImmediately(nil)
            return
        }
        let name = urls.count == 1 ? urls[0].lastPathComponent : "这 \(urls.count) 项"
        Alerts.confirm(title: "要立即删除「\(name)」吗？",
                       message: "此操作无法撤销。", confirmTitle: "删除", destructive: true) { ok in
            guard ok else { return }
            var errors: [String] = []
            for u in urls {
                do { try FileManager.default.removeItem(at: u) }
                catch { errors.append("\(u.lastPathComponent)：\(error.localizedDescription)") }
            }
            if errors.isEmpty { ScreenshotToast.show("已删除 · \(urls.count) 项") } else { fail(errors.joined(separator: "\n")) }
        }
    }

    static func trash(_ urls: [URL], via manager: FolderViewController? = nil) {
        if let manager {
            manager.trashFromContextMenu(urls)
            return
        }
        FileOps.trash(urls) { map, err in
            if let err = err, map.isEmpty { fail("无法移到废纸篓：\(err.localizedDescription)") }
            else { ScreenshotToast.show("已移到废纸篓 · \(map.count) 项") }
        }
    }
}
