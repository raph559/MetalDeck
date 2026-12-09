import Combine
import SwiftUI
import UIKit

@objc(MDHome)
public final class MDHome: NSObject {
    @MainActor @objc public static func makeController() -> UIViewController {
        StartupClock.mark("main", at: MDMainStartedTime())
        StartupClock.mark("home")
        let model = HomeModel()
        let service = SteamService()
        let state = HomeState()
        let pad = PadInput()
        let host = UIHostingController(rootView: HomeScreen(model: model, state: state, service: service, pad: pad))
        let root = RootController(home: host)
        let router = InputRouter(pad: pad, state: state, service: service, root: root)
        model.router = router
        // A touch on the session screen's menu button opens the menu over the game as the PS button does.
        MetalSessionController.shared.menuHandler = { [weak router] in router?.openMenu() }
        let touch = TouchControls.shared
        touch.log = { [weak model] line in model?.append(line) }
        touch.attach(to: MetalSessionController.shared, pad: pad)
        touch.root = root
        touch.gameName = { [weak state] appid in state?.library.games[appid]?.name }
        touch.editorChanged = { [weak router] in router?.updateGuestInput() }
        touch.editRequested = { [weak router] in
            router?.dismissMenus()
            touch.editInGame()
        }
        pad.start()
        model.root = root
        model.service = service
        model.state = state
        service.root = root
        service.log = { [weak model] line in model?.append(line) }
        StoreBridge.installLogger { [weak model] line in model?.append("store: \(line)") }
        service.willPlay = { Task { await ArtLoader.shared.empty() } }
        service.onLibraryChanged = { [weak state] done in
            if let state { state.reload(then: done) } else { done() }
        }
        service.onRemoteLibrary = { [weak state] games in state?.applyRemote(games) }
        state.libraryRead = { [weak service] library in service?.libraryRead(library) }
        state.withPlays = { [weak service] library in service?.addingPlays(to: library) ?? library }
        service.onPlaysChanged = { [weak state] starting in
            // A game starting first takes its picture from its cover, so the cover moves once the picture covers it.
            if starting {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { state?.playsChanged() }
            } else {
                state?.playsChanged()
            }
        }
        service.ask = { [weak state] prompt in state?.ask(prompt) }
        // Steam writes the playtime a little after the game ends.
        service.onGameEnded = { [weak state] _ in
            state?.gameEnded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { state?.reload() }
        }
        root.onAppear = { [weak model] window in model?.appeared(in: window) }
        root.onHousing = { [weak state, weak model] side, read in
            model?.append("MetalDeck: sensor housing \(side.map { "\($0)" } ?? "unknown") (\(read))")
            if state?.housing != side { state?.housing = side }
        }
        Feedback.prepare()
        StartupClock.mark("sounds")
        state.startBoot()
        StartupClock.mark("built")
        return root
    }
}

// The startup's times in MetalDeck.log, in ms since the process started. Under LiveContainer the process starts before
// the debugger attaches, and the debugger stops the whole process while it authorises Pinguin's code memory.
@MainActor
enum StartupClock {
    private static var marks: [String] = []
    private static var seen: Set<String> = []

    private static let processStart: CFAbsoluteTime? = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return nil }
        let started = info.kp_proc.p_un.__p_starttime
        return Double(started.tv_sec) + Double(started.tv_usec) / 1e6 - kCFAbsoluteTimeIntervalSince1970
    }()

    // The first time only.
    static func mark(_ name: String, at time: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) {
        guard seen.insert(name).inserted else { return }
        let since = processStart.map { String(Int(((time - $0) * 1000).rounded())) } ?? "?"
        marks.append("\(name) \(since)")
    }

    // The marks since the last line.
    static func line() -> String? {
        guard !marks.isEmpty else { return nil }
        defer { marks = [] }
        return "MetalDeck: startup, in ms since the process started: " + marks.joined(separator: ", ")
    }
}

// iOS pauses the guest once MetalDeck leaves the screen, so the screen stays on while a download needs it.
@MainActor
enum ScreenAwake {
    enum Reason { case downloads }
    private static var reasons: Set<Reason> = []

    static func keep(_ reason: Reason, _ on: Bool) {
        if on { reasons.insert(reason) } else { reasons.remove(reason) }
        UIApplication.shared.isIdleTimerDisabled = !reasons.isEmpty
    }
}

@MainActor
final class HomeModel: ObservableObject {
    @Published private(set) var lines: [String] = []
    @Published private(set) var busy = false { didSet { state?.busy = busy } }
    weak var root: RootController?
    var service: SteamService?
    weak var state: HomeState?
    var router: InputRouter?
    private var window: UIWindow?
    private var autoplay: AnyCancellable?
    private let engine = MetalSessionController.engine
    private var support: URL { engine.supportDirectory() }

    init() {
        append("MetalDeck \(version). Open it with Launch with JIT in LiveContainer.")
    }

    var version: String { appVersion() }

    // Every guest process and thread with the syscall it is in, to the log: for a game that loads for too long.
    func logGuestState() {
        append("MetalDeck: dumping the guest's processes")
        engine.dumpState()
    }

