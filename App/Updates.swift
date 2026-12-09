import Foundation

// A Steam app manifest's StateFlags: 4 is an installed game. Any other bit set with it says something is unfinished:
// the store writes 1030 (installed, update required, update started) over an installed game while its update runs or
// waits stopped. The bits are the store's STATE_UNFINISHED_MASK.
private let unfinishedFlags: Int64 = 2 | 32 | 128 | 256 | 512 | 1024 | 2048 | 65536 | 131072 | 262144 | 524288 | 1048576
    | 2097152 | 4194304 | 8388608

enum ManifestKind: Equatable {
    case notInstalled
    case installed
    // Installed once, and a newer build is being written or was stopped part way: the game can't start meanwhile.
    case updating
}

func manifestKind(flags: Int64) -> ManifestKind {
    guard flags & 4 != 0 else { return .notInstalled }
    return flags & unfinishedFlags == 0 ? .installed : .updating
}

// An installed game Steam has another public build of than the one its manifest records. `current` is Steam's last
// answer for it; without an answer, or without a build on disk, nothing is said.
func updateAvailable(_ game: Game, current: UInt64?) -> Bool {
    guard let current, current != 0, game.canRunHere, game.isInstalled, game.installedBuild != 0 else { return false }
    return current != game.installedBuild
}

// What the check asks Steam about: the installed games and the build each records.
func installedBuilds(_ games: [Game]) -> [(UInt32, UInt64)] {
    games.filter { $0.canRunHere && $0.isInstalled && $0.installedBuild != 0 }
        .map { ($0.id, $0.installedBuild) }
        .sorted { $0.0 < $1.0 }
}

struct StoreUpdate: Equatable, Sendable {
    let appId: UInt32
    let installed: UInt64
    let current: UInt64
}

func updateRequestJSON(_ builds: [(UInt32, UInt64)]) -> String? {
    guard !builds.isEmpty else { return nil }
    let pairs = builds.map { [NSNumber(value: $0.0), NSNumber(value: $0.1)] }
    guard let data = try? JSONSerialization.data(withJSONObject: pairs) else { return nil }
    return String(data: data, encoding: .utf8)
}

// The games Steam says are out of date; nil when it gave no answer.
func parseUpdates(_ object: [String: Any]) -> [StoreUpdate]? {
    guard object["ok"] as? Bool == true, let list = object["updates"] as? [[String: Any]] else { return nil }
    return list.compactMap { item in
        guard let app = (item["appId"] as? NSNumber)?.uint32Value,
              let installed = (item["installed"] as? NSNumber)?.uint64Value,
              let current = (item["public"] as? NSNumber)?.uint64Value, current != 0 else { return nil }
        return StoreUpdate(appId: app, installed: installed, current: current)
    }
}

// The updates queued by themselves: the games out of date by Steam's answer, and the ones whose update stopped part way
// when MetalDeck closed, that the player hasn't stopped and that aren't already waiting or running, the most recently
// played first.
func autoUpdates(games: [UInt32: Game], current: [UInt32: UInt64], skipped: Set<UInt32>, waiting: [UInt32],
                 running: Set<UInt32>) -> [UInt32] {
    let candidates = Set(current.keys).union(games.values.filter(\.updating).map(\.id))
    let due = candidates.compactMap { id -> Game? in
        guard let game = games[id], game.updating || updateAvailable(game, current: current[id]), !skipped.contains(id),
              !waiting.contains(id), !running.contains(id) else { return nil }
        return game
    }
    return due.sorted { first, second in
        switch (first.lastPlayed, second.lastPlayed) {
        case let (a?, b?) where a != b: return a > b
        case (_?, nil): return true
        case (nil, _?): return false
        default: return first.name.localizedStandardCompare(second.name) == .orderedAscending
        }
    }.map(\.id)
}

// The queued update to start now: none while another runs, and a game being played waits for it to end.
func nextUpdate(queue: [UInt32], running: Set<UInt32>, busy: Set<UInt32>) -> UInt32? {
    guard running.isEmpty else { return nil }
    return queue.first { !busy.contains($0) }
}
