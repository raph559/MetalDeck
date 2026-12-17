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
        // The game's keyboard comes up under the menus over a game: the home's insets leave it out there, which
        // ignoresSafeArea(.keyboard) in the menus did not do for the insets HomeScreen reads.
        if #available(iOS 16.4, *) {
            root.keep(state.$overlay.map { $0 != nil }.removeDuplicates().sink { [weak host] over in
                host?.safeAreaRegions = over ? .container : .all
            })
        }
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
        touch.familyChosen = { [weak service] appid in service?.controlsChosen(for: appid) }
        Diagnostics.shared.log = { [weak model] line in model?.append(line) }
        GameResolution.shared.log = { [weak model] line in model?.append(line) }
        GameResolution.shared.gameName = { [weak state] appid in state?.library.games[appid]?.name }
        Diagnostics.shared.service = service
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
        service.onSteamListAsked = { [weak state] in state?.steamListAsked() }
        service.onRemoteLibrary = { [weak state] games in state?.applyRemote(games) }
        state.libraryRead = { [weak service] library in service?.libraryRead(library) }
        state.log = { [weak model] line in Task { @MainActor in model?.append(line) } }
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
        root.log = { [weak model] line in model?.append(line) }
        root.onHousing = { [weak state, weak model] side, read in
            model?.append("MetalDeck: sensor housing \(side.map { "\($0)" } ?? "none") (\(read))")
            state?.moveHousing(to: side)
        }
        Feedback.prepare()
        StartupClock.mark("sounds")
        state.startBoot()
        // With the startup animation off, the home is the first thing shown.
        if !state.booting { DispatchQueue.main.async { [weak state] in state?.actions?.startupEnded() } }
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
        let switches = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("PINGUIN_NATIVE_") }
            .map { "\($0.key)=\($0.value)" }.sorted()
        if !switches.isEmpty { append("MetalDeck: engine switches: " + switches.joined(separator: " ")) }
    }

    var version: String { appVersion() }

    func append(_ line: String?) {
        guard let line else { return }
        keep(line.replacingOccurrences(of: "PINGUIN ", with: ""))
    }

    // MetalDeck's own lines in MetalDeck.log beside the engine's logs; the launch before stays as MetalDeck.previous.log.
    private var logFile: FileHandle?
    private let stamper: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        formatter.formatOptions = [.withTime, .withColonSeparatorInTime]
        return formatter
    }()

    private func keep(_ line: String) {
        if logFile == nil {
            let current = support.appendingPathComponent("MetalDeck.log")
            let previous = support.appendingPathComponent("MetalDeck.previous.log")
            try? FileManager.default.removeItem(at: previous)
            try? FileManager.default.moveItem(at: current, to: previous)
            guard FileManager.default.createFile(atPath: current.path, contents: nil) else { return }
            logFile = FileHandle(forWritingAtPath: current.path)
        }
        try? logFile?.write(contentsOf: Data("\(stamper.string(from: Date())) \(line)\n".utf8))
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

    // tools/device.py's test sessions and checks, from runAutorun; Settings has its own Diagnostics. A test session
    // needs the one guest session: Steam quits cleanly first.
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
                service.play(game, warn: false)
            }
    }
}
