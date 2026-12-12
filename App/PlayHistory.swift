import Foundation

// What Steam says the account has played of a game, on all its devices.
struct SteamPlayed: Codable, Equatable {
    var minutes: Int
    var lastPlayed: Date?
}

// What MetalDeck saw played of a game on this device.
struct PlayedHere: Codable, Equatable {
    // A session Steam was told about, through Steam for games, that its figure isn't known to hold yet.
    struct Told: Codable, Equatable {
        var started: Date
        var ended: Date
        var seconds: Int
    }

    var lastPlayed: Date?
    // Every session's time.
    var seconds = 0
    // The time of the sessions Steam wasn't told about: its figure never holds it.
    var untold = 0
    var awaiting: [Told] = []
}

// The game being played, kept on disk so a session MetalDeck is closed during still counts.
struct PlaySession: Codable, Equatable {
    let appid: UInt32
    var account: String
    let started: Date
    // When the game was last seen running, and the time counted up to then.
    var seen: Date
    var seconds: TimeInterval = 0
    var told = false
    var lowMemory: Bool?
    var unityFolder: String?
    var graphicsRefusedAt: Date?

    func recentGraphicsRefusal(at time: Date) -> Bool {
        guard let graphicsRefusedAt else { return false }
        return (0...15).contains(time.timeIntervalSince(graphicsRefusedAt))
    }
}

// What was played, by Steam account: Steam's last answer and MetalDeck's own record. MetalDeck runs games without
// Valve's client, which alone wrote localconfig.vdf, so that file stays as the client last left it.
struct PlayHistory: Codable, Equatable {
    struct Account: Codable, Equatable {
        var steam: [UInt32: SteamPlayed] = [:]
        var here: [UInt32: PlayedHere] = [:]
    }

    // The account signed in last; empty until one has been.
    private(set) var account = ""
    private(set) var accounts: [String: Account] = [:]
    private(set) var running: PlaySession?
    // Unity announces the preferences folder in its player log line. Older histories have no exit information.
    var unityCrashes: [UInt32: String]?

    // Everything the account signed in played on this device, in seconds.
    var secondsHere: Int { accounts[account]?.here.values.reduce(0) { $0 + $1.seconds } ?? 0 }

    // Accounts share the guest's graphics settings on this device.
    func hasPlayedHere(_ appid: UInt32) -> Bool {
        running?.appid == appid || accounts.values.contains { $0.here[appid] != nil }
    }

    // A longer gap between two sightings of the game is MetalDeck suspended, not the game played.
    static let longestGap: TimeInterval = 60
    // How long after a session ends Steam has had time to count it in its figure, when it was told about it.
    static let steamSettles: TimeInterval = 60
    // How far apart the phone's clock and Steam's may be.
    static let clockSlack: TimeInterval = 30

    mutating func use(account next: String) {
        guard next != account else { return }
        // What was played before anyone signed in goes to the first account that does.
        if account.isEmpty && accounts[next] == nil {
            if let before = accounts.removeValue(forKey: "") { accounts[next] = before }
            if running?.account == "" { running?.account = next }
        }
        account = next
    }

    mutating func start(_ appid: UInt32, at now: Date) {
        close()
        running = PlaySession(appid: appid, account: account, started: now, seen: now)
    }

    mutating func steamHeard(_ appid: UInt32) {
        if running?.appid == appid { running?.told = true }
    }

    // Save transitions only. A small recovery near the threshold shouldn't rewrite the history every second.
    mutating func recordMemory(availableMiB: Int, warning: Bool = false, unityFolder: String? = nil) -> Bool {
        guard let session = running else { return false }
        let previous = session.lowMemory == true
        let low = warning || availableMiB < (previous ? 384 : 256)
        let folder = low ? unityFolder ?? session.unityFolder : nil
        guard previous != low || folder != session.unityFolder else { return false }
        running?.lowMemory = low
        running?.unityFolder = folder
        return true
    }

    mutating func closeInterrupted() {
        guard let session = running else { return }
        // A memory kill leaves no exit callback. Older sessions kept the folder only for a pending retry.
        let folder = session.unityFolder ?? unityCrashes?[session.appid]
        close(unityCrash: session.lowMemory == true ? folder : nil)
    }

    mutating func recordGraphicsRefusal(at now: Date) -> Bool {
        guard let session = running else { return false }
        running?.graphicsRefusedAt = now
        return !session.recentGraphicsRefusal(at: now)
    }

    mutating func stillRunning(at now: Date) {
        guard var session = running else { return }
        let gap = now.timeIntervalSince(session.seen)
        if gap > 0 && gap <= Self.longestGap { session.seconds += gap }
        session.seen = max(now, session.seen)
        running = session
    }

