import Foundation

struct StoreLibraryLaunch: Equatable, Sendable {
    let executable: String
    let arguments: String
    let workingDir: String
    var description = ""
}

struct StoreLibraryGame: Equatable, Sendable {
    let appId: UInt32
    let name: String
    let installDir: String
    let launch: StoreLibraryLaunch?
    let linuxDownload: Int64
    let linuxDisk: Int64
    let developer: String
    let publisher: String
    let released: TimeInterval
    let reviewScore: Int
    let reviewPercent: Int
    let metacritic: Int
    let controllerSupport: String
    // Every entry Play offers, the plain one first.
    var launches: [StoreLibraryLaunch] = []
    // The library art's paths in appinfo, under the app's folder on Steam's CDN; empty when it gives none.
    var coverPath = ""
    var heroPath = ""
    var logoPath = ""
}

// A library image this device's Steam cache lacks: where Steam's CDN keeps it, and the name the library reads it under
// in appcache/librarycache/<appid>.
struct ArtFetch: Equatable, Sendable {
    let appId: UInt32
    // Tried in order until one answers.
    let urls: [URL]
    let file: String
}

private let steamArtBase = "https://shared.steamstatic.com/store_item_assets/"

// A path under the app's folder on Steam's CDN, never outside it.
private func steamArtURL(_ appId: UInt32, _ path: String) -> URL? {
    guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
    return URL(string: steamArtBase + "steam/apps/\(appId)/\(path)")
}

// The covers first, which every screen shows, then the logos, small, then the heroes, large and shown only behind the
// game in focus. A path appinfo gives is used as it is,
// else Steam's usual file name.
func missingArt(_ library: Library, remote: [StoreLibraryGame]) -> [ArtFetch] {
    var covers: [ArtFetch] = [], heroes: [ArtFetch] = [], logos: [ArtFetch] = []
    for entry in remote.sorted(by: { $0.appId < $1.appId }) {
        guard let art = library.games[entry.appId]?.art else { continue }
        // appinfo's path first, then Steam's usual names: some games have only the 600x900 cover, not the 2x one.
        func fetch(_ path: String, _ names: [String]) -> ArtFetch? {
            var urls: [URL] = []
            for candidate in [path] + names {
                if let url = steamArtURL(entry.appId, candidate), !urls.contains(url) { urls.append(url) }
            }
            return urls.isEmpty ? nil : ArtFetch(appId: entry.appId, urls: urls, file: names[0])
        }
        if art.cover == nil, let item = fetch(entry.coverPath, ["library_600x900_2x.jpg", "library_600x900.jpg"]) {
            covers.append(item)
        }
        if art.hero == nil, let item = fetch(entry.heroPath, ["library_hero.jpg"]) { heroes.append(item) }
        if art.logo == nil, let item = fetch(entry.logoPath, ["logo.png"]) { logos.append(item) }
    }
    return covers + logos + heroes
}

// Steam's store names some covers and heroes as no rule guesses (a portrait.png): IStoreBrowseService/GetItems with
// include_assets gives each app's own file names. The question for a few apps, and what its answer gives for the
// images that failed.
func storeAssetsQuery(_ appIds: [UInt32]) -> URL? {
    let ids = appIds.map { "{\"appid\":\($0)}" }.joined(separator: ",")
    let input = "{\"ids\":[\(ids)],\"context\":{\"language\":\"english\",\"country_code\":\"US\"},"
        + "\"data_request\":{\"include_assets\":true}}"
    var components = URLComponents(string: "https://api.steampowered.com/IStoreBrowseService/GetItems/v1/")
    components?.queryItems = [URLQueryItem(name: "input_json", value: input)]
    return components?.url
}

