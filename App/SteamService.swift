import UIKit

// Native Steam store (Rust CM + CDN downloader + native auth) alongside Pinguin's clientless game session.
// Neither the Steam client nor its web helper is ever launched.
@MainActor
final class SteamService: ObservableObject {
    @Published private(set) var storeState = StoreState.connecting
    @Published private(set) var engineState = EngineState.checkingJIT
    @Published private(set) var launching: UInt32?
    @Published private(set) var playing: UInt32?
    @Published private(set) var downloads: [UInt32: StoreDownload] = [:]
    @Published private(set) var uninstalling: Set<UInt32> = []
    @Published var notice: String?

    weak var root: RootController?
    var log: ((String) -> Void)?
    // Before a game starts: the home lets go of what it holds in memory.
    var willPlay: (() -> Void)?
    var onGameEnded: ((UInt32) -> Void)?
    var onLibraryChanged: (() -> Void)?
    var onRemoteLibrary: (([StoreLibraryGame]) -> Void)?

    private let engine = MetalSessionController.engine
    private let session = MetalSessionController.shared
    private var window: UIWindow?
    private var poll: Task<Void, Never>?
    private var watch: EngineWatch?
    // Each begin and each suspend starts a new run; a JIT answer for an older one is dropped.
    private var run = 0
    private var stopAsked = false
    private var sessionAttached = false

