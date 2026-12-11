import Foundation

// Steam's library art for the games this device's Steam cache has none for, as on a fresh install: fetched from
// Steam's CDN into appcache/librarycache, `parallel` at a time with the next starting as each ends, each file tried
// once a launch. A game drawn on screen without its art goes first. `arrived` runs at most every `settle` seconds
// while files come, and once at the end, for the library to read them.
actor LibraryArt {
    static let shared = LibraryArt()
    private static let parallel = 16
    private static let settle: TimeInterval = 0.75
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.httpMaximumConnectionsPerHost = parallel
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()
    private var tried: Set<String> = []
    private var queue: [ArtFetch] = []
    // The covers and logos of games on screen, before the rest.
    private var urgent: [ArtFetch] = []
    // Games drawn before their art was asked for, as on the first screen after signing in.
    private var shown: [UInt32] = []
    private var running = false
    private var fetched = 0
    private var absent = 0
    private var bytes = 0

    func fetch(_ wanted: [ArtFetch], into cache: URL, log: (@Sendable (String) -> Void)?,
               arrived: @escaping @Sendable () async -> Void) {
        let fresh = wanted.filter { tried.insert("\($0.appId)/\($0.file)").inserted }
        guard !fresh.isEmpty else { return }
        queue += fresh
        let early = shown
        shown = []
        early.forEach(prefer)
        guard !running else { return }
        running = true
        log?("MetalDeck: library art: fetching \(queue.count) images Steam's cache on this device lacks")
        Task { await self.drain(into: cache, log: log, arrived: arrived) }
    }

    private func next() -> ArtFetch? {
        if !urgent.isEmpty { return urgent.removeFirst() }
        return queue.isEmpty ? nil : queue.removeFirst()
    }

    // A game on screen without its art: its cover and logo next, its hero right after the games on screen.
    func prefer(_ appId: UInt32) {
        let mine = queue.filter { $0.appId == appId }
        guard !mine.isEmpty else {
            if !shown.contains(appId) { shown = Array((shown + [appId]).suffix(40)) }
            return
        }
        queue.removeAll { $0.appId == appId }
        urgent += mine.filter { $0.file != "library_hero.jpg" }
        queue.insert(contentsOf: mine.filter { $0.file == "library_hero.jpg" }, at: 0)
    }

    private func count(_ size: Int?) {
        if let size {
            fetched += 1
            bytes += size
        } else {
            absent += 1
        }
    }

    private func drain(into cache: URL, log: (@Sendable (String) -> Void)?, arrived: @escaping @Sendable () async -> Void) async {
        let started = Date()
        var told = Date.distantPast
        var unseen = 0
        await withTaskGroup(of: Int?.self) { group in
            var active = 0
            while active < Self.parallel, let item = next() {
                active += 1
                group.addTask { [session] in await Self.download(item, into: cache, session: session) }
            }
            while let size = await group.next() {
                active -= 1
                count(size)
                if size != nil { unseen += 1 }
                if unseen > 0, Date().timeIntervalSince(told) >= Self.settle {
                    unseen = 0
                    told = Date()
                    await arrived()
                }
                while active < Self.parallel, let item = next() {
                    active += 1
                    group.addTask { [session] in await Self.download(item, into: cache, session: session) }
                }
            }
        }
        if unseen > 0 { await arrived() }
        running = false
        let seconds = Date().timeIntervalSince(started)
        log?("MetalDeck: library art: \(fetched) images fetched (\(bytes / 1_000_000) MB in \(Int(seconds.rounded())) s), "
             + "\(absent) not on Steam's CDN")
    }

    // The file's size once written, or nil.
    private static func download(_ item: ArtFetch, into cache: URL, session: URLSession) async -> Int? {
        guard let (data, response) = try? await session.data(from: item.url),
              (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
        let folder = cache.appendingPathComponent(String(item.appId))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (try? data.write(to: folder.appendingPathComponent(item.file), options: .atomic)) == nil ? nil : data.count
    }
}