func storeAssetFetches(_ json: Data, failed: [ArtFetch]) -> [ArtFetch] {
    guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
          let items = (root["response"] as? [String: Any])?["store_items"] as? [[String: Any]] else { return [] }
    var assets: [UInt32: [String: Any]] = [:]
    for item in items {
        if let id = (item["appid"] as? NSNumber)?.uint32Value, let found = item["assets"] as? [String: Any] {
            assets[id] = found
        }
    }
    return failed.compactMap { fetch in
        guard let found = assets[fetch.appId], let format = found["asset_url_format"] as? String,
              format.hasPrefix("steam/apps/\(fetch.appId)/") else { return nil }
        let keys = fetch.file == "library_hero.jpg" ? ["library_hero_2x", "library_hero"]
            : fetch.file == "logo.png" ? [] : ["library_capsule_2x", "library_capsule"]
        let urls = keys.compactMap { key -> URL? in
            guard let name = found[key] as? String, !name.isEmpty, !name.contains("/"), !name.contains("..") else {
                return nil
            }
            return URL(string: steamArtBase + format.replacingOccurrences(of: "${FILENAME}", with: name))
        }.filter { !fetch.urls.contains($0) }
        return urls.isEmpty ? nil : ArtFetch(appId: fetch.appId, urls: urls, file: fetch.file)
    }
}

struct StoreDownload: Equatable, Sendable {
    var done: Int64
    var total: Int64
    var phase: String
}

struct LaunchEntry: Equatable {
    let executable: String
    let arguments: [String]
    let workingDir: String?
    // Steam's label for the entry; empty for the plain Play one.
    var description = ""
}

struct GameArt: Equatable {
    var cover: URL?
    var hero: URL?
    var heroBlur: URL?
    var logo: URL?
}

enum InstallState: Equatable {
    case notInstalled
    case downloading(done: Int64, total: Int64)
    case installed(guestDir: String, sizeOnDisk: Int64)
}

struct GameReview: Equatable {
    // Steam's review summary, 1 (overwhelmingly negative) to 9 (overwhelmingly positive).
    let score: Int
    let percent: Int

    var summary: String {
        let names = ["Overwhelmingly Negative", "Very Negative", "Negative", "Mostly Negative", "Mixed",
                     "Mostly Positive", "Positive", "Very Positive", "Overwhelmingly Positive"]
        return names[min(max(score, 1), 9) - 1]
    }
}

enum ControllerSupport: Equatable { case full, partial }

struct GameDetails: Equatable {
    var developer: String?
    var publisher: String?
    var released: Date?
    var review: GameReview?
    var metacritic: Int?
    var controller: ControllerSupport?
    var languages: [String] = []
    // Bytes of the Linux or OS-neutral public depots in English; 0 when appinfo gives no sizes.
    var download: Int64 = 0
    var disk: Int64 = 0
}

struct Game: Identifiable, Equatable {
    let id: UInt32
    let name: String
    var art: GameArt
    var lastPlayed: Date?
    var playtimeMinutes: Int
    var install: InstallState
    // nil when the game has no Linux build: it needs Windows support.
    var launch: LaunchEntry?
    var details = GameDetails()
    // Every entry Play offers, the plain one first; Play asks which one when there are several.
    var launches: [LaunchEntry] = []
    // The build the manifest records, 0 when it records none; what an update is checked against.
    var installedBuild: UInt64 = 0
    // An installed game whose update runs or stopped part way: its files are on disk, but it can't start.
    var updating = false
    // The size the manifest records while it updates, since `install` then counts what was downloaded.
    var installedBytes: Int64 = 0

    var canRunHere: Bool { launch != nil }

    var isInstalled: Bool {
        if case .installed = install { return true }
        return false
    }
}

struct Library: Equatable {
    var games: [UInt32: Game] = [:]
    var recent: [Game] = []
    var installed: [Game] = []
    var all: [Game] = []
    var readyToInstall: [Game] = []

    init(games: [UInt32: Game] = [:]) {
        self.games = games
        let byName = games.values.sorted { sortKey($0.name) < sortKey($1.name) }
        all = byName
        recent = Array(byName.filter { $0.lastPlayed != nil }
            .sorted { $0.lastPlayed! > $1.lastPlayed! }
            .prefix(10))
        readyToInstall = byName.filter { $0.canRunHere && $0.install == .notInstalled }
        installed = byName.filter { $0.install != .notInstalled }.sorted { first, second in
            switch (first.lastPlayed, second.lastPlayed) {
            case let (a?, b?): return a > b
            case (_?, nil): return true
            default: return false
            }
        }
    }
}

