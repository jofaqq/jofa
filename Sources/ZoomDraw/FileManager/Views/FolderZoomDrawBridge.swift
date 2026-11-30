import AppKit

/// 把 ZoomDraw 的右键菜单（自定义菜单）接到文件管理器上：
/// 点在文件上就在那个文件上弹出，菜单里的动作直接用文件管理器自己的功能（撤销、冲突处理、进度、就地重命名）。
extension FolderViewController {

    /// 右键点击：先选中被点的项（已选中则保持多选），再弹出 ZoomDraw 的菜单。
    /// 鼠标下没有文件时取消选择并按当前目录显示空白处菜单。
    func presentZoomDrawContextMenu(clicked url: URL?) {
        prepareSelectionForContextMenu(clicked: url)

        var info = ContextInfo()
        info.fileManager = self
        let urls = selectedURLs
        if urls.isEmpty {
            info.kind = .blank
            info.dir = operationDirectory
        } else {
            info.kind = .files
            info.urls = urls
        }

        // 「显示原生右键菜单」：弹出文件管理器自己的标准菜单
        ContextMenuController.shared.presentFromFileManager(info) { [weak self] origin in
            guard let self else { return }
            let menu = self.makeContextMenu()
            menu.popUp(positioning: nil, at: origin, in: nil)
        }
    }

    // MARK: 菜单动作的回调

    /// 新建文件 / 文件夹后：刷新并选中，立即进入重命名
    func didCreateExternally(_ url: URL) {
        UndoStack.shared.push("新建") { FileOperations.trash([url]).errors }
        pendingRename = url
        reload()
    }

    /// 重命名：直接在列表里就地改名
    func renameInPlace(_ url: URL) {
        layoutController?.select([url])
        layoutController?.beginRename(url)
    }

    /// 废纸篓：走撤销栈，选中项消失后选中相邻项
    func trashFromContextMenu(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let first = urls.first { pendingSelectIndex = items.firstIndex { samePath($0.url, first) } }
        FileTransfer.trash(urls)
        reload()
    }

    /// 放回原处：把废纸篓里选中的项目送回原来的文件夹（可撤销）
    func putBackFromContextMenu(_ urls: [URL]) {
        let result = TrashRestore.putBack(urls)
        if !result.restored.isEmpty {
            let restored = result.restored
            UndoStack.shared.push("放回原处") { UndoStack.moveBack(restored.map { (from: $0.from, to: $0.to) }) }
        }
        if result.errors.isEmpty {
            ScreenshotToast.show("已放回原处 · \(urls.count) 项")
        } else {
            FileTransfer.presentErrors(result.errors)
        }
        reload()
    }

    @objc func putBackSelection(_ sender: Any?) {
        putBackFromContextMenu(selectedURLs)
    }

    /// 发送到：走带进度、冲突处理、撤销的传输引擎
    func sendFromContextMenu(_ urls: [URL], to folder: URL, move: Bool) {
        FileTransfer.run(urls: urls, to: folder, move: move)
    }

    /// 常用目录：在当前标签页里跳转
    func gotoFromContextMenu(_ folder: URL) {
        navigate(to: folder)
    }

    /// 拷贝 / 剪切 / 粘贴：ZoomDraw 菜单里新增的项，直接调文件管理器自己的实现
    func copyFromContextMenu() { copy(nil) }
    func cutFromContextMenu() { cut(nil) }
    func pasteFromContextMenu() { paste(nil) }

    /// 压缩、解压、新建模板文件等在后台改了目录：刷新
    func refreshAfterExternalChange() { reload() }
}
