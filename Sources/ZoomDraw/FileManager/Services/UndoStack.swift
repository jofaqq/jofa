import Foundation

/// 文件操作撤销栈：支持移动、重命名、复制、移到废纸篓、新建
final class UndoStack {
    static let shared = UndoStack()

    private struct Entry {
        let title: String
        let action: () -> [String]
    }

    private var entries: [Entry] = []

    var canUndo: Bool { !entries.isEmpty }
    var nextTitle: String? { entries.last?.title }

    /// action 执行撤销，返回错误信息列表
    func push(_ title: String, _ action: @escaping () -> [String]) {
        entries.append(Entry(title: title, action: action))
        if entries.count > 50 { entries.removeFirst() }
    }

    func undo() {
        guard let entry = entries.popLast() else { return }
        FileTransfer.presentErrors(entry.action())
    }

    // MARK: - 常用撤销动作

    static func moveBack(_ pairs: [(from: URL, to: URL)]) -> [String] {
        let fm = FileManager.default
        var errors: [String] = []
        for pair in pairs.reversed() {
            if fm.fileExists(atPath: pair.from.path) {
                errors.append("\(pair.from.lastPathComponent)：原位置已有同名项目")
                continue
            }
            do { try fm.moveItem(at: pair.to, to: pair.from) }
            catch { errors.append("\(pair.to.lastPathComponent)：\(error.localizedDescription)") }
        }
        return errors
    }

    static func restore(_ trashed: [(original: URL, trashed: URL)]) -> [String] {
        moveBack(trashed.map { (from: $0.original, to: $0.trashed) })
    }
}
