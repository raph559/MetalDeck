import Foundation

// CHANGELOG.md and WhatsNew.md travel in the app, so the sheet says what the GitHub page says.
struct ReleaseNote: Equatable {
    struct Line: Equatable {
        let lead: String?
        let text: String
        let details: [String]
    }

    struct Section: Equatable {
        let title: String
        let lines: [Line]
    }

    let version: String
    let sections: [Section]

    var changes: Int { sections.reduce(0) { $0 + $1.lines.count } }
}

struct Highlight: Equatable {
    let symbol: String
    let title: String
    let line: String
}

// `## 1.1.0`, its summary, `### Heading`, then `- **Lead**: text` bullets with `  - ` details under them.
func parseChangelog(_ text: String) -> [ReleaseNote] {
    var notes: [ReleaseNote] = []
    var version: String?
    var sections: [ReleaseNote.Section] = []
    var title: String?
    var lines: [ReleaseNote.Line] = []

    func closeSection() {
        if let title, !lines.isEmpty { sections.append(.init(title: title, lines: lines)) }
        title = nil
        lines = []
    }
    func closeRelease() {
        closeSection()
        if let version, !sections.isEmpty { notes.append(ReleaseNote(version: version, sections: sections)) }
        version = nil
        sections = []
    }

    for raw in text.components(separatedBy: .newlines) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if raw.hasPrefix("## ") {
            closeRelease()
            version = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
        } else if raw.hasPrefix("### ") {
            closeSection()
            title = line.dropFirst(4).trimmingCharacters(in: .whitespaces)
        } else if title != nil, line.hasPrefix("- ") {
            let item = String(line.dropFirst(2))
            if raw.hasPrefix("- ") {
                let (lead, rest) = splitLead(item)
                lines.append(.init(lead: lead, text: rest, details: []))
            } else if let last = lines.popLast() {
                lines.append(.init(lead: last.lead, text: last.text, details: last.details + [item]))
            }
        }
    }
    closeRelease()
    return notes
}

// `**Lead**: text` or `**Lead:** text`; a bullet without one keeps its whole text.
func splitLead(_ item: String) -> (String?, String) {
    guard item.hasPrefix("**"), let close = item.range(of: "**", range: item.index(item.startIndex, offsetBy: 2)..<item.endIndex)
    else { return (nil, item) }
    var lead = String(item[item.index(item.startIndex, offsetBy: 2)..<close.lowerBound])
    var rest = item[close.upperBound...].drop { $0 == " " }
    if rest.hasPrefix(":") { rest = rest.dropFirst().drop { $0 == " " } }
    if lead.hasSuffix(":") { lead.removeLast() }
    guard !lead.isEmpty, !rest.isEmpty else { return (nil, item) }
    return (lead, String(rest))
}

// `## 1.1.0`, then `- symbol | Title | One line.` items.
func parseHighlights(_ text: String) -> [String: [Highlight]] {
    var result: [String: [Highlight]] = [:]
    var version: String?
    for raw in text.components(separatedBy: .newlines) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("## ") {
            version = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
        } else if let version, line.hasPrefix("- ") {
            let parts = line.dropFirst(2).components(separatedBy: " | ").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty }) else { continue }
            result[version, default: []].append(Highlight(symbol: parts[0], title: parts[1], line: parts[2]))
        }
    }
    return result
}

// 1.1.0 is MetalDeck 1.1; 1.1.2 stays whole.
func releaseName(_ version: String) -> String {
    version.hasSuffix(".0") && version.split(separator: ".").count == 3 ? String(version.dropLast(2)) : version
}

func versionOrder(_ a: String, _ b: String) -> ComparisonResult {
    let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
    for index in 0..<max(x.count, y.count) {
        let l = index < x.count ? x[index] : 0, r = index < y.count ? y[index] : 0
        if l != r { return l < r ? .orderedAscending : .orderedDescending }
    }
    return .orderedSame
}

enum WhatsNewOffer: Equatable {
    case none
    // Remember this version without showing anything: a first install has nothing new to tell.
    case record
    case show
}

// Once per version that has highlights, after an update, never on the first launch nor after going back a version.
func whatsNewOffer(current: String, seen: String?, launchedBefore: Bool, hasHighlights: Bool) -> WhatsNewOffer {
    guard hasHighlights else { return .none }
    guard let seen else { return launchedBefore ? .show : .record }
    return versionOrder(current, seen) == .orderedDescending ? .show : .none
}

struct WhatsNewState: Equatable {
    enum Page: Equatable {
        case highlights, notes
    }

    var page: Page
    // On the highlights: 0 Continue, 1 Full release notes.
    var focus = 0
    // The release the notes show, newest first.
    var release = 0
    // The first line in view, for the controller's scrolling.
    var line = 0
    // Opened on the notes, with no highlights before them: B closes.
    var notesOnly = false
    // The highlight the controller is on, once it went into a list too tall for the sheet.
    var item: Int?
    // What the sheet's layout leaves the controller: a list taller than its room, stacked over the buttons or beside.
    var listScrolls = false
    var stacked = false
}

struct WhatsNewContent {
    let notes: [ReleaseNote]
    let highlights: [String: [Highlight]]

    static let bundled = WhatsNewContent(notes: read("CHANGELOG").map(parseChangelog) ?? [],
                                         highlights: read("WhatsNew").map(parseHighlights) ?? [:])

    private static func read(_ name: String) -> String? {
        Bundle.main.url(forResource: name, withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
    var currentHighlights: [Highlight] { highlights[current] ?? [] }

    // The rows the notes scroll through: each section's title, then its lines.
    func rows(_ release: Int) -> Int {
        guard notes.indices.contains(release) else { return 0 }
        return notes[release].sections.reduce(0) { $0 + 1 + $1.lines.count }
    }
}
