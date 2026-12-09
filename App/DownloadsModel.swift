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

// The download speed limit's shortcuts, in bytes a second; 0 is none. Any other limit is typed under Custom.
let downloadLimits: [UInt64] = [0, 1, 2, 5, 10].map { $0 * 1_000_000 }

// The lowest limit kept. A request is paid for in one go, up to a whole chunk of 1 MiB once decompressed, so at this
// limit the next one waits 2.1 s at most: the bar still moves every two seconds, and the speed shown, measured over
// five seconds, never sags. The wait comes before a request starts, so the store's stall checks and timeouts never see
// it. Two downloads at once, a game and Steam's runtime, share it and step every four seconds each.
let downloadLimitFloor: UInt64 = 500_000
// The highest that can be typed: three digits before the point.
let downloadLimitCeiling: UInt64 = 999_900_000

// A limit as it is shown, to the tenth it was typed to: in MB/s, or in KB/s under 1 MB/s.
func downloadLimitTitle(_ bytesPerSecond: UInt64) -> String {
    guard bytesPerSecond > 0 else { return "No limit" }
    guard bytesPerSecond >= 1_000_000 else { return formatRate(bytesPerSecond: Double(bytesPerSecond)) }
    let (whole, rest) = bytesPerSecond.quotientAndRemainder(dividingBy: 1_000_000)
    if rest == 0 { return "\(whole) MB/s" }
    guard rest % 100_000 == 0 else { return formatRate(bytesPerSecond: Double(bytesPerSecond)) }
    return "\(whole).\(rest / 100_000) MB/s"
}

// Options' line for the limit, with the one set.
func speedLimitLine(_ bytesPerSecond: UInt64) -> String {
    "\(DownloadOption.limit.title) · \(downloadLimitTitle(bytesPerSecond))"
}

// The shortcut a kept limit is, if it is one.
func downloadLimitStep(_ bytesPerSecond: UInt64) -> Int? {
    downloadLimits.firstIndex(of: bytesPerSecond)
}

// The limit's question: the shortcuts, then Custom, which takes any limit on a keypad. The limit set is marked and the
// controller starts on it; a limit that is no shortcut is Custom's, with its value.
func downloadLimitPrompt(_ current: UInt64, choose: @escaping (UInt64) -> Void,
                         custom: @escaping () -> Void) -> Prompt {
    let step = downloadLimitStep(current)
    let mark = { (on: Bool) in on ? "checkmark.circle.fill" : "circle" }
    let shortcuts = downloadLimits.indices.map { at in
        PromptChoice(title: downloadLimitTitle(downloadLimits[at]), role: .normal, symbol: mark(at == step)) {
            choose(downloadLimits[at])
        }
    }
    let customTitle = step == nil ? "Custom · \(downloadLimitTitle(current))" : "Custom"
    return Prompt(title: DownloadOption.limit.title, message: "All downloads share it, and it applies at once.",
                  choices: shortcuts + [PromptChoice(title: customTitle, role: .normal, symbol: mark(step == nil),
                                                     run: custom),
                                        PromptChoice(title: "Close", role: .cancel, run: {})],
                  eyebrow: "Downloads", layout: .list, focus: step ?? downloadLimits.count)
}

// The limit a typed value sets, in MB/s to a tenth, raised to the floor; nil while nothing or zero is typed, since No
// limit is in the list.
func downloadLimit(typed entry: NumberEntry) -> UInt64? {
    guard entry.isPositive, let bytes = entry.value(times: 1_000_000) else { return nil }
    return min(max(bytes, downloadLimitFloor), downloadLimitCeiling)
}

// What the keypad shows before anything is typed: the limit set, in the MB/s it is typed in.
func downloadLimitPlaceholder(_ bytesPerSecond: UInt64) -> String {
    guard bytesPerSecond > 0 else { return "No limit" }
    let (whole, rest) = bytesPerSecond.quotientAndRemainder(dividingBy: 1_000_000)
    let tenths = (rest + 50_000) / 100_000
    return tenths == 0 ? "\(whole) MB/s" : tenths == 10 ? "\(whole + 1) MB/s" : "\(whole).\(tenths) MB/s"
}

// Custom's question: a limit in MB/s typed on the question's keypad, one decimal at most. Set waits for a number other
// than zero, and a limit under the floor is raised to it.
func customLimitPrompt(_ current: UInt64, set: @escaping (UInt64) -> Void) -> Prompt {
    let number = PromptNumber(NumberEntry(whole: 3, decimals: 1), placeholder: downloadLimitPlaceholder(current),
                              unit: "MB/s")
    let range = "From \(downloadLimitTitle(downloadLimitFloor)) to \(downloadLimitTitle(downloadLimitCeiling))."
    return Prompt(title: DownloadOption.limit.title,
                  message: "\(range) All downloads share it, and it applies at once.",
                  choices: [PromptChoice(title: "Cancel", role: .cancel, run: {}),
                            PromptChoice(title: "Set", role: .normal) {
                                if let limit = downloadLimit(typed: number.entry) { set(limit) }
                            }],
                  eyebrow: "Downloads", layout: .number, number: number)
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
