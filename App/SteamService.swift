import UIKit

// Steam's client, signed in and without its interface, from the app's start to its end; games start through the
// engine next to it.
@MainActor
final class SteamService: ObservableObject {
    typealias State = SteamState

    @Published private(set) var state = State.checkingJIT
    @Published private(set) var launching: UInt32?
    @Published private(set) var playing: UInt32?
    // Waiting for Steam's web helper to come back before its window is shown.
    @Published private(set) var opening = false
    @Published var notice: String?
    // Installs asked of the client's console, with when, until Steam writes their manifest.
    @Published private(set) var installs: [UInt32: TimeInterval] = [:]
    // Of those, the ones the client hasn't taken yet: the engine may bring the web helper back for them.
    @Published private(set) var installsHanded: Set<UInt32> = []
    // Installs the client never started: their page offers Steam's own install window instead.
    @Published private(set) var installsUnanswered: Set<UInt32> = []

    weak var root: RootController?
    var log: ((String) -> Void)?
    // Before a game starts: the home lets go of what it holds in memory.
    var willPlay: (() -> Void)?
    var onGameEnded: ((UInt32) -> Void)?
    var onLeftSteam: (() -> Void)?

    private let engine = MetalSessionController.engine
    private let session = MetalSessionController.shared
    private var window: UIWindow?
    private var poll: Task<Void, Never>?
    private var watch: SteamWatch?
    // Each begin and each suspend starts a new run; a JIT answer for an older one is dropped.
    private var run = 0
    private var stopAsked = false
    private var opener: Task<Void, Never>?
    private var helperStop: Task<Void, Never>?
    // The engine ends the web helper once, after the first sign-in of a start; a restored one is MetalDeck's to end.
    private var signedInThisRun = false
    private var helperRestored = false
    private var windowForSignIn = false
    // Pinguin measured 10 to 20 s for the client to start its web helper again.
    private let helperWait: UInt64 = 12_000_000_000
    // The engine's own rule waits as long for the interface to finish its sign-in.
    private let helperGraceAfterSignIn: UInt64 = 15

    var canPlay: Bool { state == .signedIn && playing == nil && launching == nil && !opening }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func begin(in window: UIWindow) {
        self.window = window
        run += 1
        guard engine.steamInstalled() else {
            state = .notInstalled
            return
        }
        state = .checkingJIT
        let current = run
        engine.checkJIT { [weak self] available in
            guard let self, self.run == current else { return }
            if available { self.start() } else { self.state = .noJIT }
        }
    }

