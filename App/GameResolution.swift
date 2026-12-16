import Foundation

// The render resolution in force: from a game's start, before it opens, to its end, that game's (RenderScales);
// otherwise the general one. Every change reaches the X screen through apply, at once.
@MainActor
final class GameResolution {
    static let shared = GameResolution()

    private let session = MetalSessionController.shared
    private var scales = RenderScales.read(.standard)
    private(set) var game: UInt32?
    var log: ((String) -> Void)?

    private init() {}

    // A game's resolution, or with nil the general one, as the menus show and set it.
    func percent(for game: UInt32?) -> Double { scales.chosen(for: game) }

    func lastPreset(for game: UInt32?) -> Double { scales.preset(for: game) }

    func set(_ percent: Double, for game: UInt32?) {
        scales.set(percent, for: game)
        save()
        apply()
    }

    func keepPreset(_ percent: Double, for game: UInt32?) {
        scales.setPreset(percent, for: game)
        save()
    }

    // The X screen takes the game's resolution, and ready runs once it has it, so the game opens at that size.
    func gameStarting(_ game: UInt32, ready: @escaping () -> Void) {
        self.game = game
        let start = scales.launch(game)
        save()
        apply()
        log?(renderResolutionLine(game: game, percent: start.percent, own: start.own,
                                  geometry: session.xScreenGeometry ?? "no screen"))
        session.afterResizes(ready)
    }

    func gameEnded() {
        guard game != nil else { return }
        game = nil
        apply()
    }

    private func apply() {
        session.renderScale = scales.resolution(for: game).percent
    }

    private func save() {
        scales.write(.standard)
    }
}
