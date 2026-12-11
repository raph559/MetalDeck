import Foundation

// Downloads' column: every download, or one kind.
enum DownloadsFilter: Int, CaseIterable, Equatable {
    case all, downloading, paused, installed

    var title: String {
        switch self {
        case .all: return "All Downloads"
        case .downloading: return "Downloading"
        case .paused: return "Paused"
        case .installed: return "Completed"
        }
    }

    var symbol: String {
        switch self {
        case .all: return "tray.full.fill"
        case .downloading: return "arrow.down.circle.fill"
        case .paused: return "pause.circle.fill"
        case .installed: return "checkmark.circle.fill"
        }
    }

    func shows(_ group: DownloadGroup) -> Bool {
        switch self {
        case .all: return true
        case .downloading: return group == .downloading
        case .paused: return group == .paused
        case .installed: return group == .installed
        }
    }
}

enum DownloadGroup: Equatable {
    case downloading, paused, installed

    var title: String {
        switch self {
        case .downloading: return "Downloading"
        case .paused: return "Paused"
        case .installed: return "Completed"
        }
    }
}

extension DownloadEntry {
    // X on the entry: a game's download stops where it is and waits under Paused. Steam's runtime has no paused state
    // and isn't started again this launch, so stopping it is cancelling it.
    var action: (title: String, symbol: String) {
        switch status {
        case .active: return queued ? ("Cancel", "xmark") : hasPage ? ("Pause", "pause.fill") : ("Cancel", "xmark")
        case .paused: return ("Resume", "arrow.down")
        case .installed: return ("Play", "play.fill")
        }
    }

    // Steam's runtimes are not games of the library: they have no page.
    var hasPage: Bool { !isSteamRuntime(game.id) }

    // An update waiting its turn: X takes it out of the queue.
    var queued: Bool {
        if case .active(let download) = status { return download.phase == queuedPhase }
        return false
    }

    // A download a running game holds: it goes on by itself when the game ends.
    var waiting: Bool {
        if case .active(let download) = status { return download.phase == waitingPhase }
        return false
    }

    // A game's download, running or paused, can be cancelled: it stops and what it wrote is removed. The runtime's X
    // already cancels it, and an update only stops: the game it updates stays.
    var cancellable: Bool {
        guard hasPage, !update else { return false }
        switch status {
        case .active, .paused: return true
        case .installed: return false
        }
    }

    var group: DownloadGroup {
        switch status {
        case .active: return .downloading
        case .paused: return .paused
        case .installed: return .installed
        }
    }
}

func downloadCount(_ entries: [DownloadEntry], _ filter: DownloadsFilter) -> Int {
    entries.lazy.filter { filter.shows($0.group) }.count
}

// The filter's entries by group, in the order downloadEntries gives them.
func downloadSections(_ entries: [DownloadEntry], _ filter: DownloadsFilter)
    -> [(group: DownloadGroup, entries: [DownloadEntry])] {
    [DownloadGroup.downloading, .paused, .installed].compactMap { group in
        guard filter.shows(group) else { return nil }
        let members = entries.filter { $0.group == group }
        return members.isEmpty ? nil : (group, members)
    }
}

// Where the controller is on Downloads: the column or the list. Which entry of the list it is on is HomeState's
// downloadsFocus, kept by id while entries come and go.
// A download's buttons the controller can stand on, as on its card: what it does (Pause, Resume, ...), then Cancel.
enum DownloadPill: Equatable {
    case action, cancel
}

struct DownloadsPlace: Equatable {
    private(set) var filter = DownloadsFilter.all
    private(set) var inColumn = false
    // On the focused download's buttons rather than on its card.
    private(set) var pill: DownloadPill?
    // On the speed limit beside the graph, over the list: its switch or its value.
    private(set) var limit: LimitStop?
    // The value typed with the controller, while it is.
    var wheels: LimitWheels?
    // Which way the last change of filter went, for the list's transition.
    private(set) var move = ShelfMove.down

    mutating func show(_ next: DownloadsFilter) {
        guard next != filter else { return }
        move = next.rawValue > filter.rawValue ? .down : .up
        filter = next
    }

    @discardableResult
    mutating func moveInColumn(by step: Int) -> Bool {
        guard let next = DownloadsFilter(rawValue: filter.rawValue + step) else { return false }
        show(next)
        return true
    }

    mutating func cycle(by step: Int) {
        let all = DownloadsFilter.allCases
        show(all[((filter.rawValue + step) % all.count + all.count) % all.count])
    }

    mutating func toColumn() {
        inColumn = true
        limit = nil
        pill = nil
    }

    mutating func leavePill() {
        pill = nil
    }

    // Right from a download goes onto its buttons in their order, left back to the card; a button it lacks is passed
    // over. False where there is nothing further that way.
    @discardableResult
    mutating func movePill(_ direction: Direction, canAct: Bool, cancellable: Bool) -> Bool {
        let order: [DownloadPill] = (canAct ? [.action] : []) + (cancellable ? [.cancel] : [])
        let index = pill.flatMap { order.firstIndex(of: $0) }
        switch direction {
        case .right:
            let next = index.map { $0 + 1 } ?? 0
            guard next < order.count else { return false }
            pill = order[next]
        case .left:
            guard let index else {
                guard pill != nil else { return false }
                pill = nil
                return true
            }
            pill = index > 0 ? order[index - 1] : nil
        case .up, .down:
            return false
        }
        return true
    }

    // Into the list, when it has anything.
    @discardableResult
    mutating func enter(count: Int) -> Bool {
        guard count > 0 else { return false }
        inColumn = false
        limit = nil
        pill = nil
        return true
    }

