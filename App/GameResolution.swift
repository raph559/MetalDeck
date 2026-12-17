import Foundation

// The render resolution in force: from a game's start, before it opens, to its end, that game's (RenderScales);
// otherwise the general one. Every change reaches the X screen through apply, at once, except for a game seen keeping
// its size through a resize: its changes wait for its next start.
@MainActor
final class GameResolution {
    static let shared = GameResolution()

    private let session = MetalSessionController.shared
    private var scales = RenderScales.read(.standard)
    private var follow = ScreenFollow()
    private var framesAtOpen: UInt64 = 0
    // A game with nothing over it, and the line it is to show then.
    private var gameFree = false
    private var heldNotice: String?
    private(set) var game: UInt32?
    var log: ((String) -> Void)?
    var gameName: ((UInt32) -> String?)?

    private init() {
        session.xScreenResized = { [weak self] _, percent in self?.follow.resized(at: percent) }
    }

    // A game's resolution, or with nil the general one, as the menus show and set it.
    func percent(for game: UInt32?) -> Double { scales.chosen(for: game) }

    func lastPreset(for game: UInt32?) -> Double { scales.preset(for: game) }

    // Whether a change for the game waits for its next start.
    func waits(for game: UInt32?) -> Bool {
        guard let game, game == self.game else { return false }
        return scales.keepsSize(game)
    }

    func set(_ percent: Double, for game: UInt32?) {
        if let game, game == self.game {
            heldNotice = nil
            guard scales.choose(percent, running: game) else {
                save()
                session.settingsChanged?()
                log?(waitingLogLine(game: game, percent: percent))
                notice(nextStartNotice(name(of: game)))
                return
            }
        } else {
            scales.set(percent, for: game)
        }
        save()
        apply()
    }

    func keepPreset(_ percent: Double, for game: UInt32?) {
        scales.setPreset(percent, for: game)
        save()
    }

    // The X screen takes the game's resolution, and ready runs once it has it, so the game opens at that size. The
    // engine then says whether the game renders at the screen's size.
    func gameStarting(_ game: UInt32, ready: @escaping () -> Void) {
        self.game = game
        let start = scales.launch(game)
        save()
        apply()
        log?(renderResolutionLine(game: game, percent: start.percent, own: start.own,
                                  geometry: session.xScreenGeometry ?? "no screen"))
        session.afterResizes { [weak self] in
            if let self, self.game == game { self.watch(game, at: start.percent) }
            ready()
        }
    }

    func gameEnded() {
        guard game != nil else { return }
        game = nil
        follow.ended()
        heldNotice = nil
        session.followHandler = nil
        apply()
    }

    // Whether a game is in front with nothing over it: a line waits until it is.
    func gameInFront(free: Bool) {
        gameFree = free
        guard free, let text = heldNotice else { return }
        heldNotice = nil
        session.showNotice(text)
    }

    private func watch(_ game: UInt32, at percent: Double) {
        follow.started(game, at: percent)
        framesAtOpen = session.gameFrames
        session.followHandler = { [weak self] followed, width, height in
            self?.answered(followed: followed, width: Int(width), height: Int(height))
        }
    }

    private func answered(followed: Bool, width: Int, height: Int) {
        guard let game = follow.game else { return }
        let decision = follow.answered(followed: followed, width: width, height: height,
                                       drew: session.gameFrames > framesAtOpen)
        let screen = session.xScreenGeometry ?? "no screen"
        var told = decision
        switch decision {
        case .none:
            return
        case .ownSize(let width, let height):
            notice(ownSizeNotice(name(of: game), width: width, height: height, screen: screen))
        case .revert(_, let kept):
            // The resolution chosen last, which may still be on its way to the screen.
            let wanted = scales.resolution(for: game).percent
            told = .revert(wanted: wanted, kept: kept)
            if wanted != kept { scales.keepForNextLaunch(wanted, running: kept, for: game) }
            scales.setKeepsSize(true, for: game)
            save()
            apply()
            if wanted != kept { notice(nextStartNotice(name(of: game))) }
        case .keepsSize, .follows:
            let keeps = decision == .keepsSize
            if !keeps { heldNotice = nil }
            guard keeps != scales.keepsSize(game) else { return }
            scales.setKeepsSize(keeps, for: game)
            save()
            session.settingsChanged?()
        }
        if let line = followLogLine(game: game, told, screen: screen) { log?(line) }
    }

    private func notice(_ text: String) {
        if gameFree {
            session.showNotice(text)
        } else {
            heldNotice = text
        }
    }

    private func name(of game: UInt32) -> String {
        gameName?(game) ?? "The game"
    }

    private func apply() {
        session.renderScale = scales.resolution(for: game).percent
    }

    private func save() {
        scales.write(.standard)
    }
}
