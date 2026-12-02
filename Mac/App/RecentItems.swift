import Observation
import PassCore

/// Items you opened or copied from, newest first. In memory, and forgotten on lock.
@Observable
final class RecentItems {
    private(set) var ids: [String] = []

    func add(_ id: String) {
        if ids.first == id { return }
        ids = Array(([id] + ids.filter { $0 != id }).prefix(5))
    }

    func clear() { if !ids.isEmpty { ids = [] } }
}
