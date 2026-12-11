import Combine
import Foundation

// What the downloads move, read from Stores twice a second while something downloads: all of them together for
// Downloads' graph, and each running one for its card. Nothing is read, and no timer runs, while nothing downloads.
@MainActor
final class TrafficMonitor: ObservableObject {
    @Published private(set) var history = TrafficHistory()
    @Published private(set) var games: [UInt32: TrafficHistory] = [:]
    private var running: [UInt32] = []
    private var reading: Task<Void, Never>?
    private var following: AnyCancellable?

    // The downloads running, as the service changes them.
    func follow<P: Publisher>(_ downloads: P) where P.Output == [UInt32], P.Failure == Never {
        following = downloads.removeDuplicates().sink { [weak self] ids in
            self?.running = ids
            self?.update()
        }
    }

    // Downloads wait while a game runs: nothing moves, so nothing is read.
    var paused = false {
        didSet { if paused != oldValue { update() } }
    }

    private func update() {
        let active = !running.isEmpty && !paused
        if active, reading == nil {
            reading = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    self.read()
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
            }
        } else if !active, let task = reading {
            task.cancel()
            reading = nil
            // What moved up to the stop, then the graph stands still.
            read()
            history.stop()
        }
    }

    private func read() {
        let now = ProcessInfo.processInfo.systemUptime
        let all = StoreBridge.traffic(appId: 0)
        history.record(network: all.network, disk: all.disk, at: now)
        var games = self.games.filter { running.contains($0.key) }
        for appid in running {
            let own = StoreBridge.traffic(appId: appid)
            games[appid, default: TrafficHistory(span: 4)].record(network: own.network, disk: own.disk, at: now)
        }
        self.games = games
    }
}
