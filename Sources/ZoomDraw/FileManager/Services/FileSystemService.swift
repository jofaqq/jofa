import Foundation

enum FileSystemService {
    static func loadItems(at url: URL, showHidden: Bool) throws -> [FileItem] {
        if VirtualFolder.isVirtual(url) { return RecentsStore.shared.items() }
        let urls = try FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: FileItem.resourceKeys,
            options: showHidden ? [] : [.skipsHiddenFiles]
        )
        return urls.map { FileItem(url: $0) }
    }
}

/// 监听单个目录的变化，带防抖
final class DirectoryWatcher {
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private let onChange: () -> Void

    init?(url: URL, onChange: @escaping () -> Void) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        self.onChange = onChange

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .extend],
            queue: .main
        )
        src.setEventHandler { [weak self] in self?.schedule() }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onChange() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    deinit {
        pending?.cancel()
        source?.cancel()
    }
}
