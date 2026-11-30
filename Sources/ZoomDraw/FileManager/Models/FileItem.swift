import Foundation
import UniformTypeIdentifiers

struct FileItem: Hashable {
    let url: URL
    let name: String
    let isDirectory: Bool
    let isPackage: Bool
    let size: Int64?
    let modificationDate: Date?
    let kind: String
    let contentType: UTType?

    /// 可以像文件夹一样进入（应用包等视为文件）
    var isNavigable: Bool { isDirectory && !isPackage }

    static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .fileSizeKey,
        .contentModificationDateKey, .localizedTypeDescriptionKey, .contentTypeKey,
    ]

    init(url: URL) {
        let keys = Set(Self.resourceKeys)
        let values = try? url.resourceValues(forKeys: keys)
        // 指向文件夹的符号链接，按目标判断是否为文件夹
        var target = values
        if values?.isSymbolicLink == true {
            target = try? url.resolvingSymlinksInPath().resourceValues(forKeys: keys)
        }
        self.url = url
        self.name = url.lastPathComponent
        self.isDirectory = target?.isDirectory ?? false
        self.isPackage = target?.isPackage ?? false
        self.size = values?.fileSize.map(Int64.init)
        self.modificationDate = values?.contentModificationDate
        self.kind = values?.localizedTypeDescription ?? ""
        self.contentType = values?.contentType
    }

    static func == (lhs: FileItem, rhs: FileItem) -> Bool { lhs.url == rhs.url }
    func hash(into hasher: inout Hasher) { hasher.combine(url) }

    func conforms(to type: UTType) -> Bool { contentType?.conforms(to: type) ?? false }
}

enum SortKey: String, Codable {
    case name, date, size, kind
}

struct NavigationHistory {
    private var backStack: [URL] = []
    private var forwardStack: [URL] = []

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    mutating func visit(from current: URL) {
        backStack.append(current)
        forwardStack.removeAll()
    }

    mutating func back(from current: URL) -> URL? {
        guard let previous = backStack.popLast() else { return nil }
        forwardStack.append(current)
        return previous
    }

    mutating func forward(from current: URL) -> URL? {
        guard let next = forwardStack.popLast() else { return nil }
        backStack.append(current)
        return next
    }
}

func samePath(_ a: URL, _ b: URL) -> Bool {
    a.standardizedFileURL.path == b.standardizedFileURL.path
}
