import UIKit

// A line over the home for a few seconds: something that went wrong, or a download that finished.
struct Notice: Equatable {
    enum Kind { case problem, done }
    let kind: Kind
    let text: String

    static func problem(_ text: String) -> Notice { Notice(kind: .problem, text: text) }
    static func done(_ text: String) -> Notice { Notice(kind: .done, text: text) }
}

// Native Steam store (Rust CM + CDN downloader + native auth) alongside Pinguin's clientless game session.
// Neither the Steam client nor its web helper is ever launched.
@MainActor
final class SteamService: ObservableObject {
    @Published private(set) var storeState = StoreState.connecting
    @Published private(set) var engineState = EngineState.checkingJIT
    @Published private(set) var launching: UInt32?
    @Published private(set) var playing: UInt32?
    @Published private(set) var downloads: [UInt32: StoreDownload] = [:]
    // The downloads in the order they started, and the games installed since MetalDeck opened, newest first.
    @Published private(set) var downloadOrder: [UInt32] = []
    @Published private(set) var completed: [UInt32] = []
    @Published private(set) var uninstalling: Set<UInt32> = []
    @Published var notice: Notice?

    weak var root: RootController?
    var log: ((String) -> Void)?
    // Before a game starts: the home lets go of what it holds in memory.
    var willPlay: (() -> Void)?
    var onGameEnded: ((UInt32) -> Void)?
    // Re-reads the library, then calls back once the home shows what is on disk.
    var onLibraryChanged: ((@escaping () -> Void) -> Void)?
    var onRemoteLibrary: (([StoreLibraryGame]) -> Void)?

    private let engine = MetalSessionController.engine
    private let session = MetalSessionController.shared
    private var window: UIWindow?
    private var poll: Task<Void, Never>?
    private var watch: EngineWatch?
    // Each begin and each suspend starts a new run; a JIT answer for an older one is dropped.
    private var run = 0
    // Each saved-login attempt, sign-in and sign-out starts a new one; a saved-login answer for an older one is dropped.
    private var storeRun = 0
    private var stopAsked = false
    private var sessionAttached = false
    private var meters: [UInt32: DownloadMeter] = [:]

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

    // A download's speed in bytes a second, at a time on the system's uptime clock.
    func rate(of appid: UInt32, at time: TimeInterval) -> Double? {
        meters[appid]?.bytesPerSecond(at: time)
    }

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
        storeRun += 1
        let current = storeRun
        storeState = .connecting
        let (steamRoot, registry) = (steamRootPath, registryVdfPath)
        Task { [weak self] in
            let result = await StoreBridge.signInSaved(steamRoot: steamRoot, registryVdf: registry)
            guard let self, self.storeRun == current else { return }
            switch result {
            case .success(let account):
                self.didSignInNatively(account)
            case .failure(.noSavedLogin), .failure(.rememberMeOff):
                self.storeState = .notSignedIn
                self.log?("MetalDeck: no saved Steam login")
            case .failure(.message("superseded")):
                // A QR sign-in started meanwhile; its own answer signs in.
                self.storeState = .notSignedIn
                self.log?("MetalDeck: a newer Steam sign-in replaced the saved-login attempt")
            case .failure(.message(let err)) where savedLoginRefused(err):
                self.storeState = .notSignedIn
                self.log?("MetalDeck: the saved Steam login no longer works (\(err)); sign in again")
            case .failure(.message(let err)):
                self.storeState = .error(err)
                self.log?("MetalDeck: native Steam sign-in failed: \(err)")
            }
        }
    }

    func didSignInNatively(_ account: StoreAccount) {
        storeRun += 1
        storeState = .signedIn(account.account)
        log?("MetalDeck: signed in natively as \(account.account)")
        refreshLibrary()
    }

    func refreshLibrary() {
        guard storeState.isSignedIn else { return }
        Task { [weak self] in
            guard let games = await StoreBridge.loadLibrary(), let self else { return }
            self.onRemoteLibrary?(games)
            self.libraryChanged {}
        }
    }

    func signOut() {
        let (steamRoot, registry) = (steamRootPath, registryVdfPath)
        for appid in downloads.keys { StoreBridge.cancelInstall(appId: appid) }
        downloads = [:]
        downloadOrder = []
        completed = []
        meters = [:]
        ScreenAwake.keep(.downloads, false)
        storeRun += 1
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
        guard canPlay, !uninstalling.contains(game.id), case .installed(let directory, _) = game.install,
              let launch = game.launch else { return }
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
            notice = .problem("\(game.name) didn't start. The log has the details.")
            return
        }
        log?("MetalDeck: starting \(game.name)")
        session.whenGameShows(within: 300) { [weak self] in self?.reveal(game) }
    }

    private func reveal(_ game: Game) {
        guard launching == game.id, !stopAsked else { return }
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
            notice = .problem("\(game.name) didn't start. The log has the details.")
        } else if seconds < 5 {
            notice = .problem("\(game.name) closed right after it started. The log has the details.")
        }
        onGameEnded?(game.id)
    }

    func install(_ game: Game) {
        guard storeState.isSignedIn, game.canRunHere, downloads[game.id] == nil, !uninstalling.contains(game.id)
        else { return }
        let appid = game.id, name = game.name
        downloads[appid] = StoreDownload(done: 0, total: game.details.disk, phase: "preparing")
        downloadOrder.removeAll { $0 == appid }
        downloadOrder.append(appid)
        completed.removeAll { $0 == appid }
        meters[appid] = DownloadMeter()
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
                self.meters[appid]?.add(done: done, phase: phase, at: self.now)
            }
        }
        Task { [weak self] in
            let outcome = await StoreBridge.installApp(
                appId: appid, targetOs: "linux", language: "english",
                steamRoot: steamRoot, libraryHost: steamRoot, libraryGuest: guestLib, journalDir: journal,
                onProgress: reportProgress
            )
            guard let self else { return }
            switch outcome {
            case .ok: self.log?("MetalDeck: installed \(name)")
            case .cancelled: self.log?("MetalDeck: cancelled install of \(name)")
            case .failed(let err): self.log?("MetalDeck: install failed for \(name): \(err)")
            }
            // The download stays listed until the library shows what it left on disk.
            self.libraryChanged { [weak self] in
                guard let self else { return }
                self.downloads.removeValue(forKey: appid)
                self.downloadOrder.removeAll { $0 == appid }
                self.meters.removeValue(forKey: appid)
                ScreenAwake.keep(.downloads, !self.downloads.isEmpty)
                switch outcome {
                case .ok:
                    self.completed.insert(appid, at: 0)
                    if self.notice?.kind != .problem { self.notice = .done("\(name) is installed") }
                case .cancelled:
                    break
                case .failed(let err):
                    self.notice = .problem("Could not install \(name): \(err)")
                }
            }
        }
    }

    private func libraryChanged(then done: @escaping () -> Void) {
        if let onLibraryChanged { onLibraryChanged(done) } else { done() }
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
            switch result {
            case .success:
                self.log?("MetalDeck: uninstalled \(name)")
                self.libraryChanged { [weak self] in
                    self?.uninstalling.remove(appid)
                    self?.completed.removeAll { $0 == appid }
                }
            case .failure(let err):
                self.uninstalling.remove(appid)
                self.log?("MetalDeck: uninstall failed for \(name): \(err.localizedDescription)")
                self.notice = .problem("Could not uninstall \(name): \(err.localizedDescription)")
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