private func sortKey(_ name: String) -> String {
    let lowered = name.lowercased()
    return lowered.hasPrefix("the ") ? String(lowered.dropFirst(4)) : lowered
}

func splitArguments(_ line: String) -> [String] {
    var arguments: [String] = []
    var current = ""
    var quoted = false
    var started = false
    for character in line {
        if character == "\"" {
            quoted.toggle()
            started = true
        } else if character.isWhitespace && !quoted {
            if started { arguments.append(current) }
            current = ""
            started = false
        } else {
            current.append(character)
            started = true
        }
    }
    if started { arguments.append(current) }
    return arguments
}

enum SteamLibrary {
    enum Failure: Error { case badMagic(String) }

    // The owned games as Steam's own files describe them. steamRoot is the host folder of the guest's Steam
    // install; guestRoot is the host folder of the guest's / (library folder paths are guest paths).
    static func load(steamRoot: URL, guestRoot: URL) throws -> Library {
        let apps = try readAppInfo(steamRoot.appendingPathComponent("appcache/appinfo.vdf"))
        let packages = try readPackageInfo(steamRoot.appendingPathComponent("appcache/packageinfo.vdf"))
        let played = readPlayed(steamRoot: steamRoot)
        let folders = libraryFolders(steamRoot: steamRoot, guestRoot: guestRoot)
        let cache = steamRoot.appendingPathComponent("appcache/librarycache")

        var inPackages: [UInt32: Set<UInt32>] = [:]
        for (package, appids) in packages {
            for appid in appids { inPackages[appid, default: []].insert(package) }
        }

        var games: [UInt32: Game] = [:]
        for (appid, info) in apps {
            guard let common = info["common"], common["type"]?.string?.lowercased() == "game" else { continue }
            let owners = inPackages[appid] ?? []
            let lastPlayed = played[appid]?.lastPlayed
            let launches = launchEntries(info.at("config", "launch"))
            let read = install(appid: appid, folders: folders, guestRoot: guestRoot)
            guard !owners.subtracting([0]).isEmpty || (owners.contains(0) && lastPlayed != nil) else { continue }
            games[appid] = Game(id: appid,
                                name: common["name"]?.string ?? "App \(appid)",
                                art: art(appid: appid, common: common, cache: cache),
                                lastPlayed: lastPlayed,
                                playtimeMinutes: played[appid]?.playtime ?? 0,
                                install: read.state,
                                launch: launches.first,
                                details: details(info),
                                launches: launches,
                                installedBuild: read.build, updating: read.updating, installedBytes: read.bytes)
        }
        return Library(games: games)
    }

    // Only the install states, from the appmanifests: cheap enough to follow a download every few seconds.
    static func refreshInstalls(_ library: Library, steamRoot: URL, guestRoot: URL) -> Library {
        let folders = libraryFolders(steamRoot: steamRoot, guestRoot: guestRoot)
        var games = library.games
        for (appid, game) in games {
            let read = install(appid: appid, folders: folders, guestRoot: guestRoot)
            if read.state != game.install { games[appid]?.install = read.state }
            if read.build != game.installedBuild { games[appid]?.installedBuild = read.build }
            if read.updating != game.updating { games[appid]?.updating = read.updating }
            if read.bytes != game.installedBytes { games[appid]?.installedBytes = read.bytes }
        }
        return Library(games: games)
    }

