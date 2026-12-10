import Foundation

// A quick check in Settings' Diagnostics. Each runs where it stands: none leaves Settings or starts a session on the
// screen.
enum DiagnosticCheck: String, CaseIterable, Equatable {
    case jit, fex, vulkan, opengl, runtime, steam, cdn

    var title: String {
        switch self {
        case .jit: return "JIT"
        case .fex: return "FEX"
        case .vulkan: return "Vulkan"
        case .opengl: return "OpenGL"
        case .runtime: return "Steam runtime"
        case .steam: return "Steam"
        case .cdn: return "Steam CDN"
        }
    }

    var symbol: String {
        switch self {
        case .jit: return "bolt.fill"
        case .fex: return "arrow.triangle.2.circlepath"
        case .vulkan: return "square.stack.3d.up.fill"
        case .opengl: return "cube.fill"
        case .runtime: return "shippingbox.fill"
        case .steam: return "person.crop.circle.badge.checkmark"
        case .cdn: return "network"
        }
    }

    // What it looks at, under its title until it has run.
    var purpose: String {
        switch self {
        case .jit: return "The code memory games run in"
        case .fex: return "An x86-64 program run through FEX, as PC games are"
        case .vulkan: return "The GPU and driver games' Vulkan is given"
        case .opengl: return "OpenGL through Zink, for games that draw with it"
        case .runtime: return "The Linux runtime Steam's games need"
        case .steam: return "MetalDeck's session with Steam"
        case .cdn: return "How fast one of Steam's download servers answers"
        }
    }

    // The checks that run a program in the guest, which the engine runs one after another.
    var runsInGuest: Bool { self == .fex || self == .vulkan || self == .opengl }
}

// What a check found: it works; it cannot tell yet, for a step the user has not taken (signing in, installing a first
// Linux game), which is no fault; or something is broken.
enum CheckOutcome: Equatable {
    case passed(String)
    case notReady(String)
    case failed(String)
}

// Where a check is: not run yet, running, or done with what it found, and how long it took when it found it running.
enum CheckState: Equatable {
    case notRun
    case running
    case passed(String, TimeInterval)
    case notReady(String)
    case failed(String, TimeInterval)

    init(_ outcome: CheckOutcome, seconds: TimeInterval) {
        switch outcome {
        case .passed(let detail): self = .passed(detail, seconds)
        case .notReady(let detail): self = .notReady(detail)
        case .failed(let detail): self = .failed(detail, seconds)
        }
    }

    var detail: String? {
        switch self {
        case .passed(let detail, _), .notReady(let detail), .failed(let detail, _): return detail
        case .notRun, .running: return nil
        }
    }

    // A step not taken, which shows in grey rather than as a fault.
    var isNotReady: Bool {
        if case .notReady = self { return true }
        return false
    }
}

// A check's time: milliseconds under a second, then seconds to the tenth.
func checkTime(_ seconds: TimeInterval) -> String {
    seconds < 1 ? "\(max(Int((seconds * 1000).rounded()), 0)) ms" : String(format: "%.1f s", seconds)
}

// What a check's row says beside it.
func checkStatus(_ state: CheckState) -> String {
    switch state {
    case .notRun: return "Run"
    case .running: return "Running…"
    case .passed(_, let seconds): return "OK · \(checkTime(seconds))"
    case .notReady: return "Not ready"
    case .failed(_, let seconds): return "Failed · \(checkTime(seconds))"
    }
}

// The line a finished check writes to the log.
func checkLogLine(_ check: DiagnosticCheck, _ state: CheckState) -> String? {
    switch state {
    case .passed(let detail, let seconds):
        return "MetalDeck: check \(check.title): ok in \(checkTime(seconds)), \(detail)"
    case .notReady(let detail):
        return "MetalDeck: check \(check.title): not ready, \(detail)"
    case .failed(let detail, let seconds):
        return "MetalDeck: check \(check.title): FAIL in \(checkTime(seconds)), \(detail)"
    case .notRun, .running:
        return nil
    }
}