    private var guestRoot: URL { engine.supportDirectory().appendingPathComponent("NativeRoot") }
    private var steamRootURL: URL { guestRoot.appendingPathComponent("home/deck/.local/share/Steam") }
    private var registryVdfURL: URL { guestRoot.appendingPathComponent("home/deck/.steam/registry.vdf") }
    private var journalDirURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("store-journal")
    }

    var steamRootPath: String { steamRootURL.path }
    var registryVdfPath: String { registryVdfURL.path }
    var canPlay: Bool { engineState == .ready && playing == nil && launching == nil }
    var canInstall: Bool { storeState.isSignedIn }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func begin(in window: UIWindow) {
        self.window = window
        run += 1
        connectStore()
        engineState = .checkingJIT
        let current = run
        engine.checkJIT { [weak self] available in
            guard let self, self.run == current else { return }
            if available { self.startEngine() } else { self.engineState = .noJIT }
        }
    }

    func connectStore() {
        storeState = .connecting
        let (steamRoot, registry) = (steamRootPath, registryVdfPath)
        Task { [weak self] in
            let result = await StoreBridge.signInSaved(steamRoot: steamRoot, registryVdf: registry)
            guard let self else { return }
            switch result {
            case .success(let account):
                self.didSignInNatively(account)
            case .failure(.noSavedLogin), .failure(.rememberMeOff):
                self.storeState = .notSignedIn
                self.log?("MetalDeck: no saved Steam login")
            case .failure(.message(let err)):
                self.storeState = .error(err)
                self.log?("MetalDeck: native Steam sign-in failed: \(err)")
            }
        }
    }

    func didSignInNatively(_ account: StoreAccount) {
        storeState = .signedIn(account.account)
        log?("MetalDeck: signed in natively as \(account.account)")
        refreshLibrary()
    }

    func refreshLibrary() {
        guard storeState.isSignedIn else { return }
        Task { [weak self] in
            guard let games = await StoreBridge.loadLibrary(), let self else { return }
            self.onRemoteLibrary?(games)
            self.onLibraryChanged?()
        }
    }

    func signOut() {
        let (steamRoot, registry) = (steamRootPath, registryVdfPath)
        for appid in downloads.keys { StoreBridge.cancelInstall(appId: appid) }
        downloads = [:]
        ScreenAwake.keep(.downloads, false)
        storeState = .notSignedIn
        Task {
            await StoreBridge.signOut(steamRoot: steamRoot, registryVdf: registry, clearSaved: true)
        }
        log?("MetalDeck: signed out of Steam")
    }

    private func startEngine() {
        guard let window else { return }
        stopAsked = false
        sessionAttached = false
        watch = EngineWatch(startedAt: now)
        session.lineHandler = { [weak self] line in self?.log?(line) }
        session.prepareSteamSession()
        engine.steamGeometry = session.steamGeometry(for: window)
        engineState = .starting
        let current = run
        engine.startSteamGameSession(line: { [weak self] line in self?.log?(line ?? "") },
                                     attach: { [weak self] fd in
            guard let self, self.run == current, !self.stopAsked else {
                close(fd)
                return
            }
            self.session.attachScreen(fd)
            self.sessionAttached = true
            self.tick()
        })
        poll?.cancel()
        poll = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.tick()
            }
        }
    }

    private func tick() {
        guard !stopAsked, let next = watch?.tick(state: engineState, now: now,
                                                 sessionReady: sessionAttached && engine.hasRunningGuests,
                                                 guestsRunning: engine.hasRunningGuests) else { return }
        engineState = next
        if next == .ready {
            log?("MetalDeck: game session ready (no Steam client, no web helper)")
        } else if next == .stopped {
            poll?.cancel()
            log?(watch?.sessionSeen == true ? "MetalDeck: the game session stopped"
                                            : "MetalDeck: the game session didn't start")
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
        session.whenGameShows(within: 300) { [weak self] in self?.reveal(game) }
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

    func install(_ game: Game) {
        guard storeState.isSignedIn, game.canRunHere, downloads[game.id] == nil, !uninstalling.contains(game.id)
        else { return }
        let appid = game.id, name = game.name
        downloads[appid] = StoreDownload(done: 0, total: game.details.disk, phase: "preparing")
        ScreenAwake.keep(.downloads, true)
        notice = nil
        log?("MetalDeck: native install started for \(name) (\(appid))")
        let steamRoot = steamRootPath
        let journal = journalDirURL.path
        let guestLib = "/home/deck/.local/share/Steam"
        let reportProgress: @Sendable (Int64, Int64, String) -> Void = { [weak self] done, total, phase in
            Task { @MainActor [weak self] in
                guard let self, self.downloads[appid] != nil else { return }
                self.downloads[appid] = StoreDownload(done: done, total: total, phase: phase)
            }
        }
        Task { [weak self] in
            let outcome = await StoreBridge.installApp(
                appId: appid, targetOs: "linux", language: "english",
                steamRoot: steamRoot, libraryHost: steamRoot, libraryGuest: guestLib, journalDir: journal,
                onProgress: reportProgress
            )
            guard let self else { return }
            self.downloads.removeValue(forKey: appid)
            ScreenAwake.keep(.downloads, !self.downloads.isEmpty)
            switch outcome {
            case .ok:
                self.log?("MetalDeck: installed \(name)")
                self.onLibraryChanged?()
            case .cancelled:
                self.log?("MetalDeck: cancelled install of \(name)")
                self.onLibraryChanged?()
            case .failed(let err):
                self.log?("MetalDeck: install failed for \(name): \(err)")
                self.notice = "Could not install \(name): \(err)"
                self.onLibraryChanged?()
            }
        }
    }

    func cancelInstall(_ appid: UInt32) {
        guard downloads[appid] != nil else { return }
        StoreBridge.cancelInstall(appId: appid)
        log?("MetalDeck: cancelling install \(appid)")
    }

    func uninstall(_ game: Game) {
        guard playing != game.id, launching != game.id, downloads[game.id] == nil, !uninstalling.contains(game.id)
        else { return }
        let appid = game.id, name = game.name
        uninstalling.insert(appid)
        let steamRoot = steamRootPath
        let guestLib = "/home/deck/.local/share/Steam"
        Task { [weak self] in
            let result = await StoreBridge.uninstallApp(appId: appid, steamRoot: steamRoot,
                                                        libraryHost: steamRoot, libraryGuest: guestLib)
            guard let self else { return }
            self.uninstalling.remove(appid)
            switch result {
            case .success:
                self.log?("MetalDeck: uninstalled \(name)")
                self.onLibraryChanged?()
            case .failure(let err):
                self.log?("MetalDeck: uninstall failed for \(name): \(err.localizedDescription)")
                self.notice = "Could not uninstall \(name): \(err.localizedDescription)"
            }
        }
    }

    func closeGame() {
        if !engine.stopSteamGame(done: { _ in }) {
            launching = nil
            if root?.screenInFront == true { root?.showScreen(false, animated: true) }
        }
    }

    // Ends the game, then the game session: the one guest session is free for a check.
    func suspend(then done: @escaping () -> Void) {
        run += 1
        stopAsked = true
        sessionAttached = false
        poll?.cancel()
        guard [.starting, .ready, .stopped].contains(engineState) || engine.hasRunningGuests else {
            done()
            return
        }
        engineState = .stopping
        let stopEngine: () -> Void = { [weak self] in
            self?.engine.stop(done: {
                self?.session.steamSessionEnded()
                self?.engineState = .stopped
                done()
            })
        }
        if engine.steamGameRunning, engine.stopSteamGame(done: { _ in stopEngine() }) { return }
        stopEngine()
    }

    func restartEngine() {
        suspend { [weak self] in
            guard let self, let window = self.window else { return }
            self.begin(in: window)
        }
    }

    func quitApp() {
        for appid in downloads.keys { StoreBridge.cancelInstall(appId: appid) }
        suspend { exit(0) }
    }
}
