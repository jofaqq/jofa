import Foundation

enum ViewLayout: String, Codable, CaseIterable {
    case list, icon, column
}

/// 一个文件夹的视图设置（布局、排序、列、图标大小、隐藏文件）
struct ViewSettings: Codable, Equatable {
    var layout: ViewLayout = .list
    var sortKey: SortKey = .name
    var sortAscending = true
    var iconSize: Double = 80
    var showHidden = false
    var columnWidths: [String: Double] = [:]
    var hiddenColumns: [String] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        layout = (try? c.decode(ViewLayout.self, forKey: .layout)) ?? .list
        sortKey = (try? c.decode(SortKey.self, forKey: .sortKey)) ?? .name
        sortAscending = (try? c.decode(Bool.self, forKey: .sortAscending)) ?? true
        iconSize = (try? c.decode(Double.self, forKey: .iconSize)) ?? 80
        showHidden = (try? c.decode(Bool.self, forKey: .showHidden)) ?? false
        columnWidths = (try? c.decode([String: Double].self, forKey: .columnWidths)) ?? [:]
        hiddenColumns = (try? c.decode([String].self, forKey: .hiddenColumns)) ?? []
    }
}

private struct ViewStateDisk: Codable {
    var global: ViewSettings
    var folders: [String: ViewSettings]
}

/// 视图记忆：每个文件夹单独保存，没有设置过的使用全局默认
final class ViewStateStore {
    static let shared = ViewStateStore()

    private(set) var global = ViewSettings()
    private var folders: [String: ViewSettings] = [:]
    private let fileURL: URL
    private var pendingSave: DispatchWorkItem?

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ZoomDraw", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("viewstate.json")

        if let data = try? Data(contentsOf: fileURL),
           let disk = try? JSONDecoder().decode(ViewStateDisk.self, from: data) {
            global = disk.global
            folders = disk.folders
        }
    }

    private func key(_ url: URL) -> String { url.standardizedFileURL.path }

    func settings(for url: URL) -> ViewSettings { folders[key(url)] ?? global }

    func hasCustom(for url: URL) -> Bool { folders[key(url)] != nil }

    func save(_ settings: ViewSettings, for url: URL) {
        folders[key(url)] = settings
        scheduleSave()
    }

    func reset(_ url: URL) {
        folders.removeValue(forKey: key(url))
        scheduleSave()
    }

    func setGlobal(_ settings: ViewSettings) {
        global = settings
        scheduleSave()
    }

    /// 防抖写盘（拖动列宽等操作会频繁触发）
    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flush() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func flush() {
        pendingSave?.cancel()
        let disk = ViewStateDisk(global: global, folders: folders)
        if let data = try? JSONEncoder().encode(disk) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