// The Steam check, from MetalDeck's session: no account yet, or one still connecting, is a step not taken; an account
// Steam does not answer for is broken.
func steamCheckOutcome(_ state: StoreState) -> CheckOutcome {
    switch state {
    case .signedIn: return .passed("Signed in")
    case .connecting: return .notReady("Still connecting")
    case .notSignedIn: return .notReady("Not signed in")
    case .error(let message): return .failed(message.isEmpty ? "Unknown" : message)
    }
}

// What the CDN check needs before it asks a server: a session with Steam. Without one it cannot check anything, and an
// account Steam does not answer for is the Steam check's failure. nil when it can ask.
func cdnPrerequisite(_ state: StoreState) -> CheckOutcome? {
    switch state {
    case .signedIn: return nil
    case .connecting: return .notReady("Steam is still connecting")
    case .notSignedIn: return .notReady("Not signed in to Steam")
    case .error: return .notReady("Not connected to Steam")
    }
}

// What Stores answers for the CDN check: {"ok", "host", "ms"}, or {"ok": false, "error"}, "not_signed_in" when it has
// no session.
func cdnCheckResult(_ answer: [String: Any]) -> CheckOutcome {
    if answer["ok"] as? Bool == true, let host = answer["host"] as? String, let ms = answer["ms"] as? NSNumber {
        return .passed("\(host), \(ms.intValue) ms")
    }
    switch answer["error"] as? String {
    case "not_signed_in": return .notReady("Not connected to Steam")
    case let error?: return .failed(error.isEmpty ? "Unknown" : error)
    case nil: return .failed("Unknown")
    }
}

// The runtime check: not installed yet, or its download not finished, is a step not taken, since it comes with the first
// Linux game; a manifest that says installed while its folder is missing or empty is broken.
func runtimeCheckOutcome(_ state: InstallState, build: UInt64, folderThere: Bool) -> CheckOutcome {
    switch state {
    case .notInstalled:
        return .notReady("Not installed: it comes with the first Linux game installed")
    case .downloading(let done, let total):
        guard total > 0 else { return .notReady("Download not finished") }
        return .notReady("Download not finished: \(formatSize(bytes: done)) of \(formatSize(bytes: total))")
    case .installed:
        guard folderThere else { return .failed("Installed, but its folder is missing") }
        return .passed(build > 0 ? "Installed, build \(build)" : "Installed")
    }
}

// A piece of an engine's answer, none when it is missing or empty.
private func given(_ text: String?) -> String? {
    text.flatMap { $0.isEmpty ? nil : $0 }
}

// The FEX check's answer: the line its x86-64 program wrote, or why it failed.
func fexCheckResult(ok: Bool, detail: String?) -> CheckOutcome {
    let shown = given(detail) ?? "Unknown"
    return ok ? .passed(shown) : .failed(shown)
}

// The Vulkan check's answer: the GPU's name, its driver and version, what the driver says of itself, and the Vulkan
// it offers, each left out when the driver does not give it. Any error, even an empty one, means the GPU was not read.
func vulkanCheckResult(info: [String: String]?, error: String?) -> CheckOutcome {
    if let error { return .failed(given(error) ?? "Unknown") }
    let info = info ?? [:]
    let driver = [given(info["driverName"]), given(info["driverVersion"])].compactMap { $0 }.joined(separator: " ")
    let parts = [given(info["deviceName"]), given(driver), given(info["driverInfo"]),
                 given(info["apiVersion"]).map { "Vulkan \($0)" }].compactMap { $0 }
    return .passed(parts.isEmpty ? "Unknown" : parts.joined(separator: ", "))
}

// The OpenGL check's answer: the renderer and version zink gives, or, when it failed, the reason in the renderer's place.
func openGLCheckResult(ok: Bool, renderer: String?, version: String?) -> CheckOutcome {
    let parts = [given(renderer), ok ? given(version) : nil].compactMap { $0 }
    let shown = parts.isEmpty ? "Unknown" : parts.joined(separator: ", ")
    return ok ? .passed(shown) : .failed(shown)
}

