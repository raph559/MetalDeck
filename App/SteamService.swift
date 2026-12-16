import Combine
import UIKit
import os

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
    // When the launched game was started, until it ends.
    @Published private(set) var playingSince: Date?
    // What the launched game does until it draws steadily.
    @Published private(set) var loading: String?
    @Published private(set) var downloads: [UInt32: StoreDownload] = [:]
    // The downloads in the order they started, and the games installed since MetalDeck opened, newest first.
    @Published private(set) var downloadOrder: [UInt32] = []
    @Published private(set) var completed: [UInt32] = []
    @Published private(set) var uninstalling: Set<UInt32> = []
    // Downloads the player cancelled, from the question until their files are gone.
    @Published private(set) var cancelling: Set<UInt32> = []
    // The download speed limit every download shares: on or off, and the last value set in bytes a second, which stays
    // when it is turned off. Speeds show in MB/s or Mbps, the limit's value too, without the unit changing it.
    @Published private(set) var limitOn = SteamService.readLimit().on
    @Published private(set) var limitValue = SteamService.readLimit().bytes
    @Published private(set) var speedUnit =
        SpeedUnit(rawValue: UserDefaults.standard.integer(forKey: SteamService.speedUnitKey)) ?? .megabytes
    // What the downloads move, apart from the service so that only what draws it follows it twice a second.
    let traffic = TrafficMonitor()
    @Published var notice: Notice?
    // Games started from MetalDeck find Steam signed in as the player: off until the player turns it on.
    @Published private(set) var steamForGames = UserDefaults.standard.bool(forKey: SteamService.steamForGamesKey)
    // The signed-in account's profile picture; nil until Steam gives it.
    @Published private(set) var avatar: URL?
    // The launch entry Play takes without asking, by app id, as launchKey gives it.
    @Published private(set) var launchChoices = SteamService.readLaunchChoices()
    // The public build Steam gave for each installed game it said was out of date, at its last check.
    @Published private(set) var outdated: [UInt32: UInt64] = [:]
    // The updates waiting their turn, in order: one runs at a time.
    @Published private(set) var updateQueue: [UInt32] = []
    // The games whose latest run is an update, for Downloads to say so.
    @Published private(set) var updateRuns: Set<UInt32> = []
    // New versions of the installed games install by themselves, as in Steam: on until the player turns it off.
    @Published private(set) var autoUpdate = SteamService.readAutoUpdate()

    weak var root: RootController?
    var log: ((String) -> Void)?
    // Before a game starts: the home lets go of what it holds in memory.
    var willPlay: (() -> Void)?
    var onGameEnded: ((UInt32) -> Void)?
    // Re-reads the library, then calls back once the home shows what is on disk.
    var onLibraryChanged: ((@escaping () -> Void) -> Void)?
    // Steam's list of the account's games is asked for, then given, or nil when Steam doesn't give it.
    var onSteamListAsked: (() -> Void)?
    var onRemoteLibrary: (([StoreLibraryGame]?) -> Void)?
    // What was played changed; true when a game just started.
    var onPlaysChanged: ((Bool) -> Void)?
    // Puts a question over the home.
    var ask: ((Prompt) -> Void)?

    static let steamForGamesKey = "steamForGames"
    static let autoUpdateKey = "autoUpdate"
    private static let limitOnKey = "downloadLimitOn"
    private static let limitBytesKey = "downloadLimitBytes"
    // Where build 204 kept the value, in tenths of MB/s.
    private static let limitTenthsKey = "downloadLimitTenths"
    private static let speedUnitKey = "speedUnit"
    // Where builds 201 and 202 kept the limit, in bytes a second.
    private static let legacyLimitKey = "downloadLimit"
    // How often Steam is asked again about the installed games' builds while MetalDeck is open.
    private static let updateCheckSeconds: UInt64 = 30 * 60
    private static let launchChoicesKey = "launchChoices"
    // Where the session finds steamclient.so in the guest, and where games reach MetalDeck's Steam service.
    private static let steamClientGuestDirectory = "/opt/metaldeck/steam/linux64"
    private static let steamClientGuestDirectory32 = "/opt/metaldeck/steam/linux32"
    private static let steamServiceGuestPath = "/tmp/metaldeck-steam.sock"

    private let engine = MetalSessionController.engine
    private let session = MetalSessionController.shared
    private let network = NetworkStatus.shared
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
    private var steamServing = false
    // The game the Steam service was prepared for, until it ends.
    private var steamGame: UInt32?
    private var loadWatch: Task<Void, Never>?
    private var launchFailure = LaunchFailureWatch()
    private var textureExit = TextureExitWatch()
    private var watchStartupUntil: TimeInterval = 0
    private let traceLaunch = Bundle.main.object(forInfoDictionaryKey: "MDTraceLaunch") as? Bool == true
    private var closingFailedLaunch = false
    // Each start counts one: a start that waited for the X screen opens its game only if none came after it.
    private var starts = 0
    private let resolution = GameResolution.shared
    // Telling Steam the game plays; the end waits for it, so a late message can't leave the account in game.
    private var steamPlaying: Task<Void, Never>?
    // Downloads wait from a game's launch to its end, as Steam's do with downloads during gameplay off.
    private var gameRunning = false {
        didSet {
            guard gameRunning != oldValue else { return }
            StoreBridge.setGameRunning(gameRunning)
            traffic.paused = gameRunning
            watchDumpRequests(gameRunning)
        }
    }
    // A frame dump for rendering bugs is asked from outside the app, by a "dump-frame" file in the support folder.
    private var dumpWatch: Task<Void, Never>?
    // The running game and Steam's rule for it, while the controller is offered to it or not.
    private var padGame: (id: UInt32, steam: TouchFamily)?
    // The game the player closed, so its end isn't taken for a crash.
    private var closeAsked: UInt32?
    // Set while a game runs with Steam for games off if Valve's Steam API reports steamclient.so or Steam missing.
    private var steamClientMissing = false
    private var steamRuntimesTried: Set<UInt32> = []
    private var sessionWatch: Task<Void, Never>?
    private var sessionTriggers: Set<AnyCancellable> = []
    // When the session was last opened again by itself, on the uptime clock.
    private var lastReopen: TimeInterval?
    // The library as the home last read it: the installed games the check asks about.
    private var lastLibrary: Library?
    private var checkingUpdates = false
    private var checkedUpdates = false
    private var updateAttempt: Date?
    private var updateWatch: Task<Void, Never>?
    // Games their update isn't queued for again by itself this launch: it failed, or the player stopped it. The Update
    // button still starts it.
    private var updatesNotRetried: Set<UInt32> = []
    // The updates the player stopped, kept for the next launches: only Resume starts them again.
    private var pausedUpdates = SteamService.readPausedUpdates()
    private static let pausedUpdatesKey = "pausedUpdates"
    // The game session picks its x86 libraries when it starts; one started before the runtime was installed is stale.
    private var sessionStale = false
    private var plays: PlayHistory
    private var unityFolder: String?
    private var interruptedGame: PlaySession?
    private var playWatch: Task<Void, Never>?
    // One writer, so an older history never lands over a newer one.
    private static let playsWriter = DispatchQueue(label: "metaldeck.plays", qos: .utility)

    private var guestRoot: URL { engine.supportDirectory().appendingPathComponent("NativeRoot") }
    private var steamRootURL: URL { guestRoot.appendingPathComponent("home/deck/.local/share/Steam") }
    private var registryVdfURL: URL { guestRoot.appendingPathComponent("home/deck/.steam/registry.vdf") }
    private var journalDirURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("store-journal")
    }

    var steamRootPath: String { steamRootURL.path }
    var registryVdfPath: String { registryVdfURL.path }
    // The account Steam's files sign in with, for its card while Steam is offline or connecting.
    var savedAccount: String? { (try? Data(contentsOf: registryVdfURL)).flatMap(autoLoginUser(registry:)) }
    var canPlay: Bool { engineState == .ready && !gameRunning && playing == nil && launching == nil }
    var canInstall: Bool { storeState.isSignedIn }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // A download's speed in bytes a second, at a time on the system's uptime clock.
    func rate(of appid: UInt32, at time: TimeInterval) -> Double? {
        meters[appid]?.bytesPerSecond(at: time)
    }

    func begin(in window: UIWindow) {
        self.window = window
        StoreBridge.setDownloadLimit(bytesPerSecond: downloadLimit)
        traffic.follow($downloads.map { $0.keys.sorted() })
        connectStore()
        watchSession()
        startSession()
    }

    // Looked at every 15 s, which costs a lock and a short string, and when the network comes back or MetalDeck becomes
    // active again.
    private func watchSession() {
        sessionWatch?.cancel()
        sessionWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                self?.checkSession(.timer)
            }
        }
        guard sessionTriggers.isEmpty else { return }
        // @Published sends before the value changes: the main queue hop reads it after.
        network.$online.removeDuplicates().dropFirst().filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.checkSession(.networkBack) }
            .store(in: &sessionTriggers)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.checkSession(.active) }
            .store(in: &sessionTriggers)
        NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            .sink { [weak self] _ in self?.recordGameMemory(warning: true) }
            .store(in: &sessionTriggers)
    }

    private func checkSession(_ check: SteamSessionCheck) {
        let step = steamSessionStep(state: storeState, loggedOn: StoreBridge.loggedOn(), online: network.online,
                                    gameRunning: launching != nil || playing != nil, check: check,
                                    sinceLastTry: lastReopen.map { now - $0 })
        switch step {
        case .none:
            return
        case .lost:
            storeRun += 1
            storeState = .error("connection lost")
            log?("MetalDeck: the Steam session dropped (network \(network.online ? "on" : "off"), "
                 + "\(launching != nil || playing != nil ? "a game runs" : "no game runs")); Steam reads as offline")
        case .reopen:
            lastReopen = now
            log?("MetalDeck: opening the Steam session again: \(storeState.isSignedIn ? "it dropped" : check.logText)")
            connectStore()
        }
    }

    private func startSession() {
        run += 1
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
        plays.use(account: account.steamId)
        playsChanged()
        refreshLibrary()
        readAvatar(steamId: account.steamId)
        checkedUpdates = false
        checkUpdates()
        watchUpdates()
    }

    // From the account's public profile, which gives its pictures without a key.
    private func readAvatar(steamId: String) {
        guard let id = UInt64(steamId), id != 0,
              let url = URL(string: "https://steamcommunity.com/profiles/\(id)?xml=1") else { return }
        let run = storeRun
        Task { [weak self] in
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            let answer = try? await URLSession.shared.data(for: request)
            let found = answer.flatMap { data, response in
                (response as? HTTPURLResponse)?.statusCode == 200
                    ? profileAvatar(String(decoding: data, as: UTF8.self)) : nil
            }
            await MainActor.run {
                guard let self, self.storeRun == run else { return }
                self.avatar = found
                if found == nil { self.log?("MetalDeck: Steam gave no profile picture") }
            }
        }
    }

    func refreshLibrary() {
        guard storeState.isSignedIn else { return }
        refreshPlayTimes()
        onSteamListAsked?()
        Task { [weak self] in
            let games = await StoreBridge.loadLibrary()
            guard let self else { return }
            self.onRemoteLibrary?(games)
            if games == nil {
                self.log?("MetalDeck: Steam did not give the library")
            } else {
                self.libraryChanged {}
            }
        }
    }

    func signOut() {
        let (steamRoot, registry) = (steamRootPath, registryVdfPath)
        for appid in downloads.keys { StoreBridge.cancelInstall(appId: appid) }
        downloads = [:]
        downloadOrder = []
        completed = []
        meters = [:]
        outdated = [:]
        updateQueue = []
        updateRuns = []
        updatesNotRetried = []
        updateWatch?.cancel()
        ScreenAwake.keep(.downloads, false)
        storeRun += 1
        storeState = .notSignedIn
        avatar = nil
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
        configureSteamService()
        let current = run
        engine.startSteamGameSession(line: { [weak self] line in self?.handleEngineLine(line ?? "") },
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

    // What a game started now would go without, when Play asks first.
    var shortfall: LaunchShortfall? {
        launchShortfall(internet: network.online, steamForGames: steamForGames, steamConnected: steamConnected)
    }

    private var steamConnected: Bool { storeState.isSignedIn && StoreBridge.loggedOn() }

    // The autorun starts its game without the warning.
    func play(_ game: Game, warn: Bool = true) {
        guard canStart(game) else { return }
        if game.launches.count > 1 {
            if let entry = keptLaunch(for: game) {
                play(game, with: entry, warn: warn)
            } else {
                chooseLaunch(game)
            }
            return
        }
        notice = nil
        let connected = steamConnected
        guard warn, let ask, let missing = launchShortfall(internet: network.online, steamForGames: steamForGames,
                                                           steamConnected: connected) else {
            launch(game)
            return
        }
        log?("MetalDeck: offline question before \(game.name) starts: "
             + "\(missing == .noInternet ? "no internet" : "Steam not connected") (store \(storeState.logWord), "
             + "Steam session \(connected ? "on" : "off"), Steam for games \(steamForGames ? "on" : "off"))")
        ask(offlinePrompt(game, missing: missing, steamForGames: steamForGames, signedOut: storeState == .notSignedIn,
                          device: UIDevice.current.model) { [weak self] go in
            guard let self else { return }
            self.log?("MetalDeck: offline question for \(game.name): \(go ? "Play anyway" : "Cancel")")
            if go, self.canStart(game) { self.launch(game) }
        })
    }

    // Checked again once Play's questions are answered: a download or an update can start while one is up.
    private func canStart(_ game: Game) -> Bool {
        guard canPlay, !uninstalling.contains(game.id), case .installed = game.install, game.launch != nil,
              !updateInProgress(game.id)
        else { return false }
        // A session started now would find the runtime half written.
        if let running = steamRuntimes.first(where: { downloads[$0.id] != nil }) {
            notice = .problem("\(running.name) is still downloading. \(game.name) can start once it is installed.")
            return false
        }
        return true
    }

    private func launch(_ game: Game) {
        guard steamForGames else {
            start(game)
            return
        }
        launching = game.id
        // A new build's root unpack, after the session started, can take the copy the session start made.
        _ = stageSteamClient()
        let (steamRoot, registry) = (steamRootPath, registryVdfPath)
        let language = steamLanguage(preferred: Locale.preferredLanguages.first ?? "en")
        Task { [weak self] in
            let prepared = await StoreBridge.steamPrepare(appId: game.id, steamRoot: steamRoot, registryVdf: registry,
                                                          libraryGuest: "/home/deck/.local/share/Steam",
                                                          language: language)
            guard let self, self.launching == game.id else { return }
            self.launching = nil
            if self.stopAsked {
                Task { await StoreBridge.steamEnd() }
                return
            }
            switch prepared {
            case .failure(let error):
                self.log?("MetalDeck: Steam for games has no account for \(game.name) (\(error.localizedDescription))")
                self.start(game)
            case .success(let state):
                switch steamLaunchStep(owned: state.owned, playingBlocked: state.playingBlocked) {
                case .notOwned:
                    Task { await StoreBridge.steamEnd() }
                    self.notice = .problem("\(game.name) isn't owned by this Steam account.")
                case .askTakeOver:
                    self.ask?(takeOverPrompt(game, playHere: { [weak self] in
                        self?.startWithSteam(game, takeOver: true)
                    }, cancel: {
                        Task { await StoreBridge.steamEnd() }
                    }))
                case .play:
                    self.startWithSteam(game, takeOver: false)
                }
            }
        }
    }

    private func startWithSteam(_ game: Game, takeOver: Bool) {
        guard canPlay else {
            Task { await StoreBridge.steamEnd() }
            return
        }
        steamGame = game.id
        steamPlaying = Task { [weak self] in
            if await StoreBridge.steamSetPlaying(appId: game.id, takeOver: takeOver) { self?.steamHeard(game.id) }
        }
        start(game)
    }

    private func start(_ game: Game) {
        guard canPlay, case .installed(let directory, _) = game.install, let launch = game.launch else { return }
        if plays.unityCrashes == nil {
            let previous = guestRoot.deletingLastPathComponent().appendingPathComponent("MetalDeck.previous.log")
            plays.unityCrashes = UnityPreferences.previousCrashes(in: previous)
        }
        let retry = plays.unityCrashes?[game.id]
        var arguments = launch.arguments
        if !plays.hasPlayedHere(game.id) || retry != nil {
            let graphics = LaunchGraphics.request(launch, directory: directory, guestRoot: guestRoot,
                                                  afterUnityCrash: retry)
            let reason = retry == nil ? "first launch of" : "after a crash of"
            log?("MetalDeck: \(reason) \(game.name), \(graphics.summary)")
            arguments += graphics.arguments
        }
        unityFolder = nil
        willPlay?()
        launching = game.id
        gameRunning = true
        let started = Date()
        padGame = (game.id, TouchFamily(steam: game))
        offerPad()
        steamClientMissing = false
        launchFailure = LaunchFailureWatch()
        textureExit = TextureExitWatch()
        watchStartupUntil = now + 60
        closeAsked = nil
        session.prepareGameScreen()
        starts += 1
        let (attempt, current) = (starts, run)
        // Some games keep the size the X screen has when they open.
        resolution.gameStarting(game.id) { [weak self] in
            guard let self, self.starts == attempt else { return }
            guard self.run == current, !self.stopAsked, self.launching == game.id else { return self.notOpened(game) }
            self.open(game, directory: directory, launch: launch, arguments: arguments, started: started)
        }
    }

    private func open(_ game: Game, directory: String, launch: LaunchEntry, arguments: [String], started: Date) {
        let initialXFrames = session.xFrames
        let initialGPUFrames = session.gameFrames
        let accepted = engine.launchSteamGame(UInt(game.id), installDir: directory, executable: launch.executable,
                                              arguments: arguments, directory: launch.workingDir,
                                              exit: { [weak self] status in
            self?.gameExited(game, status: status, started: started, initialGPUFrames: initialGPUFrames,
                             initialXFrames: initialXFrames)
        })
        guard accepted else {
            notOpened(game)
            if let prompt = gameEndPrompt(game, end: .didNotStart) { ask?(prompt) }
            return
        }
        playingSince = started
        log?("MetalDeck: starting \(game.name)")
        plays.start(game.id, at: started)
        playsChanged(starting: true)
        watchPlay()
        session.whenGameShows(within: 300) { [weak self] in self?.reveal(game) }
        watchLoading(game, initialXFrames: initialXFrames, initialGPUFrames: initialGPUFrames)
    }

    // What a start set before its game opened goes: the game did not open. Another game may be preparing by then.
    private func notOpened(_ game: Game) {
        if launching == game.id { launching = nil }
        gameRunning = false
        padGame = nil
        pinguin_gamepad_set_guest_pad(true)
        resolution.gameEnded()
        session.endGameScreen()
        endSteamGame()
    }

    // The running game's family chosen, in Settings or over the game: the engine gives the game the controller or
    // takes it back at once.
    func controlsChosen(for appid: UInt32) {
        guard padGame?.id == appid else { return }
        offerPad(changed: true)
    }

    private func offerPad(changed: Bool = false) {
        guard let game = padGame else { return }
        let steam = game.steam
        let chosen = TouchControls.shared.layouts.family(of: game.id, steam: steam)
        let ownPad = guestPadOffered(steam: steam, chosen: chosen)
        pinguin_gamepad_set_guest_pad(ownPad)
        let now = changed ? " now" : ""
        log?(steam == .controller ? "MetalDeck: the controller is the game's own\(now) (Steam lists controller support)"
             : ownPad ? "MetalDeck: the controller is the game's own\(now) (Controller chosen over Steam's rule)"
             : "MetalDeck: the controller stays the keyboard and mouse\(now) (Steam lists no controller support)")
    }

    // Until the game draws steadily, the game page and then the screen say what it does, and the log gets the
    // engine's line every 5 s.
    private func watchLoading(_ game: Game, initialXFrames: UInt64, initialGPUFrames: UInt64,
                              failureOnly: Bool = false) {
        loadWatch?.cancel()
        loadWatch = Task { @MainActor [weak self] in
            var frames = FrameWatch()
            var idleWindow = IdleWindowWatch(xFrames: initialXFrames)
            var logged = -5.0
            var lastTrace: String?
            var nextTrace = 0.0
            var traceCount = 0
            var shownAt: Double?
            var steadySamples = 0
            while !Task.isCancelled {
                guard let self, let load = self.engine.steamGameLoad() else { break }
                self.recordGameMemory()
                let shown = self.playing == game.id
                guard shown || self.launching == game.id else { break }
                if !self.stopAsked, self.closeAsked == nil,
                   self.launchFailure.shouldClose(xFrames: self.session.xFrames,
                                                  gameFrames: shown ? self.session.gameFrames : nil, cores: load.cores,
                                                  megabytesPerSecond: load.megabytesPerSecond,
                                                  blocksPerSecond: load.blocksPerSecond,
                                                  active: UIApplication.shared.applicationState == .active, at: self.now) {
                    self.closeFailedLaunch(game)
                    return
                }
                let received = self.session.xFrames
                let ready = self.launching == game.id && !self.launchFailure.pending &&
                    idleWindow.ready(window: load.window, xFrames: received, cores: load.cores,
                                     megabytesPerSecond: load.megabytesPerSecond,
                                     blocksPerSecond: load.blocksPerSecond, at: load.seconds)
                if self.traceLaunch, !failureOnly, traceCount < 80 {
                    let pending = self.launchFailure.pending
                    let state = shown ? "shown" : pending ? "failure" : idleWindow.state.rawValue
                    if state != lastTrace || load.seconds >= nextTrace {
                        lastTrace = state
                        traceCount += 1
                        nextTrace = load.seconds + 5
                        let x = received &- initialXFrames
                        let gpu = self.session.gameFrames &- initialGPUFrames
                        let window = load.window?.isEmpty == false
                        let rates = String(format: "cpu %.3f readMB/s %.2f blocks/s %.0f",
                                           load.cores, load.megabytesPerSecond, load.blocksPerSecond)
                        self.log?("MetalDeck: launch trace \(Int(load.seconds)) s window \(window) x \(x) gpu \(gpu) "
                                  + "shown \(shown) pending \(pending) idleCheck \(state) \(rates)")
                    }
                }
                if ready {
                    self.session.revealWaitingGame("an idle X window")
                    break
                }
                if shown {
                    let since = shownAt ?? load.seconds
                    shownAt = since
                    let steady = frames.steady(frames: self.session.gameFrames + self.session.xFrames, at: load.seconds)
                    if steady && !self.launchFailure.pending { break }
                    // A renderer can briefly flush queued frames after its helper has failed.
                    steadySamples = steady ? steadySamples + 1 : 0
                    if steadySamples >= 3 {
                        self.launchFailure = LaunchFailureWatch()
                        break
                    }
                    if (failureOnly || load.seconds - since >= 15) && !self.launchFailure.pending { break }
                }
                if !failureOnly {
                    let line = loadingLine(seconds: load.seconds, megabytesPerSecond: load.megabytesPerSecond,
                                           blocksPerSecond: load.blocksPerSecond, busiestThread: load.busiestThread,
                                           busiestCores: load.busiestCores)
                    self.loading = line
                    self.session.loadingText = line
                    if load.seconds - logged >= 5 {
                        logged = load.seconds
                        self.log?("MetalDeck: loading: \(load.summary ?? "")")
                    }
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            if !Task.isCancelled { self?.stopLoadingWatch() }
        }
    }

    private func closeFailedLaunch(_ game: Game) {
        closingFailedLaunch = true
        let detail = launchFailure.reason
        loading = "Startup failed. Closing the game…"
        session.loadingText = loading
        log?("MetalDeck: closing \(game.name) after 5 s without progress. \(detail ?? "Fatal launch error.")")
        _ = engine.stopSteamGame { [weak self] ended in
            guard !ended, let self, self.closingFailedLaunch, !self.stopAsked,
                  self.launching == game.id || self.playing == game.id else { return }
            self.stopLoadingWatch()
            self.launching = nil
            self.playing = nil
            TouchControls.shared.gameEnded()
            if self.root?.screenInFront == true { self.root?.showScreen(false, animated: true) }
            if let prompt = gameEndPrompt(game, end: .stillRunning, detail: detail) { self.ask?(prompt) }
        }
    }

    private func stopLoadingWatch() {
        loadWatch?.cancel()
        loadWatch = nil
        loading = nil
        session.loadingText = nil
    }

    private func watchDumpRequests(_ on: Bool) {
        dumpWatch?.cancel()
        dumpWatch = nil
        guard on else { return }
        let request = engine.supportDirectory().appendingPathComponent("dump-frame")
        dumpWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                if FileManager.default.fileExists(atPath: request.path) {
                    try? FileManager.default.removeItem(at: request)
                    guard let self else { break }
                    let folder: String? = self.engine.dumpNextFrame()
                    self.log?("MetalDeck: frame dump asked, " + (folder.map { "writing to \($0)" } ?? "one is already under way"))
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func reveal(_ game: Game) {
        guard launching == game.id, !stopAsked, !closingFailedLaunch else { return }
        launching = nil
        TouchControls.shared.gameStarted(game.id)
        playing = game.id
        session.mode = .game
        root?.showScreen(true, animated: true)
        if traceLaunch { log?("MetalDeck: game screen requested") }
    }

    private func handleEngineLine(_ line: String) {
        log?(line)
        if gameRunning, unityFolder == nil, line.contains("Logging to /") {
            unityFolder = UnityPreferences.folder(in: line)
        }
        if gameRunning, lineIsGraphicsRefusal(line), plays.recordGraphicsRefusal(at: Date()) {
            savePlays()
        }
        if gameRunning, plays.running?.graphicsRefusedAt != nil {
            textureExit.record(line)
        }
        if gameRunning, !closingFailedLaunch, !stopAsked, closeAsked == nil, let id = playing ?? launching,
           launching != nil || loadWatch != nil || now < watchStartupUntil {
            let name = line.hasSuffix(": Error") ? lastLibrary?.games[id]?.name : nil
            launchFailure.record(line, at: now, gameName: name, launchXFrames: launching != nil ? session.xFrames : nil)
            if loadWatch == nil, playing == id, launchFailure.pending, let game = lastLibrary?.games[id] {
                watchLoading(game, initialXFrames: session.xFrames, initialGPUFrames: session.gameFrames,
                             failureOnly: true)
            }
        }
        if !steamForGames, (launching != nil || playing != nil), lineNeedsSteamClient(line) {
            steamClientMissing = true
        }
    }

    private let graphicsRefusal = "The game requested more graphics memory than was available. Vulkan refused the allocation."

    private func gameExited(_ game: Game, status: Int32, started: Date, initialGPUFrames: UInt64,
                            initialXFrames: UInt64) {
        let starting = launching == game.id
        let failedStart = closingFailedLaunch && (starting || playing == game.id)
        let launchDetail = starting || launchFailure.pending ? launchFailure.detail(at: now, exitStatus: status) : nil
        let graphicsDetail = plays.running?.recentGraphicsRefusal(at: Date()) == true ? graphicsRefusal : nil
        let detail = failedStart ? launchFailure.reason : launchDetail ?? graphicsDetail
        let silent = stopAsked || closeAsked == game.id || (closingFailedLaunch && !failedStart)
        closingFailedLaunch = false
        let drewFrames = session.gameFrames > initialGPUFrames || session.xFrames >= initialXFrames + 10
        let failedLookup = starting && !drewFrames && !silent && launchFailure.failedExecutableLookup(at: now, exitStatus: status)
        let offerSteam = shouldOfferSteamForGames(steamForGames: steamForGames, steamMissing: steamClientMissing,
                                                  drewFrames: drewFrames, stopping: silent)
        steamClientMissing = false
        stopLoadingWatch()
        launching = nil
        playing = nil
        TouchControls.shared.gameEnded()
        gameRunning = false
        playingSince = nil
        padGame = nil
        pinguin_gamepad_set_guest_pad(true)
        endSteamGame()
        resolution.gameEnded()
        session.endGameScreen()
        if root?.screenInFront == true { root?.showScreen(false, animated: true) }
        let seconds = Date().timeIntervalSince(started)
        let end: GameEnd
        if !silent && status == 0 && graphicsDetail != nil && textureExit.confirmed(for: game.name) {
            end = .textureFailure
        } else if !silent && (failedStart || (status == 0 && launchFailure.textureError && launchDetail != nil)) {
            end = .failedLaunch
        } else {
            end = GameEnd(status: status, seconds: seconds, closedByPlayer: silent,
                          beforeFirstFrame: starting && !drewFrames)
        }
        closeAsked = nil
        log?("MetalDeck: \(game.name) ended with status \(status) after \(Int(seconds)) s"
             + (end == .quit ? "" : ", told to the player as \(end)"))
        if sessionStale { restartStaleSession() }
        if offerSteam {
            log?("MetalDeck: \(game.name) asked for Steam while Steam for games is off")
            ask?(steamNeededPrompt(game) { [weak self] in
                guard let self else { return }
                self.ask?(steamForGamesNotice(self))
            })
        } else if let prompt = gameEndPrompt(game, end: end, detail: detail) {
            ask?(prompt)
        }
        let crash: String?
        if case .crashed = end { crash = unityFolder } else { crash = nil }
        endPlay(started: status != -1 && !failedLookup, unityCrash: crash)
        onGameEnded?(game.id)
        queueFoundUpdates()
        startNextUpdate()
        checkSession(.gameEnded)
    }

    func install(_ game: Game) {
        if game.updating {
            update(game)
            return
        }
        guard storeState.isSignedIn, game.canRunHere, downloads[game.id] == nil, !uninstalling.contains(game.id)
        else { return }
        updateRuns.remove(game.id)
        var pending = game
        pending.install = .downloading(done: 0, total: game.details.disk)
        installSteamRuntime(for: [pending])
        let resuming: (Int64, Int64)? = {
            if case .downloading(let done, let total) = game.install, done > 0, total > 0 { return (done, total) }
            return nil
        }()
        download(game.id, name: game.name, total: game.details.disk, listedWhenDone: true, resuming: resuming)
    }

    // MARK: Play history

    private static var playsURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MetalDeck/plays.json")
    }

    init() {
        plays = PlayHistory.read(Self.playsURL)
        if let session = plays.running {
            interruptedGame = session
            plays.closeInterrupted()
            try? plays.write(Self.playsURL)
        }
    }

    func addingPlays(to library: Library) -> Library {
        library.adding(plays)
    }

    var playedHere: Int { plays.secondsHere }

    // Written before going on: MetalDeck may be closed right after.
    private func savePlays() {
        let (kept, url) = (plays, Self.playsURL)
        do {
            try Self.playsWriter.sync { try kept.write(url) }
        } catch {
            log?("MetalDeck: what was played could not be saved: \(error.localizedDescription)")
        }
    }

    private func playsChanged(starting: Bool = false) {
        savePlays()
        onPlaysChanged?(starting)
    }

    private func steamHeard(_ appid: UInt32) {
        plays.steamHeard(appid)
        savePlays()
    }

    private func recordGameMemory(warning: Bool = false) {
        guard plays.running != nil else { return }
        let available = Int(os_proc_available_memory() / 1_048_576)
        if plays.recordMemory(availableMiB: available, warning: warning, unityFolder: unityFolder) {
            log?("MetalDeck: game memory: \(available) MiB left, system warning \(warning)")
            savePlays()
        }
    }

    private func watchPlay() {
        playWatch?.cancel()
        playWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.plays.stillRunning(at: Date())
                _ = self.plays.recordMemory(availableMiB: Int(os_proc_available_memory() / 1_048_576),
                                            unityFolder: self.unityFolder)
                // Off the main thread while the game runs.
                let (kept, url) = (self.plays, Self.playsURL)
                Self.playsWriter.async { try? kept.write(url) }
            }
        }
    }

    // The game closed, or never started.
    private func endPlay(started: Bool = true, unityCrash: String? = nil) {
        guard plays.running != nil else { return }
        playWatch?.cancel()
        playWatch = nil
        if started { plays.end(at: Date(), unityCrash: unityCrash) } else { plays.drop() }
        playsChanged()
        // Steam has counted a session it was told about by then.
        refreshPlayTimes(after: PlayHistory.steamSettles + 15)
    }

    // Steam's play times for the account. Not while a game runs: a figure taken then would already hold part of it.
    private func refreshPlayTimes(after delay: TimeInterval = 0) {
        let run = storeRun
        Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard let self, self.storeRun == run, self.storeState.isSignedIn, self.plays.running == nil else { return }
            let asked = Date()
            let answer = await StoreBridge.playTimes()
            guard self.storeRun == run else { return }
            guard let answer else {
                self.log?("MetalDeck: Steam gave no play times")
                return
            }
            self.plays.steamAnswered(answer, asked: asked)
            self.log?("MetalDeck: Steam gave play times for \(answer.count) games")
            self.playsChanged()
        }
    }

    // MARK: Updates

    // Steam has another public build of the installed game than the one on disk, by its last answer.
    func hasUpdate(_ game: Game) -> Bool {
        updateAvailable(game, current: outdated[game.id])
    }

    // The game's update runs or waits its turn: it can't start meanwhile.
    func updateInProgress(_ appid: UInt32) -> Bool {
        updateQueue.contains(appid) || (downloads[appid] != nil && updateRuns.contains(appid))
    }

    private var updatesRunning: Set<UInt32> { Set(downloads.keys).intersection(updateRuns) }

    func setAutoUpdate(_ on: Bool) {
        guard on != autoUpdate else { return }
        autoUpdate = on
        UserDefaults.standard.set(on, forKey: Self.autoUpdateKey)
        log?("MetalDeck: updating games by themselves \(on ? "on" : "off")")
        if on { queueFoundUpdates() }
    }

    private static func readAutoUpdate() -> Bool {
        UserDefaults.standard.object(forKey: autoUpdateKey) as? Bool ?? true
    }

    private static func readPausedUpdates() -> Set<UInt32> {
        Set((UserDefaults.standard.stringArray(forKey: pausedUpdatesKey) ?? []).compactMap { UInt32($0) })
    }

    private func setPaused(_ appid: UInt32, _ paused: Bool) {
        guard pausedUpdates.contains(appid) != paused else { return }
        if paused { pausedUpdates.insert(appid) } else { pausedUpdates.remove(appid) }
        UserDefaults.standard.set(pausedUpdates.sorted().map(String.init), forKey: Self.pausedUpdatesKey)
    }

    // One request to Steam for all the installed games. Its answer replaces the last one; no answer leaves it, and
    // nothing is said that Steam didn't say.
    func checkUpdates() {
        guard storeState.isSignedIn, !checkingUpdates, let games = lastLibrary?.games.values else { return }
        let installed = installedBuilds(Array(games))
        checkingUpdates = true
        updateAttempt = Date()
        let run = storeRun
        Task { [weak self] in
            let found = await StoreBridge.checkUpdates(installed: installed)
            guard let self else { return }
            self.checkingUpdates = false
            guard self.storeRun == run else { return }
            guard let found else {
                self.log?("MetalDeck: Steam gave no answer about the games' updates")
                return
            }
            self.checkedUpdates = true
            self.outdated = Dictionary(found.map { ($0.appId, $0.current) }, uniquingKeysWith: { $1 })
            self.log?("MetalDeck: update check: \(installed.count) installed, \(found.count) out of date")
            self.queueFoundUpdates()
        }
    }

    // While MetalDeck is open, and nothing is being played.
    private func watchUpdates() {
        updateWatch?.cancel()
        let run = storeRun
        updateWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.updateCheckSeconds * 1_000_000_000)
                guard let self, self.storeRun == run else { return }
                if self.playing == nil && self.launching == nil { self.checkUpdates() }
            }
        }
    }

    // What a check found, and an update MetalDeck's closing stopped, go in the queue by themselves when the setting is on
    // and nothing plays. The queue is started whenever this runs, so one that waited on a launch that failed goes on.
    private func queueFoundUpdates() {
        if autoUpdate, playing == nil, launching == nil, storeState.isSignedIn, let games = lastLibrary?.games {
            let due = autoUpdates(games: games, current: outdated, skipped: updatesNotRetried.union(pausedUpdates),
                                  waiting: updateQueue, running: updatesRunning)
            if !due.isEmpty {
                updateQueue += due
                log?("MetalDeck: \(due.count) update(s) queued")
            }
        }
        startNextUpdate()
    }

    // The Update button, and Resume on an update stopped part way: it takes its turn behind a running one. A game being
    // played waits for it to end.
    func update(_ game: Game) {
        guard storeState.isSignedIn, game.canRunHere, downloads[game.id] == nil, !updateQueue.contains(game.id),
              !uninstalling.contains(game.id), hasUpdate(game) || game.updating else { return }
        updatesNotRetried.remove(game.id)
        setPaused(game.id, false)
        notice = nil
        updateQueue.append(game.id)
        startNextUpdate()
    }

    private func dequeueUpdate(_ appid: UInt32) -> Bool {
        guard updateQueue.contains(appid) else { return false }
        updateQueue.removeAll { $0 == appid }
        updatesNotRetried.insert(appid)
        return true
    }

    private func startNextUpdate() {
        let busy = Set([playing, launching].compactMap { $0 })
        guard let next = nextUpdate(queue: updateQueue, running: updatesRunning, busy: busy) else { return }
        updateQueue.removeAll { $0 == next }
        guard let game = lastLibrary?.games[next], game.canRunHere, storeState.isSignedIn, downloads[next] == nil,
              !uninstalling.contains(next) else {
            startNextUpdate()
            return
        }
        updateRuns.insert(next)
        let resuming: (Int64, Int64)? = {
            if game.updating, case .downloading(let done, let total) = game.install, done > 0, total > 0 {
                return (done, total)
            }
            return nil
        }()
        download(next, name: game.name, total: game.details.disk, listedWhenDone: true, update: true, resuming: resuming)
    }

    func keptLaunch(for game: Game) -> LaunchEntry? {
        rememberedLaunch(launchChoices[game.id], in: game.launches)
    }

    // Play's question for a game with several launch entries. Its checkbox starts ticked when a choice is kept, so
    // the game page's Change can also forget it.
    func chooseLaunch(_ game: Game) {
        guard game.launches.count > 1, let ask else { return }
        let flag = PromptFlag("Always start this way", on: keptLaunch(for: game) != nil)
        ask(launchPrompt(game, flag: flag) { [weak self] entry in
            guard let self else { return }
            guard let entry else {
                if !flag.on { self.rememberLaunch(nil, for: game.id) }
                return
            }
            self.rememberLaunch(flag.on ? entry : nil, for: game.id)
            self.play(game, with: entry)
        })
    }

    // The game page's Launch Options: one entry chosen there, kept for next time when its switch is on.
    func play(_ game: Game, with entry: LaunchEntry, keeping: Bool) {
        rememberLaunch(keeping ? entry : nil, for: game.id)
        play(game, with: entry)
    }

    // The switch alone: on keeps the entry Play would take, off forgets it.
    func keepLaunch(_ entry: LaunchEntry?, for game: Game) {
        rememberLaunch(entry, for: game.id)
    }

    private func play(_ game: Game, with entry: LaunchEntry, warn: Bool = true) {
        var chosen = game
        chosen.launch = entry
        chosen.launches = []
        play(chosen, warn: warn)
    }

    private func rememberLaunch(_ entry: LaunchEntry?, for appid: UInt32) {
        launchChoices[appid] = entry.map(launchKey)
        let stored = Dictionary(uniqueKeysWithValues: launchChoices.map { (String($0.key), $0.value) })
        UserDefaults.standard.set(stored, forKey: Self.launchChoicesKey)
    }

    private static func readLaunchChoices() -> [UInt32: String] {
        let stored = UserDefaults.standard.dictionary(forKey: launchChoicesKey) as? [String: String] ?? [:]
        return Dictionary(uniqueKeysWithValues: stored.compactMap { key, value in UInt32(key).map { ($0, value) } })
    }

    // The Steam runtime Linux games need: what its manifest says, its build, and whether its folder has anything in it.
    var steamRuntime: (state: InstallState, build: UInt64, folderThere: Bool) {
        let state = SteamLibrary.installState(appid: steamRuntimeAppID, steamRoot: steamRootURL, guestRoot: guestRoot)
        guard case .installed(let dir, _) = state else { return (state, 0, false) }
        let build = SteamLibrary.installedBuild(appid: steamRuntimeAppID, steamRoot: steamRootURL, guestRoot: guestRoot)
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: guestRoot.appendingPathComponent(dir).path))
        return (state, build, !(entries ?? []).isEmpty)
    }

    // The space installing the game takes, with the runtimes when they come too, and the space left for it.
    func installSpace(for game: Game) -> InstallSpace {
        var pending = game
        pending.install = .downloading(done: 0, total: game.details.disk)
        let runtimeBytes: Int64 = storeState.isSignedIn ? steamRuntimes.reduce(0) { sum, runtime in
            guard !steamRuntimesTried.contains(runtime.id) else { return sum }
            let state = SteamLibrary.installState(appid: runtime.id, steamRoot: steamRootURL, guestRoot: guestRoot)
            return sum + (steamRuntimeNeeded(state, games: [pending]) ? runtime.disk : 0)
        } : 0
        let total = (try? guestRoot.resourceValues(forKeys: [.volumeTotalCapacityKey]))?.volumeTotalCapacity
        return InstallSpace(game: game.details.disk, runtime: runtimeBytes, free: freeSpace(),
                            total: total.flatMap { $0 > 0 ? Int64($0) : nil })
    }

    // What iOS would free for an app the user installs, less what the downloads running now still write.
    private func freeSpace() -> Int64? {
        let key = URLResourceKey.volumeAvailableCapacityForImportantUsageKey
        guard let free = (try? guestRoot.resourceValues(forKeys: [key]))?.volumeAvailableCapacityForImportantUsage,
              free > 0 else { return nil }
        let pending = downloads.reduce(Int64(0)) { sum, entry in
            let (appid, download) = entry
            let fallback = steamRuntimes.first { $0.id == appid }?.disk ?? 0
            let total = download.total > 0 ? download.total : fallback
            return sum + max(0, total - download.done)
        }
        return max(0, free - pending)
    }

    // The library as the home read it: a Linux game on disk brings the runtime, as with the Steam client.
    func libraryRead(_ library: Library) {
        installSteamRuntime(for: Array(library.games.values))
        lastLibrary = library
        if let previous = interruptedGame, let game = library.games[previous.appid] {
            interruptedGame = nil
            let lastSeen = max(previous.seen, previous.graphicsRefusedAt ?? previous.seen)
            let detail = previous.recentGraphicsRefusal(at: lastSeen) ? graphicsRefusal : nil
            if !gameRunning, launching == nil,
               let prompt = gameEndPrompt(game, end: .interrupted, detail: detail, lowMemory: previous.lowMemory == true) {
                log?("MetalDeck: previous session interrupted while playing \(game.name)")
                ask?(prompt)
            }
        }
        // Until a check is answered, each read of the library tries again, no more than every two minutes.
        if !checkedUpdates, updateAttempt.map({ Date().timeIntervalSince($0) > 120 }) ?? true { checkUpdates() }
        queueFoundUpdates()
    }

    // Once per runtime each time MetalDeck opens: a failed or cancelled runtime download is not started again behind
    // the player.
    private func installSteamRuntime(for games: [Game]) {
        guard storeState.isSignedIn else { return }
        for runtime in steamRuntimes {
            guard !steamRuntimesTried.contains(runtime.id), downloads[runtime.id] == nil else { continue }
            let state = SteamLibrary.installState(appid: runtime.id, steamRoot: steamRootURL, guestRoot: guestRoot)
            guard steamRuntimeNeeded(state, games: games) else { continue }
            steamRuntimesTried.insert(runtime.id)
            let resuming: (Int64, Int64)? = {
                if case .downloading(let done, let total) = state, done > 0, total > 0 { return (done, total) }
                return nil
            }()
            download(runtime.id, name: runtime.name, total: 0, listedWhenDone: false, resuming: resuming)
        }
    }

    private func download(_ appid: UInt32, name: String, total: Int64, listedWhenDone: Bool, update: Bool = false,
                          resuming: (done: Int64, total: Int64)? = nil) {
        let free = freeSpace()
        if let resuming, resuming.done > 0, resuming.total > 0 {
            downloads[appid] = StoreDownload(done: resuming.done, total: resuming.total, phase: resumingPhase)
        } else {
            downloads[appid] = StoreDownload(done: 0, total: total, phase: "preparing")
        }
        downloadOrder.removeAll { $0 == appid }
        downloadOrder.append(appid)
        completed.removeAll { $0 == appid }
        meters[appid] = DownloadMeter()
        ScreenAwake.keep(.downloads, true)
        notice = nil
        let freeText = free.map { formatSize(bytes: $0) } ?? "unknown"
        log?("MetalDeck: native \(update ? "update" : "install") started for \(name) (\(appid)), \(freeText) free")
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
                freeBytes: free, onProgress: reportProgress
            )
            guard let self else { return }
            let verb = update ? "update" : "install"
            switch outcome {
            case .ok: self.log?("MetalDeck: \(update ? "updated" : "installed") \(name)")
            case .cancelled: self.log?("MetalDeck: cancelled \(verb) of \(name)")
            case .failed(let err): self.log?("MetalDeck: \(verb) failed for \(name): \(err)")
            }
            if update {
                if case .ok = outcome {
                    self.updatesNotRetried.remove(appid)
                    self.setPaused(appid, false)
                } else {
                    self.updatesNotRetried.insert(appid)
                }
            }
            // The download stays listed until the library shows what it left on disk.
            self.libraryChanged { [weak self] in
                guard let self else { return }
                self.downloads.removeValue(forKey: appid)
                self.downloadOrder.removeAll { $0 == appid }
                self.meters.removeValue(forKey: appid)
                ScreenAwake.keep(.downloads, !self.downloads.isEmpty)
                // However a cancelled download ended, even finished just before the stop reached it, its files go.
                if self.cancelling.contains(appid) {
                    self.uninstall(appid, name: name)
                    return
                }
                switch outcome {
                case .ok:
                    if listedWhenDone { self.completed.insert(appid, at: 0) }
                    if isSteamRuntime(appid) { self.restartStaleSession() }
                    if self.notice?.kind != .problem { self.notice = .done("\(name) is \(update ? "updated" : "installed")") }
                case .cancelled:
                    if isSteamRuntime(appid), self.sessionStale { self.restartStaleSession() }
                case .failed(let err):
                    if isSteamRuntime(appid), self.sessionStale { self.restartStaleSession() }
                    self.notice = .problem(installErrorText(err, name: name, updating: update))
                }
                self.startNextUpdate()
            }
        }
    }

    private func libraryChanged(then done: @escaping () -> Void) {
        if let onLibraryChanged { onLibraryChanged(done) } else { done() }
    }

    func cancelInstall(_ appid: UInt32) {
        if dequeueUpdate(appid) { return }
        guard downloads[appid] != nil else { return }
        if updateRuns.contains(appid) {
            updatesNotRetried.insert(appid)
            setPaused(appid, true)
        }
        StoreBridge.cancelInstall(appId: appid)
        log?("MetalDeck: cancelling install \(appid)")
    }

    // Cancel: a game's download stops if it runs, then its files go as an uninstalled game's do.
    func cancelDownload(_ game: Game) {
        let appid = game.id
        guard !isSteamRuntime(appid), !cancelling.contains(appid), !uninstalling.contains(appid) else { return }
        // An update only stops: the game stays installed at the build it has, and the update waits to be resumed.
        if game.updating || updateInProgress(appid) {
            cancelInstall(appid)
            return
        }
        cancelling.insert(appid)
        if downloads[appid] != nil {
            cancelInstall(appid)
        } else {
            uninstall(appid, name: game.name)
        }
    }

    func uninstall(_ game: Game) {
        uninstall(game.id, name: game.name)
    }

    private func uninstall(_ appid: UInt32, name: String) {
        guard playing != appid, launching != appid, downloads[appid] == nil, !uninstalling.contains(appid) else {
            cancelling.remove(appid)
            return
        }
        updateQueue.removeAll { $0 == appid }
        updateRuns.remove(appid)
        setPaused(appid, false)
        uninstalling.insert(appid)
        let steamRoot = steamRootPath
        let guestLib = "/home/deck/.local/share/Steam"
        // Stores keeps a download's resume journal in a folder per app under the journal directory. A new install
        // skips what the journal has as written, so it goes before the files do.
        let journal = journalDirURL.appendingPathComponent(String(appid))
        Task { [weak self] in
            await Task.detached { _ = try? FileManager.default.removeItem(at: journal) }.value
            let result = await StoreBridge.uninstallApp(appId: appid, steamRoot: steamRoot,
                                                        libraryHost: steamRoot, libraryGuest: guestLib)
            guard let self else { return }
            switch result {
            // No app manifest: a download stopped while it prepared left nothing on disk.
            case .success, .failure(.message("not_installed")):
                self.log?("MetalDeck: uninstalled \(name)")
                self.libraryChanged { [weak self] in
                    self?.uninstalling.remove(appid)
                    self?.cancelling.remove(appid)
                    self?.completed.removeAll { $0 == appid }
                }
            case .failure(let err):
                self.uninstalling.remove(appid)
                self.cancelling.remove(appid)
                self.log?("MetalDeck: uninstall failed for \(name): \(err.localizedDescription)")
                self.notice = .problem("Could not uninstall \(name): \(err.localizedDescription)")
            }
        }
    }

    func closeGame() {
        guard !closingFailedLaunch else { return }
        closeAsked = playing ?? launching
        if !engine.stopSteamGame(done: { _ in }) {
            launching = nil
            gameRunning = false
            resolution.gameEnded()
            endPlay()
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

    var downloadLimit: UInt64 { limitOn ? limitValue : 0 }

    // Turns the limit on at a value typed by touch or with the controller. It reaches the downloads already running.
    func setDownloadLimit(bytes: UInt64) {
        guard bytes > 0 else { return }
        limitOn = true
        limitValue = bytes
        saveLimit()
    }

    func setSpeedUnit(_ unit: SpeedUnit) {
        guard unit != speedUnit else { return }
        speedUnit = unit
        UserDefaults.standard.set(unit.rawValue, forKey: Self.speedUnitKey)
    }

    // Off keeps the value for next time.
    func turnDownloadLimitOff() {
        guard limitOn else { return }
        limitOn = false
        saveLimit()
    }

    private func saveLimit() {
        UserDefaults.standard.set(limitOn, forKey: Self.limitOnKey)
        UserDefaults.standard.set(Int(clamping: limitValue), forKey: Self.limitBytesKey)
        StoreBridge.setDownloadLimit(bytesPerSecond: downloadLimit)
        log?("MetalDeck: download speed limit \(limitOn ? formatSpeed(Double(limitValue), unit: speedUnit) : "off")")
    }

    private static func readLimit() -> (on: Bool, bytes: UInt64) {
        let defaults = UserDefaults.standard
        return keptLimit(on: defaults.object(forKey: limitOnKey) as? Bool,
                         bytes: defaults.object(forKey: limitBytesKey) as? Int,
                         tenths: defaults.object(forKey: limitTenthsKey) as? Int,
                         legacyBytes: defaults.integer(forKey: legacyLimitKey))
    }

    // Turning it on or off restarts the game session, which takes the Steam client folder when it starts.
    func setSteamForGames(_ on: Bool) {
        guard on != steamForGames else { return }
        steamForGames = on
        UserDefaults.standard.set(on, forKey: Self.steamForGamesKey)
        log?("MetalDeck: Steam for games \(on ? "on" : "off")")
        if playing == nil && launching == nil && window != nil { restartEngine() }
    }

    private func endSteamGame() {
        guard steamGame != nil else { return }
        steamGame = nil
        let playing = steamPlaying
        steamPlaying = nil
        Task {
            await playing?.value
            await StoreBridge.steamEnd()
        }
    }

    private func configureSteamService() {
        if steamForGames && stageSteamClient() {
            engine.steamClientDirectory = Self.steamClientGuestDirectory
            engine.steamClientDirectory32 = Self.steamClientGuestDirectory32
            if !steamServing {
                steamServing = engine.listenGuestUnixPath(Self.steamServiceGuestPath, accept: Self.steamAcceptor())
                log?(steamServing ? "MetalDeck: Steam for games on: steamclient.so in \(Self.steamClientGuestDirectory) "
                                    + "and \(Self.steamClientGuestDirectory32), service at \(Self.steamServiceGuestPath)"
                                  : "MetalDeck: the Steam service could not listen in the guest")
            }
        } else {
            engine.steamClientDirectory = nil
            engine.steamClientDirectory32 = nil
            if steamServing {
                engine.stopGuestUnixPath(Self.steamServiceGuestPath)
                steamServing = false
            }
        }
    }

    // Runs on the connecting guest's thread.
    private nonisolated static func steamAcceptor() -> (Int32) -> Void {
        { fd in
            if !StoreBridge.steamServe(fd: fd) { close(fd) }
        }
    }

    // The bundle's 64-bit and 32-bit steamclient.so in the guest root, rewritten only when changed.
    private func stageSteamClient() -> Bool {
        let ok64 = stageSteamClient(resource: "steamclient", into: Self.steamClientGuestDirectory)
        let ok32 = stageSteamClient(resource: "steamclient32", into: Self.steamClientGuestDirectory32)
        return ok64 && ok32
    }

    private func stageSteamClient(resource: String, into guestDirectory: String) -> Bool {
        guard let source = Bundle.main.url(forResource: resource, withExtension: "so"),
              let bytes = try? Data(contentsOf: source) else {
            log?("MetalDeck: \(resource).so is missing from the app")
            return false
        }
        let folder = guestRoot.appendingPathComponent(String(guestDirectory.dropFirst()))
        let target = folder.appendingPathComponent("steamclient.so")
        if (try? Data(contentsOf: target)) == bytes { return true }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let partial = folder.appendingPathComponent("steamclient.so.part")
            try bytes.write(to: partial)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: partial.path)
            guard rename(partial.path, target.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return true
        } catch {
            log?("MetalDeck: \(resource).so could not be placed in the guest: \(error.localizedDescription)")
            return false
        }
    }

    private func restartStaleSession() {
        sessionStale = true
        guard playing == nil, launching == nil, window != nil,
              !steamRuntimes.contains(where: { downloads[$0.id] != nil }) else { return }
        sessionStale = false
        log?("MetalDeck: restarting the game session for Steam Linux Runtime")
        suspend { [weak self] in self?.startSession() }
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