    // Merges owned games fetched directly from Steam CM (native Stores) into the local VDF library, so a fresh
    // install without appinfo.vdf or newly bought games appear without ever running the web helper.
    static func merge(local: Library, remote: [StoreLibraryGame], steamRoot: URL, guestRoot: URL) -> Library {
        guard !remote.isEmpty else { return local }
        let folders = libraryFolders(steamRoot: steamRoot, guestRoot: guestRoot)
        let cache = steamRoot.appendingPathComponent("appcache/librarycache")
        var games = local.games
        func launchEntry(_ launch: StoreLibraryLaunch) -> LaunchEntry {
            var entry = LaunchEntry(executable: launch.executable, arguments: splitArguments(launch.arguments),
                                    workingDir: launch.workingDir.isEmpty ? nil : launch.workingDir)
            entry.description = launch.description
            return entry
        }
        for entry in remote {
            let launch = entry.launch.map(launchEntry)
            let launches = entry.launches.map(launchEntry)
            // Steam's answer is newer than appinfo.vdf, which a Steam client wrote when it last ran: it says whether
            // the public branch still has a Linux build, and how big its install is. A Linux build on disk still runs.
            if var game = games[entry.appId] {
                if launch != nil || !game.isInstalled {
                    game.launch = launch
                    game.launches = launches
                }
                game.details.download = entry.linuxDownload
                game.details.disk = entry.linuxDisk
                games[entry.appId] = game
                continue
            }
            var details = GameDetails()
            if !entry.developer.isEmpty { details.developer = entry.developer }
            if !entry.publisher.isEmpty { details.publisher = entry.publisher }
            if entry.released > 0 { details.released = Date(timeIntervalSince1970: entry.released) }
            if (1...9).contains(entry.reviewScore) {
                details.review = GameReview(score: entry.reviewScore, percent: entry.reviewPercent)
            }
            if entry.metacritic > 0 { details.metacritic = entry.metacritic }
            switch entry.controllerSupport {
            case "full": details.controller = .full
            case "partial": details.controller = .partial
            default: break
            }
            details.download = entry.linuxDownload
            details.disk = entry.linuxDisk
            let folder = cache.appendingPathComponent(String(entry.appId))
            func cached(_ names: [String]) -> URL? {
                names.lazy.map { folder.appendingPathComponent($0) }
                    .first { FileManager.default.fileExists(atPath: $0.path) }
            }
            let art = GameArt(cover: cached(["library_600x900_2x.jpg", "library_600x900.jpg"]),
                              hero: cached(["library_hero.jpg"]),
                              heroBlur: nil,
                              logo: cached(["logo.png"]))
            let read = install(appid: entry.appId, folders: folders, guestRoot: guestRoot)
            games[entry.appId] = Game(id: entry.appId, name: entry.name, art: art, lastPlayed: nil,
                                      playtimeMinutes: 0, install: read.state, launch: launch, details: details,
                                      launches: launches, installedBuild: read.build, updating: read.updating,
                                      installedBytes: read.bytes)
        }
        return Library(games: games)
    }

    static func readAppInfo(_ url: URL) throws -> [UInt32: VDF] {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        var offset = 0
        let magic = try readUInt32(data, &offset)
        _ = try readUInt32(data, &offset)
        var keys: [String]?
        switch magic {
        case 0x07564429:
            let tableOffset = Int(try readUInt64(data, &offset))
            var at = tableOffset
            let count = Int(try readUInt32(data, &at))
            var table: [String] = []
            table.reserveCapacity(count)
            for _ in 0..<count {
                guard let end = data[at...].firstIndex(of: 0) else { throw VDFError.truncated(at: at) }
                table.append(VDF.decode(data[at..<end]))
                at = end + 1
            }
            keys = table
        case 0x07564428:
            keys = nil
        default:
            throw Failure.badMagic(String(magic, radix: 16))
        }
        var apps: [UInt32: VDF] = [:]
        while true {
            let appid = try readUInt32(data, &offset)
            if appid == 0 { break }
            let size = Int(try readUInt32(data, &offset))
            let next = offset + size
            var at = offset + 60
            let root = try VDF.binary(data, at: &at, keys: keys)
            apps[appid] = root["appinfo"] ?? root
            offset = next
        }
        return apps
    }

    static func readPackageInfo(_ url: URL) throws -> [UInt32: [UInt32]] {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        var offset = 0
        let magic = try readUInt32(data, &offset)
        _ = try readUInt32(data, &offset)
        guard magic == 0x06565528 || magic == 0x06565527 else { throw Failure.badMagic(String(magic, radix: 16)) }
        var packages: [UInt32: [UInt32]] = [:]
        while true {
            let package = try readUInt32(data, &offset)
            if package == 0xFFFFFFFF { break }
            offset += 24 + (magic == 0x06565528 ? 8 : 0)
            let root = try VDF.binary(data, at: &offset, keys: nil)
            let body = root[String(package)] ?? root
            let appids = (body["appids"]?.object ?? [:]).values.compactMap { $0.int }.map { UInt32(truncatingIfNeeded: $0) }
            packages[package] = appids
        }
        return packages
    }

