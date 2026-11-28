import Foundation

struct ReadCompletionCards {
    private enum State {
        case unread
        case read(Date)
    }

    private static let maximumReadCards = 5
    private static let retention: TimeInterval = 60
    private var completions: [String: State] = [:]

    func containsReadCards() -> Bool {
        completions.values.contains { state in
            if case .read = state { return true }
            return false
        }
    }

    mutating func finished(_ sessionID: String) {
        completions[sessionID] = .unread
    }

    @discardableResult
    mutating func markRead(_ sessionID: String, now: Date) -> Bool {
        guard case .unread? = completions[sessionID] else { return false }
        completions[sessionID] = .read(now)
        return true
    }

    mutating func remove(_ sessionID: String) {
        completions.removeValue(forKey: sessionID)
    }

    mutating func retain(_ isStillIdle: (String) -> Bool) {
        completions = completions.filter { isStillIdle($0.key) }
    }

    func groupsToRemove(from idleGroups: [Set<String>], now: Date) -> [Set<String>] {
        let fullyRead = idleGroups.compactMap { group -> (ids: Set<String>, readAt: Date)? in
            let times = group.compactMap { id -> Date? in
                guard case .read(let readAt)? = completions[id] else { return nil }
                return readAt
            }
            // A related running or unread card keeps its whole group.
            guard times.count == group.count, let lastRead = times.max() else { return nil }
            return (group, lastRead)
        }.sorted { first, second in
            if first.readAt != second.readAt { return first.readAt < second.readAt }
            return (first.ids.min() ?? "") < (second.ids.min() ?? "")
        }

        var remaining = fullyRead.reduce(0) { $0 + $1.ids.count }
        var removals: [Set<String>] = []
        for group in fullyRead {
            let expired = now.timeIntervalSince(group.readAt) >= Self.retention
            guard expired || remaining > Self.maximumReadCards else { break }
            removals.append(group.ids)
            remaining -= group.ids.count
        }
        return removals
    }
}
