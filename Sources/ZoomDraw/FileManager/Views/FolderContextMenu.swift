import AppKit

/// 右键菜单：只复用已有的文件操作（与菜单栏同一套动作），外加系统通用项（打开方式、在 Finder 中显示、共享）。
/// 不引入任何自定义命令。
extension FolderViewController {

    /// 右键点击前的选中处理：点在未选中的项上则改选该项；点在空白处则清空选择
    func prepareSelectionForContextMenu(clicked url: URL?) {
        guard let layoutController else { return }
        if let url {
            if !selectedURLs.contains(where: { samePath($0, url) }) { layoutController.select([url]) }
        } else if !selectedURLs.isEmpty {
            layoutController.select([])
        }
    }

    func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = true
        let urls = selectedURLs

        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }

        if urls.isEmpty {
            add("新建文件夹", #selector(newFolder(_:)))
            add("新建文件", #selector(newFile(_:)))
            menu.addItem(.separator())
            add("粘贴", #selector(paste(_:)))
            menu.addItem(.separator())
            add("在 Finder 中显示", #selector(revealFolderInFinder(_:)))
            return menu
        }

        add("打开", #selector(openFromMenu(_:)))
        if urls.count == 1, !FileItem(url: urls[0]).isNavigable, let sub = openWithMenu(for: urls[0]) {
            let item = NSMenuItem(title: "打开方式", action: nil, keyEquivalent: "")
            item.submenu = sub
            menu.addItem(item)
        }
        add("在 Finder 中显示", #selector(revealInFinder(_:)))
        add("快速查看", #selector(togglePreview(_:)))
        menu.addItem(.separator())

        add("拷贝", #selector(copy(_:)))
        add("剪切", #selector(cut(_:)))
        add("粘贴", #selector(paste(_:)))
        add("拷贝路径", #selector(copyPath(_:)))
        menu.addItem(.separator())

        add("重命名", #selector(renameSelection(_:)))
        if urls.allSatisfy(TrashLocation.contains) {
            add("放回原处", #selector(putBackSelection(_:)))
            add("立即删除…", #selector(deleteImmediately(_:)))
        } else {
            add("移到废纸篓", #selector(moveToTrash(_:)))
        }
        menu.addItem(.separator())

        menu.addItem(NSSharingServicePicker(items: urls).standardShareMenuItem)
        return menu
    }

    private func openWithMenu(for url: URL) -> NSMenu? {
        let apps = NSWorkspace.shared.urlsForApplications(toOpen: url)
        guard !apps.isEmpty else { return nil }
        let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: url)
        let sub = NSMenu()
        func entry(_ app: URL, isDefault: Bool) -> NSMenuItem {
            let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
            let item = NSMenuItem(title: isDefault ? "\(name)（默认）" : name, action: #selector(openWithApp(_:)), keyEquivalent: "")
            let icon = NSWorkspace.shared.icon(forFile: app.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            item.representedObject = [app, url]
            item.target = self
            return item
        }
        if let defaultApp {
            sub.addItem(entry(defaultApp, isDefault: true))
            sub.addItem(.separator())
        }
        for app in apps where app != defaultApp { sub.addItem(entry(app, isDefault: false)) }
        return sub
    }

    @objc func openFromMenu(_ sender: Any?) { openSelection() }

    @objc func revealInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting(selectedURLs)
    }

    @objc func revealFolderInFinder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([operationDirectory])
    }

    @objc func openWithApp(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [URL], pair.count == 2 else { return }
        NSWorkspace.shared.open([pair[1]], withApplicationAt: pair[0], configuration: NSWorkspace.OpenConfiguration())
    }
}