    mutating func toLimit() {
        inColumn = false
        limit = .toggle
        pill = nil
    }

    // On the limit, right goes from the switch to the value while it shows, left back and on to the column, and down
    // into the list when it has anything.
    @discardableResult
    mutating func moveOnLimit(_ direction: Direction, valueShown: Bool, listed: Int) -> Bool {
        guard let stop = limit else { return false }
        switch (stop, direction) {
        case (.toggle, .right) where valueShown: limit = .value
        case (.value, .left): limit = .toggle
        case (.toggle, .left): toColumn()
        case (_, .down) where listed > 0: limit = nil
        default: return false
        }
        return true
    }

    // Back on the switch, as the value goes when the limit is turned off.
    mutating func toSwitch() {
        if limit == .value { limit = .toggle }
    }

    // An empty list leaves the controller in the column, unless it is on the limit.
    mutating func fit(count: Int) {
        if count == 0 && limit == nil { inColumn = true }
    }
}

// What an entry's card says: its state, what is done, and how fast it goes.
struct DownloadLines: Equatable {
    let state: String
    let done: String
    let pace: String
}

func downloadLines(_ entry: DownloadEntry, rate: Double?, unit: SpeedUnit = .megabytes) -> DownloadLines {
    func part(_ done: Int64, of total: Int64) -> String {
        let percent = Int((Double(min(done, total)) / Double(total) * 100).rounded(.down))
        return "\(percent)% · \(formatSize(bytes: min(done, total))) of \(formatSize(bytes: total))"
    }
    switch entry.status {
    case .active(let download):
        switch download.phase {
        case "preparing":
            return DownloadLines(state: "Preparing", done: "Connecting to Steam's servers", pace: "")
        case resumingPhase:
            let state = entry.update ? "Resuming update" : "Resuming download"
            return DownloadLines(state: state, done: download.total > 0 ? part(download.done, of: download.total) : "",
                                 pace: state)
        case "registering":
            return DownloadLines(state: "Finishing", done: "Adding the game to the library", pace: "")
        case queuedPhase:
            return DownloadLines(state: "Queued", done: "Waiting its turn", pace: "")
        case waitingPhase:
            let held = "Paused while playing"
            return DownloadLines(state: held, done: download.total > 0 ? part(download.done, of: download.total) : "",
                                 pace: held)
        default:
            let state = download.phase == "shared" ? "Shared files" : entry.update ? "Updating" : "Downloading"
            guard download.total > 0 else { return DownloadLines(state: state, done: "Working out the size", pace: "") }
            var pace = ""
            if let rate {
                pace = formatSpeed(rate, unit: unit)
                if let left = remainingSeconds(done: download.done, total: download.total, bytesPerSecond: rate) {
                    pace += " · " + formatRemaining(seconds: left)
                }
            }
            return DownloadLines(state: state, done: part(download.done, of: download.total), pace: pace)
        }
    case .paused(let done, let total):
        return DownloadLines(state: entry.update ? "Update paused" : "Paused",
                             done: done > 0 && total > 0 ? part(done, of: total) : entry.update ? "Not finished" : "Partly downloaded",
                             pace: "")
    case .installed:
        let state = entry.update ? "Updated" : "Installed"
        if case .installed(_, let bytes) = entry.game.install, bytes > 0 {
            return DownloadLines(state: state, done: formatSize(bytes: bytes), pace: "")
        }
        return DownloadLines(state: state, done: "Ready to play", pace: "")
    }
}

// The phase Stores reports while a game runs: the download waits for it to end, as Steam's do.
let waitingPhase = "waiting"

// Stop is the runtime's cancel, which only stops it; Cancel stops a game's download and removes what it wrote.
enum DownloadOption: Equatable {
    case pause, stop, resume, cancel, play, page

    var title: String {
        switch self {
        case .pause: return "Pause"
        case .stop, .cancel: return "Cancel download"
        case .resume: return "Resume"
        case .play: return "Play"
        case .page: return "Game page"
        }
    }

    var symbol: String {
        switch self {
        case .pause: return "pause.fill"
        case .stop, .cancel: return "xmark"
        case .resume: return "arrow.down"
        case .play: return "play.fill"
        case .page: return "info.circle"
        }
    }
}

// Options' answers for an entry: what X does when it can, cancelling a game's download, and the game's page.
func downloadOptions(_ entry: DownloadEntry, canAct: Bool) -> [DownloadOption] {
    guard entry.hasPage else { return entry.group == .downloading ? [.stop] : [] }
    // An update stops and resumes; it has no Cancel, which would remove the game it updates.
    switch entry.status {
    case .active: return entry.queued ? [.stop, .page] : [.pause] + (entry.update ? [] : [.cancel]) + [.page]
    case .paused: return (canAct ? [.resume] : []) + (entry.update ? [] : [.cancel]) + [.page]
    case .installed: return (canAct ? [.play] : []) + [.page]
    }
}

// Cancel's question. Keep download is the answer the controller starts on.
func cancelDownloadPrompt(_ entry: DownloadEntry, cancel: @escaping () -> Void) -> Prompt {
    let name = entry.game.name
    let written = entry.progress.map { "The \(formatSize(bytes: $0.done)) already downloaded" }
        ?? "What it has downloaded"
    return Prompt(title: name, message: "\(written) will be removed from this device.",
                  choices: [PromptChoice(title: "Keep download", role: .cancel, run: {}),
                            PromptChoice(title: "Cancel download", role: .destructive, run: cancel)],
                  question: "Are you sure you want to cancel the download of \(name)?", eyebrow: "Cancel download",
                  layout: .row, game: entry.game)
}
