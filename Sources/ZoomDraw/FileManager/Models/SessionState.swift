import Foundation

struct PaneState: Codable {
    var tabs: [String]
    var selected: Int
}

struct SessionState: Codable {
    var dual: Bool
    var sideBySide: Bool
    var activeRight: Bool
    var left: PaneState
    var right: PaneState?
}

/// 窗口、标签页、双窗格状态，重启后恢复
enum SessionStore {
    private static let key = "session.v1"

    static func load() -> SessionState? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(SessionState.self, from: data)
    }

    static func save(_ state: SessionState) {
        if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