    private struct Played { var lastPlayed: Date?; var playtime: Int }

    private static func readPlayed(steamRoot: URL) -> [UInt32: Played] {
        guard let config = localConfig(steamRoot: steamRoot),
              let data = try? Data(contentsOf: config),
              let root = try? VDF.text(data),
              let apps = root.at("UserLocalConfigStore", "Software", "Valve", "Steam", "apps")?.object
        else { return [:] }
        var played: [UInt32: Played] = [:]
        for (key, value) in apps {
            guard let appid = UInt32(key) else { continue }
            let last = value["LastPlayed"]?.int ?? 0
            played[appid] = Played(lastPlayed: last > 0 ? Date(timeIntervalSince1970: TimeInterval(last)) : nil,
                                   playtime: Int(value["Playtime"]?.int ?? 0))
        }
        return played
    }

    // The most recent user's localconfig.vdf: loginusers.vdf names them; else the newest one in userdata.
    private static func localConfig(steamRoot: URL) -> URL? {
        let userdata = steamRoot.appendingPathComponent("userdata")
        if let data = try? Data(contentsOf: steamRoot.appendingPathComponent("config/loginusers.vdf")),
           let users = (try? VDF.text(data))?["users"]?.object {
            let chosen = users.max { first, second in
                let a = (first.value["MostRecent"]?.int ?? 0, first.value["Timestamp"]?.int ?? 0)
                let b = (second.value["MostRecent"]?.int ?? 0, second.value["Timestamp"]?.int ?? 0)
                return a < b
            }
            if let chosen, let steamID = UInt64(chosen.key) {
                let url = userdata.appendingPathComponent("\(steamID & 0xFFFFFFFF)/config/localconfig.vdf")
                if FileManager.default.fileExists(atPath: url.path) { return url }
            }
        }
        let accounts = (try? FileManager.default.contentsOfDirectory(atPath: userdata.path)) ?? []
        return accounts.map { userdata.appendingPathComponent("\($0)/config/localconfig.vdf") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .max { modified($0) < modified($1) }
    }

    private static func modified(_ url: URL) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .distantPast
    }

    // Library folder guest paths; the Steam install itself when libraryfolders.vdf is missing.
    private static func libraryFolders(steamRoot: URL, guestRoot: URL) -> [String] {
        var folders: [String] = []
        if let data = try? Data(contentsOf: steamRoot.appendingPathComponent("config/libraryfolders.vdf")),
           let entries = (try? VDF.text(data))?["libraryfolders"]?.object {
            for key in entries.keys.sorted(by: { (Int($0) ?? 0) < (Int($1) ?? 0) }) {
                if let path = entries[key]?["path"]?.string { folders.append(path) }
            }
        }
        if folders.isEmpty {
            let root = guestRoot.standardizedFileURL.path
            let steam = steamRoot.standardizedFileURL.path
            folders.append(steam.hasPrefix(root) ? String(steam.dropFirst(root.count)) : steam)
        }
        return folders.map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
    }

    static func installState(appid: UInt32, steamRoot: URL, guestRoot: URL) -> InstallState {
        install(appid: appid, folders: libraryFolders(steamRoot: steamRoot, guestRoot: guestRoot), guestRoot: guestRoot).state
    }

    // The build an installed app's manifest gives, 0 when none does.
    static func installedBuild(appid: UInt32, steamRoot: URL, guestRoot: URL) -> UInt64 {
        let folders = libraryFolders(steamRoot: steamRoot, guestRoot: guestRoot)
        return install(appid: appid, folders: folders, guestRoot: guestRoot).build
    }

    // What a game's manifest says. An installed game whose update is running or stopped reads as a download, with the
    // build and size it has until the update ends, so nothing treats it as one that can start.
    private struct InstallRead {
        var state = InstallState.notInstalled
        var build: UInt64 = 0
        var updating = false
        var bytes: Int64 = 0
    }

