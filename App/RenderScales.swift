import Foundation

// The render resolution: the share of the display's width and height the X screen has, in percent, 25 to 100
// (native). A game takes the general one until the player sets its own over it. The general one keeps the keys it had
// before games had their own; the engine reads renderScale too, for a screen it sizes itself.
struct RenderScales: Equatable {
    static let generalKey = "renderScale", generalPresetKey = "resolutionPreset", gamesKey = "gameRenderScales"

    // What a game keeps of its own: its resolution, the preset leaving Native goes back to, a resolution it is to
    // start at next time, when it kept its size through a change made while it ran, and whether it keeps its size
    // through a resize, so that its changes wait for its next start.
    struct Own: Equatable {
        var percent: Double?
        var preset: Double?
        var nextLaunch: Double?
        var keepsSize = false
    }

    private(set) var general: Double?
    private(set) var generalPreset: Double?
    private(set) var games: [UInt32: Own] = [:]

    init(general: Double? = nil, generalPreset: Double? = nil, games plist: Any? = nil) {
        self.general = general
        self.generalPreset = generalPreset
        for (key, value) in plist as? [String: Any] ?? [:] {
            guard let game = UInt32(key), let values = value as? [String: Any] else { continue }
            let own = Own(percent: values["percent"] as? Double, preset: values["preset"] as? Double,
                          nextLaunch: values["nextLaunch"] as? Double, keepsSize: values["keepsSize"] as? Double == 1)
            if own != Own() { games[game] = own }
        }
    }

    static func read(_ defaults: UserDefaults) -> RenderScales {
        RenderScales(general: defaults.object(forKey: generalKey) as? Double,
                     generalPreset: defaults.object(forKey: generalPresetKey) as? Double,
                     games: defaults.object(forKey: gamesKey))
    }

    func write(_ defaults: UserDefaults) {
        if let general { defaults.set(general, forKey: Self.generalKey) }
        if let generalPreset { defaults.set(generalPreset, forKey: Self.generalPresetKey) }
        defaults.set(gamesPlist, forKey: Self.gamesKey)
    }

    var gamesPlist: [String: [String: Double]] {
        var plist: [String: [String: Double]] = [:]
        for (game, own) in games {
            var values: [String: Double] = [:]
            values["percent"] = own.percent
            values["preset"] = own.preset
            values["nextLaunch"] = own.nextLaunch
            if own.keepsSize { values["keepsSize"] = 1 }
            plist[String(game)] = values
        }
        return plist
    }

    private static func valid(_ percent: Double?) -> Double? {
        guard let percent, percent >= 25, percent <= 100 else { return nil }
        return percent
    }

    // A game's resolution, or with no game or none of its own the general one, and whether it is the game's own.
    func resolution(for game: UInt32?) -> (percent: Double, own: Bool) {
        if let game, let own = Self.valid(games[game]?.percent) { return (own, true) }
        return (Self.valid(general) ?? 100, false)
    }

    // What the menus show: the resolution a game waits to start at, or the one in force.
    func chosen(for game: UInt32?) -> Double {
        if let game, let next = Self.valid(games[game]?.nextLaunch) { return next }
        return resolution(for: game).percent
    }

    // The preset leaving Native goes back to; 0 when none was kept.
    func preset(for game: UInt32?) -> Double {
        game.flatMap { games[$0]?.preset } ?? generalPreset ?? 0
    }

    // A game's own resolution, or with no game the general one. A resolution the game waited to start at goes.
    mutating func set(_ percent: Double, for game: UInt32?) {
        guard let percent = Self.valid(percent) else { return }
        guard let game else {
            general = percent
            return
        }
        games[game, default: Own()].percent = percent
        games[game]?.nextLaunch = nil
    }

    mutating func setPreset(_ percent: Double, for game: UInt32?) {
        guard let game else {
            generalPreset = percent
            return
        }
        games[game, default: Own()].preset = percent
    }

    // A game that kept its size through a change goes on at `kept` and starts at `wanted` next time.
    mutating func keepForNextLaunch(_ wanted: Double, running kept: Double, for game: UInt32) {
        guard let wanted = Self.valid(wanted), let kept = Self.valid(kept) else { return }
        games[game, default: Own()].percent = kept
        games[game]?.nextLaunch = wanted
    }

    func keepsSize(_ game: UInt32) -> Bool { games[game]?.keepsSize == true }

    mutating func setKeepsSize(_ keeps: Bool, for game: UInt32) {
        guard keeps != keepsSize(game) else { return }
        games[game, default: Own()].keepsSize = keeps
        if games[game] == Own() { games[game] = nil }
    }

    // A resolution chosen for a game while it runs. One that keeps its size waits for its next start, unless it is
    // the one in force. Whether the X screen is to take it now.
    mutating func choose(_ percent: Double, running game: UInt32) -> Bool {
        let now = resolution(for: game).percent
        guard keepsSize(game), let wanted = Self.valid(percent), wanted != now else {
            set(percent, for: game)
            return true
        }
        keepForNextLaunch(wanted, running: now, for: game)
        return false
    }

    // A game starts: a resolution it waited to start at becomes its own. What it starts at.
    mutating func launch(_ game: UInt32) -> (percent: Double, own: Bool) {
        if let next = Self.valid(games[game]?.nextLaunch) {
            games[game]?.percent = next
            games[game]?.nextLaunch = nil
        }
        return resolution(for: game)
    }
}

func renderResolutionLine(game: UInt32, percent: Double, own: Bool, geometry: String) -> String {
    "MetalDeck: render resolution for game \(game): \(String(format: "%g", percent)) % (\(geometry)), "
        + (own ? "its own" : "the general one")
}
