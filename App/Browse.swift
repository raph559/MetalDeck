import Foundation

// A name as search compares it: lowercase, accents and apostrophes gone ("Garry's" is "garrys"), other punctuation a
// word break, without a leading "the".
func searchKey(_ text: String, dropThe: Bool = true) -> String {
    let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
    var words: [String] = []
    var current = ""
    for scalar in folded.unicodeScalars {
        if CharacterSet.alphanumerics.contains(scalar) {
            current.unicodeScalars.append(scalar)
        } else if ["'", "\u{2018}", "\u{2019}"].contains(scalar) {
            continue
        } else if !current.isEmpty {
            words.append(current)
            current = ""
        }
    }
    if !current.isEmpty { words.append(current) }
    if dropThe && words.count > 1 && words[0] == "the" { words.removeFirst() }
    return words.joined(separator: " ")
}

// 0 when the name starts with the query, 1 when each query word starts a word of the name, 2 when the name holds the
// query anywhere; nil when it doesn't match. "The" counts and doesn't, so "the w" and "witch" both find The Witcher.
// Words typed joined match from a word's start: "halflife" finds Half-Life, "dl" doesn't find Upload Labs.
func searchRank(_ name: String, query: String) -> Int? {
    let full = searchKey(query, dropThe: false)
    guard !full.isEmpty else { return 0 }
    func rank(_ key: String, _ wanted: String) -> Int? {
        if key.hasPrefix(wanted) { return 0 }
        let words = key.split(separator: " ")
        if wanted.split(separator: " ").allSatisfy({ part in words.contains { $0.hasPrefix(part) } }) { return 1 }
        if key.contains(wanted) { return 2 }
        let joined = wanted.replacingOccurrences(of: " ", with: "")
        guard let start = words.indices.first(where: { words[$0...].joined().hasPrefix(joined) }) else { return nil }
        return start == 0 ? 0 : 1
    }
    return [rank(searchKey(name), searchKey(query)), rank(searchKey(name, dropThe: false), full)].compactMap { $0 }.min()
}

enum LibraryTab: CaseIterable {
    case all, installed, runsHere, favorites, collections

    var title: String {
        switch self {
        case .all: return "All Games"
        case .installed: return "Installed"
        case .runsHere: return "Runs Here"
        case .favorites: return "Favorites"
        case .collections: return "Collections"
        }
    }

    var next: LibraryTab { Self.allCases[(Self.allCases.firstIndex(of: self)! + 1) % Self.allCases.count] }
    var previous: LibraryTab {
        Self.allCases[(Self.allCases.firstIndex(of: self)! + Self.allCases.count - 1) % Self.allCases.count]
    }
}

enum LibrarySort: CaseIterable {
    case name, recent, playtime

    var title: String {
        switch self {
        case .name: return "A–Z"
        case .recent: return "Recently played"
        case .playtime: return "Most played"
        }
    }

    var next: LibrarySort { Self.allCases[(Self.allCases.firstIndex(of: self)! + 1) % Self.allCases.count] }
}

