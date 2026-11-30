import AppKit

/// 文件管理器打开时的主菜单（ZoomDraw 平时没有主菜单）
enum FileManagerMenu {
    static func build(target ctl: MainWindowController, host: FileManagerHost) -> NSMenu {
        let main = NSMenu()

        func add(_ menu: NSMenu, _ title: String, _ action: Selector?, _ key: String = "",
                 _ mods: NSEvent.ModifierFlags = [.command], target: AnyObject? = ctl, tag: Int = 0) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            item.target = target
            item.tag = tag
            menu.addItem(item)
        }
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            let menu = NSMenu(title: title)
            item.submenu = menu
            main.addItem(item)
            return menu
        }
        func fkey(_ code: Int) -> String { String(Character(UnicodeScalar(code)!)) }

        let up = fkey(NSUpArrowFunctionKey), down = fkey(NSDownArrowFunctionKey)
        let leftKey = fkey(NSLeftArrowFunctionKey), rightKey = fkey(NSRightArrowFunctionKey)

        // ZoomDraw
        let app = submenu("Jofa")
        add(app, "关于 Jofa", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), target: nil)
        app.addItem(.separator())
        add(app, "偏好设置…", #selector(FileManagerHost.showPreferences(_:)), ",", target: host)
        app.addItem(.separator())
        add(app, "隐藏 Jofa", #selector(NSApplication.hide(_:)), "h", target: nil)
        add(app, "隐藏其他", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], target: nil)
        app.addItem(.separator())
        add(app, "退出 Jofa", #selector(FileManagerHost.quitZoomDraw(_:)), "q", target: host)

        // 文件
        let file = submenu("文件")
        add(file, "新建标签页", #selector(MainWindowController.newTab(_:)), "t")
        add(file, "关闭标签页", #selector(MainWindowController.closeTab(_:)), "w")
        file.addItem(.separator())
        add(file, "新建文件夹", #selector(MainWindowController.newFolder(_:)), "n", [.command, .shift])
        add(file, "新建文件", #selector(MainWindowController.newFile(_:)), "n", [.command, .option])
        file.addItem(.separator())
        add(file, "重命名", #selector(MainWindowController.renameSelection(_:)), fkey(NSF2FunctionKey), [])
        add(file, "快速查看", #selector(MainWindowController.togglePreview(_:)), "y")
        add(file, "拷贝路径", #selector(MainWindowController.copyPath(_:)), "c", [.command, .option])
        file.addItem(.separator())
        add(file, "移到废纸篓", #selector(MainWindowController.moveToTrash(_:)), "\u{8}", [.command])
        add(file, "立即删除…", #selector(MainWindowController.deleteImmediately(_:)), "\u{8}", [.command, .option])
        file.addItem(.separator())
        add(file, "关闭文件管理器", #selector(FileManagerHost.closeManager(_:)), "w", [.command, .shift], target: host)

        // 编辑（拷贝、粘贴等走响应链：文本框编辑时由文本框处理）
        let edit = submenu("编辑")
        add(edit, "撤销", #selector(MainWindowController.undo(_:)), "z", target: nil)
        edit.addItem(.separator())
        add(edit, "拷贝", #selector(MainWindowController.copy(_:)), "c", target: nil)
        add(edit, "剪切", #selector(MainWindowController.cut(_:)), "x", target: nil)
        add(edit, "粘贴", #selector(MainWindowController.paste(_:)), "v", target: nil)
        add(edit, "全选", #selector(NSResponder.selectAll(_:)), "a", target: nil)
        edit.addItem(.separator())
        add(edit, "搜索", #selector(MainWindowController.focusSearch(_:)), "f")
        add(edit, "命令面板…", #selector(MainWindowController.showCommandPalette(_:)), "k")

        // 显示
        let view = submenu("显示")
        add(view, "图标视图", #selector(MainWindowController.setLayoutIcon(_:)), "1")
        add(view, "列表视图", #selector(MainWindowController.setLayoutList(_:)), "2")
        add(view, "分栏视图", #selector(MainWindowController.setLayoutColumn(_:)), "3")
        view.addItem(.separator())
        add(view, "显示隐藏文件", #selector(MainWindowController.toggleHidden(_:)), ".", [.command, .shift])

        let columnsItem = NSMenuItem(title: "列表中显示的列", action: nil, keyEquivalent: "")
        let columns = NSMenu(title: "列表中显示的列")
        add(columns, "修改日期", #selector(MainWindowController.toggleColumn(_:)), "", [], tag: 0)
        add(columns, "大小", #selector(MainWindowController.toggleColumn(_:)), "", [], tag: 1)
        add(columns, "种类", #selector(MainWindowController.toggleColumn(_:)), "", [], tag: 2)
        columnsItem.submenu = columns
        view.addItem(columnsItem)

        view.addItem(.separator())
        add(view, "本文件夹恢复默认视图", #selector(MainWindowController.resetFolderView(_:)), "")
        add(view, "将当前视图设为全局默认", #selector(MainWindowController.setGlobalDefaultView(_:)), "")

        // 窗格
        let pane = submenu("窗格")
        add(pane, "双窗格", #selector(MainWindowController.toggleDualPane(_:)), "u")
        add(pane, "上下排列窗格", #selector(MainWindowController.toggleSplitOrientation(_:)), "u", [.command, .option])
        add(pane, "切换活动窗格", #selector(MainWindowController.switchPane(_:)), "")
        pane.addItem(.separator())
        add(pane, "复制到对侧窗格", #selector(MainWindowController.copyToOtherPane(_:)), fkey(NSF5FunctionKey), [])
        add(pane, "移动到对侧窗格", #selector(MainWindowController.moveToOtherPane(_:)), fkey(NSF6FunctionKey), [])
        pane.addItem(.separator())
        add(pane, "对侧窗格跳到此目录", #selector(MainWindowController.sendToOtherPane(_:)), rightKey, [.command, .option])
        add(pane, "此窗格跳到对侧目录", #selector(MainWindowController.matchOtherPane(_:)), leftKey, [.command, .option])
        add(pane, "交换两个窗格的目录", #selector(MainWindowController.swapPanes(_:)), "s", [.command, .option])

        // 前往
        let go = submenu("前往")
        add(go, "后退", #selector(MainWindowController.goBack(_:)), "[")
        add(go, "前进", #selector(MainWindowController.goForward(_:)), "]")
        add(go, "上一级文件夹", #selector(MainWindowController.goUp(_:)), up)
        add(go, "打开", #selector(MainWindowController.openSelection(_:)), down)
        go.addItem(.separator())
        add(go, "前往文件夹…", #selector(MainWindowController.goToFolder(_:)), "g", [.command, .shift])

        // 窗口
        let window = submenu("窗口")
        add(window, "最小化", #selector(NSWindow.performMiniaturize(_:)), "m", target: nil)
        window.addItem(.separator())
        add(window, "上一个标签页", #selector(MainWindowController.previousTab(_:)), "[", [.command, .shift])
        add(window, "下一个标签页", #selector(MainWindowController.nextTab(_:)), "]", [.command, .shift])
        NSApp.windowsMenu = window

        return main
    }
}
