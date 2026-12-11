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

// The game page's options, behind its gear: how it starts, when it starts in more than one way, and the favorites.
enum ManageItem: Equatable {
    case launchOptions, favorite
}

func manageItems(_ game: Game) -> [ManageItem] {
    (game.isInstalled && game.launches.count > 1 ? [.launchOptions] : []) + [.favorite]
}

// The buttons right of Play on a game's page, in their order: Steam's word on controllers, the game's options, and
// Uninstall or whatever stands in its place (PageSecondary).
enum PageTool: Equatable {
    case controller, manage, secondary
}

enum PageTab: CaseIterable, Equatable {
    case info, media, launch

    var title: String {
        switch self {
        case .info: return "Game Info"
        case .media: return "Media"
        case .launch: return "Launch Options"
        }
    }
}

// What a game's page holds for the controller to stand on.
struct PageItems: Equatable {
    var tools: [PageTool] = [.controller, .manage]
    var tabs: [PageTab] = [.info, .media]
    // Game Info's way to change how the game starts, before its screenshots.
    var change = false
    // Game Info's More under the summary, after the way to change how the game starts.
    var more = false
    var shots = 0
    // Launch Options' entries; the switch that keeps the choice comes after them.
    var launches = 0
    // Screenshots to a row, which the page's width sets.
    var infoColumns = 2
    var mediaColumns = 4
}

enum PageZone: Equatable {
    case actions, tabs, content
}

// What A presses on a game's page.
enum PageTarget: Equatable {
    case play, tool(PageTool), tab(PageTab), change, shot(Int), launch(Int), keep
    // Game Info's last screenshot, when Media has more: it opens Media.
    case allShots
    // The button under Game Info's summary that shows the whole text, or the summary again.
    case moreText
}

// The controller's place on a game's page: Play and the buttons beside it, then the tabs, then what the tab shows.
// Game Info lays its screenshots out two or one to a row and Media three or more, Launch Options its entries in a
// column.
struct PageFocus: Equatable {
    private func rowLength(_ tab: PageTab) -> Int { max(tab == .media ? items.mediaColumns : items.infoColumns, 1) }

    private(set) var zone = PageZone.actions
    // 0 for Play, then the tools.
    private(set) var action = 0
    private(set) var tab = PageTab.info
    private(set) var item = 0
    private(set) var items: PageItems
    // Which way the last change of tab went, for the way the next tab's content comes in.
    private(set) var tabStep = 1

    init(items: PageItems = PageItems()) {
        self.items = items
        tab = items.tabs.first ?? .info
    }

    // Game Info's items left of its screenshots: the way to change how the game starts, then More.
    private var offset: Int { tab == .info ? (items.change ? 1 : 0) + (items.more ? 1 : 0) : 0 }

    // The buttons beside Play stand over Game Info's screenshots and over Media's two right columns: what a move down
    // from them lands on, the right-hand screenshot of the first row.
    private var underTools: Int? {
        switch tab {
        case .info:
            let shots = infoShotCount(items.shots, columns: rowLength(.info))
            return shots > 0 ? offset + min(rowLength(.info) - 1, shots - 1) : nil
        case .media:
            let last = min(rowLength(.media), items.shots) - 1
            return last >= 2 ? last : nil
        case .launch: return nil
        }
    }

    private func count(_ tab: PageTab) -> Int {
        switch tab {
        case .info:
            return (items.change ? 1 : 0) + (items.more ? 1 : 0) + infoShotCount(items.shots, columns: rowLength(.info))
        case .media: return items.shots
        case .launch: return items.launches > 0 ? items.launches + 1 : 0
        }
    }

    var target: PageTarget? {
        switch zone {
        case .actions:
            if action == 0 { return .play }
            return items.tools.indices.contains(action - 1) ? .tool(items.tools[action - 1]) : nil
        case .tabs:
            return .tab(tab)
        case .content:
            switch tab {
            case .info:
                if item < offset { return items.change && item == 0 ? .change : .moreText }
                let shown = infoShotCount(items.shots, columns: rowLength(.info))
                return item - offset == shown - 1 && items.shots > shown ? .allShots : .shot(item - offset)
            case .media: return .shot(item)
            case .launch: return item < items.launches ? .launch(item) : .keep
            }
        }
    }

