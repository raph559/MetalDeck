import Foundation

struct StoreScreenshot: Equatable {
    let thumbnail: URL
    let full: URL
}

// What Steam's public store says about a game: the page's text and screenshots, which appinfo does not carry.
struct StoreDetails: Equatable {
    var summary = ""
    // The store page's whole "About this game", which the summary, cut short by Steam, often only begins.
    var about = ""
    var genres: [String] = []
    var categories: [String] = []
    var screenshots: [StoreScreenshot] = []
    var released: String?
    var developers: [String] = []
    var publishers: [String] = []

    // The page offers the whole text when it says clearly more than the summary.
    var hasMore: Bool { about.count > summary.count + 40 }

    static func url(_ appid: UInt32) -> URL {
        URL(string: "https://store.steampowered.com/api/appdetails?appids=\(appid)&l=english")!
    }

    // The store's answer for this app, whether or not it has a page.
    static func entry(_ data: Data, appid: UInt32) -> [String: Any]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return root[String(appid)] as? [String: Any]
    }

    static func parse(_ data: Data, appid: UInt32) -> StoreDetails? {
        guard let entry = entry(data, appid: appid), entry["success"] as? Bool == true,
              let body = entry["data"] as? [String: Any] else { return nil }
        func descriptions(_ key: String) -> [String] {
            ((body[key] as? [[String: Any]]) ?? []).compactMap { $0["description"] as? String }
        }
        var details = StoreDetails()
        details.summary = plainText(body["short_description"] as? String ?? "")
        details.about = plainText(body["about_the_game"] as? String ?? "")
        if details.summary.isEmpty {
            details.summary = String(details.about.prefix(600))
        }
        details.genres = descriptions("genres")
        details.categories = descriptions("categories")
        details.screenshots = ((body["screenshots"] as? [[String: Any]]) ?? []).compactMap { shot in
            guard let thumbnail = (shot["path_thumbnail"] as? String).flatMap(URL.init(string:)),
                  let full = (shot["path_full"] as? String).flatMap(URL.init(string:)) else { return nil }
            return StoreScreenshot(thumbnail: thumbnail, full: full)
        }
        let date = (body["release_date"] as? [String: Any])?["date"] as? String
        details.released = date?.isEmpty == false ? date : nil
        details.developers = body["developers"] as? [String] ?? []
        details.publishers = body["publishers"] as? [String] ?? []
        return details
    }
}

private let blockTags: Set<String> = ["br", "p", "/p", "div", "/div", "li", "ul", "/ul", "ol", "/ol",
                                      "h1", "/h1", "h2", "/h2", "h3", "/h3", "h4", "/h4"]
private let entities: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]

// The text of a store HTML fragment: tags dropped, block tags as line breaks, entities decoded.
func plainText(_ html: String) -> String {
    var text = ""
    var index = html.startIndex
    while index < html.endIndex {
        let character = html[index]
        if character == "<", let close = html[index...].firstIndex(of: ">") {
            let name = html[html.index(after: index)..<close].lowercased()
                .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).first.map(String.init) ?? ""
            text.append(blockTags.contains(name.hasSuffix("/") ? String(name.dropLast()) : name) ? "\n" : " ")
            index = html.index(after: close)
            continue
        }
        text.append(character.isWhitespace ? " " : character)
        index = html.index(after: index)
    }
    var decoded = ""
    index = text.startIndex
    while index < text.endIndex {
        if text[index] == "&", let end = text[index...].prefix(12).firstIndex(of: ";") {
            let name = String(text[text.index(after: index)..<end])
            var replacement = entities[name]
            if replacement == nil, name.hasPrefix("#") {
                let digits = name.dropFirst()
                let value = digits.lowercased().hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                replacement = value.flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            }
            if let replacement {
                decoded += replacement
                index = text.index(after: end)
                continue
            }
        }
        decoded.append(text[index])
        index = text.index(after: index)
    }
    return decoded.split(separator: "\n")
        .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
}

// Store answers kept on disk for a few days, so a page opens complete offline and the store is asked rarely.
actor StoreClient {
    typealias Fetch = (URL) async throws -> Data
    static let retryAfter: TimeInterval = 60

    private let directory: URL
    private let maxAge: TimeInterval
    private let now: () -> Date
    private let fetch: Fetch
    private var memory: [UInt32: (details: StoreDetails?, at: Date)] = [:]
    private var failed: [UInt32: Date] = [:]
    private var pending: [UInt32: Task<Data?, Never>] = [:]

    init(directory: URL, maxAge: TimeInterval = 3 * 86400, now: @escaping () -> Date = Date.init,
         fetch: @escaping Fetch) {
        self.directory = directory
        self.maxAge = maxAge
        self.now = now
        self.fetch = fetch
    }

    func details(_ appid: UInt32) async -> StoreDetails? {
        let time = now()
        if let kept = memory[appid], time.timeIntervalSince(kept.at) < maxAge { return kept.details }
        let file = directory.appendingPathComponent("\(appid).json")
        let saved = read(file, appid: appid)
        if let saved, time.timeIntervalSince(saved.at) < maxAge {
            memory[appid] = saved
            return saved.details
        }
        if let last = failed[appid], time.timeIntervalSince(last) < Self.retryAfter { return saved?.details }
        let task = pending[appid] ?? Task { await download(appid) }
        pending[appid] = task
        let data = await task.value
        pending[appid] = nil
        guard let data, StoreDetails.entry(data, appid: appid) != nil else {
            failed[appid] = time
            return saved?.details
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        let details = StoreDetails.parse(data, appid: appid)
        memory[appid] = (details, time)
        failed[appid] = nil
        return details
    }

    private func download(_ appid: UInt32) async -> Data? {
        try? await fetch(StoreDetails.url(appid))
    }

    private func read(_ file: URL, appid: UInt32) -> (details: StoreDetails?, at: Date)? {
        guard let data = try? Data(contentsOf: file), StoreDetails.entry(data, appid: appid) != nil,
              let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        else { return nil }
        return (StoreDetails.parse(data, appid: appid), modified)
    }
}