// The JIT as MetalDeck has it: a debugger attached by StikDebug, the code memory it authorised, or neither.
func jitTitle(available: Bool, debugger: Bool) -> String {
    if debugger { return "Debugger attached" }
    return available ? "Code memory authorised" : "Not available"
}

// ProcessInfo.ThermalState's raw value as iOS names it.
func thermalTitle(_ raw: Int) -> String {
    let names = ["Nominal", "Fair", "Serious", "Critical"]
    return names.indices.contains(raw) ? names[raw] : "Unknown"
}

// UIDevice's battery level, 0 to 1 or -1 when unknown, and its state: 1 unplugged, 2 charging, 3 full.
func batteryTitle(level: Float, state: Int) -> String {
    guard level >= 0 else { return "Unknown" }
    let percent = "\(Int((level * 100).rounded()))%"
    switch state {
    case 2: return "\(percent), charging"
    case 3: return "\(percent), full"
    default: return percent
    }
}

func lowPowerNote(_ on: Bool) -> String { on ? "Low Power Mode on" : "Low Power Mode off" }

// The device's memory as Apple counts it, in whole decimal gigabytes: iOS reports a little less than that.
func memoryTitle(bytes: UInt64) -> String {
    bytes > 0 ? "\(Int((Double(bytes) / 1e9).rounded())) GB" : "Unknown"
}

// The screen in landscape, in points, its scale and its fastest refresh.
func screenTitle(width: Double, height: Double, scale: Double, fps: Int) -> String {
    guard width > 0, height > 0 else { return "Unknown" }
    let shown = scale == scale.rounded() ? "\(Int(scale))" : String(format: "%.2f", scale)
    let size = "\(Int(max(width, height).rounded())) × \(Int(min(width, height).rounded())) pt, @\(shown)x"
    return fps > 0 ? "\(size), \(fps) Hz" : size
}

// Where the screen's notch or Dynamic Island is, as RootController reads it; none without one.
func housingNote(_ side: HousingSide?) -> String {
    switch side {
    case .leading: return "Notch or Dynamic Island on the left"
    case .trailing: return "Notch or Dynamic Island on the right"
    case nil: return "No notch or Dynamic Island"
    }
}

// What the process takes of the memory iOS lets it have before ending it.
func processMemoryTitle(used: UInt64?, available: UInt64?) -> String {
    guard let used, let available, used > 0 else { return "Unknown" }
    return "\(formatSize(bytes: Int64(clamping: used))) of \(formatSize(bytes: Int64(clamping: used + available)))"
}

// A log file's line under its name: its size and when it last changed.
func logFileNote(bytes: Int64, modified: Date, now: Date) -> String {
    let today = Calendar.current.isDate(modified, inSameDayAs: now)
    let formatter = DateFormatter()
    formatter.dateStyle = today ? .none : .medium
    formatter.timeStyle = .short
    return "\(formatSize(bytes: bytes)) · \(today ? "today " : "")\(formatter.string(from: modified))"
}

// How a log's line reads: a failure, a success, or neither.
enum LogTone: Equatable { case plain, pass, fail }

func logTone(_ line: String) -> LogTone {
    if line.contains("FAIL") || line.contains("error:") { return .fail }
    if line.contains("PASS") || line.hasSuffix(": ok") || line.contains(": ok in ") || line.contains(" works in ") {
        return .pass
    }
    return .plain
}

// What a log holds, as Diagnostics shows it: the engine's PINGUIN prefix taken off, no NUL bytes.
func logLines(_ text: String) -> [String] {
    text.replacingOccurrences(of: "\0", with: "")
        .split(separator: "\n", omittingEmptySubsequences: false)
        .map { $0.replacingOccurrences(of: "PINGUIN ", with: "") }
}

// The names Steam keeps for the accounts signed in on the device, in config/loginusers.vdf: account and persona names.
func loginUserNames(_ users: VDF) -> [String] {
    (users["users"]?.object ?? [:]).values.flatMap { user in
        [user["accountname"]?.string, user["personaname"]?.string].compactMap { $0 }
    }
}

