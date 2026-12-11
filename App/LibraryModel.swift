import Foundation

// A collection the account made on Steam, with the apps put in it.
struct SteamCollection: Equatable, Identifiable {
    let id: String
    let name: String
    let apps: [UInt32]
}

// What the library holds besides the games: the favorites kept on this device, Steam's collections and the filter.
struct LibraryExtras: Equatable {
    var favorites: Set<UInt32> = []
    // nil until Steam has given them.
    var collections: [SteamCollection]?
    var collectionsFailed = false
    var openCollection: String?
    var controllerOnly = false

    var opened: SteamCollection? { openCollection.flatMap { id in collections?.first { $0.id == id } } }

    func listsCollections(_ tab: LibraryTab) -> Bool { tab == .collections && opened == nil }

    func shownCollections(query: String) -> [SteamCollection] {
        (collections ?? []).filter { searchRank($0.name, query: query) != nil }
    }

    mutating func toggleFavorite(_ appid: UInt32) {
        if favorites.remove(appid) == nil { favorites.insert(appid) }
    }
}

// How the games on screen give way to others: a tab lower or higher in the column, into a collection or back out.
enum ShelfMove: Equatable {
    case down, up, into, out

    init(from old: LibraryTab, to new: LibraryTab) {
        let order = LibraryTab.allCases
        self = (order.firstIndex(of: new) ?? 0) >= (order.firstIndex(of: old) ?? 0) ? .down : .up
    }
}

// Where the cover at `index` stands in a grid of `columns`, from the grid's top left corner; `pitch` is from one cover
// to the next, across and down.
func gridOrigin(_ index: Int, columns: Int, pitch: CGSize) -> CGPoint {
    let columns = max(columns, 1)
    return CGPoint(x: CGFloat(index % columns) * pitch.width, y: CGFloat(index / columns) * pitch.height)
}

func collectionGames(_ library: Library, _ collection: SteamCollection) -> [Game] {
    let apps = Set(collection.apps)
    return library.all.filter { apps.contains($0.id) }
}

// The space the games take, and what the device has free for more; nil when iOS doesn't say.
struct LibraryStorage: Equatable {
    var games: Int64 = 0
    var free: Int64?

    // All the games can have: what they hold already and what is free.
    var total: Int64? { free.map { games + $0 } }
    var fraction: Double? { total.flatMap { $0 > 0 ? Double(games) / Double($0) : nil } }
}

// The space the games take: an installed game's size, and what a download has written so far, a running one by its
// progress and a paused one by what its manifest kept. A game the library reads as installed counts once, though its
// download is still listed while the library catches up. Steam's runtime is not one of the library's games.
func gamesBytes(_ library: Library, downloads: [UInt32: StoreDownload]) -> Int64 {
    library.games.values.reduce(Int64(0)) { sum, game in
        switch game.install {
        case .installed(_, let bytes): return sum + max(bytes, 0)
        // An update runs over the files the game has: they stay counted whatever the update has written.
        case .downloading(let done, _):
            return sum + max(downloads[game.id]?.done ?? done, game.updating ? game.installedBytes : 0, 0)
        case .notInstalled: return sum + max(downloads[game.id]?.done ?? 0, 0)
        }
    }
}

// What iOS said was free, and what the games took then.
struct SpaceReading: Equatable {
    let free: Int64
    let games: Int64
}

// Between two of iOS's readings, what the games wrote since the last one is no longer free, and what was removed is
// free again: the total the games can have stays as it was.
func gamesStorage(games: Int64, reading: SpaceReading?) -> LibraryStorage {
    LibraryStorage(games: games, free: reading.map { max($0.free - (games - $0.games), 0) })
}

func storageLine(_ storage: LibraryStorage, installed: Int) -> String {
    let games = formatSize(bytes: storage.games)
    let size = storage.total.map { "\(games) / \(formatSize(bytes: $0))" } ?? games
    return "\(size)  •  \(installed) Installed"
}

