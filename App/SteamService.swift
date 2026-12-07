import UIKit

enum SteamWindowReason: Equatable {
    case signIn, menu, install(UInt32)
}

// Steam's client, signed in and without its interface, from the app's start to its end; games start through the
// engine next to it.
@MainActor
final class SteamService: ObservableObject {
    enum State: Equatable {
        case notInstalled, checkingJIT, noJIT, starting, connecting, signedIn, notSignedIn, stopped, stopping
    }

    @Published private(set) var state = State.checkingJIT
    @Published private(set) var launching: UInt32?
    @Published private(set) var playing: UInt32?
    // Waiting for Steam's web helper to come back before its window is shown.
    @Published private(set) var opening = false
    @Published var notice: String?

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
    private var clientSeen = false
    private var signInDeadline: Date?
    private var stopAsked = false
    private var opener: Task<Void, Never>?
    private var helperRestored = false
    // Pinguin measured 10 to 20 s for the client to start its web helper again.
    private let helperWait: UInt64 = 12_000_000_000
    // A client that recovers from an unclean stop re-extracts itself for about 25 s before it opens its pipe, so the
    // sign-in time limit runs from the pipe, not from the start.
    private let signInLimit: TimeInterval = 45

    var canPlay: Bool { state == .signedIn && playing == nil && launching == nil && !opening }

    func begin(in window: UIWindow) {
        self.window = window
        guard engine.steamInstalled() else {
            state = .notInstalled
            return
        }
        state = .checkingJIT
        engine.checkJIT { [weak self] available in
            guard let self else { return }
            if available { self.start() } else { self.state = .noJIT }
        }
    }

    private func start() {
        guard let window else { return }
        stopAsked = false
        clientSeen = false
        signInDeadline = nil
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
        let running = engine.steamClientRunning()
        if running && !clientSeen {
            clientSeen = true
            if state == .starting { state = .connecting }
            signInDeadline = Date().addingTimeInterval(signInLimit)
        }
        if clientSeen && !running && !stopAsked && [.connecting, .signedIn, .notSignedIn].contains(state) {
            state = .stopped
            poll?.cancel()
            log?("MetalDeck: the Steam client stopped")
        }
        if state == .connecting, let deadline = signInDeadline, Date() > deadline {
            state = .notSignedIn
        }
    }

    private func signInChanged(_ signedIn: Bool) {
        log?(signedIn ? "MetalDeck: Steam signed in" : "MetalDeck: Steam not signed in")
        if signedIn {
            state = .signedIn
            signInDeadline = nil
            if steamShown { leaveSteam() }
        } else if state == .signedIn {
            state = .connecting
            signInDeadline = Date().addingTimeInterval(signInLimit)
        }
    }

    func play(_ game: Game) {
        guard canPlay, case .installed(let directory, _) = game.install, let launch = game.launch else { return }
        willPlay?()
        notice = nil
        launching = game.id
        let started = Date()
        let accepted = engine.launchSteamGame(UInt(game.id), installDir: directory, executable: launch.executable,
                                              arguments: launch.arguments, directory: launch.workingDir,
                                              exit: { [weak self] status in
            self?.gameExited(game, status: status, started: started)
        })
        guard accepted else {
            launching = nil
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

    private var steamShown: Bool { session.mode == .steam && root?.screenInFront == true && playing == nil }

    // Steam's own window over the home: its sign-in, its whole interface, or its install dialog for one game. While the
    // client isn't signed in its web helper still runs, so the window is there at once.
    func showSteam(reason: SteamWindowReason) {
        guard !opening, playing == nil, launching == nil, root?.screenInFront != true,
              [.connecting, .signedIn, .notSignedIn].contains(state) else { return }
        guard state == .signedIn else {
            if case .install = reason { return }
            engine.showSteamWindow()
            presentSteam()
            return
        }
        guard reason != .signIn else { return }
        engine.restoreSteamWebHelper()
        helperRestored = true
        opening = true
        log?("MetalDeck: opening Steam's window")
        opener = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: self?.helperWait ?? 0)
            guard let self, !Task.isCancelled, self.opening else { return }
            self.opening = false
            guard self.state == .signedIn, self.playing == nil, self.launching == nil else { return }
            if case .install(let appid) = reason {
                self.engine.openSteamURL("steam://install/\(appid)")
            } else {
                self.engine.showSteamWindow()
            }
            self.presentSteam()
        }
    }

    private func presentSteam() {
        session.mode = .steam
        session.leaveHandler = { [weak self] in self?.leaveSteam() }
        root?.showScreen(true, animated: true)
    }

    // Back from Steam's own window to the home. A helper started for the window ends again; the one still signing the
    // client in is the engine's to end.
    func leaveSteam() {
        if helperRestored && state == .signedIn {
            let ended = engine.stopSteamWebHelper()
            log?("MetalDeck: Steam's window closed, \(ended) web helper processes ended")
        }
        helperRestored = false
        root?.showScreen(false, animated: true)
        onLeftSteam?()
    }

    func closeGame() {
        if !engine.stopSteamGame(done: { _ in }) {
            launching = nil
            if root?.screenInFront == true { root?.showScreen(false, animated: true) }
        }
    }

    // Ends the game, then the client, then the engine: the one guest session is free for a check.
    func suspend(then done: @escaping () -> Void) {
        stopAsked = true
        poll?.cancel()
        opener?.cancel()
        opening = false
        helperRestored = false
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
