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
    case none, test, game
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
    case none, openOverlay, closeOverlay, openMenu, closeMenu
}

// PS: over a game, its menu; on the home, the menu panel. A test session keeps it: its own menu stops it.
func guideAction(_ context: InputContext) -> GuideAction {
    switch context.screen {
    case .game: return context.overlayOpen ? .closeOverlay : .openOverlay
    case .test: return .none
    case .none:
        if context.modalOpen { return .none }
        return context.menuOpen ? .closeMenu : .openMenu
    }
}

enum StoreState: Equatable {
    case connecting
    case signedIn(String)
    case notSignedIn
    case error(String)

    var isSignedIn: Bool {
        if case .signedIn = self { return true }
        return false
    }

    var account: String? {
        if case .signedIn(let name) = self { return name }
        return nil
    }
}

enum EngineState: Equatable {
    case checkingJIT, noJIT, starting, ready, stopped, stopping
}

// Follows Pinguin's clientless game session (no Steam client, no web helper) once a second. Ready once X11 attaches
// while guest processes run; stops if all guests exit or startup exceeds rootLimit (long first root unpack).
struct EngineWatch {
    let rootLimit: TimeInterval = 600
    let startedAt: TimeInterval
    private(set) var sessionSeen = false
    private var guestsSeen = false

    init(startedAt: TimeInterval) {
        self.startedAt = startedAt
    }

    mutating func tick(state: EngineState, now: TimeInterval, sessionReady: Bool, guestsRunning: Bool) -> EngineState? {
        var next = state
        if sessionReady && !sessionSeen {
            sessionSeen = true
            if next == .starting { next = .ready }
        }
        if sessionSeen && !sessionReady && next == .ready {
            next = .stopped
        }
        if guestsRunning { guestsSeen = true }
        if !sessionSeen && next == .starting && !guestsRunning && (guestsSeen || now - startedAt > rootLimit) {
            next = .stopped
        }
        return next == state ? nil : next
    }
}