    func append(_ line: String?) {
        guard let line else { return }
        let shown = line.replacingOccurrences(of: "PINGUIN ", with: "")
        lines.append(shown)
        if lines.count > 5000 { lines.removeFirst(lines.count - 4000) }
        keep(shown)
    }

    // MetalDeck's own lines in MetalDeck.log beside the engine's logs; the launch before stays as MetalDeck.previous.log.
    private var logFile: FileHandle?

    private func keep(_ line: String) {
        if logFile == nil {
            let current = support.appendingPathComponent("MetalDeck.log")
            let previous = support.appendingPathComponent("MetalDeck.previous.log")
            try? FileManager.default.removeItem(at: previous)
            try? FileManager.default.moveItem(at: current, to: previous)
            guard FileManager.default.createFile(atPath: current.path, contents: nil) else { return }
            logFile = FileHandle(forWritingAtPath: current.path)
        }
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current,
                                                formatOptions: [.withTime, .withColonSeparatorInTime])
        try? logFile?.write(contentsOf: Data("\(stamp) \(line)\n".utf8))
    }

    // The engine's log files in Application Support/Pinguin, newest first.
    func logFiles() -> [String] {
        let folder = support
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        func modified(_ name: String) -> Date {
            let attributes = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            return attributes?[.modificationDate] as? Date ?? .distantPast
        }
        return names.filter { $0.hasSuffix(".log") }.sorted { modified($0) > modified($1) }
    }

    // A log file's last 1 MiB: a long session's log can be far bigger.
    func readLog(_ name: String) -> [String] {
        guard let handle = FileHandle(forReadingAtPath: support.appendingPathComponent(name).path)
        else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 1 << 20 ? size - (1 << 20) : 0)
        let data = (try? handle.readToEnd()) ?? Data()
        return String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\0", with: "")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.replacingOccurrences(of: "PINGUIN ", with: "") }
    }

    func appeared(in window: UIWindow) {
        StartupClock.mark("shown")
        append(StartupClock.line())
        self.window = window
        // As soon as a frame is on screen and the startup's animation is with the render server: the debugger stops the
        // whole process while it authorises the code memory, and StikDebug leaves without authorising it when asked
        // after about 4 s.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            guard let state else { return askCodeMemory(window) }
            state.afterBootStart { [weak self] in self?.askCodeMemory(window) }
        }
    }

    private func askCodeMemory(_ window: UIWindow) {
        StartupClock.mark("code memory asked")
        engine.prepareCodeMemory()
        engine.checkJIT { [weak self] _ in
            StartupClock.mark("code memory answered")
            self?.state?.codeMemoryAnswered()
            self?.append(StartupClock.line())
            self?.append(StartupFeedback.route.map { "MetalDeck: startup sound and taps: \($0)" })
        }
        if !runAutorun() { service?.begin(in: window) }
    }

    // Steam again once a check or a test session is over.
    private func restartSteam() {
        guard let window else { return }
        service?.begin(in: window)
    }

    // A test session needs the one guest session: Steam quits cleanly first.
    func play(_ kind: MetalSessionKind) {
        guard !busy else { return }
        busy = true
        service?.suspend { [weak self] in
            guard let self else { return }
            let session = MetalSessionController.shared
            session.lineHandler = { [weak self] line in self?.append(line) }
            session.endHandler = { [weak self] in
                guard let self else { return }
                self.busy = false
                self.root?.showScreen(false, animated: true)
                self.append("The session has ended.")
                self.restartSteam()
            }
            self.state?.cover = nil
            session.startTestSession(kind)
            self.root?.showScreen(true, animated: true)
        }
    }

    enum Check { case selfTest, vulkan, fex }

    func run(_ check: Check) {
        guard !busy else { return }
        busy = true
        service?.suspend { [weak self] in
            guard let self else { return }
            let line: (String?) -> Void = { [weak self] text in self?.append(text) }
            let done: () -> Void = { [weak self] in
                self?.busy = false
                self?.restartSteam()
            }
            switch check {
            case .selfTest: self.engine.runSelfTest(line: line, done: done)
            case .vulkan: self.engine.runVulkanTest(line: line, done: done)
            case .fex: self.engine.runFEXTest(line: line, done: done)
            }
        }
    }

    // tools/device.py writes the test to run into the support directory before it starts the app.
    // Whether it started a check or a test session, which then starts Steam when it ends.
    func runAutorun() -> Bool {
        let name = engine.takeAutorun() ?? ""
        if name.hasPrefix("play:"), let appid = UInt32(name.dropFirst(5)) {
            playWhenSignedIn(appid)
            return false
        }
        switch name {
        case "selftest": run(.selfTest)
        case "vktest": run(.vulkan)
        case "fextest": run(.fex)
        case "mines": play(.mines)
        case "gears": play(.gears)
        case "vkcube": play(.cube)
        case "x86cube": play(.x86Cube)
        case "opengl": play(.openGL)
        default: return false
        }
        return true
    }

    // Headless runtime starts as usual; the game starts once the runtime is ready and the library lists it.
    private func playWhenSignedIn(_ appid: UInt32) {
        guard let service, let state else { return }
        append("MetalDeck: autorun plays \(appid) once the runtime is ready")
        // @Published sends before the property changes: the main queue hop reads both after it.
        autoplay = service.$engineState.combineLatest(state.$library)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak service, weak state] engineState, library in
                guard engineState == .ready, let game = library.games[appid], let service, let state else { return }
                self?.autoplay = nil
                guard game.isInstalled, game.canRunHere else {
                    self?.append("MetalDeck: autorun can't play \(game.name): it isn't an installed Linux game")
                    return
                }
                state.page = appid
                service.play(game)
            }
    }
}