// The left column's places, top to bottom.
enum LibrarySidebarItem: Equatable {
    case tab(LibraryTab), settings

    static let all = LibraryTab.allCases.map(LibrarySidebarItem.tab) + [.settings]

    func moved(by step: Int) -> LibrarySidebarItem {
        let index = Self.all.firstIndex(of: self) ?? 0
        return Self.all[min(max(index + step, 0), Self.all.count - 1)]
    }
}

// Filter's question: the order, and the controller box that applies with whichever answer closes it.
func libraryFilterPrompt(sort: LibrarySort, controllerOnly: Bool,
                         apply: @escaping (LibrarySort, Bool) -> Void) -> Prompt {
    let flag = PromptFlag("Full controller support only", on: controllerOnly)
    let orders = LibrarySort.allCases.map { order in
        PromptChoice(title: order.title, role: .normal, symbol: order == sort ? "checkmark" : "arrow.up.arrow.down") {
            apply(order, flag.on)
        }
    }
    let done = PromptChoice(title: "Done", role: .cancel) { apply(sort, flag.on) }
    return Prompt(title: "Sort & filter", message: "", choices: orders + [done], eyebrow: "Library", layout: .list,
                  symbol: "line.3.horizontal.decrease", flag: flag, focus: LibrarySort.allCases.firstIndex(of: sort) ?? 0)
}

enum LibraryOption: Equatable {
    case primary, page, favorite, secondary
}

// Options' question for a game: `primary` and `secondary` are what its page's two buttons would do now.
func libraryOptionsPrompt(_ game: Game, primary: (title: String, symbol: String)?, favorite: Bool,
                          secondary: (title: String, symbol: String)?,
                          run: @escaping (LibraryOption) -> Void) -> Prompt {
    var entries: [(option: LibraryOption, title: String, symbol: String)] = []
    if let primary { entries.append((.primary, primary.title, primary.symbol)) }
    entries.append((.page, "Game page", "info.circle"))
    entries.append(favorite ? (.favorite, "Remove from Favorites", "star.slash")
        : (.favorite, "Add to Favorites", "star"))
    if let secondary { entries.append((.secondary, secondary.title, secondary.symbol)) }
    let choices = entries.map { entry in
        PromptChoice(title: entry.title, role: .normal, symbol: entry.symbol) { run(entry.option) }
    }
    let close = PromptChoice(title: "Close", role: .cancel, run: {})
    return Prompt(title: game.name, message: "", choices: choices + [close], eyebrow: "Options", layout: .list,
                  game: game)
}

// While Steam's library is on its way every tab says so, except the list of collections, which says it on its own.
func libraryEmptyText(_ tab: LibraryTab, extras: LibraryExtras, query: String, store: StoreState,
                      list: SteamListState, loading: Bool) -> String {
    let place = tab == .collections ? extras.opened?.name ?? tab.title : tab.title
    let signedIn = store.isSignedIn
    if loading && !extras.listsCollections(tab) { return steamLibraryLoadingText }
    if !query.trimmingCharacters(in: .whitespaces).isEmpty {
        return "No game in \(place) matches \u{201C}\(query)\u{201D}."
    }
    if extras.listsCollections(tab) {
        if extras.collections != nil { return "No collections on Steam yet." }
        if !signedIn { return "Sign in to Steam to see your collections." }
        return extras.collectionsFailed ? "Steam did not give your collections." : "Reading your collections from Steam…"
    }
    if extras.controllerOnly { return "No game in \(place) has full controller support." }
    switch tab {
    case .all: return steamLibraryEmptyText(store: store, list: list)
    case .installed: return "No game is installed yet. Install one from Runs Here."
    case .runsHere: return "None of your games has a Linux build yet."
    case .favorites: return "No favorites yet. Add one from a game's Options."
    case .collections: return "No game of yours is in \(place)."
    }
}
