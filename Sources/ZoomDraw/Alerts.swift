import AppKit

/// 统一的提示框入口。
///
/// 应用级模态（`runModal`）会接管整个应用：弹框期间截图 / 放大 / 画笔这些要接管屏幕的功能
/// 拿不到焦点，看起来就是「快捷键失灵」。所以只要有窗口可用，就一律用窗口内的 sheet 显示；
/// 实在没有窗口时才退回模态或轻提示。
enum Alerts {

    /// 能挂 sheet 的窗口
    static func hostWindow() -> NSWindow? {
        if let w = NSApp.keyWindow, w.isVisible, w.attachedSheet == nil, w.canBecomeKey { return w }
        if let w = NSApp.mainWindow, w.isVisible, w.attachedSheet == nil { return w }
        return NSApp.windows.first {
            $0.isVisible && $0.canBecomeKey && $0.attachedSheet == nil && !($0 is NSPanel)
        }
    }

    /// 只是告知，不关心用户点了什么
    static func show(_ alert: NSAlert) {
        if let w = hostWindow() {
            alert.beginSheetModal(for: w, completionHandler: nil)
        } else {
            ScreenshotToast.show(alert.messageText + (alert.informativeText.isEmpty ? "" : "：" + alert.informativeText),
                                 duration: 4)
        }
    }

    /// 需要知道用户点了哪个按钮：有窗口时用 sheet，没有窗口才用应用级模态
    static func run(_ alert: NSAlert, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        if let w = hostWindow() {
            alert.beginSheetModal(for: w) { completion($0) }
        } else {
            completion(alert.runModal())
        }
    }

    /// 单行文本输入（返回 nil 表示取消）
    static func prompt(title: String, message: String = "", value: String, button: String,
                       completion: @escaping (String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(string: value)
        field.frame = NSRect(x: 0, y: 0, width: 340, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "取消")
        alert.window.initialFirstResponder = field
        run(alert) { response in
            completion(response == .alertFirstButtonReturn ? field.stringValue : nil)
        }
    }

    /// 确认框（destructive 为 true 时第一个按钮显示为红色）
    static func confirm(title: String, message: String, confirmTitle: String,
                        destructive: Bool = false, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "取消")
        if destructive { alert.buttons.first?.hasDestructiveAction = true }
        run(alert) { completion($0 == .alertFirstButtonReturn) }
    }
}