struct DiagnosticsView: View {
    @ObservedObject var model: HomeModel
    @State private var showLog = false
    // Until Steam installs its Linux runtime, Pinguin runs the x86 tests on its own x86 root (Pinguin 0a2c011),
    // which has not run under FEX on the phone yet.
    private let unconfirmed = "Without Steam's runtime: on Pinguin's own x86 root, not yet confirmed on the phone"

    var body: some View {
        List {
            Section {
                PlayRow(title: "Self-test", detail: "Shell, Python, signals and the JIT", symbol: "checkmark.seal") {
                    check(.selfTest)
                }
                PlayRow(title: "Vulkan check",
                        detail: "The GPU through KosmicKrisp, then the PC's vulkaninfo under FEX",
                        symbol: "cpu.fill") {
                    check(.vulkan)
                }
                PlayRow(title: "FEX check",
                        detail: "PC programs and libraries under FEX. \(unconfirmed)",
                        symbol: "memorychip") {
                    check(.fex)
                }
            } header: {
                Text("Checks")
            }
            .disabled(model.busy)
            Section {
                PlayRow(title: "Mines", detail: "X11 with xdemineur", symbol: "square.grid.3x3.fill") {
                    model.play(.mines)
                }
                PlayRow(title: "Vulkan cube", detail: "vkcube on KosmicKrisp", symbol: "cube.fill") {
                    model.play(.cube)
                }
                PlayRow(title: "OpenGL",
                        detail: "glxgears on zink, ARM64 then x86 under FEX",
                        symbol: "gearshape.2.fill") {
                    model.play(.openGL)
                }
                PlayRow(title: "x86 cube",
                        detail: "The PC's vkcube under FEX. \(unconfirmed)",
                        symbol: "cube") {
                    model.play(.x86Cube)
                }
            } header: {
                Text("Test sessions")
            }
            .disabled(model.busy)
            Section {
                PlayRow(title: "Log guest state",
                        detail: "Every guest process and thread with the syscall it is in, to the log",
                        symbol: "doc.text.magnifyingglass") {
                    model.logGuestState()
                    showLog = true
                }
            } header: {
                Text("Guest")
            }
        }
        .navigationTitle("Diagnostics")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink {
                    LogView(model: model)
                } label: {
                    Image(systemName: "text.alignleft")
                }
            }
        }
        .navigationDestination(isPresented: $showLog) {
            LogView(model: model)
        }
    }

    // A check's results are its log, so it opens as the check starts.
    private func check(_ check: HomeModel.Check) {
        model.run(check)
        showLog = true
    }
}

private enum LogSource: Hashable {
    case live
    case file(String)

    var title: String {
        switch self {
        case .live: return "This launch"
        case .file(let name): return name
        }
    }
}

struct LogView: View {
    @ObservedObject var model: HomeModel
    @State private var source = LogSource.live
    @State private var fileLines: [String] = []
    @State private var files: [String] = []

    private var lines: [String] { source == .live ? model.lines : fileLines }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        Text(line)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Self.color(of: line))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(index)
                    }
                }
                .padding(12)
                .textSelection(.enabled)
            }
            .background(Color.black)
            .overlay {
                if lines.isEmpty {
                    Text("Nothing logged yet").foregroundStyle(.secondary)
                }
            }
            .onAppear { proxy.scrollTo(lines.count - 1, anchor: .bottom) }
            .onChange(of: lines.count) { count in proxy.scrollTo(count - 1, anchor: .bottom) }
        }
        .navigationTitle(source.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    Picker("Log", selection: $source) {
                        Text("This launch").tag(LogSource.live)
                        ForEach(files, id: \.self) { name in
                            Text(name).tag(LogSource.file(name))
                        }
                    }
                } label: {
                    Image(systemName: "doc.text.magnifyingglass")
                }
                ShareLink(item: lines.joined(separator: "\n"))
            }
        }
        .onAppear { files = model.logFiles() }
        .onChange(of: source) { source in
            if case .file(let name) = source { fileLines = model.readLog(name) }
        }
    }

    private static func color(of line: String) -> Color {
        if line.contains("FAIL") { return .red }
        if line.contains("PASS") || line.hasSuffix(": ok") { return .green }
        return Color(white: 0.85)
    }
}

private struct PlayRow: View {
    let title: String
    let detail: String
    let symbol: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.title2)
                    .frame(width: 36)
                    .foregroundStyle(enabled ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }
}