    private static func install(appid: UInt32, folders: [String], guestRoot: URL) -> InstallRead {
        for folder in folders {
            let manifest = guestRoot.appendingPathComponent("\(folder)/steamapps/appmanifest_\(appid).acf")
            guard let data = try? Data(contentsOf: manifest), let state = (try? VDF.text(data))?["AppState"] else { continue }
            let kind = manifestKind(flags: state["StateFlags"]?.int ?? 0)
            let size = state["SizeOnDisk"]?.int ?? 0
            let build = UInt64(max(state["buildid"]?.int ?? 0, 0))
            if kind == .installed, let dir = state["installdir"]?.string {
                return InstallRead(state: .installed(guestDir: "\(folder)/steamapps/common/\(dir)", sizeOnDisk: size),
                                   build: build, bytes: size)
            }
            // A fresh install's manifest has no byte counts until the client has the depot manifests.
            let downloading = InstallState.downloading(done: state["BytesDownloaded"]?.int ?? 0,
                                                       total: state["BytesToDownload"]?.int ?? 0)
            if kind == .updating {
                return InstallRead(state: downloading, build: build, updating: true, bytes: size)
            }
            return InstallRead(state: downloading)
        }
        return InstallRead()
    }

    // The Linux entries Steam's Play offers for the public branch, default ones first, in Steam's order. Servers,
    // editors, VR, safe mode, benchmarks and the like are never Play; an entry tied to other branches is left out.
    static func launchEntries(_ launch: VDF?) -> [LaunchEntry] {
        guard let entries = launch?.object else { return [] }
        var ranked: [(rank: Int, key: Int, entry: LaunchEntry)] = []
        for (key, entry) in entries {
            let type = entry["type"]?.string?.lowercased() ?? ""
            let rank: Int
            switch type {
            case "", "default": rank = 0
            case "none": rank = 1
            case _ where type.hasPrefix("option"): rank = 2
            default: continue
            }
            let executable = (entry["executable"]?.string ?? "").replacingOccurrences(of: "\\", with: "/")
            guard !executable.isEmpty else { continue }
            let systems = (entry.at("config", "oslist")?.string ?? "").lowercased()
                .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let lowered = executable.lowercased()
            let linux = systems.contains("linux") || (systems.isEmpty && !lowered.hasSuffix(".exe") && !lowered.hasSuffix(".bat"))
            guard linux else { continue }
            let branches = (entry.at("config", "betakey")?.string ?? "").split(separator: " ")
            guard branches.isEmpty || branches.contains("public") else { continue }
            let directory = (entry["workingdir"]?.string ?? "").replacingOccurrences(of: "\\", with: "/")
            var candidate = LaunchEntry(executable: executable,
                                        arguments: splitArguments(entry["arguments"]?.string ?? ""),
                                        workingDir: directory.isEmpty ? nil : directory)
            candidate.description = entry["description"]?.string ?? ""
            guard !ranked.contains(where: { $0.entry.executable == executable && $0.entry.arguments == candidate.arguments })
            else { continue }
            ranked.append((rank, Int(key) ?? Int.max, candidate))
        }
        return ranked.sorted { ($0.rank, $0.key) < ($1.rank, $1.key) }.map(\.entry)
    }

    static let languageNames: [String: String] = [
        "english": "English", "french": "French", "german": "German", "italian": "Italian", "spanish": "Spanish (Spain)",
        "latam": "Spanish (Latin America)", "portuguese": "Portuguese", "brazilian": "Portuguese (Brazil)",
        "russian": "Russian", "polish": "Polish", "japanese": "Japanese", "koreana": "Korean",
        "schinese": "Simplified Chinese", "tchinese": "Traditional Chinese", "turkish": "Turkish", "ukrainian": "Ukrainian",
        "dutch": "Dutch", "czech": "Czech", "hungarian": "Hungarian", "swedish": "Swedish", "danish": "Danish",
        "finnish": "Finnish", "norwegian": "Norwegian", "greek": "Greek", "romanian": "Romanian", "bulgarian": "Bulgarian",
        "thai": "Thai", "vietnamese": "Vietnamese", "arabic": "Arabic", "indonesian": "Indonesian",
    ]

