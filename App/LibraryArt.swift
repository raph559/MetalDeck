import Foundation

// Steam's library art for the games this device's Steam cache has none for, as on a fresh install: fetched from
// Steam's CDN into appcache/librarycache, a few at a time, each file tried once a launch. `arrived` runs after each
// batch that brought files, for the library to read them.
actor LibraryArt {
    static let shared = LibraryArt()
    private static let parallel = 6
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()
    private var tried: Set<String> = []
    private var queue: [ArtFetch] = []
    private var running = false
    private var fetched = 0
    private var absent = 0

    func fetch(_ wanted: [ArtFetch], into cache: URL, log: (@Sendable (String) -> Void)?,
               arrived: @escaping @Sendable () async -> Void) {
        let fresh = wanted.filter { tried.insert("\($0.appId)/\($0.file)").inserted }
        guard !fresh.isEmpty else { return }
        queue += fresh
        guard !running else { return }
        running = true
        log?("MetalDeck: library art: fetching \(queue.count) images Steam's cache on this device lacks")
        Task { await self.drain(into: cache, log: log, arrived: arrived) }
    }

    private func drain(into cache: URL, log: (@Sendable (String) -> Void)?, arrived: @escaping @Sendable () async -> Void) async {
        while !queue.isEmpty {
            let batch = Array(queue.prefix(Self.parallel * 4))
            queue.removeFirst(batch.count)
            let results = await withTaskGroup(of: Bool.self) { group -> [Bool] in
                var results: [Bool] = []
                for (index, item) in batch.enumerated() {
                    if index >= Self.parallel, let done = await group.next() { results.append(done) }
                    group.addTask { [session] in await Self.download(item, into: cache, session: session) }
                }
                for await done in group { results.append(done) }
                return results
            }
            let got = results.filter { $0 }.count
            fetched += got
            absent += results.count - got
            if got > 0 { await arrived() }
        }
        running = false
        log?("MetalDeck: library art: \(fetched) images fetched, \(absent) not on Steam's CDN")
    }

    private static func download(_ item: ArtFetch, into cache: URL, session: URLSession) async -> Bool {
        guard let (data, response) = try? await session.data(from: item.url),
              (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return false }
        let folder = cache.appendingPathComponent(String(item.appId))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (try? data.write(to: folder.appendingPathComponent(item.file), options: .atomic)) != nil
    }
}
