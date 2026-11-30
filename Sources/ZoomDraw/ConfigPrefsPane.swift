import AppKit

/// 偏好设置 →「配置」标签页：导入 / 导出全部配置
final class ConfigPrefsPane: NSView {
    private let includeCheck = NSButton(checkboxWithTitle: "导出时同时包含历史与内容", target: nil, action: nil)
    private let backupLabel = NSTextField(wrappingLabelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        build()
        NotificationCenter.default.addObserver(self, selector: #selector(refreshBackupInfo),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }

    private func build() {
        let pad: CGFloat = 20
        let width = bounds.width - pad * 2
        var top = bounds.height - 18

        func place(_ v: NSView, height: CGFloat, x: CGFloat = 20, w: CGFloat? = nil, gap: CGFloat = 10) {
            top -= height
            v.frame = NSRect(x: x, y: top, width: w ?? width - (x - pad), height: height)
            v.autoresizingMask = [.minYMargin]
            addSubview(v)
            top -= gap
        }
        /// 按实际排版量出文字高度，不靠估算行数
        func note(_ text: String, lines: Int = 0, size: CGFloat = 12, color: NSColor = .secondaryLabelColor, x: CGFloat = 20) -> (NSTextField, CGFloat) {
            let tf = NSTextField(wrappingLabelWithString: text)
            tf.font = NSFont.systemFont(ofSize: size)
            tf.textColor = color
            let w = width - (x - pad)
            tf.preferredMaxLayoutWidth = w
            let h = ceil(tf.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: w, height: 10000)).height ?? CGFloat(lines) * (size + 5))
            return (tf, h + 2)
        }

        let title = NSTextField(labelWithString: "配置导入 / 导出")
        title.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        place(title, height: 20, gap: 6)

        let (intro, introH) = note("把 Jofa 的全部配置打包成一个 .jofaconfig 文件。换电脑、重装系统或想备份时，导出一份，到另一台电脑上导入即可，不用再逐项设置。", lines: 2)
        place(intro, height: introH, gap: 12)

        // 按钮
        let exportButton = NSButton(title: "导出配置…", target: self, action: #selector(exportTapped))
        let importButton = NSButton(title: "导入配置…", target: self, action: #selector(importTapped))
        for b in [exportButton, importButton] {
            b.bezelStyle = .rounded
            b.controlSize = .regular
        }
        top -= 28
        exportButton.frame = NSRect(x: pad, y: top, width: 120, height: 28)
        importButton.frame = NSRect(x: pad + 130, y: top, width: 120, height: 28)
        exportButton.autoresizingMask = [.minYMargin]
        importButton.autoresizingMask = [.minYMargin]
        addSubview(exportButton)
        addSubview(importButton)
        top -= 16

        includeCheck.target = self
        includeCheck.action = #selector(includeChanged)
        includeCheck.state = ConfigBackup.includeData ? .on : .off
        includeCheck.font = NSFont.systemFont(ofSize: 12)
        place(includeCheck, height: 18, gap: 2)
        let (includeNote, includeH) = note("勾选后会多带上：剪贴板历史、暂存板内容、AI 对话历史、文件搜索的使用记录。这些可能含有隐私内容，文件也会变大；不勾选则只导出设置。", size: 11, x: pad + 18)
        place(includeNote, height: includeH, x: pad + 18, gap: 10)

        // 包含什么
        let sep = NSBox(frame: NSRect(x: pad, y: top, width: width, height: 1))
        sep.boxType = .separator
        sep.autoresizingMask = [.minYMargin, .width]
        addSubview(sep)
        top -= 12

        let what = NSTextField(labelWithString: "导出的配置包括")
        what.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        place(what, height: 16, gap: 4)
        let (list, listH) = note("""
        • 全局快捷键，暂存板（自动浮现、收起、窗口行为）
        • 右键菜单：菜单项与快捷键、新建模板、常用目录、发送到的最近目录、触发方式
        • 文件管理器：侧边栏位置与排序、各目录的视图记忆、快捷键
        • 程序坞预览、窗口切换器、菜单栏管理、剪贴板与文件搜索的设置
        • 快捷搜索的搜索引擎，AI 的接口地址、模型、API 密钥
        """, lines: 5, size: 12)
        place(list, height: listH, gap: 10)

        let (warn, warnH) = note("注意：配置文件里的 AI API 密钥是明文保存的，请把文件当作密码一样保管，不要发给别人或放在公开位置。", lines: 2, color: .systemOrange)
        place(warn, height: warnH, gap: 6)
        let (limit, limitH) = note("系统授权（辅助功能、屏幕录制、输入监控等）属于每台电脑，不会随配置迁移，换电脑后需要重新授权。窗口位置、会话和这台电脑的废纸篓记录也不导出。两台电脑用户名不同时，配置里的路径会自动换成当前用户的。", lines: 3)
        place(limit, height: limitH, gap: 10)

        // 备份
        let sep2 = NSBox(frame: NSRect(x: pad, y: top, width: width, height: 1))
        sep2.boxType = .separator
        sep2.autoresizingMask = [.minYMargin, .width]
        addSubview(sep2)
        top -= 12

        let bt = NSTextField(labelWithString: "导入前自动备份")
        bt.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        place(bt, height: 16, gap: 4)
        backupLabel.font = NSFont.systemFont(ofSize: 12)
        backupLabel.textColor = .secondaryLabelColor
        place(backupLabel, height: 32, gap: 8)
        let openButton = NSButton(title: "打开备份文件夹", target: self, action: #selector(openBackups))
        openButton.bezelStyle = .rounded
        openButton.controlSize = .small
        openButton.font = NSFont.systemFont(ofSize: 11)
        top -= 24
        openButton.frame = NSRect(x: pad, y: top, width: 120, height: 24)
        openButton.autoresizingMask = [.minYMargin]
        addSubview(openButton)

        refreshBackupInfo()
    }

    @objc private func refreshBackupInfo() {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(at: ConfigBackup.backupDir,
                                                  includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.pathExtension == ConfigBackup.fileExtension }
        if files.isEmpty {
            backupLabel.stringValue = "每次导入之前，会先把当前配置存一份备份，万一导入错了可以导回来。保留最近 \(ConfigBackup.backupLimit) 份。目前还没有备份。"
        } else {
            let newest = files.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max()
            let f = DateFormatter()
            f.dateStyle = .medium
            f.timeStyle = .short
            backupLabel.stringValue = "每次导入之前，会先把当前配置存一份备份，万一导入错了可以导回来。保留最近 \(ConfigBackup.backupLimit) 份，现有 \(files.count) 份，最近一份：\(newest.map { f.string(from: $0) } ?? "—")。"
        }
    }

    @objc private func includeChanged() { ConfigBackup.includeData = includeCheck.state == .on }
    @objc private func exportTapped() { ConfigBackupUI.export(from: window) }
    @objc private func importTapped() { ConfigBackupUI.importConfig(from: window) }
    @objc private func openBackups() { ConfigBackupUI.openBackupFolder() }
}