    private func start() {
        guard let window else { return }
        stopAsked = false
        signedInThisRun = false
        helperRestored = false
        windowForSignIn = false
        watch = SteamWatch(startedAt: now)
        session.lineHandler = { [weak self] line in self?.log?(line) }
        session.prepareSteamSession()
        engine.steamDeckInterface = false
        engine.steamWebHelperGPU = false
        engine.steamArguments = nil
        engine.steamWebHelperFlags = ["--enable-low-end-device-mode"]
        engine.steamWebHelperOff = false
        engine.steamWebHelperUntilSignedIn = true
        engine.steamGeometry = session.steamGeometry(for: window)
        engine.steamSignInChanged = { [weak self] signedIn in self?.signInChanged(signedIn) }
        state = .starting
        engine.startSteam(line: { [weak self] line in self?.log?(line ?? "") },
                          attach: { [weak self] fd in self?.session.attachScreen(fd) })
        poll?.cancel()
        poll = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.tick()
            }
        }
    }

    private func tick() {
        guard !stopAsked, let next = watch?.tick(state: state, now: now, clientRunning: engine.steamClientRunning(),
                                                 guestsRunning: engine.hasRunningGuests) else { return }
        state = next
        if next == .stopped {
            poll?.cancel()
            log?(watch?.clientSeen == true ? "MetalDeck: the Steam client stopped"
                                           : "MetalDeck: the Steam client didn't start")
        }
    }

    private func signInChanged(_ signedIn: Bool) {
        log?(signedIn ? "MetalDeck: Steam signed in" : "MetalDeck: Steam not signed in")
        if let next = watch?.signInChanged(signedIn, state: state, now: now) { state = next }
        guard signedIn else { return }
        signedInThisRun = true
        if steamShown {
            if windowForSignIn { leave(helperAfter: helperGraceAfterSignIn) }
        } else if helperRestored {
            stopHelper(after: helperGraceAfterSignIn)
        }
    }

    func play(_ game: Game) {
        guard canPlay, case .installed(let directory, _) = game.install, let launch = game.launch else { return }
        willPlay?()
        notice = nil
        launching = game.id
        let started = Date()
        session.prepareGameScreen()
        let accepted = engine.launchSteamGame(UInt(game.id), installDir: directory, executable: launch.executable,
                                              arguments: launch.arguments, directory: launch.workingDir,
                                              exit: { [weak self] status in
            self?.gameExited(game, status: status, started: started)
        })
        guard accepted else {
            launching = nil
            session.endGameScreen()
            notice = "\(game.name) didn't start. The log has the details."
            return
        }
        log?("MetalDeck: starting \(game.name)")
        session.whenNextFrame(within: 20) { [weak self] in self?.reveal(game) }
    }

    private func reveal(_ game: Game) {
        guard launching == game.id else { return }
        launching = nil
        playing = game.id
        session.mode = .game
        session.leaveHandler = { [weak self] in self?.closeGame() }
        root?.showScreen(true, animated: true)
    }

    private func gameExited(_ game: Game, status: Int32, started: Date) {
        launching = nil
        playing = nil
        session.endGameScreen()
        if root?.screenInFront == true { root?.showScreen(false, animated: true) }
        let seconds = Date().timeIntervalSince(started)
        log?("MetalDeck: \(game.name) ended with status \(status) after \(Int(seconds)) s")
        if status == -1 {
            notice = "\(game.name) didn't start. The log has the details."
        } else if seconds < 5 {
            notice = "\(game.name) closed right after it started. The log has the details."
        }
        onGameEnded?(game.id)
    }

    // Without Steam's interface: the client's own console command, the call its install dialog ends in.
    func install(_ game: Game) {
        guard state == .signedIn, game.canRunHere, game.install == .notInstalled, installs[game.id] == nil else { return }
        let appid = game.id, name = game.name, asked = run
        installsUnanswered.remove(appid)
        installs[appid] = now
        installsHanded.insert(appid)
        log?("MetalDeck: asked Steam to install \(name)")
        engine.installSteamApp(UInt(appid), done: { [weak self] started in
            guard let self, self.run == asked, self.installsHanded.remove(appid) != nil else { return }
            if started {
                self.installs[appid] = self.now
                self.log?("MetalDeck: Steam took the install of \(name)")
            } else {
                self.installs[appid] = nil
                self.installsUnanswered.insert(appid)
                self.log?("MetalDeck: Steam didn't take the install of \(name)")
            }
        })
    }

    // After each look at the install states.
    func followInstalls(_ library: Library) {
        for (appid, askedAt) in installs {
            guard let game = library.games[appid] else {
                installs[appid] = nil
                continue
            }
            switch installProgress(askedAt: askedAt, now: now, install: game.install,
                                   taken: !installsHanded.contains(appid)) {
            case .waiting:
                break
            case .started:
                installs[appid] = nil
                log?("MetalDeck: Steam started installing \(game.name)")
            case .noAnswer:
                installs[appid] = nil
                installsUnanswered.insert(appid)
                log?("MetalDeck: Steam wrote no manifest for \(game.name) after app_install")
            }
        }
    }

    private var steamShown: Bool { session.mode == .steam && root?.screenInFront == true && playing == nil }

    // Steam's own window over the home: its sign-in, its whole interface, or its install dialog for one game.
    func showSteam(reason: SteamWindowReason) {
        guard !opening, playing == nil, launching == nil, root?.screenInFront != true else { return }
        let helperRunning = !signedInThisRun || helperRestored
        switch steamWindowPlan(reason, state: state, helperRunning: helperRunning, installing: !installsHanded.isEmpty) {
        case .refuse:
            if !installsHanded.isEmpty { notice = "Steam's window opens once Steam has taken the download." }
            return
        case .showNow:
            openWindow(reason)
        case .restoreHelper:
            engine.restoreSteamWebHelper()
            helperRestored = true
            opening = true
            log?("MetalDeck: opening Steam's window")
            opener = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: self?.helperWait ?? 0)
                guard let self, !Task.isCancelled, self.opening else { return }
                self.opening = false
                guard steamWindowPlan(reason, state: self.state, helperRunning: true,
                                      installing: !self.installsHanded.isEmpty) == .showNow,
                      self.playing == nil, self.launching == nil, self.root?.screenInFront != true else {
                    if self.state == .signedIn { self.stopHelper(after: 0) }
                    return
                }
                self.openWindow(reason)
            }
        }
    }

    private func openWindow(_ reason: SteamWindowReason) {
        helperStop?.cancel()
        if case .install(let appid) = reason {
            engine.openSteamURL("steam://install/\(appid)")
        } else {
            engine.showSteamWindow()
        }
        windowForSignIn = state != .signedIn
        session.mode = .steam
        session.leaveHandler = { [weak self] in self?.leaveSteam() }
        root?.showScreen(true, animated: true)
    }

    // Back from Steam's own window to the home.
    func leaveSteam() {
        leave(helperAfter: 0)
    }

    // A helper restored for the window ends again once the client is signed in; until then the client needs it.
    private func leave(helperAfter seconds: UInt64) {
        if helperRestored && state == .signedIn { stopHelper(after: seconds) }
        windowForSignIn = false
        root?.showScreen(false, animated: true)
        onLeftSteam?()
    }

    private func stopHelper(after seconds: UInt64) {
        helperStop?.cancel()
        helperStop = Task { @MainActor [weak self] in
            if seconds > 0 { try? await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
            guard let self, !Task.isCancelled, self.helperRestored, !self.steamShown, self.state == .signedIn
            else { return }
            self.helperRestored = false
            let ended = self.engine.stopSteamWebHelper()
            self.log?("MetalDeck: Steam's web helper ended again (\(ended) processes)")
        }
    }

    func closeGame() {
        if !engine.stopSteamGame(done: { _ in }) {
            launching = nil
            if root?.screenInFront == true { root?.showScreen(false, animated: true) }
        }
    }

    // Ends the game, then the client, then the engine: the one guest session is free for a check.
    func suspend(then done: @escaping () -> Void) {
        run += 1
        stopAsked = true
        poll?.cancel()
        opener?.cancel()
        helperStop?.cancel()
        opening = false
        helperRestored = false
        windowForSignIn = false
        installs = [:]
        installsHanded = []
        guard [.starting, .connecting, .signedIn, .notSignedIn, .stopped].contains(state) || engine.hasRunningGuests else {
            done()
            return
        }
        state = .stopping
        let stopEngine: () -> Void = { [weak self] in
            self?.engine.stop(done: {
                self?.session.steamSessionEnded()
                self?.state = .stopped
                done()
            })
        }
        let quitClient: () -> Void = { [weak self] in
            guard let self, self.engine.steamClientRunning() else { return stopEngine() }
            self.engine.shutdownSteamWaiting(8, done: { _ in stopEngine() })
        }
        if engine.steamGameRunning, engine.stopSteamGame(done: { _ in quitClient() }) { return }
        quitClient()
    }

    func restart() {
        suspend { [weak self] in
            guard let self, let window = self.window else { return }
            self.begin(in: window)
        }
    }

    func quitApp() {
        suspend { exit(0) }
    }
}
