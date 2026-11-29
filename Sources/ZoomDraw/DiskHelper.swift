import AppKit

/// 外接磁盘（U 盘 / 移动硬盘 / SD 卡）里的一个卷或分区
struct DiskVolume {
    var id: String            // 例如 disk4s1；整盘没有分区时是 disk4
    var wholeDisk: String     // 物理整盘，例如 disk4（APFS 卷指向它背后的物理盘）
    var name: String
    var fs: String            // 格式显示名；读不出来时为空
    var size: Int64
    var mountPoint: String?
    var writable: Bool?
    var media: String         // 设备名，例如 "SanDisk Ultra"
    var wholeSize: Int64

    var isMounted: Bool { mountPoint != nil }
    var isNTFS: Bool { fs.uppercased().contains("NTFS") }
    var isWholeDiskRow: Bool { id == wholeDisk }

    var stateText: String {
        guard isMounted else { return "未挂载" }
        return writable == false ? "已挂载 · 只读" : "已挂载 · 可读写"
    }
}

/// 调用系统自带的 diskutil，不带任何驱动或常驻服务
enum DiskTool {
    struct Output { var status: Int32; var text: String }

    static func run(_ args: [String]) -> Output {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return Output(status: -1, text: error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return Output(status: p.terminationStatus, text: String(decoding: data, as: UTF8.self))
    }

    private static func plist(_ args: [String]) -> [String: Any]? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    private static func int64(_ v: Any?) -> Int64 { (v as? NSNumber)?.int64Value ?? 0 }

    private static func wholeDiskID(of id: String) -> String {
        guard let r = id.range(of: #"^disk\d+"#, options: .regularExpression) else { return id }
        return String(id[r])
    }

    /// 列出所有外接磁盘上的卷（阻塞，请在后台线程调用）。includeImages 只给自测用：磁盘映像（.dmg）默认不算（设环境变量 ZOOMDRAW_DISK_IMAGES=1 可显示，方便用 .dmg 测试）
    static func list(includeImages: Bool = ProcessInfo.processInfo.environment["ZOOMDRAW_DISK_IMAGES"] == "1") -> [DiskVolume] {
        guard let root = plist(["list", "-plist", "external"]),
              let disks = root["AllDisksAndPartitions"] as? [[String: Any]] else { return [] }

        var infoCache: [String: [String: Any]] = [:]
        func info(_ id: String) -> [String: Any] {
            if let c = infoCache[id] { return c }
            let i = plist(["info", "-plist", id]) ?? [:]
            infoCache[id] = i
            return i
        }

        var rows: [DiskVolume] = []

        func accept(whole: String) -> Bool {
            let i = info(whole)
            if (i["Internal"] as? NSNumber)?.boolValue == true { return false }
            if !includeImages, (i["BusProtocol"] as? String) == "Disk Image" { return false }
            return true
        }

        func makeRow(id: String, whole: String, nameHint: String?, mount: String?, sizeHint: Int64) -> DiskVolume {
            let i = info(id)
            let fs = (i["FilesystemUserVisibleName"] as? String) ?? (i["FilesystemName"] as? String) ?? ""
            let name = (i["VolumeName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? nameHint ?? ""
            let mp = (i["MountPoint"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? mount
            let writable = (i["WritableVolume"] as? NSNumber)?.boolValue ?? (i["Writable"] as? NSNumber)?.boolValue
            let size = int64(i["Size"]) > 0 ? int64(i["Size"]) : sizeHint
            let wi = info(whole)
            return DiskVolume(id: id, wholeDisk: whole, name: name, fs: fs, size: size, mountPoint: mp,
                              writable: mp == nil ? nil : writable,
                              media: (wi["MediaName"] as? String) ?? "", wholeSize: int64(wi["Size"]))
        }

        for disk in disks {
            let did = disk["DeviceIdentifier"] as? String ?? ""
            // APFS 容器：卷列在容器里，物理盘是它背后的存储
            if let vols = disk["APFSVolumes"] as? [[String: Any]] {
                let store = ((disk["APFSPhysicalStores"] as? [[String: Any]])?.first?["DeviceIdentifier"] as? String) ?? did
                let whole = wholeDiskID(of: store)
                guard accept(whole: whole) else { continue }
                for v in vols {
                    guard let vid = v["DeviceIdentifier"] as? String else { continue }
                    rows.append(makeRow(id: vid, whole: whole, nameHint: v["VolumeName"] as? String,
                                        mount: v["MountPoint"] as? String, sizeHint: int64(v["Size"])))
                }
                continue
            }
            guard accept(whole: did) else { continue }
            let parts = (disk["Partitions"] as? [[String: Any]]) ?? []
            var count = 0
            for p in parts {
                let content = p["Content"] as? String ?? ""
                if content == "EFI" || content == "Apple_APFS" || content.hasPrefix("Apple_Boot") || content == "Apple_Free" { continue }
                guard let pid = p["DeviceIdentifier"] as? String else { continue }
                rows.append(makeRow(id: pid, whole: did, nameHint: p["VolumeName"] as? String,
                                    mount: p["MountPoint"] as? String, sizeHint: int64(p["Size"])))
                count += 1
            }
            if count == 0 && !parts.contains(where: { ($0["Content"] as? String) == "Apple_APFS" }) {
                // 没有分区表（整盘直接格式化），或整盘读不出任何卷：用整盘当一行，方便格式化
                rows.append(makeRow(id: did, whole: did, nameHint: disk["VolumeName"] as? String,
                                    mount: disk["MountPoint"] as? String, sizeHint: int64(disk["Size"])))
            }
        }
        return rows
    }
}

/// 菜单栏 →「U 盘助手」：列出外接磁盘，能挂载、修复、弹出、格式化
final class DiskHelperController: NSObject, NSWindowDelegate {
    static let shared = DiskHelperController()

    private var window: NSWindow?
    private var table: ListTable!
    private var rows: [DiskVolume] = []
    private let status = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private var buttons: [String: NSButton] = [:]
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var busy = false
    private var loading = false

    func show() {
        if window == nil { build() }
        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        startWatching()
        refresh()
    }

    func windowWillClose(_ notification: Notification) { stopWatching() }

    // MARK: 构建

    private func build() {
        let W: CGFloat = 640, H: CGFloat = 400
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: W, height: H),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = "U 盘助手"
        win.isReleasedWhenClosed = false
        win.delegate = self
        let content = win.contentView!
        let pad: CGFloat = 20

        let title = NSTextField(labelWithString: "外接磁盘（U 盘 / 移动硬盘 / SD 卡）")
        title.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        title.frame = NSRect(x: pad, y: H - 36, width: W - pad * 2, height: 18)
        content.addSubview(title)

        table = ListTable(frame: NSRect(x: pad, y: 150, width: W - pad * 2, height: H - 196), columns: [
            .init(id: "name", title: "名称", width: 200, flexible: true),
            .init(id: "fs", title: "格式", width: 100),
            .init(id: "size", title: "容量", width: 80),
            .init(id: "state", title: "状态", width: 140),
        ])
        table.rowCount = { [weak self] in self?.rows.count ?? 0 }
        table.text = { [weak self] row, col in
            guard let self = self, row < self.rows.count else { return "" }
            let v = self.rows[row]
            switch col {
            case "name":
                let n = v.name.isEmpty ? "（无名称）" : v.name
                return v.media.isEmpty || v.media == "Disk Image" ? n : "\(n) · \(v.media)"
            case "fs": return v.fs.isEmpty ? "无法识别" : v.fs
            case "size": return ByteCountFormatter.string(fromByteCount: v.size, countStyle: .file)
            default: return v.stateText
            }
        }
        table.textColor = { [weak self] row, col in
            guard let self = self, row < self.rows.count, col == "state" || col == "fs" else { return .labelColor }
            let v = self.rows[row]
            if col == "fs" { return v.fs.isEmpty ? .systemOrange : .labelColor }
            return !v.isMounted ? .systemOrange : (v.writable == false ? .systemOrange : .secondaryLabelColor)
        }
        table.onSelect = { [weak self] in self?.updateControls() }
        table.scroll.autoresizingMask = [.width, .height]
        content.addSubview(table.scroll)

        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.maximumNumberOfLines = 3
        hint.cell?.wraps = true
        hint.lineBreakMode = .byWordWrapping
        hint.frame = NSRect(x: pad, y: 100, width: W - pad * 2, height: 42)
        content.addSubview(hint)

        let defs: [(String, String, Selector)] = [
            ("open", "在访达中打开", #selector(openTapped)),
            ("mount", "挂载", #selector(mountTapped)),
            ("repair", "修复", #selector(repairTapped)),
            ("eject", "弹出", #selector(ejectTapped)),
            ("format", "格式化…", #selector(formatTapped)),
            ("refresh", "刷新", #selector(refreshTapped)),
        ]
        var x = pad
        for (key, text, action) in defs {
            let b = NSButton(title: text, target: self, action: action)
            b.bezelStyle = .rounded
            b.frame = NSRect(x: x, y: 58, width: key == "open" ? 110 : 84, height: 28)
            content.addSubview(b)
            buttons[key] = b
            x += b.frame.width + 8
        }
        buttons["format"]?.hasDestructiveAction = true

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.frame = NSRect(x: pad, y: 24, width: 16, height: 16)
        content.addSubview(spinner)
        status.font = NSFont.systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.frame = NSRect(x: pad + 22, y: 24, width: W - pad * 2 - 22, height: 16)
        content.addSubview(status)
        window = win
    }

    // MARK: 刷新

    private func startWatching() {
        stopWatching()
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        }
        // 读不出来的盘不会触发挂载通知，定时看一下
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in self?.refresh() }
    }

    private func stopWatching() {
        timer?.invalidate(); timer = nil
        let nc = NSWorkspace.shared.notificationCenter
        observers.forEach(nc.removeObserver)
        observers.removeAll()
    }

    private func refresh() {
        guard !busy, !loading else { return }
        loading = true
        let selected = selectedRow?.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let list = DiskTool.list()
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.loading = false
                self.rows = list
                self.table.reload()
                if let s = selected, let i = list.firstIndex(where: { $0.id == s }) {
                    self.table.table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
                } else if self.table.selectedRow < 0, !list.isEmpty {
                    self.table.table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                }
                if !self.busy { self.status.stringValue = list.isEmpty ? "没有检测到外接磁盘，插入后会自动出现" : "共 \(list.count) 个卷" }
                self.updateControls()
            }
        }
    }

    private var selectedRow: DiskVolume? {
        let r = table?.selectedRow ?? -1
        return r >= 0 && r < rows.count ? rows[r] : nil
    }

    private func updateControls() {
        let v = selectedRow
        buttons["open"]?.isEnabled = !busy && v?.isMounted == true
        buttons["mount"]?.isEnabled = !busy && v != nil && v?.isMounted == false && v?.isWholeDiskRow == false
        buttons["repair"]?.isEnabled = !busy && v != nil && v?.isWholeDiskRow == false
        buttons["eject"]?.isEnabled = !busy && v != nil
        buttons["format"]?.isEnabled = !busy && v != nil
        buttons["refresh"]?.isEnabled = !busy
        guard let v = v else { hint.stringValue = ""; return }
        if v.isNTFS {
            hint.stringValue = "NTFS：macOS 只能读取，不能写入（系统不带 NTFS 写入驱动）。要写入需要装第三方驱动；只想在 Mac 和 Windows 间通用，先把数据拷出来再「格式化」成 exFAT。"
        } else if v.fs.isEmpty {
            hint.stringValue = "系统认不出这个磁盘的格式（可能是 Linux 的 ext4 等，或文件系统已损坏）。先点「修复」试一次；不行的话只能「格式化」（会清空数据）。"
        } else if !v.isMounted {
            hint.stringValue = "这个卷没有挂载，访达里看不到。先点「挂载」；失败的话点「修复」，通常是上次没有安全弹出留下的标记。"
        } else if v.writable == false {
            hint.stringValue = "这个卷是只读的。可能是磁盘上的写保护开关，或文件系统有问题，可以试试「修复」。"
        } else {
            hint.stringValue = "拔出前请点「弹出」，直接拔会让 exFAT / FAT32 留下「未正常卸载」的标记，下次可能打不开。"
        }
    }

    // MARK: 动作

    private func setBusy(_ on: Bool, _ message: String) {
        busy = on
        status.stringValue = message
        if on { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        updateControls()
    }

    /// 后台执行；需要管理员权限时（输出里有 privileges）再用系统密码框重试一次
    private func execute(_ message: String, args: [String], success: String, done: ((Bool) -> Void)? = nil) {
        setBusy(true, message)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let out = DiskTool.run(args)
            DispatchQueue.main.async {
                guard let self = self else { return }
                if out.status != 0, out.text.lowercased().contains("privileges") || out.text.lowercased().contains("permission") {
                    self.retryAsAdmin(args, success: success, done: done)
                    return
                }
                self.finish(out, success: success, done: done)
            }
        }
    }

    private func retryAsAdmin(_ args: [String], success: String, done: ((Bool) -> Void)?) {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let cmd = "/usr/sbin/diskutil " + args.map(q).joined(separator: " ")
        let escaped = cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let src = "do shell script \"\(escaped)\" with administrator privileges"
        var err: NSDictionary?
        let result = NSAppleScript(source: src)?.executeAndReturnError(&err)
        if let err = err {
            let msg = (err[NSAppleScript.errorMessage] as? String) ?? "已取消"
            finish(DiskTool.Output(status: 1, text: msg), success: success, done: done)
        } else {
            finish(DiskTool.Output(status: 0, text: result?.stringValue ?? ""), success: success, done: done)
        }
    }

    private func finish(_ out: DiskTool.Output, success: String, done: ((Bool) -> Void)?) {
        setBusy(false, out.status == 0 ? success : "失败")
        if out.status != 0 {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "操作没有成功"
            let lines = out.text.split(separator: "\n").suffix(6).joined(separator: "\n")
            alert.informativeText = lines.isEmpty ? "diskutil 没有返回信息" : lines
            alert.addButton(withTitle: "好")
            alert.runModal()
        }
        done?(out.status == 0)
        refresh()
    }

    @objc private func refreshTapped() { refresh() }

    @objc private func openTapped() {
        guard let mp = selectedRow?.mountPoint else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: mp))
    }

    @objc private func mountTapped() {
        guard let v = selectedRow else { return }
        execute("正在挂载「\(v.name)」…", args: ["mount", v.id], success: "已挂载")
    }

    @objc private func repairTapped() {
        guard let v = selectedRow else { return }
        execute("正在检查并修复「\(v.name)」…（大容量盘可能要几分钟）", args: ["repairVolume", v.id], success: "修复完成")
    }

    @objc private func ejectTapped() {
        guard let v = selectedRow else { return }
        execute("正在弹出…", args: ["eject", v.wholeDisk], success: "已弹出，可以拔出了")
    }

    @objc private func formatTapped() {
        guard let v = selectedRow else { return }
        // 动手前再确认一次它确实是外接磁盘，绝不能碰内置盘
        guard DiskTool.list().contains(where: { $0.wholeDisk == v.wholeDisk }) else {
            status.stringValue = "这个磁盘已经不在了"
            return refresh()
        }
        let siblings = rows.filter { $0.wholeDisk == v.wholeDisk }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .critical
        let diskName = v.media.isEmpty || v.media == "Disk Image" ? v.wholeDisk : v.media
        alert.messageText = "格式化整个磁盘「\(diskName)」？"
        let names = siblings.map { $0.name.isEmpty ? $0.id : $0.name }.joined(separator: "、")
        alert.informativeText = "容量 \(ByteCountFormatter.string(fromByteCount: v.wholeSize, countStyle: .file))，设备 \(v.wholeDisk)。\n磁盘上的所有卷（\(names)）的全部数据都会被清除，无法撤销。"

        let fsPopup = NSPopUpButton(frame: NSRect(x: 60, y: 30, width: 260, height: 26), pullsDown: false)
        let options: [(String, String, String)] = [
            ("exFAT（推荐，Mac / Windows 通用，单文件无 4GB 限制）", "ExFAT", "MBR"),
            ("FAT32（老设备、车载、相机；单文件最大 4GB）", "FAT32", "MBR"),
            ("APFS（只给 Mac 用）", "APFS", "GPT"),
            ("Mac OS 扩展（日志式，只给 Mac 用）", "JHFS+", "GPT"),
        ]
        for o in options { fsPopup.addItem(withTitle: o.0) }
        let nameField = NSTextField(string: "U盘")
        nameField.frame = NSRect(x: 60, y: 0, width: 260, height: 24)
        let l1 = NSTextField(labelWithString: "格式"); l1.frame = NSRect(x: 0, y: 33, width: 56, height: 18)
        let l2 = NSTextField(labelWithString: "名称"); l2.frame = NSRect(x: 0, y: 3, width: 56, height: 18)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 58))
        [l1, fsPopup, l2, nameField].forEach(box.addSubview)
        alert.accessoryView = box
        alert.addButton(withTitle: "清除并格式化")
        alert.addButton(withTitle: "取消")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let opt = options[max(0, fsPopup.indexOfSelectedItem)]
        var name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = "U盘" }
        name = name.replacingOccurrences(of: "/", with: "-")
        if opt.1 == "FAT32" { name = String(name.uppercased().prefix(11)) }   // FAT32 的卷名只能大写、最多 11 个字符
        execute("正在格式化…", args: ["eraseDisk", opt.1, name, opt.2, v.wholeDisk], success: "格式化完成")
    }
}