// The library screen's games: the tab's, in the chosen order; with a query, the best matches first.
func libraryGames(_ library: Library, tab: LibraryTab, sort: LibrarySort, query: String,
                  extras: LibraryExtras = LibraryExtras()) -> [Game] {
    var pool: [Game]
    switch tab {
    case .all: pool = library.all
    case .installed: pool = library.all.filter { $0.install != .notInstalled }
    case .runsHere: pool = library.all.filter(\.canRunHere)
    case .favorites: pool = library.all.filter { extras.favorites.contains($0.id) }
    case .collections: pool = extras.opened.map { collectionGames(library, $0) } ?? []
    }
    if extras.controllerOnly { pool = pool.filter { $0.details.controller == .full } }
    let ordered: [Game]
    switch sort {
    case .name:
        ordered = pool
    case .recent:
        ordered = pool.enumerated().sorted { a, b in
            let x = a.element.lastPlayed ?? .distantPast, y = b.element.lastPlayed ?? .distantPast
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
    case .playtime:
        ordered = pool.enumerated().sorted { a, b in
            let x = a.element.playtimeMinutes, y = b.element.playtimeMinutes
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
    }
    guard !searchKey(query).isEmpty else { return ordered }
    return ordered.enumerated()
        .compactMap { offset, game in searchRank(game.name, query: query).map { (rank: $0, offset: offset, game: game) } }
        .sorted { ($0.rank, $0.offset) < ($1.rank, $1.offset) }
        .map(\.game)
}

// The controller's place in a grid of games, row by row; a move past an edge does nothing.
struct GridFocus: Equatable {
    private(set) var count: Int
    private(set) var columns: Int
    private(set) var index = 0

    init(count: Int, columns: Int) {
        self.count = max(count, 0)
        self.columns = max(columns, 1)
    }

    mutating func setCount(_ count: Int) {
        self.count = max(count, 0)
        index = min(index, max(self.count - 1, 0))
    }

    mutating func setColumns(_ columns: Int) {
        self.columns = max(columns, 1)
    }

    mutating func focus(_ index: Int) {
        guard count > 0 else { return }
        self.index = min(max(index, 0), count - 1)
    }

    mutating func move(_ direction: Direction) -> Bool {
        guard count > 0 else { return false }
        let column = index % columns
        switch direction {
        case .left:
            guard column > 0 else { return false }
            index -= 1
        case .right:
            guard column < columns - 1, index + 1 < count else { return false }
            index += 1
        case .up:
            guard index >= columns else { return false }
            index -= columns
        case .down:
            guard index - column + columns < count else { return false }
            index = min(index + columns, count - 1)
        }
        return true
    }
}

enum KeyboardKey: Equatable {
    case character(Character), space, delete
}

// The on-screen keyboard the controller types search with. Every row spans ten columns; a move up or down keeps
// the column.
struct PadKeyboard: Equatable {
    struct Slot: Equatable {
        let key: KeyboardKey
        let start: Int
        let width: Int
    }

    static let rows: [[Slot]] = {
        func letters(_ text: String) -> [Slot] {
            text.enumerated().map { Slot(key: .character($1), start: $0, width: 1) }
        }
        return [letters("1234567890"), letters("qwertyuiop"),
                letters("asdfghjkl") + [Slot(key: .delete, start: 9, width: 1)],
                letters("zxcvbnm") + [Slot(key: .space, start: 7, width: 3)]]
    }()

    private(set) var row = 1
    private(set) var column = 0

    private var slot: Int {
        Self.rows[row].firstIndex { $0.start <= column && column < $0.start + $0.width } ?? 0
    }

    var key: KeyboardKey { Self.rows[row][slot].key }

    func isFocused(row: Int, slot: Int) -> Bool { row == self.row && slot == self.slot }

    mutating func move(_ direction: Direction) -> Bool {
        let current = slot
        switch direction {
        case .left:
            guard current > 0 else { return false }
            column = Self.rows[row][current - 1].start
        case .right:
            guard current < Self.rows[row].count - 1 else { return false }
            column = Self.rows[row][current + 1].start
        case .up:
            guard row > 0 else { return false }
            row -= 1
        case .down:
            guard row < Self.rows.count - 1 else { return false }
            row += 1
        }
        return true
    }

    static func apply(_ key: KeyboardKey, to text: String) -> String {
        switch key {
        case .character(let character): return text + String(character)
        case .delete: return String(text.dropLast())
        case .space: return text.isEmpty || text.hasSuffix(" ") ? text : text + " "
        }
    }
}

enum PageZone: Equatable {
    case action, screenshots, details
}

enum PageCommand: Equatable {
    case primary, secondary, signIn, openShot(Int), none
}

// A on a game's page: Play or Install only from its action, never from a screenshot or the details. The button beside
// it (Uninstall, Cancel, Sign in) only while the page shows one.
func pageCommand(_ focus: PageFocus, notSignedIn: Bool, hasSecondary: Bool = false) -> PageCommand {
    switch focus.zone {
    case .action:
        if focus.secondary && hasSecondary { return .secondary }
        return notSignedIn ? .signIn : .primary
    case .screenshots: return .openShot(focus.shot)
    case .details: return .none
    }
}

// The controller's place on a game's page: its action, then its screenshots, then the rest.
struct PageFocus: Equatable {
    private(set) var zone = PageZone.action
    // On the button beside the main one.
    private(set) var secondary = false
    private(set) var shot = 0
    private(set) var shotCount: Int

    init(shotCount: Int) {
        self.shotCount = max(shotCount, 0)
    }

    private var zones: [PageZone] { shotCount > 0 ? [.action, .screenshots, .details] : [.action, .details] }

    mutating func setShotCount(_ count: Int) {
        shotCount = max(count, 0)
        shot = min(shot, max(shotCount - 1, 0))
        if zone == .screenshots && shotCount == 0 { zone = .details }
    }

    mutating func focusShot(_ index: Int) {
        guard shotCount > 0 else { return }
        zone = .screenshots
        shot = min(max(index, 0), shotCount - 1)
    }

    // Coming back up to the action lands on the main button.
    mutating func move(_ direction: Direction, hasSecondary: Bool = false) -> Bool {
        switch direction {
        case .up, .down:
            let zones = zones
            let next = (zones.firstIndex(of: zone) ?? 0) + (direction == .up ? -1 : 1)
            guard zones.indices.contains(next) else { return false }
            zone = zones[next]
            secondary = false
        case .left:
            if zone == .action {
                guard secondary else { return false }
                secondary = false
                return true
            }
            guard zone == .screenshots, shot > 0 else { return false }
            shot -= 1
        case .right:
            if zone == .action {
                guard hasSecondary, !secondary else { return false }
                secondary = true
                return true
            }
            guard zone == .screenshots, shot < shotCount - 1 else { return false }
            shot += 1
        }
        return true
    }
}
