import Foundation

func formatPlaytime(minutes: Int) -> String {
    if minutes <= 0 { return "Never played" }
    if minutes < 60 { return "\(minutes) min" }
    let hours = minutes / 60, rest = minutes % 60
    return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
}

func formatLastPlayed(_ date: Date?, now: Date, calendar: Calendar) -> String {
    guard let date else { return "Never" }
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                       to: calendar.startOfDay(for: now)).day ?? 0
    if days <= 0 { return "Today" }
    if days == 1 { return "Yesterday" }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_GB")
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    if days < 7 {
        formatter.dateFormat = "EEEE"
    } else if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
        formatter.dateFormat = "d MMM"
    } else {
        formatter.dateFormat = "d MMM yyyy"
    }
    return formatter.string(from: date)
}

func formatSize(bytes: Int64) -> String {
    let value = Double(bytes)
    if value < 1e9 { return "\(Int((value / 1e6).rounded())) MB" }
    if value < 100e9 { return String(format: "%.1f GB", value / 1e9) }
    return "\(Int((value / 1e9).rounded())) GB"
}

enum Direction {
    case up, down, left, right
}

// The controller's place in the home's rows. A row keeps the column it was left at; a row entered for the first
// time takes the current column, as far as it reaches.
struct FocusGrid {
    private(set) var rowCounts: [Int]
    private var columns: [Int]
    private var visited: [Bool]
    private(set) var row: Int

    var column: Int { columns.indices.contains(row) ? columns[row] : 0 }

    init(rowCounts: [Int]) {
        self.rowCounts = rowCounts
        columns = Array(repeating: 0, count: rowCounts.count)
        visited = Array(repeating: false, count: rowCounts.count)
        row = rowCounts.firstIndex { $0 > 0 } ?? 0
        if visited.indices.contains(row) { visited[row] = true }
    }

    mutating func setRowCounts(_ counts: [Int]) {
        rowCounts = counts
        columns = counts.indices.map { index in
            min(columns.indices.contains(index) ? columns[index] : 0, max(counts[index] - 1, 0))
        }
        visited = counts.indices.map { visited.indices.contains($0) ? visited[$0] : false }
        if !counts.indices.contains(row) || counts[row] == 0 {
            row = counts.indices.contains(row) ? nearestRow(to: row) : (counts.firstIndex { $0 > 0 } ?? 0)
        }
    }

    mutating func move(_ direction: Direction) -> Bool {
        guard rowCounts.indices.contains(row), rowCounts[row] > 0 else { return false }
        switch direction {
        case .left:
            guard columns[row] > 0 else { return false }
            columns[row] -= 1
            return true
        case .right:
            guard columns[row] < rowCounts[row] - 1 else { return false }
            columns[row] += 1
            return true
        case .up, .down:
            let step = direction == .up ? -1 : 1
            var next = row + step
            while rowCounts.indices.contains(next) {
                if rowCounts[next] > 0 {
                    if !visited[next] { columns[next] = min(columns[row], rowCounts[next] - 1) }
                    visited[next] = true
                    row = next
                    return true
                }
                next += step
            }
            return false
        }
    }

    mutating func focus(row: Int, column: Int) {
        guard rowCounts.indices.contains(row), rowCounts[row] > 0 else { return }
        self.row = row
        visited[row] = true
        columns[row] = min(max(column, 0), rowCounts[row] - 1)
    }

    private func nearestRow(to index: Int) -> Int {
        for distance in 1..<max(rowCounts.count, 1) {
            for candidate in [index - distance, index + distance]
            where rowCounts.indices.contains(candidate) && rowCounts[candidate] > 0 {
                return candidate
            }
        }
        return index
    }
}

// A held direction moves once at once, again after initialDelay, then every interval.
struct RepeatGate {
    let initialDelay: TimeInterval
    let interval: TimeInterval
    private var held: Direction?
    private var nextAt: TimeInterval = 0
    private var blocked = false

    init(initialDelay: TimeInterval = 0.4, interval: TimeInterval = 0.12) {
        self.initialDelay = initialDelay
        self.interval = interval
    }

    // A direction held from before (the stick in a game when PS opens its menu) does nothing until it is let go.
    mutating func block() {
        guard held != nil else { return }
        blocked = true
        held = nil
    }

    mutating func update(_ direction: Direction?, at time: TimeInterval) -> Direction? {
        guard let direction else {
            held = nil
            blocked = false
            return nil
        }
        guard !blocked else { return nil }
        if direction != held {
            held = direction
            nextAt = time + initialDelay
            return direction
        }
        guard time >= nextAt else { return nil }
        nextAt = time + interval
        return direction
    }
}

func stickDirection(x: Float, y: Float, threshold: Float = 0.5) -> Direction? {
    if abs(x) >= abs(y) {
        guard abs(x) >= threshold else { return nil }
        return x > 0 ? .right : .left
    }
    guard abs(y) >= threshold else { return nil }
    return y > 0 ? .up : .down
}

// The guest gets the controller back only once the buttons are up, so a game never sees the press that left a menu.
struct GuestInputGate {
    private(set) var on = false