    mutating func end(at now: Date, unityCrash: String? = nil) {
        stillRunning(at: now)
        close(unityCrash: unityCrash)
    }

    // Ends the session as far as the game was seen running, which is all that is known of one MetalDeck was closed
    // during.
    mutating func close(unityCrash: String? = nil) {
        guard let session = running else { return }
        running = nil
        if unityCrashes == nil { unityCrashes = [:] }
        unityCrashes?[session.appid] = unityCrash
        var mine = accounts[session.account] ?? Account()
        var here = mine.here[session.appid] ?? PlayedHere()
        let seconds = Int(session.seconds.rounded())
        here.lastPlayed = [here.lastPlayed, session.seen].compactMap { $0 }.max()
        here.seconds += seconds
        if session.told {
            here.awaiting.append(PlayedHere.Told(started: session.started, ended: session.seen, seconds: seconds))
        } else {
            here.untold += seconds
        }
        mine.here[session.appid] = here
        accounts[session.account] = mine
    }

    // The game never started: nothing was played.
    mutating func drop() {
        running = nil
    }

    // Steam's answer for the account, asked for at `asked`. A session it was told about is in its figure once that figure
    // was asked well after the session ended and shows the game played since the session started. One Steam never
    // registered stays counted here, like one it wasn't told about.
    mutating func steamAnswered(_ games: [UInt32: SteamPlayed], asked: Date) {
        var mine = accounts[account] ?? Account()
        mine.steam = games
        for (appid, here) in mine.here where !here.awaiting.isEmpty {
            guard let last = games[appid]?.lastPlayed else { continue }
            mine.here[appid]?.awaiting = here.awaiting.filter { session in
                session.ended > asked.addingTimeInterval(-Self.steamSettles)
                    || last < session.started.addingTimeInterval(-Self.clockSlack)
            }
        }
        accounts[account] = mine
    }

    // A game's last played date and play time, given what localconfig.vdf has for it.
    // Last played is the latest of Steam's, localconfig.vdf's and MetalDeck's, a session running now included.
    // Play time is Steam's when it has the game, plus MetalDeck's sessions that figure doesn't hold: the ones Steam
    // wasn't told about, and the told ones it isn't known to hold yet. Without Steam's figure it is localconfig.vdf's
    // plus every session MetalDeck saw. A session's time counts once it ends.
    func figures(_ appid: UInt32, lastPlayed: Date?, minutes: Int) -> (lastPlayed: Date?, minutes: Int) {
        let steam = accounts[account]?.steam[appid]
        let here = accounts[account]?.here[appid]
        let now = running.flatMap { $0.appid == appid && $0.account == account ? $0.started : nil }
        let last = [steam?.lastPlayed, lastPlayed, here?.lastPlayed, now].compactMap { $0 }.max()
        guard let steam else { return (last, minutes + (here?.seconds ?? 0) / 60) }
        let missing = (here?.untold ?? 0) + (here?.awaiting.reduce(0) { $0 + $1.seconds } ?? 0)
        return (last, steam.minutes + missing / 60)
    }

    static func read(_ url: URL) -> PlayHistory {
        guard let data = try? Data(contentsOf: url),
              let kept = try? JSONDecoder().decode(PlayHistory.self, from: data) else { return PlayHistory() }
        return kept
    }

    func write(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

extension Library {
    // The library read from Steam's files with what was played added: Recent, Installed and every sort follow.
    func adding(_ plays: PlayHistory) -> Library {
        var added = games
        var changed = false
        for (appid, game) in games {
            let figures = plays.figures(appid, lastPlayed: game.lastPlayed, minutes: game.playtimeMinutes)
            guard figures.lastPlayed != game.lastPlayed || figures.minutes != game.playtimeMinutes else { continue }
            added[appid]?.lastPlayed = figures.lastPlayed
            added[appid]?.playtimeMinutes = figures.minutes
            changed = true
        }
        return changed ? Library(games: added) : self
    }
}

// Stores' answer with Steam's play times; nil when Steam gave none. A last played time within a day of 1970 is no date.
func parsePlayTimes(_ object: [String: Any]) -> [UInt32: SteamPlayed]? {
    guard object["ok"] as? Bool == true, let list = object["games"] as? [[String: Any]] else { return nil }
    let games = list.compactMap { item -> (UInt32, SteamPlayed)? in
        guard let appid = (item["appId"] as? NSNumber)?.uint32Value else { return nil }
        let last = (item["lastPlayed"] as? NSNumber)?.doubleValue ?? 0
        return (appid, SteamPlayed(minutes: (item["minutes"] as? NSNumber)?.intValue ?? 0,
                                   lastPlayed: last > 86_400 ? Date(timeIntervalSince1970: last) : nil))
    }
    return Dictionary(games, uniquingKeysWith: { $1 })
}
