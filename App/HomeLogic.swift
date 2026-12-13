import Foundation

func formatPlaytime(minutes: Int) -> String {
    if minutes <= 0 { return "Never played" }
    if minutes < 60 { return "\(minutes) min" }
    let hours = minutes / 60, rest = minutes % 60
    return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
}

// The side menu's line under the game being played, from how long ago it was started.
func playingLine(seconds: TimeInterval) -> String {
    let minutes = Int(max(seconds, 0).rounded()) / 60
    if minutes < 1 { return "Just started" }
    if minutes < 60 { return "Playing for \(minutes)m" }
    let rest = minutes % 60
    return rest == 0 ? "Playing for \(minutes / 60)h" : "Playing for \(minutes / 60)h \(rest)m"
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

// A partial install with no download running is paused. MetalDeck's manifest keeps the count it started with (none
// downloaded), so only a count past zero says how far it got.
// `update` says the running download is an update, and `outdated` that an installed game has one to install.
func installStatus(_ game: Game, download: StoreDownload?, update: Bool = false, outdated: Bool = false) -> String {
    if let download {
        if download.phase == resumingPhase {
            let state = update ? "Resuming update" : "Resuming download"
            return download.total > 0
                ? "\(state) \(Int(min(download.done, download.total) * 100 / download.total))%"
                : state
        }
        return download.total > 0
            ? "\(update ? "Updating" : "Downloading") \(Int(min(download.done, download.total) * 100 / download.total))%"
            : "Preparing \(update ? "update" : "download")"
    }
    switch game.install {
    case .installed: return game.canRunHere ? (outdated ? "Update available" : "Installed") : "Needs Windows support"
    case .downloading(let done, let total):
        let paused = game.updating ? "Update paused" : "Paused"
        return done > 0 && total > 0 ? "\(paused) at \(Int(min(done, total) * 100 / total))%" : paused
    case .notInstalled: return game.canRunHere ? "Not installed" : "Needs Windows support"
    }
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

// A held direction moves once at once, again after initialDelay, then every interval, the interval shrinking to
// fastest over rampTime of repeats.
struct RepeatGate {
    let initialDelay: TimeInterval
    let interval: TimeInterval
    let fastest: TimeInterval
    let rampTime: TimeInterval
    private var held: Direction?
    private var nextAt: TimeInterval = 0
    private var repeatsFrom: TimeInterval = 0
    private var blocked = false
    // The last move was a repeat of a held direction, the next one due after nextInterval.
    private(set) var repeating = false
    private(set) var nextInterval: TimeInterval

    init(initialDelay: TimeInterval = 0.4, interval: TimeInterval = 0.12, fastest: TimeInterval = 0.06,
         rampTime: TimeInterval = 1) {
        self.initialDelay = initialDelay
        self.interval = interval
        self.fastest = fastest
        self.rampTime = rampTime
        nextInterval = interval
    }

    // A direction held from before (the stick in a game when PS opens its menu) does nothing until it is let go.
    mutating func block() {
        guard held != nil else { return }
        blocked = true
        held = nil
        repeating = false
    }

    mutating func update(_ direction: Direction?, at time: TimeInterval) -> Direction? {
        guard let direction else {
            held = nil
            blocked = false
            repeating = false
            return nil
        }
        guard !blocked else { return nil }
        if direction != held {
            held = direction
            nextAt = time + initialDelay
            repeatsFrom = nextAt
            repeating = false
            return direction
        }
        guard time >= nextAt else { return nil }
        let ramp = min(max((time - repeatsFrom) / rampTime, 0), 1)
        nextInterval = interval - (interval - fastest) * ramp
        nextAt = time + nextInterval
        repeating = true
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

// The home's screens under a game's page and the menus.
enum HomeSection: Equatable {
    case home, library, downloads, settings
}

struct InputContext {
    var screen = ScreenContent.none
    var bootShown = false
    // The menus drawn over the game, or fading out over it.
    var overlayOpen = false
    var modalOpen = false
    var powerOpen = false
    var quickOpen = false
    var menuOpen = false
    var pageOpen = false
    var section = HomeSection.home
    var keyboardOpen = false
    var signInShown = false
    var quitting = false
    var promptOpen = false
    // A game's picture fills the screen while it starts.
    var launchShown = false
    // The on-screen controls' editor is over everything.
    var editorOpen = false
}

enum InputTarget: Equatable {
    case guest, ignore, boot, modal, prompt, power, quick, menu, page, keyboard, library, downloads, settings, signIn, home,
         editor
}

// Where the controller's moves and presses go. Over a game, the menus drawn over it, and nothing while they fade out;
// the startup takes every press, so none reaches the home under it. Once MetalDeck is quitting, nothing takes them.
func inputTarget(_ context: InputContext) -> InputTarget {
    if context.quitting { return .ignore }
    if context.editorOpen { return .editor }
    if context.screen != .none {
        guard context.screen == .game, context.overlayOpen else { return .guest }
        if context.powerOpen { return .power }
        if context.quickOpen { return .quick }
        return context.menuOpen ? .menu : .ignore
    }
    if context.bootShown { return .boot }
    if context.promptOpen { return .prompt }
    if context.modalOpen { return .modal }
    if context.powerOpen { return .power }
    if context.quickOpen { return .quick }
    if context.menuOpen { return .menu }
    // Nothing under a starting game's picture moves, though the menus still open over it.
    if context.launchShown { return .ignore }
    if context.pageOpen { return .page }
    switch context.section {
    case .library: return context.keyboardOpen ? .keyboard : .library
    case .downloads: return .downloads
    case .settings: return .settings
    case .home: return context.signInShown ? .signIn : .home
    }
}

enum GuideGesture: Equatable {
    case short, long
}

enum GuideAction: Equatable {
    case none, skipBoot, openMenu, closeMenu, openQuick, closeQuick
}

// PS opens and closes the side menu, held it opens and closes quick access, the same over a game and on the home; one
// switches to the other. A test session keeps PS: its own menu stops it. Over a game only the menus drawn over it
// count, not one left open on the home as the game came in front.
func guideAction(_ context: InputContext, _ gesture: GuideGesture) -> GuideAction {
    if context.quitting || context.editorOpen { return .none }
    var menuOpen = context.menuOpen, quickOpen = context.quickOpen
    switch context.screen {
    case .test: return .none
    case .game:
        if !context.overlayOpen {
            menuOpen = false
            quickOpen = false
        }
    case .none:
        if context.bootShown { return .skipBoot }
        if context.modalOpen { return .none }
    }
    switch gesture {
    case .short: return menuOpen && !quickOpen ? .closeMenu : .openMenu
    case .long: return quickOpen ? .closeQuick : .openQuick
    }
}

// The PS button: let go sooner than holdTime, a short press, when it is let go; held that long, a long press, at once.
struct GuidePress {
    let holdTime: TimeInterval
    private var downAt: TimeInterval?
    private var fired = false

    init(holdTime: TimeInterval = 0.45) {
        self.holdTime = holdTime
    }

    var held: Bool { downAt != nil }

    mutating func press(at time: TimeInterval) {
        downAt = time
        fired = false
    }

    mutating func check(at time: TimeInterval) -> GuideGesture? {
        guard let downAt, !fired, time - downAt >= holdTime else { return nil }
        fired = true
        return .long
    }

    mutating func release(at time: TimeInterval) -> GuideGesture? {
        guard let downAt else { return nil }
        defer { cancel() }
        if fired { return nil }
        return time - downAt >= holdTime ? .long : .short
    }

    // The controller went, or the app left the screen: its release will never come.
    mutating func cancel() {
        downAt = nil
        fired = false
    }
}

enum SideMenuItem: Equatable {
    case resume, quickSettings, closeGame, home, library, downloads, settings, power
}

// Over a game, only what is drawn over it: the game stays in front while it runs.
func sideMenuItems(inGame: Bool) -> [SideMenuItem] {
    inGame ? [.resume, .quickSettings, .closeGame, .power] : [.home, .library, .downloads, .settings, .power]
}

func sideMenuItem(for section: HomeSection) -> SideMenuItem {
    switch section {
    case .home: return .home
    case .library: return .library
    case .downloads: return .downloads
    case .settings: return .settings
    }
}

enum PowerItem: Equatable {
    case restartRuntime, quit, cancel
}

// Restarting the runtime would end a game or a check, so it is offered only on the home with nothing running.
func powerItems(inGame: Bool, idle: Bool) -> [PowerItem] {
    (!inGame && idle ? [.restartRuntime] : []) + [.quit, .cancel]
}

// Power's highlight stays on its choice while the choices change under it. A choice that goes leaves it on Cancel,
// never on the choice that took its row.
func powerFocus(_ focus: PowerItem, in items: [PowerItem]) -> PowerItem {
    items.contains(focus) ? focus : .cancel
}

func movePowerFocus(_ focus: PowerItem, by step: Int, in items: [PowerItem]) -> PowerItem {
    let shown = powerFocus(focus, in: items)
    guard let index = items.firstIndex(of: shown) else { return shown }
    return items[min(max(index + step, 0), items.count - 1)]
}

// The controller's place in a list whose rows come and go (downloads): it stays on its item, or when that goes, on
// the one now at its place.
struct ItemFocus<ID: Equatable>: Equatable {
    private(set) var id: ID?
    private var index = 0

    init() {}

    mutating func update(_ ids: [ID]) {
        if let id, let found = ids.firstIndex(of: id) {
            index = found
            return
        }
        guard !ids.isEmpty else {
            id = nil
            index = 0
            return
        }
        index = min(index, ids.count - 1)
        id = ids[index]
    }

    mutating func move(by step: Int, in ids: [ID]) -> Bool {
        update(ids)
        let next = min(max(index + step, 0), ids.count - 1)
        guard !ids.isEmpty, next != index else { return false }
        index = next
        id = ids[next]
        return true
    }
}

// A choice step places away, past the ones that can't be taken now, stopping at the ends; where it is when none can.
func stepChoice(_ index: Int, by step: Int, enabled: [Bool]) -> Int {
    guard step != 0 else { return index }
    var next = index + step.signum()
    var moved = 0
    var found = index
    while enabled.indices.contains(next) {
        if enabled[next] {
            found = next
            moved += 1
            if moved == abs(step) { break }
        }
        next += step.signum()
    }
    return found
}

// A level from 0 to 1, in tenths.
func stepLevel(_ value: Double, by step: Int) -> Double {
    min(max(((value * 10).rounded() + Double(step)) / 10, 0), 1)
}

// The frame limits offered on a screen that shows up to `fastest` frames a second, the lowest first so that the right
// arrow raises the limit: ProMotion's own rates below it (asked for 90, iOS gave 80), then 0 for all of them.
func frameLimits(fastest: Int) -> [Int] {
    [30, 60, 80].filter { $0 < fastest } + [0]
}

// The engine counts a limit below 24 or at the screen's rate and above as none (PinguinShownRate).
func frameLimitIndex(_ stored: Int, in limits: [Int], fastest: Int) -> Int {
    let all = max(limits.count - 1, 0)
    guard stored >= 24, stored < fastest else { return all }
    return limits.firstIndex(of: stored) ?? all
}

// A download's speed, from its progress over the last `window` seconds of a phase that moves bytes. A new phase or a
// count that goes back starts over; with no news for a while, the bytes are spread over the time without news too.
struct DownloadMeter {
    let window: TimeInterval
    private var samples: [(time: TimeInterval, done: Int64)] = []
    private var phase = ""
    private static let moving: Set<String> = ["downloading", "shared"]

    init(window: TimeInterval = 5) {
        self.window = window
    }

    mutating func add(done: Int64, phase: String, at time: TimeInterval) {
        if phase != self.phase || done < samples.last?.done ?? 0 {
            samples.removeAll()
            self.phase = phase
        }
        samples.append((time, done))
        while let first = samples.first, samples.count > 2, time - first.time > window { samples.removeFirst() }
    }

    func bytesPerSecond(at now: TimeInterval) -> Double? {
        guard Self.moving.contains(phase), let first = samples.first, let last = samples.last,
              last.time - first.time >= 1.5 else { return nil }
        let end = now - last.time > 3 ? now : last.time
        return Double(last.done - first.done) / (end - first.time)
    }
}

func remainingSeconds(done: Int64, total: Int64, bytesPerSecond: Double?) -> TimeInterval? {
    guard let rate = bytesPerSecond, rate > 0, total > done else { return nil }
    return Double(total - done) / rate
}

func formatRate(bytesPerSecond: Double) -> String {
    if bytesPerSecond < 1e6 { return "\(Int((bytesPerSecond / 1e3).rounded())) KB/s" }
    if bytesPerSecond < 100e6 { return String(format: "%.1f MB/s", bytesPerSecond / 1e6) }
    return "\(Int((bytesPerSecond / 1e6).rounded())) MB/s"
}

func formatRemaining(seconds: TimeInterval) -> String {
    if seconds < 60 { return "Less than a minute left" }
    if seconds < 3600 { return "About \(Int((seconds / 60).rounded())) min left" }
    let hours = Int(seconds) / 3600, rest = (Int(seconds) % 3600) / 60
    return rest == 0 ? "About \(hours) h left" : "About \(hours) h \(rest) min left"
}

// Several downloads as one: the bytes done of all the bytes to get, nil while one total is unknown.
func combinedFraction(_ parts: [(done: Int64, total: Int64)]) -> Double? {
    guard !parts.isEmpty, parts.allSatisfy({ $0.total > 0 }) else { return nil }
    let total = parts.reduce(Int64(0)) { $0 + $1.total }
    let done = parts.reduce(Int64(0)) { $0 + min(max($1.done, 0), $1.total) }
    return Double(done) / Double(total)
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

    var accountLine: String {
        switch self {
        case .connecting: return "Connecting…"
        case .signedIn(let name): return name
        case .notSignedIn: return "Not signed in"
        case .error: return "Offline"
        }
    }

    // For the log, without the account's name.
    var logWord: String {
        switch self {
        case .connecting: return "connecting"
        case .signedIn: return "signed in"
        case .notSignedIn: return "not signed in"
        case .error: return "unreachable"
        }
    }
}

enum SteamListState: Equatable { case waiting, read, failed }

// Steam's list of the account's games, from the moment it is asked for until a library read that carries it is shown.
// The read that carries it may start after a read already in flight, which only has what was on disk.
struct SteamListWatch: Equatable {
    private(set) var state = SteamListState.waiting
    private var asks = 0
    private var held = 0

    // What a read starting now carries: the answer to the latest ask, or nothing yet.
    var carried: Int { held }

    mutating func asked() {
        asks += 1
        state = .waiting
    }

    mutating func answered(_ given: Bool) {
        if given {
            held = asks
        } else if state == .waiting {
            state = .failed
        }
    }

    mutating func applied(_ carried: Int) {
        if carried > 0 && carried == asks { state = .read }
    }
}

// The home and the Library show that Steam's library is on its way, not an empty library, until the disk was read
// and Steam either gave the list or can't.
func steamLibraryLoading(filesRead: Bool, store: StoreState, list: SteamListState) -> Bool {
    guard filesRead else { return true }
    switch store {
    case .connecting: return true
    case .signedIn: return list == .waiting
    case .notSignedIn, .error: return false
    }
}

let steamLibraryLoadingText = "Loading your library"

// The line under the loading state's title: what it waits for now.
func steamLibraryLoadingLine(filesRead: Bool, store: StoreState) -> String {
    guard filesRead else { return "Reading the games on this device…" }
    return store == .connecting ? "Connecting to Steam…" : "Getting your games from Steam…"
}

func steamLibraryEmptySymbol(store: StoreState, list: SteamListState) -> String {
    switch store {
    case .error: return "wifi.exclamationmark"
    case .notSignedIn: return "person.crop.circle"
    case .connecting, .signedIn: return list == .failed ? "exclamationmark.triangle" : "square.stack"
    }
}

func steamLibraryEmptyText(store: StoreState, list: SteamListState) -> String {
    switch store {
    case .error: return "Steam can't be reached right now."
    case .notSignedIn: return "Sign in to Steam to see your games."
    case .connecting, .signedIn:
        return list == .failed ? "Steam did not give your library." : "No games in Steam's library yet."
    }
}

// When MetalDeck looks at its Steam session again: every few seconds, and on what may have brought the session back.
enum SteamSessionCheck: Equatable {
    case timer, networkBack, active, gameEnded

    var logText: String {
        switch self {
        case .timer: return "the session is back"
        case .networkBack: return "the network is back"
        case .active: return "MetalDeck is active again"
        case .gameEnded: return "the game ended"
        }
    }
}

enum SteamSessionStep: Equatable { case none, lost, reopen }

// Steam drops a session MetalDeck still reads as signed in when the network goes or the phone sleeps; nothing else
// notices. A dropped session is said to be lost, and opened again with the saved login once the network is up and no
// game runs: signing in during a game would load the library under it. A failed one is tried again only when something
// may have changed, and at least a minute apart, so a Steam that keeps refusing isn't asked again and again.
func steamSessionStep(state: StoreState, loggedOn: Bool, online: Bool, gameRunning: Bool, check: SteamSessionCheck,
                      sinceLastTry: Double?) -> SteamSessionStep {
    let canTry = online && !gameRunning && (sinceLastTry ?? .infinity) >= 60
    switch state {
    case .signedIn: return loggedOn ? .none : canTry ? .reopen : .lost
    case .error: return canTry && (loggedOn || check != .timer) ? .reopen : .none
    case .connecting, .notSignedIn: return .none
    }
}

// A saved login Steam refused, or one that no longer decrypts: only signing in again helps. The EResults are Steam's
// InvalidPassword, AccessDenied, AccountNotFound, Revoked, Expired and AccountLogonDenied.
func savedLoginRefused(_ error: String) -> Bool {
    if error == "decrypt_failed" { return true }
    let prefix = "logon_failed: eresult="
    guard error.hasPrefix(prefix), let eresult = Int(error.dropFirst(prefix.count).prefix(while: \.isNumber)) else {
        return false
    }
    return [5, 15, 18, 26, 27, 63].contains(eresult)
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

struct DownloadEntry: Identifiable {
    enum Status {
        case active(StoreDownload)
        case paused(done: Int64, total: Int64)
        case installed
    }

    let game: Game
    let status: Status
    // The download is an update of an installed game: its cancel never removes the game.
    var update = false
    var id: UInt32 { game.id }

    // How far it got, nil while unknown: before Steam gives the size (the size until then is a guess), or for a partial
    // install whose manifest kept no count.
    var progress: (done: Int64, total: Int64)? {
        switch status {
        case .active(let download):
            return download.total > 0 && download.phase != "preparing" ? (download.done, download.total) : nil
        case .paused(let done, let total):
            return done > 0 && total > 0 ? (done, total) : nil
        case .installed:
            return nil
        }
    }
}

// Steam's Linux runtimes, tools every account owns: 4.0 is the base x86 root and 1.0 (scout) fills in the legacy
// 32-bit and 64-bit libraries older Linux games link against. MetalDeck installs games itself, so it installs both.
let steamRuntimeAppID: UInt32 = 4183110
let steamRuntimeName = "Steam Linux Runtime 4.0"
let steamScoutAppID: UInt32 = 1070560
let steamScoutName = "Steam Linux Runtime 1.0 (scout)"

func steamRuntimeNeeded(_ runtime: InstallState, games: [Game]) -> Bool {
    if case .installed = runtime { return false }
    return games.contains { game in
        guard game.canRunHere else { return false }
        if case .notInstalled = game.install { return false }
        return true
    }
}

// What each runtime takes on disk once installed, for the space an install asks for before its exact size is known.
let steamRuntimeDisk: Int64 = 711_000_000
let steamScoutDisk: Int64 = 240_000_000

let steamRuntimes: [(id: UInt32, name: String, disk: Int64)] = [
    (steamRuntimeAppID, steamRuntimeName, steamRuntimeDisk),
    (steamScoutAppID, steamScoutName, steamScoutDisk),
]

func isSteamRuntime(_ appid: UInt32) -> Bool {
    steamRuntimes.contains { $0.id == appid }
}

// The space an install takes, asked before it starts as Steam does. The game's size is 0 when Steam doesn't say and the
// free space nil when iOS doesn't: neither blocks, and the installer checks again with the exact size.
struct InstallSpace: Equatable {
    let game: Int64
    let runtime: Int64
    let free: Int64?
    // The device's capacity, for the storage bar; nil when iOS doesn't say.
    let total: Int64?

    var needed: Int64 { game + runtime }
    var fits: Bool { free.map { $0 >= needed } ?? true }
}

// The install's storage bar, as parts of its width: what the device already holds, this game, and past the bar's end
// what is missing. Without the capacity the bar is the free space alone; without the free space there is no bar.
func storageBar(_ space: InstallSpace) -> (used: Double, game: Double, missing: Double)? {
    guard let free = space.free else { return nil }
    let scale = Double(max(space.total ?? 0, free, 1))
    let used = space.total.map { Double(max($0 - free, 0)) / scale } ?? 0
    let game = Double(min(space.needed, free)) / scale
    let missing = Double(max(space.needed - free, 0)) / scale
    return (used, game, missing)
}

// Install stays on screen when the game doesn't fit, greyed, so the answer reads as refused rather than missing.
func installPrompt(_ game: Game, space: InstallSpace, install: @escaping () -> Void) -> Prompt {
    let runtime = space.runtime > 0
        ? "Includes \(steamRuntimeName) (\(formatSize(bytes: space.runtime))), which Linux games need." : ""
    if let free = space.free, !space.fits {
        let missing = formatSize(bytes: space.needed - free)
        let message = "\(missing) missing. Free up space in Settings › General › iPhone Storage. \(runtime)"
        return Prompt(title: game.name, message: message.trimmingCharacters(in: .whitespaces),
                      choices: [PromptChoice(title: "OK", role: .cancel, run: {}),
                                PromptChoice(title: "Install", role: .normal, enabled: false, run: {})],
                      question: "There isn't room for \(game.name).", eyebrow: "Install", layout: .row, game: game,
                      space: space, problem: true)
    }
    return Prompt(title: game.name, message: runtime,
                  choices: [PromptChoice(title: "Cancel", role: .cancel, run: {}),
                            PromptChoice(title: "Install", role: .normal, run: install)],
                  question: "Install \(game.name)?", eyebrow: "Install", layout: .row, game: game, space: space,
                  focus: 1)
}

// iOS gives the PS button to its Games app unless the user lists the app iOS sees, LiveContainer, in Home Button
// Overrides; no app can add itself there.
func psButtonPrompt(openSettings: @escaping () -> Void) -> Prompt {
    Prompt(title: "PS button",
           message: "iOS gives the PS button to its Games app. In Settings › General › Game Controller, add "
               + "LiveContainer to Home Button Overrides.",
           choices: [PromptChoice(title: "Later", role: .cancel, run: {}),
                     PromptChoice(title: "Open Settings", role: .normal, run: openSettings)],
           question: "Open MetalDeck's menu with the PS button?", eyebrow: "Controller", layout: .row,
           symbol: "gamecontroller.fill", focus: 1)
}

// Steam lets one device play on an account at a time; Play here ends the other device's game.
func takeOverPrompt(_ game: Game, playHere: @escaping () -> Void, cancel: @escaping () -> Void) -> Prompt {
    Prompt(title: game.name, message: "Another device is already playing on your Steam account.",
           choices: [PromptChoice(title: "Cancel", role: .cancel, run: cancel),
                     PromptChoice(title: "Play here", role: .normal, launches: true, run: playHere)],
           question: "Play \(game.name) here?", eyebrow: "Play", layout: .row, game: game, focus: 1)
}

// About's hidden console: seven taps on Version within a second and a half of each other open it.
struct VersionTaps {
    static let needed = 7
    static let gap: TimeInterval = 1.5
    private(set) var count = 0
    private var last: Date?

    // True on the tap that opens the console; the count starts over then, or after a pause.
    mutating func tap(at now: Date) -> Bool {
        count = last.map { now.timeIntervalSince($0) <= Self.gap } == true ? count + 1 : 1
        last = now
        guard count >= Self.needed else { return false }
        count = 0
        last = nil
        return true
    }
}

// What the console prints, from what MetalDeck knows; a figure it doesn't have leaves its line out.
struct ConsoleFacts {
    var version: String
    var device: String
    var system: String
    var memoryGB: Int
    var pinguin: String?
    var games: Int
    var installed: Int
    var playedSeconds: Int
    var mostPlayed: (name: String, minutes: Int)?
}

struct ConsoleLine: Equatable {
    enum Kind: Equatable { case kernel(String), ok, support }
    let kind: Kind
    let text: String
}

func consoleLines(_ facts: ConsoleFacts) -> [ConsoleLine] {
    var lines = [ConsoleLine(kind: .kernel("0.000000"),
                             text: "MetalDeck \(facts.version) on \(facts.device), iOS \(facts.system), \(facts.memoryGB) GB")]
    lines.append(ConsoleLine(kind: .kernel("0.000412"),
                             text: "Pinguin\(facts.pinguin.map { " " + $0 } ?? ""): x86-64 through FEX, Vulkan and OpenGL on Metal"))
    lines.append(ConsoleLine(kind: .ok, text: "Reached target Steam library: \(facts.games) games, \(facts.installed) installed."))
    if facts.playedSeconds >= 60 {
        lines.append(ConsoleLine(kind: .ok, text: "Played on MetalDeck: \(formatPlaytime(minutes: facts.playedSeconds / 60))."))
    }
    if let most = facts.mostPlayed, most.minutes > 0 {
        lines.append(ConsoleLine(kind: .ok, text: "Most played: \(most.name), \(formatPlaytime(minutes: most.minutes))."))
    }
    lines.append(ConsoleLine(kind: .support, text: "Made with ♥ by raph559."))
    return lines
}

// The banner under the lines, in figlet's standard font.
let consoleBanner = [
    #" __  __      _        _ ____            _    "#,
    #"|  \/  | ___| |_ __ _| |  _ \  ___  ___| | __"#,
    #"| |\/| |/ _ \ __/ _` | | | | |/ _ \/ __| |/ /"#,
    #"| |  | |  __/ || (_| | | |_| |  __/ (__|   < "#,
    #"|_|  |_|\___|\__\__,_|_|____/ \___|\___|_|\_\"#,
]

let supportLink = "https://ko-fi.com/raph559"

// Pinguin returns a Linux wait status. A launch script can also report its child's signal as exit code 128 + signal.
enum GameEnd: Equatable {
    case quit, didNotStart, closedAtOnce, crashed(signal: Int32), exited(code: Int32)
    case failedLaunch, textureFailure, stillRunning, interrupted

    init(status: Int32, seconds: Double, closedByPlayer: Bool, beforeFirstFrame: Bool = false) {
        guard !closedByPlayer else { self = .quit; return }
        guard status >= 0 else { self = .didNotStart; return }
        let signal = status & 0x7f
        let code = (status >> 8) & 0xff
        if (1...64).contains(signal) {
            self = .crashed(signal: signal)
        } else if (129...192).contains(code) {
            self = .crashed(signal: code - 128)
        } else if code != 0 {
            self = .exited(code: code)
        } else if beforeFirstFrame {
            self = .didNotStart
        } else if seconds < 5 {
            self = .closedAtOnce
        } else {
            self = .quit
        }
    }
}

private func signalMessage(_ signal: Int32) -> String {
    switch signal {
    case 4: return "The game tried to run an invalid instruction (SIGILL)."
    case 6: return "The game aborted after a fatal error (SIGABRT)."
    case 7: return "The game couldn't access mapped memory (SIGBUS)."
    case 8: return "A calculation failed in the game (SIGFPE)."
    case 9: return "The game was forcibly stopped (SIGKILL)."
    case 11: return "The game tried to access an invalid memory address (SIGSEGV)."
    case 15: return "The game received a termination request (SIGTERM)."
    default: return "The game stopped after receiving Linux signal \(signal)."
    }
}

func gameEndPrompt(_ game: Game, end: GameEnd, detail: String? = nil, lowMemory: Bool = false) -> Prompt? {
    let question: String
    let message: String
    switch end {
    case .quit: return nil
    case .didNotStart:
        question = "\(game.name) couldn't start."
        message = detail ?? "The session ended before the game appeared. Check the log in Settings → Diagnostics."
    case .closedAtOnce:
        question = "\(game.name) exited unexpectedly."
        message = detail ?? "The game exited within five seconds without reporting an error (exit code 0)."
    case .crashed(let signal):
        question = "\(game.name) crashed."
        message = signalMessage(signal) + (detail.map { " \($0)" } ?? "")
    case .exited(let code):
        question = "\(game.name) returned an error."
        let reason: String
        switch code {
        case 126: reason = "The launcher couldn't run the program"
        case 127: reason = "The launcher couldn't load the program or one of its dependencies"
        default: reason = "The game reported a failure"
        }
        message = detail.map { "\($0) (exit code \(code))" } ?? "\(reason) (exit code \(code))."
    case .failedLaunch:
        question = "\(game.name) couldn't start."
        message = detail ?? "The launcher stopped responding after a fatal startup error."
    case .textureFailure:
        question = "\(game.name) ran out of graphics memory."
        message = "The game couldn't load a texture and closed."
    case .stillRunning:
        question = "\(game.name) couldn't start."
        message = (detail ?? "The launcher stopped responding.") + " Restart MetalDeck before playing again."
    case .interrupted:
        question = "MetalDeck stopped unexpectedly during \(game.name)."
        message = detail ?? (lowMemory
            ? "Available memory was low before the interruption. The game may have exceeded the app's memory limit."
            : "No error code was saved. Check the previous log in Settings → Diagnostics.")
    }
    return Prompt(title: game.name, message: message,
                  choices: [PromptChoice(title: "OK", role: .cancel, run: {})],
                  question: question, eyebrow: "Game error", layout: .row, game: game, problem: true)
}

// Pinguin reports a run of repeated lines later, quoting one of the original messages.
private func isLogSummary(_ line: String) -> Bool {
    line.contains("more of the lines just before")
}

// Lines Valve's libsteam_api.so writes when Steam is missing while Steam for games is off.
func lineNeedsSteamClient(_ line: String) -> Bool {
    guard !isLogSummary(line) else { return false }
    if line.contains("steamclient.so: cannot open") { return true }
    guard line.contains("SteamAPI_Init()") else { return false }
    return line.contains("did not locate a running instance of Steam")
        || line.contains("Failed to load module")
        || line.contains("SteamAPI_IsSteamRunning() failed")
        || line.contains("unable to locate a running instance of Steam")
}

func shouldOfferSteamForGames(steamForGames: Bool, steamMissing: Bool, drewFrames: Bool, stopping: Bool) -> Bool {
    !steamForGames && steamMissing && !drewFrames && !stopping
}

func steamNeededPrompt(_ game: Game, enable: @escaping () -> Void) -> Prompt {
    Prompt(title: game.name,
           message: "Steam for games is off, so \(game.name) couldn't find Steam.",
           choices: [PromptChoice(title: "Cancel", role: .cancel, run: {}),
                     PromptChoice(title: "Enable Steam", role: .normal, run: enable)],
           question: "\(game.name) needs Steam.", eyebrow: "Play", layout: .row, game: game, focus: 1)
}

// Cancel comes first and is where the controller starts: an uninstall is only one more press away.
func uninstallPrompt(_ game: Game, uninstall: @escaping () -> Void) -> Prompt {
    Prompt(title: game.name, message: "The game files will be removed from this device.",
           choices: [PromptChoice(title: "Cancel", role: .cancel, run: {}),
                     PromptChoice(title: "Uninstall", role: .destructive, run: uninstall)],
           question: "Are you sure you want to uninstall \(game.name)?", eyebrow: "Uninstall", layout: .row, game: game)
}

// The installer's refusal for lack of space comes as "not_enough_space:<bytes to write>:<bytes free>".
func installErrorText(_ error: String, name: String, updating: Bool = false) -> String {
    let parts = error.split(separator: ":")
    if parts.count == 3, parts[0] == "not_enough_space", let needed = Int64(parts[1]), let free = Int64(parts[2]) {
        let (needs, has) = (formatSize(bytes: needed), formatSize(bytes: free))
        return "Not enough space for \(name): it needs \(needs) and \(has) is free."
    }
    return "Could not \(updating ? "update" : "install") \(name): \(error)"
}

// The library with the runtimes in it, so their downloads list like a game's. They are not games the home shows.
func withSteamRuntime(_ games: [UInt32: Game]) -> [UInt32: Game] {
    var games = games
    for runtime in steamRuntimes {
        games[runtime.id] = Game(id: runtime.id, name: runtime.name, art: GameArt(),
                                 lastPlayed: nil, playtimeMinutes: 0, install: .notInstalled, launch: nil)
    }
    return games
}

// Downloads in flight in the order they started, then the updates waiting their turn, then partial ones on disk, then
// the games installed since MetalDeck opened. A game just installed counts as installed even before the library has
// read it again; an uninstall takes it out of `completed`. `updates` are the games whose latest run is an update, and a
// queued update is a download that has not begun.
func downloadEntries(games: [UInt32: Game], downloads: [UInt32: StoreDownload], order: [UInt32],
                     completed: [UInt32], updates: Set<UInt32> = [], queued: [UInt32] = []) -> [DownloadEntry] {
    var seen = Set<UInt32>()
    var entries: [DownloadEntry] = []
    let started = order + downloads.keys.sorted().filter { !order.contains($0) }
    for appid in started {
        guard let download = downloads[appid], let game = games[appid], seen.insert(appid).inserted
        else { continue }
        entries.append(DownloadEntry(game: game, status: .active(download), update: updates.contains(appid)))
    }
    for appid in queued {
        guard let game = games[appid], seen.insert(appid).inserted else { continue }
        entries.append(DownloadEntry(game: game, status: .active(StoreDownload(done: 0, total: 0, phase: queuedPhase)),
                                     update: true))
    }
    let finished = Set(completed)
    let paused = games.values.compactMap { game -> DownloadEntry? in
        guard !seen.contains(game.id), !finished.contains(game.id),
              case .downloading(let done, let total) = game.install else { return nil }
        return DownloadEntry(game: game, status: .paused(done: done, total: total), update: game.updating)
    }
    entries += paused.sorted { $0.game.name.localizedStandardCompare($1.game.name) == .orderedAscending }
    seen.formUnion(paused.map(\.id))
    for appid in completed where !seen.contains(appid) {
        guard let game = games[appid] else { continue }
        seen.insert(appid)
        entries.append(DownloadEntry(game: game, status: .installed, update: updates.contains(appid)))
    }
    return entries
}

// The phase a queued update lists with: no download is running for it yet.
let queuedPhase = "queued"
// The phase Stores reports while checking files already on disk before resuming a stopped download.
let resumingPhase = "resuming"

struct DownloadSummary: Equatable {
    let count: Int
    let name: String?
    let fraction: Double?
    let paused: Bool
}

// The top bar's and the side menu's line: the downloads in flight as one, or else the partial ones.
func downloadSummary(_ entries: [DownloadEntry]) -> DownloadSummary? {
    let active = entries.filter { if case .active = $0.status { return true } else { return false } }
    let paused = entries.filter { if case .paused = $0.status { return true } else { return false } }
    let shown = active.isEmpty ? paused : active
    guard !shown.isEmpty else { return nil }
    return DownloadSummary(count: shown.count, name: shown.count == 1 ? shown[0].game.name : nil,
                           fraction: combinedFraction(shown.map { $0.progress ?? (done: 0, total: 0) }),
                           paused: active.isEmpty)
}

// The library's re-reads, one at a time. A request during a read gets another read after it, since the one in flight
// may have read the disk before the change; a request's follow-up runs once a read that started after it is applied.
struct ReloadQueue {
    private var loading = false
    private var again = false
    private var waiting: [() -> Void] = []
    private var reading: [() -> Void] = []

    // True when a read starts now.
    mutating func request(then done: (() -> Void)?) -> Bool {
        if let done { waiting.append(done) }
        guard !loading else {
            again = true
            return false
        }
        start()
        return true
    }

    // The read in flight is applied: its follow-ups, and whether another read starts.
    mutating func finished() -> (done: [() -> Void], again: Bool) {
        let done = reading
        reading = []
        loading = false
        guard again else { return (done, false) }
        again = false
        start()
        return (done, true)
    }

    private mutating func start() {
        loading = true
        reading = waiting
        waiting = []
    }
}

// A question over the home with a few answers, for the controller as for touch.
struct PromptChoice {
    // A destructive answer is drawn in red.
    enum Role { case normal, cancel, destructive }
    let title: String
    let role: Role
    // A second line under the title, in a list.
    var detail: String?
    var symbol: String?
    var enabled = true
    // An answer that starts a game sounds as Play does.
    var launches = false
    let run: () -> Void
}

// A checkbox under a question's answers. The asker keeps it, so the answer it runs reads it.
final class PromptFlag {
    let title: String
    var on: Bool

    init(_ title: String, on: Bool = false) {
        self.title = title
        self.on = on
    }
}

// `launch` is the launch options screen: its entries and the switch, with B or a tap outside for Cancel.
enum PromptLayout { case stacked, row, list, launch }

// What the controller can stand on in a question: an answer or the checkbox.
enum PromptTarget: Equatable { case choice(Int), flag }

struct Prompt: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let choices: [PromptChoice]
    // The question itself, in bold beside the game's art, with the message in grey under it.
    var question: String?
    // A short line over the title.
    var eyebrow: String?
    var layout = PromptLayout.stacked
    // The game the question is about, for its art.
    var game: Game?
    // Drawn where a game's art stands, for a question about no game.
    var symbol: String?
    var space: InstallSpace?
    var flag: PromptFlag?
    // The message says why the main answer can't be taken.
    var problem = false
    // The answer the controller starts on.
    var focus = 0

    // The game's art or the symbol at the left, with the answers beside it.
    var hasArt: Bool { game != nil || symbol != nil }

    // B and a tap outside: the cancel answer, if the question has one.
    var cancel: Int? { choices.firstIndex { $0.role == .cancel } }

    // In the order they are drawn: the answers, with the checkbox before the cancel one. A greyed answer is skipped.
    var targets: [PromptTarget] {
        var targets = choices.indices.filter { choices[$0].enabled && (layout != .launch || choices[$0].role != .cancel) }
            .map(PromptTarget.choice)
        if flag != nil {
            let at = targets.firstIndex { target in
                if case .choice(let index) = target { return choices[index].role == .cancel }
                return false
            }
            targets.insert(.flag, at: at ?? targets.endIndex)
        }
        return targets
    }

    var focusIndex: Int { targets.firstIndex(of: .choice(focus)) ?? 0 }

    func launches(at target: Int) -> Bool {
        guard targets.indices.contains(target), case .choice(let index) = targets[target] else { return false }
        return choices[index].launches
    }
}

// Play's question when a game starts in more than one way, each way with what it runs. Cancel hands back nil, so an
// unticked box can still forget the kept choice.
func launchPrompt(_ game: Game, flag: PromptFlag, choose: @escaping (LaunchEntry?) -> Void) -> Prompt {
    let entries = game.launches.map { entry in
        PromptChoice(title: launchChoiceTitle(entry, game: game.name), role: .normal,
                     detail: launchCommand(entry), symbol: launchSymbol(entry)) { choose(entry) }
    }
    let cancel = PromptChoice(title: "Cancel", role: .cancel) { choose(nil) }
    return Prompt(title: game.name, message: "", choices: entries + [cancel],
                  eyebrow: "Launch options", layout: .launch, game: game, flag: flag)
}

func keptLaunchLine(_ entry: LaunchEntry) -> String {
    entry.description.isEmpty ? "Starts with the default launch" : "Starts with \(entry.description)"
}

func launchCommand(_ entry: LaunchEntry) -> String {
    let program = entry.executable.split(separator: "/").last.map(String.init) ?? entry.executable
    return ([program] + entry.arguments).joined(separator: " ")
}

// From words Steam's labels share across games, never from one game's names.
func launchSymbol(_ entry: LaunchEntry) -> String {
    let text = "\(entry.description) \(entry.executable)".lowercased()
    if text.contains("debug") { return "ladybug" }
    if ["setting", "config", "setup", "option"].contains(where: { text.contains($0) }) { return "gearshape" }
    if text.contains("server") { return "server.rack" }
    if ["editor", "tool", "sdk"].contains(where: { text.contains($0) }) { return "wrench.and.screwdriver" }
    return "play.fill"
}

// The entry Play remembers for a game, kept by what it runs so a relabelled entry is still found.
func launchKey(_ entry: LaunchEntry) -> String {
    ([entry.executable] + entry.arguments).joined(separator: "\u{1f}")
}

func rememberedLaunch(_ key: String?, in entries: [LaunchEntry]) -> LaunchEntry? {
    guard let key else { return nil }
    return entries.first { launchKey($0) == key }
}

// Steam's name for the phone's language (as games read it from Steam), from a preferred language like "pt-BR" or
// "zh-Hant-TW".
func steamLanguage(preferred: String) -> String {
    let parts = preferred.split(separator: "-").map(String.init)
    let code = parts.first?.lowercased() ?? ""
    let rest = Set(parts.dropFirst().map { $0.uppercased() })
    switch code {
    case "es": return rest.isEmpty || rest.contains("ES") ? "spanish" : "latam"
    case "pt": return rest.contains("BR") ? "brazilian" : "portuguese"
    case "zh": return rest.contains("HANT") || !rest.isDisjoint(with: ["TW", "HK", "MO"]) ? "tchinese" : "schinese"
    case "nb", "nn", "no": return "norwegian"
    default:
        let names = ["en": "english", "fr": "french", "de": "german", "it": "italian", "ru": "russian",
                     "pl": "polish", "ja": "japanese", "ko": "koreana", "tr": "turkish", "uk": "ukrainian",
                     "nl": "dutch", "cs": "czech", "hu": "hungarian", "sv": "swedish", "da": "danish",
                     "fi": "finnish", "el": "greek", "ro": "romanian", "bg": "bulgarian", "th": "thai",
                     "vi": "vietnamese", "ar": "arabic", "id": "indonesian"]
        return names[code] ?? "english"
    }
}

enum SteamLaunchStep: Equatable {
    case play, notOwned, askTakeOver
}

// With Steam for games on: a game the account doesn't own doesn't start, and one already playing on another device of
// the account is asked about first.
func steamLaunchStep(owned: Bool, playingBlocked: Bool) -> SteamLaunchStep {
    if !owned { return .notOwned }
    return playingBlocked ? .askTakeOver : .play
}

// What a game started now would go without, for the question Play asks before it starts.
enum LaunchShortfall: Equatable {
    case noInternet, noSteam
}

// Without Steam for games no game finds Steam, signed in or not, so only the internet counts then.
func launchShortfall(internet: Bool, steamForGames: Bool, steamConnected: Bool) -> LaunchShortfall? {
    if !internet { return .noInternet }
    return steamForGames && !steamConnected ? .noSteam : nil
}

// Play's warning, answered true to play anyway. Without a live session a game gets the account's last saved licenses,
// or no account at all, and Steam doesn't hear that it plays. MetalDeck serves games no Steam Cloud, achievements or
// multiplayer even online, so the warning doesn't name them.
func offlinePrompt(_ game: Game, missing: LaunchShortfall, steamForGames: Bool, signedOut: Bool, device: String,
                   answer: @escaping (Bool) -> Void) -> Prompt {
    let cause: String
    switch missing {
    case .noInternet: cause = "This \(device) isn't connected to the internet."
    case .noSteam: cause = signedOut ? "MetalDeck isn't signed in to Steam." : "MetalDeck isn't connected to Steam."
    }
    let effect = steamForGames
        ? "The game can't reach Steam online: if it needs Steam, it may not start, "
            + "and Steam won't count the time played."
        : "The game's online features won't work."
    return Prompt(title: game.name, message: "\(cause) \(effect)",
                  choices: [PromptChoice(title: "Cancel", role: .cancel) { answer(false) },
                            PromptChoice(title: "Play anyway", role: .normal, launches: true) { answer(true) }],
                  question: "Play \(game.name) offline?", eyebrow: "Play", layout: .row, game: game, focus: 1)
}

// What a launched game does while it has drawn nothing yet, from the engine's figures: no percentage, only what is
// happening now.
func loadingLine(seconds: Double, megabytesPerSecond: Double, blocksPerSecond: Double, busiestThread: String?,
                 busiestCores: Double) -> String {
    var parts = ["Loading… \(Int(seconds)) s"]
    if megabytesPerSecond >= 1 { parts.append("reading files \(Int(megabytesPerSecond.rounded())) MB/s") }
    if blocksPerSecond >= 200 {
        let blocks = Int((blocksPerSecond / 100).rounded()) * 100
        let grouped = blocks >= 1000 ? "\(blocks / 1000),\(String(format: "%03d", blocks % 1000))" : "\(blocks)"
        parts.append("translating x86 code (\(grouped) blocks/s)")
    }
    if let thread = busiestThread, !thread.isEmpty, busiestCores >= 0.5 { parts.append("\(thread) busy") }
    return parts.joined(separator: " · ")
}

// The game draws steadily once its frames come at 20 a second or more between two looks.
struct FrameWatch {
    private var last: (frames: UInt64, time: Double)?

    mutating func steady(frames: UInt64, at time: Double) -> Bool {
        defer { last = (frames, time) }
        guard let last, time > last.time, frames >= last.frames else { return false }
        return Double(frames - last.frames) / (time - last.time) >= 20
    }
}

func lineIsGraphicsRefusal(_ line: String) -> Bool {
    line.contains("vulkan: refused ") && line.contains("KiB, room ") && !isLogSummary(line)
}

// Some games show their own error dialog before exiting with status zero.
struct TextureExitWatch {
    private var exception = false
    private var dialog: String?

    mutating func record(_ line: String) {
        guard !isLogSummary(line) else { return }
        if lineIsGraphicsRefusal(line) {
            exception = false
            dialog = nil
        } else if line.contains("AssetLoadException:") && line.hasSuffix("Failed to create texture!") {
            exception = true
        } else if exception && line.hasSuffix(": Error"), let start = line.range(of: "window: ") {
            dialog = String(line[start.upperBound...])
        }
    }

    func confirmed(for gameName: String) -> Bool { dialog == "\(gameName): Error" }
}

// A launcher can draw a splash screen before starting its renderer. A failed helper alone can recover.
struct LaunchFailureWatch {
    private var fatal: TimeInterval?
    private var pathFailure: TimeInterval?
    private var rendererPID: Int32?
    private var rendererFault: TimeInterval?
    private var rendererCrashed = false
    private(set) var reason: String?
    private var blocked: TimeInterval?
    private var wait: (pair: String, first: TimeInterval, last: TimeInterval)?
    private var forkRefused: TimeInterval?
    private var refused: TimeInterval?
    private var textureFailed: TimeInterval?
    private(set) var textureError = false
    private var quietSince: TimeInterval?
    private var lastFrames: UInt64?

    mutating func record(_ line: String, at time: TimeInterval, gameName: String? = nil,
                         launchXFrames: UInt64? = nil) {
        guard !textureError, !isLogSummary(line) else { return }
        if let launchXFrames {
            recordRenderer(line, at: time, xFrames: launchXFrames)
        }
        if line.hasSuffix("Error 2 encountered while resolving executable path: No such file or directory") {
            pathFailure = time
        }
        if lineIsGraphicsRefusal(line) {
            refused = time
            textureFailed = nil
        } else if let refused, time - refused <= 5, line.hasSuffix("Failed to create texture!") {
            textureFailed = time
        } else if let textureFailed, time - textureFailed <= 5, let gameName,
                  line.hasSuffix("window: \(gameName): Error") {
            textureError = true
            fatal = time
            blocked = time
            quietSince = nil
            reason = "The game ran out of graphics memory while loading a texture."
            return
        }

        if line.contains("fork refused: it would copy "), line.hasSuffix(" MiB of memory left") {
            forkRefused = time
        }

        // The thread diagnostics can change between retries of the same two processes.
        let deadlock = line.contains("fork deadlock: pid ")
        if deadlock, let match = line.range(
            of: #"fork deadlock: pid [0-9]+ waits while pid ([0-9]+) is frozen"# +
                #"(?=$| \(tid [^()"]+\)(?:; pid \1 gave its turn back in syscall -?[0-9]+)?$)"#,
            options: .regularExpression) {
            let pair = String(line[match])
            if let wait, wait.pair == pair, time - wait.last <= 12 {
                self.wait?.last = time
            } else {
                wait = (pair, time, time)
            }
        } else if line.hasSuffix("epoll_wait: Resource deadlock avoided"), let wait,
                  time - wait.last <= 1, wait.last - wait.first >= 6 {
            fatal = time
            reason = "The launcher's processes are waiting for each other and can't finish starting."
        }

        let rendererFailed = line.contains("Zygote could not fork: process_type renderer") && line.contains("child_pid -1")
        if rendererFailed || line.contains(":FATAL:") || line.contains("terminate called after throwing")
            || line.contains("Unhandled exception.") || line.contains("FATAL UNHANDLED EXCEPTION") {
            fatal = time
            quietSince = nil
            if let forkRefused, time - forkRefused <= 5, line.contains("Failed to launch zygote process") {
                reason = "There wasn't enough memory to start the launcher's renderer."
            } else if rendererFailed || line.contains("zygote") {
                reason = "The launcher couldn't start its renderer. Its processes failed to connect (zygote)."
            } else if line.contains("nss_util") {
                reason = "The launcher couldn't initialize its security libraries (NSS)."
            } else if line.contains("InitializeICU") {
                reason = "The launcher couldn't load its language data (ICU)."
            } else if line.contains("render_sandbox_host") {
                reason = "The launcher's renderer sandbox failed to start."
            } else if line.contains("OutOfMemoryException") || line.contains("bad_alloc") {
                reason = "The game couldn't allocate enough memory to start."
            } else if !line.contains(":FATAL:") {
                reason = "The game encountered an unhandled exception during startup."
            } else {
                reason = nil
            }
        } else if deadlock || line.contains("Failed to launch child process")
            || line.contains("ExceptionHandler::WaitForContinueSignal sys_read failed")
            || line.contains("Zygote could not fork:") || line.contains("(core dumped)") {
            blocked = time
        }
    }

    private mutating func recordRenderer(_ line: String, at time: TimeInterval, xFrames: UInt64) {
        // Chromium names the renderer in its OOM score warning. The warning alone is harmless.
        let marker = "Failed to adjust OOM score of renderer with pid "
        if line.contains(":renderer_main.cc(") || line.contains(marker) {
            if rendererCrashed { self = LaunchFailureWatch() }
            rendererFault = nil
            rendererPID = line.range(of: marker).flatMap { Int32(line[$0.upperBound...].prefix(while: \.isNumber)) }
            return
        }
        guard let rendererPID else { return }
        if line.contains("guest fault "), line.contains(": signal 7 code 1 "), line.contains("(libcef.so+") {
            rendererFault = time
        } else if let rendererFault, time - rendererFault <= 2,
                  line.contains("pid \(rendererPID) ("), line.contains(") ended with signal 7 (core); parent "),
                  line.hasSuffix(", forked without exec") {
            rendererCrashed = true
            fatal = time
            blocked = time
            lastFrames = xFrames
            quietSince = nil
            reason = "The launcher's renderer crashed (SIGBUS) before the game appeared."
        }
    }

    func failedExecutableLookup(at time: TimeInterval, exitStatus: Int32?) -> Bool {
        guard exitStatus == 1 << 8, let pathFailure else { return false }
        return time - pathFailure <= 5
    }

    func detail(at time: TimeInterval, exitStatus: Int32? = nil) -> String? {
        if failedExecutableLookup(at: time, exitStatus: exitStatus) {
            return "The game started but couldn't find the path to its own executable."
        }
        guard let fatal, time - fatal <= 15 else { return nil }
        return reason
    }

    var pending: Bool {
        guard let fatal, let blocked else { return false }
        return abs(fatal - blocked) <= 8
    }

    mutating func shouldClose(xFrames: UInt64, gameFrames: UInt64? = nil, cores: Double, megabytesPerSecond: Double,
                              blocksPerSecond: Double, active: Bool = true, at time: TimeInterval) -> Bool {
        guard pending, let fatal, let blocked else { return false }
        let frames = xFrames &+ (gameFrames ?? 0)
        let drew = lastFrames.map { $0 != frames } ?? false
        if time - max(fatal, blocked) > 15 || (drew && gameFrames == nil) || (rendererCrashed && gameFrames != nil) {
            self = LaunchFailureWatch()
            return false
        }
        lastFrames = frames
        if !active || drew || cores >= 0.5 || megabytesPerSecond >= 1 || blocksPerSecond >= 100 {
            quietSince = nil
            return false
        }
        if let quietSince { return time - quietSince >= 5 }
        quietSince = time
        return false
    }
}

// A launcher may keep its timers running while a static X11 window waits for input.
struct IdleWindowWatch {
    enum State: String {
        case window, frame, cpu, reading, translating, settling, ready
    }

    private let initialXFrames: UInt64
    private var idleSince: Double?
    private var lastPaint: (window: String, frames: UInt64, time: Double)?
    private(set) var state = State.window

    init(xFrames: UInt64) {
        self.initialXFrames = xFrames
    }

    mutating func ready(window: String?, xFrames: UInt64, cores: Double, megabytesPerSecond: Double,
                        blocksPerSecond: Double, at seconds: Double) -> Bool {
        guard let window, !window.isEmpty else { return reset(.window) }
        guard xFrames > initialXFrames else { return reset(.frame) }
        guard megabytesPerSecond < 1 else { return reset(.reading) }
        guard blocksPerSecond < 50 else { return reset(.translating) }
        guard cores.isFinite else { return reset(.cpu) }

        if lastPaint?.window != window {
            idleSince = nil
            lastPaint = nil
        }
        if lastPaint?.frames != xFrames {
            lastPaint = (window, xFrames, seconds)
        }
        idleSince = cores < 0.1 ? (idleSince ?? seconds) : nil
        let quiet = idleSince.map { seconds - $0 >= 3 } ?? false
        // The first X frame alone can be the desktop behind a newly mapped window.
        let repainted = xFrames - initialXFrames >= 2
        let stable = repainted && (lastPaint.map { seconds - $0.time >= 3 } ?? false)
        if quiet || stable { state = .ready }
        else { state = idleSince == nil && !repainted ? .cpu : .settling }
        return state == .ready
    }

    private mutating func reset(_ reason: State) -> Bool {
        state = reason
        lastPaint = nil
        idleSince = nil
        return false
    }
}

// How Play names a launch entry when it asks which one: Steam's label, or plain Play for the default one.
func launchChoiceTitle(_ entry: LaunchEntry, game: String) -> String {
    entry.description.isEmpty ? "Play \(game)" : entry.description
}

// In landscape iOS gives the same side margin left and right, but the sensor housing (notch or Dynamic Island) is on
// one side only, midway up. The other side keeps what the rounded corners need.
enum HousingSide: String, Equatable { case leading, trailing }

private let cornerMargin = 12.0

// A device has a housing when iOS keeps a landscape screen's sides clear of more than the rounded corners.
func hasHousing(leading: Double, trailing: Double) -> Bool { max(leading, trailing) > cornerMargin }

func sideMargins(leading: Double, trailing: Double, housing: HousingSide?) -> (leading: Double, trailing: Double) {
    switch housing {
    case .leading: return (leading, min(trailing, cornerMargin))
    case .trailing: return (min(leading, cornerMargin), trailing)
    case nil: return (leading, trailing)
    }
}

// Rows along the top or bottom edge run past the housing, so on both sides they only keep clear of the corners.
func edgeRowMargin(_ safe: Double) -> Double { min(safe, cornerMargin) }

// The mockups were drawn on an iPhone 16 Pro, whose housing takes 62 of its 402 points, 173.5 of the home's units. The
// margin they keep beside it is that room plus the design's own gap, here in the home's units.
let housingGap = 198 - 62.0 * 1125 / 402

// Content beside the housing keeps the room iOS gives it, or only the corners' clearance without one, plus the gap.
func sideMargin(room: Double, unit: Double) -> Double { max(room, cornerMargin) + housingGap * unit }

// iOS's landscape safe area reaches past the housing itself: an iPhone 16 Pro keeps 62 points clear where its island
// ends 49 points in. Beside the housing the menus' rows stand this far inside that room; elsewhere where the home's
// content does.
private let menuIntoRoom = 4.0

func menuMargin(room: Double, homeUnit: Double) -> Double {
    room > cornerMargin ? room - menuIntoRoom : sideMargin(room: room, unit: homeUnit)
}

// Quick settings keep the menus' margin from a housing on their side, and their mockup's 83 units from the edge.
func quickTrailing(room: Double, homeUnit: Double, menuUnit: Double) -> Double {
    max(menuMargin(room: room, homeUnit: homeUnit), 83 * menuUnit)
}

// How the content reaches the housing's side: put there when the side is first read or no longer known, slid there
// when the phone is turned over, faded out and back in there with Reduce Motion.
enum HousingMove: Equatable { case none, put, slide, fade }

func housingMove(from old: HousingSide?, to new: HousingSide?, calm: Bool) -> HousingMove {
    guard old != new else { return .none }
    guard old != nil, new != nil else { return .put }
    return calm ? .fade : .slide
}

// The top bar runs along the top edge, above the housing, so the housing doesn't place it: the screen's rounded corners
// do, as round on one side as on the other. Its ends keep the mockup's place beside a housing's column on both sides,
// and the corners' clearance without one.
func barMargin(column: Double, offset: Double) -> Double { max(column - offset, cornerMargin) }

func barMargins(leading: Double, trailing: Double, unit: Double) -> (leading: Double, trailing: Double) {
    let column = sideMargin(room: max(leading, trailing), unit: unit)
    return (barMargin(column: column, offset: 112.5 * unit), barMargin(column: column, offset: 115 * unit))
}

// The mockups need at least this many points across at the iPhone 16 Pro's size, a little under an iPhone SE's 16:9 at
// that height, so every iPhone keeps the size its height gives it.
let narrowestScreen = 713.0

// Every screen's sizes are the mockups' on the iPhone 16 Pro, 874 by 402 points in landscape. Another screen follows
// its height within limits, so an iPad grows them a quarter; its width changes how much fits, never how large things
// are. Only a window narrower than the mockups need, an iPad's in Stage Manager, takes its size from its width.
func screenScale(width: Double, height: Double) -> Double {
    min(max(min(height / 402, width / narrowestScreen), 0.9), 1.25)
}

// Points per mockup unit, for a mockup drawn `designHeight` units high for the iPhone 16 Pro.
func mockupUnit(width: Double, height: Double, designHeight: Double) -> Double {
    402 / designHeight * screenScale(width: width, height: height)
}

// The battery's colour in the top bar: yellow under half, orange under 30 %, red under 20 %, green while charging.
enum BatteryLevel: Equatable { case normal, low, lower, critical, charging }

// iOS hands apps the battery level in steps of 5 %; the power source's own figure is the status bar's. It is taken only
// when it falls within iOS's step, so a source that reports something else can't show a wrong level.
func batteryFraction(reported: Float, current: Int?, capacity: Int?) -> Float {
    guard reported >= 0, let current, let capacity, capacity > 0, current >= 0 else { return reported }
    let exact = Float(current) / Float(capacity)
    return abs(exact - reported) <= 0.0501 ? min(exact, 1) : reported
}

func batteryLevel(_ level: Float, charging: Bool) -> BatteryLevel {
    if charging { return .charging }
    switch level {
    case ..<0.2: return .critical
    case ..<0.3: return .lower
    case ..<0.5: return .low
    default: return .normal
    }
}

// A Steam profile's XML (steamcommunity.com/profiles/<id>?xml=1) gives its pictures; the medium one is 64 pixels.
func profileAvatar(_ xml: String) -> URL? {
    guard let open = xml.range(of: "<avatarMedium><![CDATA["),
          let close = xml.range(of: "]]></avatarMedium>", range: open.upperBound..<xml.endIndex),
          let url = URL(string: String(xml[open.upperBound..<close.lowerBound])), url.scheme == "https"
    else { return nil }
    return url
}
