import AppKit

/// 文件管理器里各个视图的 `menu(for:)` 统一走这里：
/// - 设置里启用了 ZoomDraw 右键菜单：选中被点的项，弹出 ZoomDraw 的菜单，返回 nil（系统不再弹自己的）
/// - 没启用：退回文件管理器自己的标准菜单
enum ContextMenuRouter {
    static func menu(for host: FolderViewController, clicked url: URL?) -> NSMenu? {
        guard ContextMenuSettings.enabled else {
            host.prepareSelectionForContextMenu(clicked: url)
            return host.makeContextMenu()
        }
        // menu(for:) 在事件处理中调用，等当前事件结束再弹，避免菜单嵌套
        DispatchQueue.main.async { host.presentZoomDrawContextMenu(clicked: url) }
        return nil
    }
}
