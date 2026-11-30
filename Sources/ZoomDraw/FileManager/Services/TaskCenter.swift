import AppKit

/// 一个后台文件任务（复制、移动、删除）。线程安全，可从后台线程更新进度。
final class FileTask {
    let title: String
    private let lock = NSLock()
    private var totalBytes: Int64 = 0
    private var doneBytes: Int64 = 0
    private var totalItems = 0
    private var doneItems = 0
    private var cancelled = false
    private var current = ""

    init(title: String) { self.title = title }

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    func setTotals(items: Int, bytes: Int64) {
        lock.lock(); totalItems = items; totalBytes = bytes; lock.unlock()
    }

    func add(bytes: Int64) {
        lock.lock(); doneBytes += bytes; lock.unlock()
    }

    func itemDone() {
        lock.lock(); doneItems += 1; lock.unlock()
    }

    func setCurrent(_ name: String) {
        lock.lock(); current = name; lock.unlock()
    }

    /// fraction 为 nil 表示无法确定进度
    var snapshot: (fraction: Double?, current: String) {
        lock.lock(); defer { lock.unlock() }
        if totalBytes > 0 { return (min(1, Double(doneBytes) / Double(totalBytes)), current) }
        if totalItems > 0 { return (min(1, Double(doneItems) / Double(totalItems)), current) }
        return (nil, current)
    }
}

/// 管理进行中的任务，耗时超过约 0.6 秒时自动弹出任务面板
final class TaskCenter {
    static let shared = TaskCenter()

    private var tasks: [FileTask] = []
    private var rows: [(task: FileTask, row: TaskRowView)] = []
    private var timer: Timer?
    private var panel: NSPanel?
    private let stack = NSStackView()

    func add(_ task: FileTask) {
        tasks.append(task)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, self.tasks.contains(where: { $0 === task }) else { return }
            self.show()
        }
    }

    func finish(_ task: FileTask) {
        tasks.removeAll { $0 === task }
        if let index = rows.firstIndex(where: { $0.task === task }) {
            let row = rows.remove(at: index).row
            stack.removeArrangedSubview(row)
            row.removeFromSuperview()
            resizePanel()
        }
        if tasks.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.tasks.isEmpty else { return }
                self.hide()
            }
        }
    }

    private func show() {
        if panel == nil {
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 10
            stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)

            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 80),
                            styleMask: [.titled, .utilityWindow], backing: .buffered, defer: false)
            p.title = "任务"
            p.isFloatingPanel = true
            p.hidesOnDeactivate = false
            p.becomesKeyOnlyIfNeeded = true
            p.isReleasedWhenClosed = false
            p.contentView = stack
            panel = p
        }

        for task in tasks where !rows.contains(where: { $0.task === task }) {
            let row = TaskRowView(task: task)
            rows.append((task, row))
            stack.addArrangedSubview(row)
        }
        resizePanel()

        if panel?.isVisible != true {
            if let frame = NSApp.mainWindow?.frame ?? NSScreen.main?.visibleFrame {
                panel?.setFrameOrigin(NSPoint(x: frame.maxX - 420, y: frame.minY + 20))
            }
            panel?.orderFront(nil)
        }

        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                self?.rows.forEach { $0.row.refresh() }
            }
        }
    }

    private func resizePanel() {
        stack.layoutSubtreeIfNeeded()
        panel?.setContentSize(NSSize(width: 400, height: max(40, stack.fittingSize.height)))
    }

    private func hide() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
    }
}

private final class TaskRowView: NSView {
    private let task: FileTask
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()

    init(task: FileTask) {
        self.task = task
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        title.stringValue = task.title
        title.font = .systemFont(ofSize: 12, weight: .medium)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingMiddle

        bar.style = .bar
        bar.minValue = 0
        bar.maxValue = 1
        bar.isIndeterminate = true
        bar.startAnimation(nil)

        let cancel = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "取消")
                              ?? NSImage(), target: self, action: #selector(cancelTask))
        cancel.isBordered = false
        cancel.toolTip = "取消"

        let barRow = NSStackView(views: [bar, cancel])
        barRow.orientation = .horizontal
        barRow.spacing = 8

        let column = NSStackView(views: [title, barRow, detail])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 4
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)

        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            widthAnchor.constraint(equalToConstant: 372),
            barRow.widthAnchor.constraint(equalTo: column.widthAnchor),
            detail.widthAnchor.constraint(equalTo: column.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func cancelTask() {
        task.cancel()
        detail.stringValue = "正在取消…"
    }

    func refresh() {
        let snap = task.snapshot
        if let fraction = snap.fraction {
            if bar.isIndeterminate { bar.stopAnimation(nil); bar.isIndeterminate = false }
            bar.doubleValue = fraction
        }
        if !task.isCancelled { detail.stringValue = snap.current }
    }
}
