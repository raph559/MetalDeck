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

    // Steam's runtime is not a game of the library: it has no page.
    var hasPage: Bool { game.id != steamRuntimeAppID }

    // An update waiting its turn: X takes it out of the queue.
    var queued: Bool {
        if case .active(let download) = status { return download.phase == queuedPhase }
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
struct DownloadsPlace: Equatable {
    private(set) var filter = DownloadsFilter.all
    private(set) var inColumn = false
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
    }

    // Into the list, when it has anything.
    @discardableResult
    mutating func enter(count: Int) -> Bool {
        guard count > 0 else { return false }
        inColumn = false
        return true
    }

    // An empty list leaves the controller in the column.
    mutating func fit(count: Int) {
        if count == 0 { inColumn = true }
    }
}

// What an entry's card says: its state, what is done, and how fast it goes.
struct DownloadLines: Equatable {
    let state: String
    let done: String
    let pace: String
}

func downloadLines(_ entry: DownloadEntry, rate: Double?) -> DownloadLines {
    func part(_ done: Int64, of total: Int64) -> String {
        let percent = Int((Double(min(done, total)) / Double(total) * 100).rounded(.down))
        return "\(percent)% · \(formatSize(bytes: min(done, total))) of \(formatSize(bytes: total))"
    }
    switch entry.status {
    case .active(let download):
        switch download.phase {
        case "preparing":
            return DownloadLines(state: "Preparing", done: "Connecting to Steam's servers", pace: "")
        case "registering":
            return DownloadLines(state: "Finishing", done: "Adding the game to the library", pace: "")
        case queuedPhase:
            return DownloadLines(state: "Queued", done: "Waiting its turn", pace: "")
        default:
            let state = download.phase == "shared" ? "Shared files" : entry.update ? "Updating" : "Downloading"
            guard download.total > 0 else { return DownloadLines(state: state, done: "Working out the size", pace: "") }
            var pace = ""
            if let rate {
                pace = formatRate(bytesPerSecond: rate)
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

// Stop is the runtime's cancel, which only stops it; Cancel stops a game's download and removes what it wrote.
enum DownloadOption: Equatable {
    case pause, stop, resume, cancel, limit, play, page

    var title: String {
        switch self {
        case .pause: return "Pause"
        case .stop, .cancel: return "Cancel download"
        case .resume: return "Resume"
        case .limit: return "Speed limit"
        case .play: return "Play"
        case .page: return "Game page"
        }
    }

    var symbol: String {
        switch self {
        case .pause: return "pause.fill"
        case .stop, .cancel: return "xmark"
        case .resume: return "arrow.down"
        case .limit: return "speedometer"
        case .play: return "play.fill"
        case .page: return "info.circle"
        }
    }
}

// Options' answers for an entry: what X does when it can, cancelling a game's download, the speed limit downloads
// share, and the game's page.
func downloadOptions(_ entry: DownloadEntry, canAct: Bool) -> [DownloadOption] {
    guard entry.hasPage else { return entry.group == .downloading ? [.stop, .limit] : [] }
    // An update stops and resumes; it has no Cancel, which would remove the game it updates.
    switch entry.status {
    case .active:
        return entry.queued ? [.stop, .limit, .page] : [.pause] + (entry.update ? [] : [.cancel]) + [.limit, .page]
    case .paused: return (canAct ? [.resume] : []) + (entry.update ? [] : [.cancel]) + [.limit, .page]
    case .installed: return (canAct ? [.play] : []) + [.page]
    }
}

// The download speed limits, in bytes a second; 0 is none. Seven answers fit in a question, Close included.
let downloadLimits: [UInt64] = [0, 1, 2, 5, 10, 20].map { $0 * 1_000_000 }

func downloadLimitTitle(_ bytesPerSecond: UInt64) -> String {
    guard bytesPerSecond > 0 else { return "No limit" }
    if bytesPerSecond % 1_000_000 == 0 { return "\(bytesPerSecond / 1_000_000) MB/s" }
    return formatRate(bytesPerSecond: Double(bytesPerSecond))
}

// Options' line for the limit, with the one set.
func speedLimitLine(_ bytesPerSecond: UInt64) -> String {
    "\(DownloadOption.limit.title) · \(downloadLimitTitle(bytesPerSecond))"
}

// The step a kept limit stands on: its own, or the nearest limit if the steps have changed since.
func downloadLimitIndex(_ bytesPerSecond: UInt64) -> Int {
    guard bytesPerSecond > 0 else { return 0 }
    let distance = { (index: Int) in downloadLimits[index].distance(to: bytesPerSecond).magnitude }
    return downloadLimits.indices.dropFirst().min { distance($0) < distance($1) } ?? 0
}

// The limit's question: each limit, the one set marked and the controller on it.
func downloadLimitPrompt(_ current: UInt64, choose: @escaping (UInt64) -> Void) -> Prompt {
    let index = downloadLimitIndex(current)
    let choices = downloadLimits.indices.map { at in
        PromptChoice(title: downloadLimitTitle(downloadLimits[at]), role: .normal,
                     symbol: at == index ? "checkmark.circle.fill" : "circle") { choose(downloadLimits[at]) }
    }
    return Prompt(title: DownloadOption.limit.title, message: "All downloads share it, and it applies at once.",
                  choices: choices + [PromptChoice(title: "Close", role: .cancel, run: {})], eyebrow: "Downloads",
                  layout: .list, focus: index)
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