    // The place stays where it can as the page learns more about the game.
    mutating func update(_ items: PageItems) {
        self.items = items
        action = min(action, items.tools.count)
        if !items.tabs.contains(tab) {
            tab = items.tabs.first ?? .info
            item = 0
        }
        item = min(item, max(count(tab) - 1, 0))
        if zone == .content && count(tab) == 0 { zone = .tabs }
    }

    // Touch picks a tab; the controller stays where it is.
    mutating func show(_ tab: PageTab) {
        guard let to = items.tabs.firstIndex(of: tab), tab != self.tab else { return }
        tabStep = to > (items.tabs.firstIndex(of: self.tab) ?? 0) ? 1 : -1
        self.tab = tab
        item = 0
        if zone == .content && count(tab) == 0 { zone = .tabs }
    }

    // The screenshot the viewer shows, in the tab's own grid.
    mutating func focusShot(_ index: Int) {
        guard tab != .launch, items.shots > 0 else { return }
        zone = .content
        item = offset + min(max(index, 0), items.shots - 1)
    }

    // L1 and R1: the next tab, wherever the controller is.
    mutating func switchTab(by step: Int) -> Bool {
        guard let index = items.tabs.firstIndex(of: tab), items.tabs.indices.contains(index + step) else { return false }
        tab = items.tabs[index + step]
        tabStep = step > 0 ? 1 : -1
        item = 0
        if zone == .content && count(tab) == 0 { zone = .tabs }
        return true
    }

    mutating func move(_ direction: Direction) -> Bool {
        switch zone {
        case .actions:
            switch direction {
            case .left:
                guard action > 0 else { return false }
                action -= 1
            case .right:
                guard action < items.tools.count else { return false }
                action += 1
            case .down:
                if action > 0, let under = underTools {
                    zone = .content
                    item = under
                } else {
                    zone = .tabs
                }
            case .up:
                return false
            }
        case .tabs:
            switch direction {
            case .left, .right:
                return switchTab(by: direction == .left ? -1 : 1)
            case .up:
                // Back to Play or to the button the controller came down from.
                zone = .actions
            case .down:
                guard count(tab) > 0 else { return false }
                zone = .content
                item = 0
            }
        case .content:
            return tab == .launch ? moveInList(direction) : moveInGrid(direction)
        }
        return true
    }

    private mutating func moveInList(_ direction: Direction) -> Bool {
        switch direction {
        case .up:
            if item == 0 { zone = .tabs } else { item -= 1 }
        case .down:
            guard item < count(tab) - 1 else { return false }
            item += 1
        case .left, .right:
            return false
        }
        return true
    }

    private mutating func moveInGrid(_ direction: Direction) -> Bool {
        if item < offset {
            switch direction {
            case .up:
                if item == 0 { zone = .tabs } else { item -= 1 }
            case .down:
                guard item + 1 < offset else { return false }
                item += 1
            case .right:
                guard items.shots > 0 else { return false }
                item = offset
            case .left: return false
            }
            return true
        }
        let columns = rowLength(tab), shot = item - offset
        let column = shot % columns, row = shot / columns
        switch direction {
        case .left:
            if column > 0 {
                item -= 1
            } else if offset > 0 {
                item = offset - 1
            } else {
                return false
            }
        case .right:
            guard column < columns - 1, shot + 1 < items.shots else { return false }
            item += 1
        case .up:
            if row > 0 {
                item -= columns
            } else if !items.tools.isEmpty && (tab == .info || column >= 2) {
                zone = .actions
                action = max(action, 1)
            } else {
                zone = .tabs
            }
        case .down:
            if shot + columns < items.shots {
                item += columns
            } else if (row + 1) * columns < items.shots {
                item = offset + items.shots - 1
            } else {
                return false
            }
        }
        return true
    }
}