    mutating func update(wanted: Bool, buttonsHeld: Bool) -> Bool {
        if !wanted {
            on = false
        } else if !on && !buttonsHeld {
            on = true
        }
        return on
    }
}

// What the guest's screen shows while it is in front of the home.
enum ScreenContent {
    case none, test, game, steam
}

struct InputContext {
    var screen = ScreenContent.none
    var overlayOpen = false
    var modalOpen = false
    var menuOpen = false
    var pageOpen = false
    var libraryOpen = false
    var keyboardOpen = false
    var signInShown = false
}

enum InputTarget: Equatable {
    case guest, overlay, modal, menu, page, keyboard, library, signIn, home
}

// Where the controller's moves and presses go.
func inputTarget(_ context: InputContext) -> InputTarget {
    if context.screen != .none { return context.overlayOpen ? .overlay : .guest }
    if context.modalOpen { return .modal }
    if context.menuOpen { return .menu }
    if context.pageOpen { return .page }
    if context.libraryOpen { return context.keyboardOpen ? .keyboard : .library }
    if context.signInShown { return .signIn }
    return .home
}

enum GuideAction: Equatable {
    case none, openOverlay, closeOverlay, leaveSteam, openMenu, closeMenu
}

// PS: over a game, its menu; in Steam's window, back home; on the home, the menu panel. A test session keeps it: its
// own menu stops it.
func guideAction(_ context: InputContext) -> GuideAction {
    switch context.screen {
    case .game: return context.overlayOpen ? .closeOverlay : .openOverlay
    case .steam: return .leaveSteam
    case .test: return .none
    case .none:
        if context.modalOpen { return .none }
        return context.menuOpen ? .closeMenu : .openMenu
    }
}

enum InstallProgress: Equatable {
    case waiting, started, noAnswer
}

// An install asked of the client through its console: started once Steam writes the game's appmanifest. Until the
// engine says the client took the command (up to about a minute, when it brings the web helper back for it) there is no
// limit; after that, a manifest that never comes means the download didn't start.
func installProgress(askedAt: TimeInterval, now: TimeInterval, install: InstallState, taken: Bool = true,
                     limit: TimeInterval = 45) -> InstallProgress {
    if install != .notInstalled { return .started }
    guard taken else { return .waiting }
    return now - askedAt > limit ? .noAnswer : .waiting
}

enum SteamState: Equatable {
    case notInstalled, checkingJIT, noJIT, starting, connecting, signedIn, notSignedIn, stopped, stopping
}

enum SteamWindowReason: Equatable {
    case signIn, menu, install(UInt32)
}

enum SteamWindowPlan: Equatable {
    case refuse, showNow, restoreHelper
}

// Steam's window needs its web helper: shown at once while one runs (the first sign-in's, or one restored before),
// after restoring it otherwise. An install needs a signed-in client. While the engine hands an install over, it may
// bring the helper back and end it again, which would take the window down with it.
func steamWindowPlan(_ reason: SteamWindowReason, state: SteamState, helperRunning: Bool,
                     installing: Bool = false) -> SteamWindowPlan {
    guard [.connecting, .signedIn, .notSignedIn].contains(state), !installing else { return .refuse }
    switch reason {
    case .install: if state != .signedIn { return .refuse }
    case .signIn: if state == .signedIn { return .refuse }
    case .menu: break
    }
    return helperRunning ? .showNow : .restoreHelper
}

// The client's start, followed once a second. A client that recovers from an unclean stop re-extracts itself for about
// 25 s before it opens its pipe, so the sign-in time limit runs from the pipe, not from the start. A start whose
// guests ran and are all gone before the pipe opened has failed. Before its first guest the engine may unpack its root
// or prepare FEX's for minutes, so a start that never ran one fails only after rootLimit.
struct SteamWatch {
    let signInLimit: TimeInterval = 45
    let rootLimit: TimeInterval = 600
    let startedAt: TimeInterval
    private(set) var clientSeen = false
    private var guestsSeen = false
    private var signInDeadline: TimeInterval?

    init(startedAt: TimeInterval) {
        self.startedAt = startedAt
    }

    // The new state after one look, or nil when it stays.
    mutating func tick(state: SteamState, now: TimeInterval, clientRunning: Bool, guestsRunning: Bool) -> SteamState? {
        var next = state
        if clientRunning && !clientSeen {
            clientSeen = true
            signInDeadline = now + signInLimit
            if next == .starting { next = .connecting }
        }
        if clientSeen && !clientRunning && [.connecting, .signedIn, .notSignedIn].contains(next) {
            next = .stopped
        }
        if guestsRunning { guestsSeen = true }
        if !clientSeen && next == .starting && !guestsRunning && (guestsSeen || now - startedAt > rootLimit) {
            next = .stopped
        }
        if next == .connecting, let deadline = signInDeadline, now > deadline {
            next = .notSignedIn
        }
        return next == state ? nil : next
    }

    mutating func signInChanged(_ signedIn: Bool, state: SteamState, now: TimeInterval) -> SteamState? {
        if signedIn {
            signInDeadline = nil
            return state == .signedIn ? nil : .signedIn
        }
        guard state == .signedIn else { return nil }
        signInDeadline = now + signInLimit
        return .connecting
    }
}