// The SteamID64s of those accounts: the keys under "users".
func loginUserIDs(_ users: VDF) -> [UInt64] {
    (users["users"]?.object ?? [:]).keys.compactMap { UInt64($0) }
}

// A SteamID64 less this is the account's 32-bit ID, which [U:1:<id>] and Steam's userdata/<id> folders write.
private let steamIDBase: UInt64 = 76_561_197_960_265_728

// The account IDs in the SteamID64s given and in those the text writes, as SteamID64s or as [U:1:<id>].
private func accountIDs(in text: String, ids: [UInt64]) -> Set<UInt64> {
    var found = Set(ids.compactMap { $0 > steamIDBase ? $0 - steamIDBase : nil })
    guard let regex = try? NSRegularExpression(pattern: #"7656119\d{10}|\[U:1:(\d+)\]"#) else { return found }
    for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
        let short = match.range(at: 1).location != NSNotFound
        guard let digits = Range(short ? match.range(at: 1) : match.range, in: text),
              let value = UInt64(text[digits]) else { continue }
        if short { found.insert(value) } else if value > steamIDBase { found.insert(value - steamIDBase) }
    }
    return found
}

// A report without what identifies the account: its names, however they are written, its SteamID64s and [U:1:<id>]s,
// and its account ID wherever the number stands alone. One pass, so a name never matches inside what replaced another
// or cuts an ID short. A name shorter than three letters, or an account ID under five digits, would take words or
// numbers with it and is left.
func redacted(_ text: String, names: [String], ids: [UInt64] = []) -> String {
    let shown = Set(names.filter { $0.count >= 3 }).sorted { $0.count > $1.count }
        .map { NSRegularExpression.escapedPattern(for: $0) }
    let accounts = accountIDs(in: text, ids: ids).filter { $0 >= 10_000 }.map { "(?<!\\d)\($0)(?!\\d)" }
    let marks = [#"7656119\d{10}"#, #"\[U:1:\d+\]"#] + accounts
    let pattern = "(\(marks.joined(separator: "|")))" + (shown.isEmpty ? "" : "|" + shown.joined(separator: "|"))
    guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }
    var out = ""
    var last = text.startIndex
    for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
        guard let found = Range(match.range, in: text) else { continue }
        out.append(contentsOf: text[last..<found.lowerBound])
        out.append(match.range(at: 1).location != NSNotFound ? "[steam id]" : "[account]")
        last = found.upperBound
    }
    out.append(contentsOf: text[last...])
    return out
}

struct ReportSection {
    let title: String
    let rows: [(title: String, value: String)]
}

// Share report's file: the facts, the checks and the logs a bug report asks for, then redacted.
func diagnosticsReport(date: String, sections: [ReportSection], checks: [(DiagnosticCheck, CheckState)],
                       logs: [(name: String, text: String)], names: [String], ids: [UInt64] = []) -> String {
    var lines = ["MetalDeck diagnostics, \(date)"]
    for section in sections {
        lines.append("")
        lines.append(section.title.uppercased())
        lines += section.rows.map { "\($0.title): \($0.value)" }
    }
    lines.append("")
    lines.append("CHECKS")
    for (check, state) in checks {
        switch state {
        case .notRun: lines.append("\(check.title): not run")
        case .running: lines.append("\(check.title): still running")
        case .passed(let detail, let seconds): lines.append("\(check.title): OK in \(checkTime(seconds)), \(detail)")
        case .notReady(let detail): lines.append("\(check.title): not ready, \(detail)")
        case .failed(let detail, let seconds):
            lines.append("\(check.title): FAILED in \(checkTime(seconds)), \(detail)")
        }
    }
    for log in logs {
        lines.append("")
        lines.append("==== \(log.name) ====")
        lines.append(log.text)
    }
    return redacted(lines.joined(separator: "\n"), names: names, ids: ids)
}
