import Foundation

// What the engine's answers say of the running game (pinguin_screen_set_follow_handler): whether it renders at the X
// screen's size. An answer is about the last resize the server took while the game ran, or, with none waiting, about
// one of the game's programs showing its first frames. The engine does not say which: MetalDeck knows the resizes it
// asked for.
struct ScreenFollow: Equatable {
    enum Resize: Equatable {
        case resolution(from: Double, to: Double)
        case back  // to the size the game kept, or one asked before it
        case other  // full screen
    }

    enum Decision: Equatable {
        case none
        // A program of the game draws at a size of its own.
        case ownSize(width: Int, height: Int)
        // The game kept its size through a change of resolution: the screen goes back to `kept`, `wanted` waits for
        // the game's next start.
        case revert(wanted: Double, kept: Double)
        // It kept its size through another resize.
        case keepsSize
        // It followed a resize.
        case follows
    }

    private(set) var game: UInt32?
    // The resolution the X screen was last set to while the game ran.
    private var screen = 100.0
    private var waiting: Resize?
    private var back: Double?
    private var toldSize: [Int] = []

    mutating func started(_ game: UInt32, at percent: Double) {
        self = ScreenFollow()
        self.game = game
        screen = percent
    }

    mutating func ended() {
        self = ScreenFollow()
    }

    // A resize the server took, asked at percent. Changes made before the engine answered are one change, from the
    // resolution before the first. Until the way back has landed, nothing is judged.
    mutating func resized(at percent: Double) {
        guard game != nil else { return }
        let previous = screen
        screen = percent
        if let back {
            waiting = .back
            if back == percent { self.back = nil }
            return
        }
        if case .resolution(let from, _) = waiting {
            waiting = .resolution(from: from, to: percent)
        } else if percent != previous {
            waiting = .resolution(from: previous, to: percent)
        } else {
            waiting = .other
        }
    }

    // drew: the game has shown frames from the GPU since it opened; an answer before is about the game before it.
    mutating func answered(followed: Bool, width: Int, height: Int, drew: Bool) -> Decision {
        let resize = waiting
        waiting = nil
        guard game != nil, drew else { return .none }
        switch resize {
        case nil:
            if followed {
                // A size first drawn at its start (a video, a menu) that gave way to the screen's.
                guard !toldSize.isEmpty else { return .none }
                toldSize = []
                return .follows
            }
            guard toldSize != [width, height] else { return .none }
            toldSize = [width, height]
            return .ownSize(width: width, height: height)
        case .back:
            return .none
        case .other:
            return followed ? .follows : .keepsSize
        case .resolution(let from, let to):
            if followed { return .follows }
            back = from
            return .revert(wanted: to, kept: from)
        }
    }
}

// "1368x950" as numbers.
func screenSize(_ geometry: String) -> (width: Int, height: Int)? {
    let parts = geometry.split(separator: "x").compactMap { Int($0) }
    return parts.count == 2 ? (parts[0], parts[1]) : nil
}

func nextStartNotice(_ name: String) -> String {
    "\(name) takes the new resolution at its next start."
}

func ownSizeNotice(_ name: String, width: Int, height: Int, screen: String) -> String {
    let pick = screenSize(screen).map { "\($0.width)×\($0.height)" } ?? screen
    return "\(name) draws at \(width)×\(height): pick \(pick) in its video settings."
}

func followLogLine(game: UInt32, _ decision: ScreenFollow.Decision, screen: String) -> String? {
    let percent = { (value: Double) in String(format: "%g", value) }
    switch decision {
    case .none:
        return nil
    case .ownSize(let width, let height):
        return "MetalDeck: game \(game) draws at \(width)x\(height), not at the X screen's \(screen): "
            + "told to pick it in its video settings"
    case .revert(let wanted, let kept):
        return "MetalDeck: game \(game) kept its size through \(percent(wanted)) %: back to \(percent(kept)) %, "
            + "\(percent(wanted)) % at its next start"
    case .keepsSize:
        return "MetalDeck: game \(game) kept its size through a resize: its resolution changes wait for its next start"
    case .follows:
        return "MetalDeck: game \(game) follows the X screen's size"
    }
}

func waitingLogLine(game: UInt32, percent: Double) -> String {
    "MetalDeck: game \(game) keeps its size: \(String(format: "%g", percent)) % waits for its next start"
}