    private static func details(_ info: VDF) -> GameDetails {
        let common = info["common"]
        var details = GameDetails()
        for association in (common?["associations"]?.object ?? [:]).sorted(by: { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) }) {
            guard let name = association.value["name"]?.string, !name.isEmpty else { continue }
            switch association.value["type"]?.string {
            case "developer" where details.developer == nil: details.developer = name
            case "publisher" where details.publisher == nil: details.publisher = name
            default: break
            }
        }
        details.developer = details.developer ?? info.at("extended", "developer")?.string
        details.publisher = details.publisher ?? info.at("extended", "publisher")?.string
        if let released = common?["steam_release_date"]?.int ?? common?["original_release_date"]?.int, released > 0 {
            details.released = Date(timeIntervalSince1970: TimeInterval(released))
        }
        if let score = common?["review_score"]?.int, (1...9).contains(score) {
            details.review = GameReview(score: Int(score), percent: Int(common?["review_percentage"]?.int ?? 0))
        }
        if let metacritic = common?["metacritic_score"]?.int, metacritic > 0 { details.metacritic = Int(metacritic) }
        switch common?["controller_support"]?.string?.lowercased() {
        case "full": details.controller = .full
        case "partial": details.controller = .partial
        default: break
        }
        let languages = (common?["supported_languages"]?.object ?? [:])
            .filter { $0.value["supported"]?.string?.lowercased() == "true" }.keys
        details.languages = languages.map { languageNames[$0] ?? $0.capitalized }
            .sorted { ($0 == "English" ? 0 : 1, $0) < ($1 == "English" ? 0 : 1, $1) }
        for (key, depot) in info["depots"]?.object ?? [:] where UInt32(key) != nil {
            guard depot["dlcappid"] == nil, depot["sharedinstall"] == nil, depot["depotfromapp"] == nil,
                  depot["optional"] == nil, let manifest = depot.at("manifests", "public") else { continue }
            let config = depot["config"]
            let systems = (config?["oslist"]?.string ?? "").lowercased()
            let language = (config?["language"]?.string ?? "").lowercased()
            guard systems.isEmpty || systems.contains("linux"), language.isEmpty || language == "english",
                  config?["lowviolence"] == nil else { continue }
            details.download += manifest["download"]?.int ?? 0
            details.disk += manifest["size"]?.int ?? 0
        }
        return details
    }

    private static func art(appid: UInt32, common: VDF, cache: URL) -> GameArt {
        let folder = cache.appendingPathComponent(String(appid))
        func existing(_ name: String?) -> URL? {
            guard let name, !name.isEmpty else { return nil }
            let url = folder.appendingPathComponent(name)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        func asset(_ key: String, fallbacks: [String]) -> URL? {
            let assets = common.at("library_assets_full", key)
            for size in ["image2x", "image"] {
                guard let images = assets?[size]?.object else { continue }
                let language = images["english"] ?? images.keys.sorted().first.flatMap { images[$0] }
                if let url = existing(language?.string) { return url }
            }
            return fallbacks.lazy.compactMap { existing($0) }.first
        }
        return GameArt(cover: asset("library_capsule", fallbacks: ["library_600x900_2x.jpg", "library_600x900.jpg"]),
                       hero: asset("library_hero", fallbacks: ["library_hero.jpg"]),
                       heroBlur: asset("library_hero_blur", fallbacks: []),
                       logo: asset("library_logo", fallbacks: ["logo.png"]))
    }

    private static func readUInt32(_ data: Data, _ offset: inout Int) throws -> UInt32 {
        guard offset + 4 <= data.count else { throw VDFError.truncated(at: offset) }
        let base = data.startIndex + offset
        var value: UInt32 = 0
        for shift in 0..<4 { value |= UInt32(data[base + shift]) << (8 * shift) }
        offset += 4
        return value
    }

    private static func readUInt64(_ data: Data, _ offset: inout Int) throws -> UInt64 {
        let low = UInt64(try readUInt32(data, &offset))
        return low | UInt64(try readUInt32(data, &offset)) << 32
    }
}
