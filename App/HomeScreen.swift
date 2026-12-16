import SwiftUI
import UIKit

enum HomeCover: String, Identifiable {
    case signIn
    var id: String { rawValue }
}

extension HomeSection {
    var title: String {
        switch self {
        case .home: return "Home"
        case .library: return "Library"
        case .downloads: return "Downloads"
        case .settings: return "Settings"
        }
    }
}

// What the home's screens and menus ask for, by touch as with the controller, and the startup's end: InputRouter does
// each.
@MainActor
protocol HomeActions: AnyObject {
    func openMenu()
    func openQuick()
    func dismissMenus()
    func choose(_ item: SideMenuItem)
    func choose(_ item: PowerItem)
    func primary(_ game: Game)
    func secondary(_ game: Game)
    func downloadAction(_ appid: UInt32)
    func showKeyboard()
    func startupEnded()
}

@MainActor
final class HomeState: ObservableObject {
    @Published private(set) var library = Library()
    var libraryRead: ((Library) -> Void)?
    // MetalDeck's log, from any thread.
    var log: (@Sendable (String) -> Void)?
    // The library as read from Steam's files; `library` is it with what was played added.
    private var filesLibrary = Library()
    var withPlays: ((Library) -> Library)?
    // The side of the screen the notch or Dynamic Island is on, from how the phone is held.
    @Published private(set) var housing: HousingSide?
    // The content fades out on its way to the housing's new side, with Reduce Motion.
    @Published private(set) var housingHidden = false
    private var housingRead: HousingSide?
    @Published var focus = FocusGrid(rowCounts: [0, 0, 0])
    @Published var page: UInt32? { didSet { pageChanged(from: oldValue) } }
    // The page shows the store's whole text instead of its summary.
    @Published var aboutOpen = false
    @Published var pageFocus = PageFocus()
    // The panel over one of the page's tools, and the option the controller is on in it.
    @Published var pageMenu: PageMenu?
    @Published var pageMenuFocus = 0
    // The screenshot shown full screen over the page.
    @Published var viewer: Int?
    @Published private(set) var store: [UInt32: StoreDetails] = [:]
    @Published private(set) var storeLoading: Set<UInt32> = []
    @Published private(set) var section = HomeSection.home
    @Published private(set) var libraryTab = LibraryTab.all
    @Published private(set) var librarySort = LibrarySort.name
    @Published var query = "" { didSet { if query != oldValue { refreshShelf(resetFocus: true) } } }
    @Published var keyboardOpen = false
    @Published var keyboard = PadKeyboard()
    @Published var grid = GridFocus(count: 0, columns: 5)
    @Published private(set) var shelf: [Game] = []
    // Asks the library screen to put the search field's cursor in, for touch.
    @Published var wantsSearchField = false
    @Published var extras = LibraryExtras(favorites: HomeState.savedFavorites) {
        didSet { extrasChanged(from: oldValue) }
    }
    // The place in the library's left column the controller is on; nil while it is on the games.
    @Published var sidebarFocus: LibrarySidebarItem?
    // Which way the last change of tab or collection went, for the games' transition.
    @Published private(set) var shelfMove = ShelfMove.down
    // Where Back goes from Settings.
    private var settingsReturn = HomeSection.home
    // PS: the side menu; PS held: quick access; Power over the side menu.
    @Published var menuOpen = false
    @Published var menuFocus = 0
    @Published var quickOpen = false
    @Published var quickFocus = 0
    // Quick settings open on the tab used last.
    @Published var quickTab = QuickTab(rawValue: UserDefaults.standard.integer(forKey: QuickTab.key)) ?? .performance {
        didSet {
            UserDefaults.standard.set(quickTab.rawValue, forKey: QuickTab.key)
            if quickTab != oldValue { quickTabStep = quickTab.rawValue > oldValue.rawValue ? 1 : -1 }
        }
    }
    // The way the last tab change went, for the rows to come in from that side.
    @Published private(set) var quickTabStep = 1
    @Published var powerOpen = false
    @Published var powerFocus = PowerItem.cancel
    // The game whose menus are drawn over it, until they have faded out.
    @Published var overlay: UInt32?
    // A game starting over the home (LaunchCurtain).
    @Published var launchShow: LaunchShow?
    var startingGame: UInt32? { launchShow.flatMap { $0.back ? nil : $0.game } }
    @Published var downloadsFocus = ItemFocus<UInt32>()
    @Published var settingsPlace = SettingsPlace()
    @Published var downloadsPlace = DownloadsPlace()
    // Sign-in, Diagnostics or Logs over the home: the controller leaves the home alone meanwhile.
    @Published var cover: HomeCover?
    var modalOpen: Bool { cover != nil || consoleOpen || whatsNew != nil }
    // What a version brought, over the home: once after an update, or from About.
    @Published var whatsNew: WhatsNewState?
    // About's hidden console, over everything until a tap or a button closes it.
    @Published var consoleOpen = false
    // The console closes only once it has printed everything: the taps that opened it may still be coming.
    var consolePrinted = false
    private var versionTaps = VersionTaps()

    func closeConsole() {
        guard consolePrinted else { return }
        Feedback.play(.back)
        consoleOpen = false
    }

    // From the fourth tap on Version each one ticks; the seventh opens the console.
    func versionTapped() {
        if versionTaps.tap(at: Date()) {
            Feedback.play(.select)
            consolePrinted = false
            consoleOpen = true
        } else if versionTaps.count >= 4 {
            Feedback.play(.move)
        }
    }
    // The sign-in page's work while the page is up, for the controller.
    weak var signInFlow: SignInFlow?
    // A question over everything on the home, and the answer the controller is on.
    @Published private(set) var prompt: Prompt?
    @Published var promptFocus = 0
    @Published private(set) var booting = false
    private var bootTimeUp = false
    private var codeMemoryReady = false
    // The startup's animation's start in media time, once the render server has it.
    private var bootStart: CFTimeInterval?
    private var afterBootStart: [() -> Void] = []
    // The startup's fade-out: it still takes every press, so none reaches the home before the home shows.
    private(set) var bootFading = false
    @Published var quitting = false
    // A check or a test session runs (HomeModel.busy).
    @Published var busy = false
    @Published private(set) var loaded = false
    @Published private(set) var steamList = SteamListWatch()
    weak var actions: HomeActions?
    let settings = EngineSettings()
    var libraryOpen: Bool { section == .library }
    private var reloads = ReloadQueue()
    private var remoteGames: [StoreLibraryGame] = []
    private let engine = MetalSessionController.engine

    static let rowTitles = ["Recent", "Installed", "Ready to install"]

    var rows: [[Game]] { [library.recent, library.installed, library.readyToInstall] }

    static let storeClient: StoreClient = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 10
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration)
        return StoreClient(directory: caches.appendingPathComponent("store")) { url in
            let (data, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            return data
        }
    }()

    var shelfGame: Game? { shelf.indices.contains(grid.index) ? shelf[grid.index] : nil }

    // The startup, unless Settings turned it off. The home ends it on time whatever the animation does, once Pinguin's
    // code memory is authorised.
    func startBoot() {
        guard settings.startupShown else { return }
        booting = true
        if UIAccessibility.isReduceMotionEnabled {
            bootTimeUpAfter(BootScreen.calmLength)
        } else {
            StartupFeedback.prepare()
        }
    }

    // The render server has the whole animation from here on; the sound and taps are set for their times.
    func bootCommitted(start: CFTimeInterval) {
        guard booting, bootStart == nil else { return }
        bootStart = start
        let now = CACurrentMediaTime()
        StartupClock.mark("animation committed")
        StartupClock.mark("animation starts", at: CFAbsoluteTimeGetCurrent() + start - now)
        StartupFeedback.start(at: start + BootFrame.ignition - BootFrame.soundHit)
        if StartupFeedback.needsFallbackTap {
            DispatchQueue.main.asyncAfter(deadline: .now() + start + BootFrame.ignition - now) { [weak self] in
                if self?.booting == true { Feedback.tap(.launch) }
            }
        }
        bootTimeUpAfter(start + BootScreen.length - now)
        runAfterBootStart()
    }

    // At once, unless the startup's animation has yet to reach the render server: the debugger stops the whole process
    // while it authorises the code memory, and only what the render server already has plays on meanwhile. Not later
    // than half a second, as StikDebug keeps a core busy until it is asked.
    func afterBootStart(_ action: @escaping () -> Void) {
        guard booting, bootStart == nil, !UIAccessibility.isReduceMotionEnabled else { return action() }
        afterBootStart.append(action)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.runAfterBootStart() }
    }

    private func runAfterBootStart() {
        let actions = afterBootStart
        afterBootStart = []
        actions.forEach { $0() }
    }

    func codeMemoryAnswered() {
        codeMemoryReady = true
        endBootWhenReady()
    }

    private func bootTimeUpAfter(_ length: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + length) { [weak self] in
            self?.bootTimeUp = true
            self?.endBootWhenReady()
        }
    }

    private func endBootWhenReady() {
        if bootTimeUp && codeMemoryReady { endBoot() }
    }

    func endBoot() {
        guard booting else { return }
        runAfterBootStart()
        StartupFeedback.stop()
        bootFading = true
        withAnimation(.easeOut(duration: BootScreen.fade)) { booting = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + BootScreen.fade) { [weak self] in
            guard let self else { return }
            self.bootFading = false
            self.actions?.startupEnded()
        }
    }

    func ask(_ question: Prompt) {
        promptFocus = question.focusIndex
        prompt = question
    }

    // A side read while the content fades is taken when it comes back.
    func moveHousing(to side: HousingSide?) {
        housingRead = side
        guard !housingHidden else { return }
        switch housingMove(from: housing, to: side, calm: UIAccessibility.isReduceMotionEnabled) {
        case .none:
            break
        case .put:
            housing = side
        case .slide:
            withAnimation(.spring(response: 0.45, dampingFraction: 0.9)) { housing = side }
        case .fade:
            withAnimation(.easeOut(duration: 0.15)) { housingHidden = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self else { return }
                self.housing = self.housingRead
                withAnimation(.easeIn(duration: 0.2)) { self.housingHidden = false }
            }
        }
    }

    // nil: the cancel answer, or none when the question has no cancel.
    func answer(_ index: Int?) {
        guard let question = prompt, let index = index ?? question.cancel, question.choices.indices.contains(index),
              question.choices[index].enabled else { return }
        prompt = nil
        question.choices[index].run()
    }

    // A on what the controller stands on: an answer answers, the checkbox ticks.
    func pressPrompt() {
        guard let question = prompt, question.targets.indices.contains(promptFocus) else { return }
        switch question.targets[promptFocus] {
        case .choice(let index): answer(index)
        case .flag: toggleFlag()
        }
    }

    func toggleFlag() {
        guard let flag = prompt?.flag else { return }
        objectWillChange.send()
        flag.on.toggle()
    }

    // The game's menus go with it. The home stays on the screen the game was started from: the home, the library, the
    // game's page or its launch options.
    func gameEnded() {
        overlay = nil
        menuOpen = false
        quickOpen = false
        powerOpen = false
        reload()
    }

    private var glideAt: (duration: TimeInterval, time: TimeInterval)?

    // The controller's next move comes from a held direction, due after this long.
    func glide(_ duration: TimeInterval?) {
        glideAt = duration.map { ($0, CACurrentMediaTime()) }
    }

    // A held direction scrolls at an even pace from cover to cover, each move running into the next; a single move
    // or a tap settles on its cover.
    // Where the focused row has scrolled to, frame by frame, and the colours each cover lights the room with: kept out
    // of the published state, so only the room's lights redraw as they change.
    let rowScroll = RowScroll()
    let lightBook = LightBook()

    // A held direction is running through the games.
    var gliding: Bool {
        guard let glideAt else { return false }
        return CACurrentMediaTime() - glideAt.time < 0.1
    }

    var focusAnimation: Animation {
        if let glideAt, CACurrentMediaTime() - glideAt.time < 0.1 { return .linear(duration: glideAt.duration + 0.02) }
        return .spring(response: 0.35, dampingFraction: 0.9)
    }

    var focusedGame: Game? {
        let rows = rows
        guard rows.indices.contains(focus.row), rows[focus.row].indices.contains(focus.column) else { return nil }
        return rows[focus.row][focus.column]
    }

    var pageGame: Game? { page.flatMap { library.games[$0] } }
    var overlayGame: Game? { overlay.flatMap { library.games[$0] } }

    private var guestRoot: URL { engine.supportDirectory().appendingPathComponent("NativeRoot") }
    private var steamRoot: URL { guestRoot.appendingPathComponent("home/deck/.local/share/Steam") }

    func reload(then done: (() -> Void)? = nil) {
        if reloads.request(then: done) { read() }
    }

    private func read() {
        let (steam, guest, remote, carried) = (steamRoot, guestRoot, remoteGames, steamList.carried)
        Task.detached(priority: .utility) { [weak self] in
            let local = (try? SteamLibrary.load(steamRoot: steam, guestRoot: guest)) ?? Library()
            let merged = SteamLibrary.merge(local: local, remote: remote, steamRoot: steam, guestRoot: guest)
            await self?.apply(merged, carried: carried)
        }
    }

    func steamListAsked() {
        steamList.asked()
    }

    // Nil when Steam did not give the list.
    func applyRemote(_ games: [StoreLibraryGame]?) {
        steamList.answered(games != nil)
        guard let games else { return }
        remoteGames = games
        reload()
    }

    private func apply(_ fresh: Library, carried: Int) {
        filesLibrary = fresh
        let shown = withPlays?(fresh) ?? fresh
        replace(with: shown)
        loaded = true
        steamList.applied(carried)
        libraryRead?(shown)
        fetchMissingArt(fresh)
        let next = reloads.finished()
        next.done.forEach { $0() }
        if next.again { read() }
    }

    // A device whose Steam cache has no art for a game, as a fresh install, gets it from Steam's CDN; the library is
    // read again as it arrives.
    private func fetchMissingArt(_ fresh: Library) {
        let wanted = missingArt(fresh, remote: remoteGames)
        guard !wanted.isEmpty else { return }
        let cache = steamRoot.appendingPathComponent("appcache/librarycache")
        let log = log
        Task { [weak self] in
            await LibraryArt.shared.fetch(wanted, into: cache, log: log) { [weak self] in
                await self?.reload()
            }
        }
    }

    // Recent, the page and the library follow what was played, the covers gliding to their new places.
    func playsChanged() {
        let shown = withPlays?(filesLibrary) ?? filesLibrary
        guard loaded, shown != library else { return }
        withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : .spring(response: 0.45, dampingFraction: 0.88)) {
            replace(with: shown)
        }
        libraryRead?(shown)
    }

    // The focused game stays focused, in its row or in the row it moved to (Ready to install to Installed).
    private func replace(with loaded: Library) {
        guard loaded != library else { return }
        let focused = focusedGame?.id
        library = loaded
        focus.setRowCounts(rows.map(\.count))
        if let focused, focusedGame?.id != focused {
            let rows = rows
            let row = rows[focus.row].contains { $0.id == focused } ? focus.row
                : rows.firstIndex { $0.contains { $0.id == focused } }
            if let row, let column = rows[row].firstIndex(where: { $0.id == focused }) {
                focus.focus(row: row, column: column)
            }
        }
        refreshShelf(resetFocus: false)
    }

    private func pageChanged(from old: UInt32?) {
        guard page != old else { return }
        viewer = nil
        pageMenu = nil
        aboutOpen = false
        pageFocus = PageFocus()
        if let page { loadStore(page) }
    }

    func chooseManage(_ item: ManageItem, for game: Game) {
        Feedback.play(.select)
        pageMenu = nil
        switch item {
        case .launchOptions: pageFocus.show(.launch)
        case .favorite: extras.toggleFavorite(game.id)
        }
    }

    // The page shows appinfo's details at once and the store's when they come, from its cache or the network.
    private func loadStore(_ appid: UInt32) {
        guard store[appid] == nil, !storeLoading.contains(appid) else { return }
        storeLoading.insert(appid)
        Task { [weak self] in
            let details = await HomeState.storeClient.details(appid)
            guard let self else { return }
            self.storeLoading.remove(appid)
            if let details { self.store[appid] = details }
        }
    }

    func showShot(_ index: Int) {
        guard let count = page.flatMap({ store[$0] })?.screenshots.count, count > 0 else { return }
        let shot = min(max(index, 0), count - 1)
        guard shot != viewer else { return }
        viewer = shot
        pageFocus.focusShot(shot)
    }

    // One of the home's screens, from the side menu or a button: a page or the pad's keyboard over the last one goes.
    func show(_ section: HomeSection) {
        page = nil
        keyboardOpen = false
        if section != .library && !query.isEmpty { query = "" }
        switch section {
        case .library:
            sidebarFocus = nil
            refreshShelf(resetFocus: false)
        case .settings:
            if self.section != .settings {
                settingsPlace = SettingsPlace()
                settingsReturn = self.section == .library ? .library : .home
            }
        case .downloads:
            if self.section != .downloads { downloadsPlace = DownloadsPlace() }
        case .home:
            break
        }
        self.section = section
    }

    func openLibrary() {
        show(.library)
    }

    func openSearch(withPad: Bool) {
        show(.library)
        libraryTab = .all
        query = ""
        refreshShelf(resetFocus: true)
        if withPad {
            keyboard = PadKeyboard()
            keyboardOpen = true
        } else {
            wantsSearchField = true
        }
    }

    func closeLibrary() {
        show(.home)
    }

    func leaveSettings() {
        show(settingsReturn)
    }

    var settingsBackTitle: String { settingsReturn.title }

    func switchTab(_ tab: LibraryTab) {
        guard tab != libraryTab || extras.openCollection != nil else { return }
        shelfMove = tab == libraryTab ? .out : ShelfMove(from: libraryTab, to: tab)
        libraryTab = tab
        extras.openCollection = nil
        refreshShelf(resetFocus: true)
    }

    private static let favoritesKey = "libraryFavorites"

    private static var savedFavorites: Set<UInt32> {
        let saved = UserDefaults.standard.array(forKey: favoritesKey) as? [Int] ?? []
        return Set(saved.compactMap { UInt32(exactly: $0) })
    }

    private func extrasChanged(from old: LibraryExtras) {
        guard extras != old else { return }
        if extras.favorites != old.favorites {
            UserDefaults.standard.set(extras.favorites.sorted().map { Int($0) }, forKey: Self.favoritesKey)
        }
        refreshShelf(resetFocus: extras.openCollection != old.openCollection || extras.controllerOnly != old.controllerOnly)
    }

    func setSort(_ sort: LibrarySort) {
        guard sort != librarySort else { return }
        librarySort = sort
        refreshShelf(resetFocus: true)
    }

    func type(_ key: KeyboardKey) {
        Feedback.play(.move)
        query = PadKeyboard.apply(key, to: query)
    }

    // A game opens its page; a collection in the list opens onto its games.
    func openShelf(_ index: Int) {
        if extras.listsCollections(libraryTab) {
            let listed = extras.shownCollections(query: query)
            guard listed.indices.contains(index) else { return }
            // A search for the collection's name would hide its games.
            query = ""
            shelfMove = .into
            extras.openCollection = listed[index].id
            return
        }
        guard shelf.indices.contains(index) else { return }
        grid.focus(index)
        page = shelf[index].id
    }

    // Back to the list, on the collection just left.
    func closeCollection() {
        guard let id = extras.openCollection else { return }
        query = ""
        shelfMove = .out
        extras.openCollection = nil
        if let index = extras.shownCollections(query: query).firstIndex(where: { $0.id == id }) { grid.focus(index) }
    }

    func setGridColumns(_ columns: Int) {
        if grid.columns != columns { grid.setColumns(columns) }
    }

    // The library screen's games, the focused one kept across install refreshes.
    private func refreshShelf(resetFocus: Bool) {
        let focused = resetFocus ? nil : shelfGame?.id
        shelf = libraryGames(library, tab: libraryTab, sort: librarySort, query: query, extras: extras)
        grid.setCount(extras.listsCollections(libraryTab) ? extras.shownCollections(query: query).count : shelf.count)
        if resetFocus {
            grid.focus(0)
        } else if let focused, let index = shelf.firstIndex(where: { $0.id == focused }) {
            grid.focus(index)
        }
    }

    // A first sign-in: no library to show yet and no saved Steam login that works.
    func showsSignIn(_ service: SteamService) -> Bool {
        service.storeState == .notSignedIn && loaded && library.games.isEmpty
    }

    func open(row: Int, column: Int) {
        focus.focus(row: row, column: column)
        page = focusedGame?.id
    }
}

struct HomeScreen: View {
    // Held, not observed: the model changes with every log line, which would draw the home again each time.
    let model: HomeModel
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        GeometryReader { geometry in
            let safe = geometry.safeAreaInsets
            let insets = homeInsets(safe, housing: state.housing)
            ZStack {
                if state.overlay != nil {
                    MenusOver(state: state, service: service, pad: pad, game: state.overlayGame, inGame: true,
                              insets: insets, keyboard: true)
                } else {
                    home(insets: insets, size: CGSize(width: geometry.size.width + safe.leading + safe.trailing,
                                                      height: geometry.size.height + safe.top + safe.bottom))
                }
                if state.booting {
                    BootScreen(committed: { state.bootCommitted(start: $0) }) { state.endBoot() }
                        .transition(.opacity)
                        .zIndex(5)
                }
                if state.whatsNew != nil {
                    WhatsNewSheet(state: state, pad: pad, insets: insets)
                        .transition(.opacity)
                        .zIndex(5.4)
                }
                if state.consoleOpen {
                    BootConsole(lines: consoleLines(consoleFacts(library: state.library, playedHere: service.playedHere)),
                                insets: insets, printed: { state.consolePrinted = true }) {
                        state.closeConsole()
                    }
                    .transition(.opacity)
                    .zIndex(5.5)
                }
                if state.quitting {
                    QuittingView().zIndex(6)
                }
            }
            .opacity(state.housingHidden ? 0 : 1)
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.35), value: state.page)
            .animation(.easeInOut(duration: 0.35), value: state.section)
            .animation(.spring(response: 0.35, dampingFraction: 0.9), value: state.menuOpen)
            .animation(.easeInOut(duration: 0.3), value: state.consoleOpen)
            .animation(.easeInOut(duration: 0.3), value: state.whatsNew != nil)
            .animation(.spring(response: 0.35, dampingFraction: 0.9), value: state.quickOpen)
            .animation(.easeOut(duration: 0.2), value: state.powerOpen)
            .animation(.easeOut(duration: 0.2), value: state.prompt?.id)
            .animation(.easeInOut(duration: 0.3), value: service.notice)
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .fullScreenCover(item: $state.cover) { _ in
            SignInScreen(state: state, service: service, pad: pad)
        }
        .onAppear { state.reload() }
        .onChange(of: service.storeState) { newState in
            if newState.isSignedIn { state.reload() }
        }
        .onChange(of: service.launching) { state.launchChanged($0, playing: service.playing) }
        .onChange(of: service.notice) { notice in
            guard notice != nil else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                if service.notice == notice { service.notice = nil }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            state.reload()
        }
    }

    @ViewBuilder
    private func home(insets: EdgeInsets, size: CGSize) -> some View {
        let layout = HomeLayout(size: size, insets: insets)
        ZStack {
            Palette.background
            Backdrop(layout: layout)
            if !state.showsSignIn(service), state.rows.indices.contains(state.focus.row) {
                CoverLights(games: state.rows[state.focus.row], row: state.focus.row, column: state.focus.column,
                            layout: layout, animation: CoverRow.motion(state.gliding), scroll: state.rowScroll,
                            book: state.lightBook)
            }
            // The home steps back while another screen or a game's page is in front of it; its room stays.
            let covered = state.section != .home || state.page != nil
            ZStack {
                if state.showsSignIn(service) {
                    SignInPanel(layout: layout, padConnected: pad.connected) { state.cover = .signIn }
                } else {
                    LibraryRows(state: state, service: service, pad: pad, layout: layout)
                }
                VStack(spacing: 0) {
                    TopBar(service: service, layout: layout,
                           downloads: downloadSummary(library: state.library, service: service),
                           openDownloads: { state.show(.downloads) },
                           openSignIn: { state.cover = .signIn },
                           library: { state.openLibrary() },
                           search: { state.openSearch(withPad: false) },
                           menu: { state.actions?.openMenu() },
                           quick: { state.actions?.openQuick() },
                           section: state.section, padConnected: pad.connected)
                    Spacer()
                }
            }
            .scaleEffect(covered && !calm ? 0.94 : 1)
            switch state.section {
            case .library:
                // The library brings its own parts in one after the other.
                LibraryScreen(state: state, service: service, pad: pad, insets: insets)
                    .transition(.asymmetric(insertion: .opacity, removal: .screen(calm: calm)))
                    .zIndex(0.8)
            case .downloads:
                // Downloads brings its own parts in one after the other, as the library and Settings do.
                DownloadsScreen(state: state, service: service, pad: pad, insets: insets)
                    .transition(.asymmetric(insertion: .opacity, removal: .screen(calm: calm)))
                    .zIndex(0.8)
            case .settings:
                // Settings brings its own parts in one after the other, as the library does.
                SettingsScreen(state: state, settings: state.settings, service: service, pad: pad, insets: insets)
                    .transition(.asymmetric(insertion: .opacity, removal: .screen(calm: calm)))
                    .zIndex(0.8)
            case .home:
                EmptyView()
            }
            if let game = state.pageGame {
                GamePage(game: game, state: state, service: service, insets: insets, padConnected: pad.connected)
                    .transition(.screen(calm: calm))
                    .zIndex(1)
            }
            if showsHints && pad.connected {
                let unit = CGFloat(pageUnit(width: Double(size.width), height: Double(size.height)))
                HintPill(glyphs: pad.glyphs, hints: hints, unit: unit)
                    .padding(.trailing, max(edgeRowMargin(insets.trailing), unit * 28))
                    .padding(.bottom, max(insets.bottom, unit * 28))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .zIndex(1.5)
            }
            if let show = state.launchShow {
                LaunchCurtain(show: show, game: state.library.games[show.game], service: service,
                              openMenu: { state.actions?.openMenu() }) {
                    if state.launchShow?.id == show.id { state.launchShow = nil }
                }
                .id(show.id)
                .zIndex(1.8)
            }
            // While a game starts, its menu: Close game stops the start.
            let starting = state.launchShow.flatMap { $0.back ? nil : state.library.games[$0.game] }
            MenusOver(state: state, service: service, pad: pad, game: starting, inGame: starting != nil, insets: insets)
                .zIndex(2)
            if let notice = service.notice {
                let unit = CGFloat(pageUnit(width: Double(size.width), height: Double(size.height)))
                NoticeBanner(notice: notice, unit: unit)
                    .padding(.horizontal, unit * 28)
                    .padding(.bottom, max(insets.bottom, unit * 28))
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(3)
            }
            if let prompt = state.prompt {
                if prompt.layout == .launch {
                    LaunchOptionsScreen(prompt: prompt, state: state, pad: pad, insets: insets)
                        .transition(.opacity)
                        .zIndex(4)
                } else {
                    PromptPanel(prompt: prompt, state: state, pad: pad, insets: insets)
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                        .zIndex(4)
                }
            }
        }
    }

    // The panels carry their own hints; the library draws its own bar; the home's games have theirs under Play.
    private var showsHints: Bool {
        !(state.menuOpen || state.quickOpen || state.powerOpen || state.prompt != nil)
            && !(state.libraryOpen && state.page == nil)
            && !((state.section == .settings || state.section == .downloads) && state.page == nil)
            && !(state.section == .home && state.page == nil && !state.showsSignIn(service))
    }

    private var hints: [(PadButton, String)] {
        if let game = state.pageGame {
            if state.viewer != nil { return [(.b, "Close")] }
            if let menu = state.pageMenu { return menu == .manage ? [(.a, "Select"), (.b, "Close")] : [(.b, "Close")] }
            var hints: [(PadButton, String)] = []
            switch state.pageFocus.target {
            case .play?:
                let play = pagePlay(game, service: service)
                if play.enabled { hints.append((.a, play.title)) } else if play.opensDownloads { hints.append((.a, "Downloads")) }
                if game.isInstalled && game.launches.count > 1 { hints.append((.y, "Launch options")) }
            case .tool(let tool)?:
                switch tool {
                case .controller: hints.append((.a, "Controller support"))
                case .manage: hints.append((.a, "Options"))
                case .secondary: if let other = pageSecondary(game, service: service) { hints.append((.a, other.title)) }
                }
            case .change?: hints.append((.a, "Change"))
            case .shot?: hints.append((.a, "View"))
            case .launch?: hints.append((.a, "Play"))
            case .keep?: hints.append((.a, "Switch"))
            case .allShots?: hints.append((.a, "Media"))
            case .moreText?: hints.append((.a, state.aboutOpen ? "Less" : "More"))
            case .tab?, nil: break
            }
            return hints + [(.b, "Back")]
        }
        switch state.section {
        case .library:
            return []
        case .downloads:
            let entries = downloadEntries(library: state.library, service: service)
            guard let id = state.downloadsFocus.id, let entry = entries.first(where: { $0.id == id }) else {
                return [(.b, "Back")]
            }
            return entry.canAct(service) ? [(.a, "Open"), (.x, entry.action.title), (.b, "Back")]
                : [(.a, "Open"), (.b, "Back")]
        case .settings:
            return [(.a, "Select"), (.b, "Back")]
        case .home:
            return [(.a, "Sign in"), (.menu, "Menu")]
        }
    }
}

// The covers: the focused one, those beside it in its row, and those of the other rows.
private enum CoverSize {
    static let focused = CGSize(width: 324.7, height: 487)
    static let beside = CGSize(width: 256.7, height: 385)
    static let other = CGSize(width: 241, height: 362)
}

// The focused row is laid out as the mockup's first one, with its game under it; the others are a name and covers.
private enum RowHeight {
    static let title: CGFloat = 50
    static let open: CGFloat = 836.5
    static let openCovers: CGFloat = 509.5
    static let detail: CGFloat = 267.5
    // From the top of the screen to the top of the focused row.
    static let above: CGFloat = 173.5
}

// The room behind the home: night blue, a cold light towards the right and a warm one, the colour of the focused cover,
// The room behind the home: night blue, with the cold light the mockup has towards its right.
struct Backdrop: View {
    let layout: HomeLayout

    var body: some View {
        let u = layout
        ZStack {
            LinearGradient(stops: [.init(color: Color(hex: 0x131b27), location: 0),
                                   .init(color: Color(hex: 0x141a29), location: 0.3),
                                   .init(color: Color(hex: 0x11141e), location: 0.68),
                                   .init(color: Color(hex: 0x0e131d), location: 0.9)],
                           startPoint: .top, endPoint: .bottom)
            RoomGlow(color: Color(hex: 0x173668), opacity: 0.8, x: u.size.width - u(488), y: u(427), radius: u(477))
        }
        .frame(width: u.size.width, height: u.size.height)
        .clipped()
        .allowsHitTesting(false)
    }
}

// A soft round light on the room.
struct RoomGlow: View {
    let color: Color
    let opacity: Double
    let x: CGFloat
    let y: CGFloat
    let radius: CGFloat

    var body: some View {
        RadialGradient(colors: [color.opacity(opacity), color.opacity(opacity * 0.5), color.opacity(0)],
                       center: .center, startRadius: 0, endRadius: radius)
            .frame(width: radius * 2, height: radius * 2)
            .position(x: x, y: y)
    }
}

@MainActor
final class RowScroll: ObservableObject {
    // The focused row, and how far along it the screen's left edge is.
    @Published private(set) var row = -1
    @Published private(set) var x: CGFloat = 0

    func report(row: Int, x: CGFloat) {
        if self.row != row { self.row = row }
        if self.x != x { self.x = x }
    }
}

@MainActor
final class LightBook: ObservableObject {
    @Published private(set) var lights: [UInt32: CoverLight] = [:]
    private var reading: Set<UInt32> = []

    func read(_ games: ArraySlice<Game>) {
        for game in games where lights[game.id] == nil && !reading.contains(game.id) {
            reading.insert(game.id)
            Task { [weak self] in
                var image: CGImage?
                if let url = game.art.cover { image = await ArtLoader.shared.image(url, maxPixel: 36) }
                let light = image?.coverLight ?? CoverLight(tileOf: game)
                self?.reading.remove(game.id)
                self?.lights[game.id] = light
            }
        }
    }
}

// The light the focused row's covers cast on the room, each in its own colours and moving with it as the row scrolls,
// frame by frame. The focused cover's is the mockup's; the others' are fainter.
private struct CoverLights: View {
    let games: [Game]
    let row: Int
    let column: Int
    let layout: HomeLayout
    // The focus's own: even while a held direction runs through the covers.
    let animation: Animation
    @ObservedObject var scroll: RowScroll
    @ObservedObject var book: LightBook

    var body: some View {
        let u = layout
        let beside = CoverRow.slot(open: true, focused: false, u)
        let x = TracksRise.available && scroll.row == row ? scroll.x
            : CoverRow.restingScroll(column: column, count: games.count, u)
        // The covers whose light reaches the screen.
        let first = min(max(Int((x - u(900)) / beside), 0), max(games.count - 1, 0))
        let last = min(max(Int((x + u.size.width + u(300)) / beside) + 1, first), max(games.count - 1, 0))
        let shown = games.isEmpty ? [] : (first...last).filter { $0 != column } + (games.indices.contains(column) ? [column] : [])
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                ForEach(shown, id: \.self) { index in
                    if let light = book.lights[games[index].id] {
                        lights(light, at: index, u)
                            .transition(.opacity)
                    }
                }
            }
            .animation(animation, value: column)
            .animation(.easeOut(duration: 0.4), value: book.lights.count)
            .offset(x: -x)
            .id(row)
            .transition(.opacity)
        }
        .animation(.easeInOut(duration: 0.35), value: row)
        .frame(width: u.size.width, height: u.size.height, alignment: .topLeading)
        .clipped()
        .allowsHitTesting(false)
        .task(id: "\(row) \(first) \(last) \(games.count)") {
            if !games.isEmpty { book.read(games[first...last]) }
        }
    }

    // A cover's two lights, placed from where it stands in the row, in the row's own coordinates.
    private func lights(_ light: CoverLight, at index: Int, _ u: HomeLayout) -> some View {
        let focused = index == column
        let cover = u(focused ? CoverSize.focused : CoverSize.beside)
        let beside = CoverRow.slot(open: true, focused: false, u), wide = CoverRow.slot(open: true, focused: true, u)
        let start = CoverRow.leading(true, u) + CGFloat(index) * beside + (index > column ? wide - beside : 0)
        let left = start + ((focused ? wide : beside) - cover.width) / 2
        let top = u(focused ? 244 : 321.5) + u.top
        let strength = focused ? 1 : 0.35
        return ZStack(alignment: .topLeading) {
            RoomGlow(color: light.key, opacity: 0.575 * strength, x: left + 0.314 * cover.width,
                     y: top + 0.191 * cover.height, radius: 1.093 * cover.width)
            RoomGlow(color: light.accent, opacity: 0.6 * strength, x: left + 1.17 * cover.width,
                     y: top + 0.166 * cover.height, radius: 1.21 * cover.width)
        }
    }
}

// A blur over what scrolls up under the top bar, fading out below it, and only while something does. UIKit's dark
// blur with its tint layer hidden, so it only blurs: SwiftUI's materials lay a grey veil over theirs.
struct BarBlur: UIViewRepresentable {
    let shown: Bool
    // How far down, as a share of its height, it stays fully blurred before it fades out.
    let solid: CGFloat

    func makeUIView(context: Context) -> BarBlurView { BarBlurView() }

    func updateUIView(_ view: BarBlurView, context: Context) {
        view.update(shown: shown, solid: solid)
    }

    final class BarBlurView: UIView {
        private let blur = UIVisualEffectView(effect: nil)
        private let fade = UIView()
        private let gradient = CAGradientLayer()
        private var shown = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            addSubview(blur)
            gradient.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
            fade.layer.addSublayer(gradient)
            blur.mask = fade
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            blur.frame = bounds
            fade.frame = bounds
            gradient.frame = bounds
            CATransaction.commit()
            hideTint()
        }

        func update(shown: Bool, solid: CGFloat) {
            gradient.locations = [0, NSNumber(value: Double(solid)), 1]
            guard shown != self.shown else { return }
            self.shown = shown
            UIView.animate(withDuration: 0.3) { self.blur.effect = shown ? UIBlurEffect(style: .dark) : nil }
            hideTint()
        }

        // The effect view draws its blur in the view whose layer is a backdrop layer; the others colour it.
        private func hideTint() {
            for view in blur.subviews where view !== blur.contentView
                && !String(describing: type(of: view.layer)).contains("Backdrop") {
                view.isHidden = true
            }
        }
    }
}

// How far along a scroll view's content its left edge is, as it scrolls, from iOS 18's scroll geometry.
private struct ReportsScroll: ViewModifier {
    let report: (CGFloat) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self, of: { $0.visibleRect.minX }) { _, x in report(x) }
        } else {
            content
        }
    }
}

private final class ScrollMark {
    var x: CGFloat = 0
}

// Whether the list has scrolled up under the top bar, from iOS 18's scroll geometry.
struct TracksRise: ViewModifier {
    @Binding var risen: Bool
    let threshold: CGFloat

    static var available: Bool {
        if #available(iOS 18.0, *) { return true }
        return false
    }

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: Bool.self, of: { $0.contentOffset.y > threshold }) { _, rose in
                risen = rose
            }
        } else {
            content
        }
    }
}

private struct LibraryRows: View {
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    let layout: HomeLayout
    @State private var risen = false

    var body: some View {
        let u = layout
        let rows = state.rows
        let barFoot = u.barTop + u.barHeight
        // About as far below the bar as the bar stands below the screen's top: whole for half that, then fading out
        // by the focused row's title, which it must not soften. Over the focused cover's breathing light it draws
        // again as the light breathes.
        let blurHeight = u(RowHeight.above) + u.top
        let blurSolid = (barFoot + (u.barTop - u.top) / 2) / blurHeight
        let lowerRow = state.focus.row > (rows.firstIndex { !$0.isEmpty } ?? 0)
        let (store, list) = (service.storeState, state.steamList.state)
        let loading = steamLibraryLoading(filesRead: state.loaded, store: store, list: list)
        let empty = rows.allSatisfy(\.isEmpty)
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: u(RowHeight.above) + u.top)
                    ForEach(rows.indices, id: \.self) { index in
                        if !rows[index].isEmpty {
                            CoverRow(index: index, games: rows[index], state: state, service: service, pad: pad,
                                     layout: u)
                                .opacity(index < state.focus.row ? 0.35 : 1)
                                .id("row\(index)")
                        }
                    }
                    Color.clear.frame(height: max(u.size.height - u(RowHeight.above + RowHeight.open) - u.top, 0))
                }
                .animation(.spring(response: 0.4, dampingFraction: 0.9), value: state.focus.row)
            }
            .modifier(TracksRise(risen: $risen, threshold: u(24)))
            .onAppear { show(state.focus.row, with: proxy, animation: nil) }
            .onChange(of: state.focus.row) { row in
                show(row, with: proxy, animation: .spring(response: 0.4, dampingFraction: 0.9))
            }
        }
        // Nothing to show yet, or nothing at all: the state in the middle of the room under the bar.
        .overlay {
            if empty {
                ZStack {
                    if loading {
                        HomeSkeleton(layout: u)
                            .transition(.opacity)
                    }
                    LibraryStatus(loading: loading, symbol: steamLibraryEmptySymbol(store: store, list: list),
                                  title: loading ? steamLibraryLoadingText
                                      : steamLibraryEmptyText(store: store, list: list),
                                  line: loading ? steamLibraryLoadingLine(filesRead: state.loaded, store: store) : nil,
                                  unit: CGFloat(statusUnit(width: Double(u.size.width), height: Double(u.size.height))))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.top, barFoot)
                }
                .animation(.easeInOut(duration: 0.35), value: loading)
                .allowsHitTesting(false)
                .transition(.opacity.animation(.easeInOut(duration: 0.35)))
            }
        }
        .overlay(alignment: .top) {
            BarBlur(shown: TracksRise.available ? risen : lowerRow, solid: blurSolid)
                .frame(height: blurHeight)
                .allowsHitTesting(false)
        }
    }

    // The focused row's name comes where the first row's is.
    private func show(_ row: Int, with proxy: ScrollViewProxy, animation: Animation?) {
        let u = layout
        let anchor = (u(RowHeight.above) + u.top) / max(u.size.height - u(RowHeight.open), 1)
        withAnimation(animation) { proxy.scrollTo("row\(row)", anchor: UnitPoint(x: 0.5, y: anchor)) }
    }
}

// The home's rows while the library loads: an open row of cover plates where the first row stands, and a smaller one
// under it, the light running along them.
private struct HomeSkeleton: View {
    let layout: HomeLayout

    var body: some View {
        let u = layout
        VStack(alignment: .leading, spacing: 0) {
            row(open: true, u)
            row(open: false, u)
                .opacity(0.5)
                .padding(.top, u(RowHeight.open - RowHeight.title - CoverSize.focused.height))
        }
        .padding(.leading, u.column)
        .padding(.top, u(RowHeight.above) + u.top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    private func row(open: Bool, _ u: HomeLayout) -> some View {
        let gap = u(34)
        let size = u(open ? CoverSize.beside : CoverSize.other)
        let count = max(Int((u.size.width - u.column) / (size.width + gap)) + 1, 3)
        return VStack(alignment: .leading, spacing: u(30)) {
            Capsule()
                .fill(Color.white.opacity(0.09))
                .frame(width: u(open ? 230 : 190), height: u(26))
                .frame(height: u(RowHeight.title) - u(30), alignment: .leading)
            HStack(alignment: .top, spacing: gap) {
                ForEach(0..<count, id: \.self) { index in
                    let cover = open && index == 0 ? u(CoverSize.focused) : size
                    SkeletonCover(size: cover, corner: cover.width * 0.075, rim: u.line(2),
                                  index: index + (open ? 0 : 2))
                }
            }
        }
    }
}

// A row's name: the focused row lit with a dot, the others drawn out with a rule.
private struct RowTitle: View {
    let title: String
    let focused: Bool
    let layout: HomeLayout

    var body: some View {
        let u = layout
        HStack(spacing: 0) {
            Text(title)
                .font(.system(size: u(focused ? 35 : 36), weight: .semibold))
                .tracking(u(-0.9))
                .foregroundStyle(Color(hex: focused ? 0xdcf0ff : 0xafb4bd))
            if focused {
                Circle()
                    .fill(Color(hex: 0x48e0fa))
                    .frame(width: u(15.3), height: u(15.3))
                    .background {
                        Circle()
                            .fill(EllipticalGradient(colors: [Color(hex: 0x48e0fa, opacity: 0.45),
                                                              Color(hex: 0x48e0fa, opacity: 0)]))
                            .frame(width: u(46), height: u(46))
                    }
                    .padding(.leading, u(16))
                    .transition(.scale.combined(with: .opacity))
                Spacer(minLength: 0)
            } else {
                Rectangle()
                    .fill(.white.opacity(0.11))
                    .frame(height: u.line(2))
                    .padding(.leading, u(27))
                    .transition(.opacity)
            }
        }
        .padding(.leading, u.column)
        .padding(.trailing, u.trailingColumn)
        .frame(height: u(RowHeight.title))
        .animation(.easeInOut(duration: 0.2), value: focused)
    }
}

private struct CoverRow: View {
    // Room the scroll view keeps above and below the covers for the light and the reflections it would clip.
    private static let roomAbove: CGFloat = 100
    private static let roomBelow: CGFloat = 190
    let index: Int
    let games: [Game]
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    let layout: HomeLayout
    // The column the row was left on, which it stays at once the focus has gone to another row.
    @State private var kept = 0
    // The focused column as last seen, to tell a move along the row from the focus coming or going.
    @State private var last: Int?
    // Where the row has scrolled to, kept without redrawing the row.
    @State private var scrolled = ScrollMark()
    @State private var glider = RowGlider()
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let u = layout
        let open = state.focus.row == index
        let column = open ? state.focus.column : nil
        let motion = Self.motion(state.gliding)
        let ringShift = CGPoint(x: (slot(open: true, focused: true) - u(CoverSize.focused.width)) / 2, y: u(11))
        VStack(alignment: .leading, spacing: 0) {
            RowTitle(title: HomeState.rowTitles[index], focused: open, layout: u)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 0) {
                        ForEach(Array(games.enumerated()), id: \.element.id) { position, game in
                            card(game, at: position, open: open, column: column)
                        }
                    }
                    .background(alignment: .topLeading) {
                        ScrollFinder { glider.attach($0, log: service.log) }
                            .frame(width: 1, height: 1)
                    }
                    // The ring glides from cover to cover: its light behind the covers it passes, its line over them.
                    .backgroundPreferenceValue(FocusedCover.self) { cover in
                        if let column, !calm {
                            RingPlace(cover: cover, shift: ringShift, otherwise: ringPlace(column),
                                      size: u(CoverSize.focused), column: column, animation: motion) {
                                SelectionFrame(cover: u(CoverSize.focused), unit: u.unit, line: false)
                            }
                            .transition(.opacity)
                        }
                    }
                    .overlayPreferenceValue(FocusedCover.self) { cover in
                        if let column, !calm {
                            RingPlace(cover: cover, shift: ringShift, otherwise: ringPlace(column),
                                      size: u(CoverSize.focused), column: column, animation: motion) {
                                SelectionLine(cover: u(CoverSize.focused), unit: u.unit)
                            }
                            .transition(.opacity)
                        }
                    }
                    .frame(height: u(open ? RowHeight.openCovers : CoverSize.other.height), alignment: .top)
                    .padding(.leading, Self.leading(open, u) + Self.aside(u))
                    // Scrolling ends with the last cover at the content's right margin, past the room the focused
                    // cover takes beyond its slot.
                    .padding(.trailing, Self.trailing(open, u) + (open ? Self.aside(u) : 0))
                    .padding(.top, u(Self.roomAbove))
                    .padding(.bottom, u(Self.roomBelow))
                }
                .padding(.top, -u(Self.roomAbove))
                .padding(.bottom, -u(Self.roomBelow))
                // Reaching past the screen's left edge by as much as a cover is drawn right of its slot, so the row
                // keeps drawing a cover while any of it shows.
                .padding(.leading, -Self.aside(u))
                .modifier(ReportsScroll { x in
                    scrolled.x = x
                    if state.focus.row == index { state.rowScroll.report(row: index, x: x) }
                })
                .animation(motion, value: column)
                .onAppear {
                    kept = column ?? kept
                    last = column
                    scroll(proxy, to: kept, open: open, animation: nil)
                }
                .onDisappear { glider.stop() }
                .onChange(of: column) { column in
                    if column != nil { state.rowScroll.report(row: index, x: scrolled.x) }
                    let along = last != nil
                    last = column
                    kept = column ?? kept
                    // A move along the open row: the scroll view follows on the covers' own spring.
                    if along, let column, glider.glide(to: CGFloat(column) * slot(open: true, focused: false),
                                                       response: Self.response(state.gliding)) {
                        return
                    }
                    glider.stop()
                    scroll(proxy, to: kept, open: column != nil, animation: motion)
                }
            }
            .padding(.top, u(open ? 9.5 : 20))
            if open, let game = state.focusedGame {
                HeroDetail(game: game, count: games.count, current: state.focus.column, state: state, service: service,
                           pad: pad, layout: u)
            }
        }
        .padding(.bottom, open ? 0 : u(28))
    }

    private func leading(_ open: Bool) -> CGFloat { Self.leading(open, layout) }

    static func leading(_ open: Bool, _ u: HomeLayout) -> CGFloat { u.column - u(open ? 13 : 15.8) }

    // Scrolling ends with the last cover at the content's right margin.
    static func trailing(_ open: Bool, _ u: HomeLayout) -> CGFloat { u.trailingColumn - u(open ? 16.5 : 15.8) }

    static func slot(open: Bool, focused: Bool, _ u: HomeLayout) -> CGFloat {
        u(focused ? 336.7 : open ? 289.7 : 272.6)
    }

    // How much wider the focused cover's place is than the others': the covers after it stand aside by this much.
    static func aside(_ u: HomeLayout) -> CGFloat { slot(open: true, focused: true, u) - slot(open: true, focused: false, u) }

    // The focused cover against one beside it: how much larger it is, and how far its corner is from the other's.
    static let grow = CoverSize.focused.height / CoverSize.beside.height

    static func lift(_ u: HomeLayout) -> CGSize {
        CGSize(width: (slot(open: true, focused: true, u) - u(CoverSize.focused.width)) / 2
                   - (slot(open: true, focused: false, u) - u(CoverSize.beside.width)) / 2,
               height: u(11) - u(88.5))
    }

    // How the row follows the focus, its scroll view moved on the covers' and the ring's own spring: briskly while a
    // held direction runs through the covers, so they slow to a stop when it is let go, more gently for a single move.
    static func response(_ gliding: Bool) -> CGFloat { gliding ? 0.2 : 0.3 }

    static func motion(_ gliding: Bool) -> Animation {
        .spring(response: Double(response(gliding)), dampingFraction: 1)
    }

    // Where the open row rests with `column` focused: how far along it the screen's left edge is.
    static func restingScroll(column: Int, count: Int, _ u: HomeLayout) -> CGFloat {
        let beside = slot(open: true, focused: false, u)
        let content = leading(true, u) + CGFloat(max(count - 1, 0)) * beside + slot(open: true, focused: true, u)
            + trailing(true, u)
        return min(CGFloat(column) * beside, max(content - u.size.width, 0))
    }

    // The focused cover's place in the row of covers.
    private func ringPlace(_ column: Int) -> CGPoint {
        let u = layout
        let beside = slot(open: true, focused: false), wide = slot(open: true, focused: true)
        return CGPoint(x: CGFloat(column) * beside + (wide - u(CoverSize.focused.width)) / 2, y: u(11))
    }

    private func slot(open: Bool, focused: Bool) -> CGFloat { Self.slot(open: open, focused: focused, layout) }

    private func card(_ game: Game, at position: Int, open: Bool, column: Int?) -> some View {
        let u = layout
        let focused = position == column
        return HomeCard(game: game, download: service.downloads[game.id],
                        update: service.hasUpdate(game) && service.downloads[game.id] == nil,
                        size: u(open ? CoverSize.beside : CoverSize.other), focused: focused, reflects: open, layout: u)
            // Every cover keeps a slot of the same width in the lazy row, so a move of the focus never lays the row
            // out again and the covers it has not drawn yet stand where it reckons them; the focused one only looks
            // larger.
            .modifier(Lens(focus: CGFloat(column ?? kept), open: open ? 1 : 0, index: CGFloat(position),
                           grow: Self.grow, lift: Self.lift(u), aside: Self.aside(u)))
            .padding(.top, u(open ? 88.5 : 0))
            .frame(width: slot(open: open, focused: false))
            .background(alignment: .topLeading) {
                if focused {
                    LaunchProbe(game: game.id, depth: 0, corner: u(CoverSize.focused.width) * 0.075,
                                art: LaunchArt(url: game.art.cover, side: u(CoverSize.focused.height)))
                        .frame(width: u(CoverSize.focused.width), height: u(CoverSize.focused.height))
                        .padding(.leading, (slot(open: true, focused: true) - u(CoverSize.focused.width)) / 2)
                        .padding(.top, u(11))
                }
            }
            .anchorPreference(key: FocusedCover.self, value: .bounds) { focused ? $0 : nil }
            // The focused cover's light falls behind its neighbours on both sides.
            .zIndex(focused ? 0 : 1)
            .id(game.id)
            .onTapGesture {
                if focused {
                    Feedback.play(.select)
                    state.open(row: index, column: position)
                } else {
                    Feedback.play(.move)
                    state.focus.focus(row: index, column: position)
                }
            }
    }

    private func scroll(_ proxy: ScrollViewProxy, to column: Int, open: Bool, animation: Animation?) {
        guard games.indices.contains(column) else { return }
        // The slot's start comes `leading` from the screen's edge, in a scroll view reaching `aside` past it.
        let reach = Self.aside(layout)
        let anchor = (leading(open) + reach) / max(layout.size.width + reach - slot(open: open, focused: false), 1)
        withAnimation(animation) { proxy.scrollTo(games[column].id, anchor: UnitPoint(x: anchor, y: 0.5)) }
    }
}

// The focused cover's slot as its row lays it out.
private struct FocusedCover: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

// The ring stands on the focused cover in the slot where the row has put it; while that cover is scrolled off and not
// drawn, on the place the row's layout gives it.
private struct RingPlace<Content: View>: View {
    let cover: Anchor<CGRect>?
    // From the slot's corner to the focused cover's.
    let shift: CGPoint
    let otherwise: CGPoint
    let size: CGSize
    let column: Int
    let animation: Animation
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { geometry in
            let place = cover.map { CGPoint(x: geometry[$0].minX + shift.x, y: geometry[$0].minY + shift.y) }
                ?? otherwise
            content
                .frame(width: size.width, height: size.height)
                .offset(x: place.x, y: place.y)
                .animation(animation, value: column)
        }
        .allowsHitTesting(false)
    }
}

// A cover of the open row as the focus passes: grown to the focused cover's size and place as the focus reaches it,
// moved aside once the focus is before it, and in between while the focus glides. A transform only, so the row is not
// laid out again at each move.
private struct Lens: GeometryEffect {
    var focus: CGFloat
    var open: CGFloat
    let index: CGFloat
    let grow: CGFloat
    let lift: CGSize
    let aside: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(focus, open) }
        set {
            focus = newValue.first
            open = newValue.second
        }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let near = max(1 - abs(index - focus), 0) * open
        let scale = 1 + (grow - 1) * near
        let x = lift.width * near + aside * min(max(index - focus, 0), 1) * open
        return ProjectionTransform(CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: x, ty: lift.height * near))
    }
}

// Moves a row's scroll view itself, frame by frame on a critically damped spring, to where the focus wants it: a held
// direction runs smoothly through the covers and slows to a stop when it is let go, where SwiftUI's scrollTo, called
// again before its last move has ended, jumps. A finger on the row takes over at once.
@MainActor
final class RowGlider: NSObject {
    private weak var scrollView: UIScrollView?
    private var log: ((String) -> Void)?
    private var link: CADisplayLink?
    private var target: CGFloat = 0
    private var velocity: CGFloat = 0
    private var response: CGFloat = 0.3
    private var last: CFTimeInterval = 0
    // Each glide's frames for MetalDeck.log: how even they came, and whether anything else moved the scroll view.
    private var frames = 0
    private var shownAt: CFTimeInterval = 0
    private var gaps: CFTimeInterval = 0
    private var worstGap: CFTimeInterval = 0
    private var written: CGFloat?
    private var movedElsewhere = 0

    func attach(_ scrollView: UIScrollView, log: ((String) -> Void)?) {
        self.log = log
        if self.scrollView !== scrollView { log?("home: a row's scroll view is found for the controller's glide") }
        self.scrollView = scrollView
    }

    // False while there is no scroll view to move.
    func glide(to x: CGFloat, response: CGFloat) -> Bool {
        guard let scrollView else {
            log?("home: a row has no scroll view found for the controller's glide; it scrolls with scrollTo")
            return false
        }
        if scrollView.isDecelerating { scrollView.setContentOffset(scrollView.contentOffset, animated: false) }
        let lowest = -scrollView.adjustedContentInset.left
        let highest = max(scrollView.contentSize.width - scrollView.bounds.width + scrollView.adjustedContentInset.right,
                          lowest)
        target = min(max(x, lowest), highest)
        self.response = response
        if link == nil {
            velocity = 0
            last = CACurrentMediaTime()
            frames = 0
            shownAt = 0
            gaps = 0
            worstGap = 0
            written = nil
            movedElsewhere = 0
            let link = CADisplayLink(target: self, selector: #selector(step))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        return true
    }

    func stop(_ why: String = "cut short") {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        velocity = 0
        if frames > 1 {
            let mean = gaps / Double(frames - 1) * 1000, worst = worstGap * 1000
            log?("home: row glide \(why) after \(frames) frames, \(String(format: "%.1f", mean)) ms apart on average, "
                 + "\(String(format: "%.1f", worst)) ms at worst; the scroll view moved by something else "
                 + "\(movedElsewhere) times")
        }
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let scrollView, !scrollView.isTracking else {
            stop("taken over by a finger")
            return
        }
        if let written, abs(scrollView.contentOffset.x - written) > 0.5 { movedElsewhere += 1 }
        if shownAt > 0 {
            let gap = link.timestamp - shownAt
            gaps += gap
            worstGap = max(worstGap, gap)
        }
        shownAt = link.timestamp
        frames += 1
        let now = link.targetTimestamp
        let elapsed = CGFloat(min(max(now - last, 0), 1.0 / 30))
        last = now
        // x(t) = (from + push t) e^(-ωt), the critically damped spring from where it is at the speed it has.
        let omega = 2 * .pi / response
        let from = scrollView.contentOffset.x - target
        let push = velocity + omega * from
        let decay = exp(-omega * elapsed)
        let away = (from + push * elapsed) * decay
        velocity = (push - omega * (from + push * elapsed)) * decay
        if abs(away) < 0.25 && abs(velocity) < 2 {
            scrollView.contentOffset.x = target
            stop("settled")
        } else {
            scrollView.contentOffset.x = target + away
            written = scrollView.contentOffset.x
        }
    }
}

// Hands over the UIKit scroll view a SwiftUI ScrollView is drawn with, found from a view inside its content.
private struct ScrollFinder: UIViewRepresentable {
    let found: (UIScrollView) -> Void

    func makeUIView(context: Context) -> FinderView {
        let view = FinderView()
        view.isUserInteractionEnabled = false
        view.found = found
        return view
    }

    func updateUIView(_ view: FinderView, context: Context) {
        view.found = found
    }

    final class FinderView: UIView {
        var found: ((UIScrollView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            var view = superview
            while let current = view {
                if let scrollView = current as? UIScrollView {
                    found?(scrollView)
                    return
                }
                view = current.superview
            }
        }
    }
}

// Where the focus is along the row, on five dots at most.
private struct PageDots: View {
    let count: Int
    let current: Int
    let layout: HomeLayout

    var body: some View {
        let u = layout
        let pages = min(max((count + 1) / 2, 1), 5)
        let page = min(current * pages / max(count, 1), pages - 1)
        HStack(spacing: u(11.5)) {
            ForEach(0..<pages, id: \.self) { index in
                Capsule()
                    .fill(.white.opacity(index == page ? 1 : 0.3))
                    .frame(width: u(index == page ? 29.5 : 10), height: u(10))
            }
        }
        .opacity(pages > 1 ? 1 : 0)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: page)
    }
}

private struct HomeCard: View {
    let game: Game
    let download: StoreDownload?
    // An update waits for the game: a mark on its cover.
    var update = false
    let size: CGSize
    let focused: Bool
    let reflects: Bool
    let layout: HomeLayout
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let u = layout
        let shape = RoundedRectangle(cornerRadius: size.width * 0.075, style: .continuous)
        ArtView(url: game.art.cover, game: game, side: u(CoverSize.focused.height))
            .frame(width: size.width, height: size.height)
            // Light catching the top of the cover, as on glass.
            .overlay {
                LinearGradient(stops: [.init(color: .white.opacity(0.08), location: 0),
                                       .init(color: .white.opacity(0), location: 0.3)],
                               startPoint: .top, endPoint: .bottom)
            }
            // The row draws the focused cover `CoverRow.grow` times larger; its labels keep their own size.
            .overlay(alignment: .topTrailing) {
                if !game.canRunHere {
                    Text("Windows")
                        .font(.system(size: u(25), weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, u(15))
                        .frame(height: u(43))
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(u(13))
                        .scaleEffect(focused ? 1 / CoverRow.grow : 1, anchor: .topTrailing)
                }
            }
            .overlay(alignment: .topTrailing) {
                if update && game.canRunHere {
                    UpdateBadge(side: u(46))
                        .padding(u(13))
                        .scaleEffect(focused ? 1 / CoverRow.grow : 1, anchor: .topTrailing)
                        .transition(.updateBadge(calm: calm, anchor: .topTrailing))
                }
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: update)
            .overlay(alignment: .bottomTrailing) {
                if focused && game.canRunHere {
                    RunsHereBadge(layout: u)
                        .padding(u(15))
                        .scaleEffect(1 / CoverRow.grow, anchor: .bottomTrailing)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottom) {
                if let fraction = downloadFraction(game, download) {
                    DownloadBar(fraction: fraction, width: size.width - 16)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(focused ? 0.1 : 0.18), lineWidth: u.line(2)))
            // With Reduce Motion the ring does not glide: each focused cover has its own, faded in.
            .background {
                if focused && calm {
                    SelectionFrame(cover: size, unit: u.unit / CoverRow.grow)
                        .transition(.opacity)
                }
            }
            // Behind the cover and its ring; the picture's foot row lies 6 units under the cover. Both kinds are
            // there, ready, and fade into each other as the cover grows or shrinks.
            .background(alignment: .top) {
                if reflects {
                    ZStack(alignment: .top) {
                        reflection(focused: false, size: size).opacity(focused ? 0 : 1)
                        reflection(focused: true, size: size).opacity(focused ? 1 : 0)
                    }
                }
            }
            .accessibilityLabel(game.name)
    }

    private func reflection(focused: Bool, size: CGSize) -> some View {
        let picture = ArtLoader.reflectionSize(focused: focused)
        let pixel = size.width / CGFloat(ArtLoader.reflectionWidth)
        return CoverReflection(game: game, focused: focused)
            .frame(width: CGFloat(picture.width) * pixel, height: CGFloat(picture.height) * pixel)
            .offset(y: size.height + layout(6) - CGFloat(ArtLoader.reflectionTop) * pixel)
    }
}

private struct CoverReflection: View {
    let game: Game
    let focused: Bool
    @State private var loaded: (key: String, image: CGImage)?

    var body: some View {
        let key = ArtLoader.reflectionKey(game, focused: focused)
        let image = loaded?.key == key ? loaded?.image : ArtLoader.shared.cachedReflection(key)
        ZStack {
            Color.clear
            if let image {
                Image(decorative: image, scale: 1).resizable()
            }
        }
        .task(id: key) {
            guard let image = await ArtLoader.shared.reflection(of: game, focused: focused) else { return }
            loaded = (key, image)
        }
        .allowsHitTesting(false)
    }
}

private func downloadFraction(_ game: Game, _ download: StoreDownload?) -> CGFloat? {
    if let download {
        return download.total > 0 ? min(max(CGFloat(download.done) / CGFloat(download.total), 0), 1) : 0
    }
    if case .downloading(let done, let total) = game.install {
        return total > 0 ? min(max(CGFloat(done) / CGFloat(total), 0), 1) : 0
    }
    return nil
}

private struct DownloadBar: View {
    let fraction: CGFloat
    let width: CGFloat

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.black.opacity(0.55))
            Capsule().fill(Palette.accent)
                .frame(width: width * fraction)
        }
        .frame(width: width, height: 4)
        .padding(.bottom, 8)
    }
}

// A cover in the library's grid: ringed and lit as on the home when the controller is on it.
struct CoverCard: View {
    let game: Game
    var download: StoreDownload?
    let height: CGFloat
    let focused: Bool

    var body: some View {
        let width = height * 2 / 3
        let shape = RoundedRectangle(cornerRadius: width * 0.075, style: .continuous)
        ArtView(url: game.art.cover, game: game, side: height)
            .frame(width: width, height: height)
            .saturation(game.canRunHere ? 1 : 0.35)
            .brightness(game.canRunHere ? 0 : -0.12)
            .overlay(alignment: .topTrailing) {
                if !game.canRunHere {
                    Text("Windows")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.6), in: Capsule())
                        .padding(7)
                }
            }
            .overlay(alignment: .bottom) {
                if let fraction = downloadFraction(game, download) {
                    DownloadBar(fraction: fraction, width: width - 16)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 1))
            .background {
                if focused {
                    SelectionFrame(cover: CGSize(width: width, height: height), unit: height / CoverSize.focused.height)
                }
            }
            .scaleEffect(focused ? 1.08 : 1, anchor: .bottom)
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: focused)
            .accessibilityLabel(game.name)
    }
}

// A game MetalDeck can run: the mark on a metal tile, and what it runs.
private struct RunsHereBadge: View {
    let layout: HomeLayout

    var body: some View {
        let u = layout
        let shape = RoundedRectangle(cornerRadius: u(10), style: .continuous)
        HStack(spacing: u(8)) {
            RoundedRectangle(cornerRadius: u(7), style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: 0xe4e5e8), Color(hex: 0xa2a4a9), Color(hex: 0xd8d8db)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: u(32), height: u(32))
                .overlay { BrandMark(color: Color(hex: 0x101216)).frame(width: u(20), height: u(21.5)) }
            VStack(alignment: .leading, spacing: 0) {
                Text("LINUX")
                    .font(.system(size: u(15.8), weight: .bold))
                Text("RUNS HERE")
                    .font(.system(size: u(12)))
                    .tracking(u(-0.6))
                    .opacity(0.85)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, u(10.5))
        .frame(height: u(47))
        .background(shape.fill(.black.opacity(0.45)))
        .overlay(shape.strokeBorder(.white.opacity(0.2), lineWidth: u.line(1.5)))
        .fixedSize()
    }
}

// Under the focused row: where the focus is along it, then the focused game and Play.
private struct HeroDetail: View {
    let game: Game
    let count: Int
    let current: Int
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    let layout: HomeLayout
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let u = layout
        let play = homePlay(game, service: service)
        let actions = u.size.width - u.trailingColumn - u(373)
        ZStack(alignment: .topLeading) {
            PageDots(count: count, current: current, layout: u)
                .frame(width: u.size.width, height: u(10))
                .offset(y: u(17.5))
            // A new game's facts come in over the last one's, rising a little as they appear.
            ZStack(alignment: .topLeading) {
                Text(game.name)
                    .font(.system(size: u(50), weight: .bold))
                    .tracking(u(-1))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(width: max(actions - u.column - u(40), 0), height: u(60), alignment: .leading)
                    .offset(y: u(62.5))
                status
                    .frame(height: u(36))
                    .offset(y: u(127.5))
                chips
                    .offset(y: u(178.5))
            }
            .offset(x: u.column)
            .id(game.id)
            .transition(calm ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: u(10))),
                                                      removal: .opacity))
            HStack(spacing: u(25)) {
                PlayButton(play: play, layout: u) { state.actions?.primary(game) }
                more
            }
            .offset(x: actions, y: u(68))
            if pad.connected && play.enabled {
                HStack(spacing: u(11.5)) {
                    Image(systemName: pad.glyphs[.a] ?? "a.circle")
                        .resizable()
                        .scaledToFit()
                        .frame(width: u(27), height: u(27))
                    Text(play.title.capitalized)
                }
                .font(.system(size: u(23)))
                .tracking(u(-1.4))
                .foregroundStyle(Color(hex: 0x959ead))
                .frame(width: u(265), height: u(30))
                .offset(x: actions, y: u(181.5))
            }
        }
        .frame(width: u.size.width, height: u(RowHeight.detail), alignment: .topLeading)
        .animation(state.gliding ? nil : .easeOut(duration: 0.22), value: game.id)
    }

    private var status: some View {
        let u = layout
        let download = service.downloads[game.id]
        return HStack(spacing: u(13)) {
            fact("clock", width: 24, formatLastPlayed(game.lastPlayed, now: Date(), calendar: .current))
            dot(4.5)
            fact("gamecontroller.fill", width: 30, formatPlaytime(minutes: game.playtimeMinutes))
            dot(4.5)
            fact(statusSymbol(download), width: 26,
                 installStatus(game, download: download, update: service.updateRuns.contains(game.id),
                               outdated: service.hasUpdate(game)))
        }
        .font(.system(size: u(26)).monospacedDigit())
        .tracking(u(-1.4))
        .foregroundStyle(Color(hex: 0xa6acb3))
        .lineLimit(1)
    }

    private var chips: some View {
        let u = layout
        let words = known
        return HStack(spacing: u(12.5)) {
            ForEach(words.indices, id: \.self) { index in
                if index > 0 { dot(5) }
                Text(words[index])
            }
        }
        .font(.system(size: u(22.3)).monospacedDigit())
        .tracking(u(-1.3))
        .foregroundStyle(Color(hex: 0xafb4bd))
        .lineLimit(1)
        .padding(.horizontal, u(16.5))
        .frame(height: u(41))
        .background(Glass(shape: RoundedRectangle(cornerRadius: u(10.5), style: .continuous), rim: u.line(1.5),
                          fill: 0.08))
    }

    private var more: some View {
        let u = layout
        return Button {
            Feedback.play(.select)
            state.page = game.id
        } label: {
            HStack(spacing: u(5.6)) {
                ForEach(0..<3, id: \.self) { _ in dot(8) }
            }
            .foregroundStyle(Color(hex: 0xb6bbc4))
            .frame(width: u(83), height: u(83))
            .background(Glass(shape: RoundedRectangle(cornerRadius: u(19), style: .continuous), rim: u.line(2.5),
                              fill: 0.09))
            .contentShape(MinimumHit(reach: 8))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Details")
    }

    private func dot(_ units: CGFloat) -> some View {
        Circle().frame(width: layout(units), height: layout(units))
    }

    private func fact(_ symbol: String, width: CGFloat, _ text: String) -> some View {
        HStack(spacing: layout(11.5)) {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .fontWeight(.medium)
                .frame(width: layout(width), height: layout(26))
            Text(text)
        }
    }

    private func statusSymbol(_ download: StoreDownload?) -> String {
        if download != nil { return "arrow.down.circle.fill" }
        guard game.canRunHere else { return "xmark.octagon.fill" }
        switch game.install {
        case .installed: return service.hasUpdate(game) ? "arrow.down.circle.fill" : "checkmark.seal.fill"
        case .downloading: return "pause.circle.fill"
        case .notInstalled: return "icloud.and.arrow.down"
        }
    }

    // What is known for sure: its size on this device, what it is built for, and Steam's word on controllers.
    private var known: [String] {
        var known: [String] = []
        if case .installed(_, let bytes) = game.install, bytes > 0 { known.append(formatSize(bytes: bytes)) }
        known.append(game.canRunHere ? "Linux" : "Windows")
        switch game.details.controller {
        case .full: known.append("Full controller support")
        case .partial: known.append("Partial controller support")
        case nil: break
        }
        return known
    }
}

// What Play does for a game on the home, the way its page's main button would.
struct HomePlay: Equatable {
    let title: String
    let symbol: String
    let enabled: Bool
    var busy = false
    var opensDownloads = false
}

@MainActor
func homePlay(_ game: Game, service: SteamService) -> HomePlay {
    if service.launching == game.id { return HomePlay(title: "STARTING", symbol: "play.fill", enabled: false, busy: true) }
    guard game.canRunHere else { return HomePlay(title: "WINDOWS ONLY", symbol: "xmark.octagon", enabled: false) }
    if let download = service.downloads[game.id] {
        let title = download.total > 0 ? "\(Int(min(download.done, download.total) * 100 / download.total))%" : "PREPARING"
        return HomePlay(title: title, symbol: "arrow.down", enabled: false, busy: true)
    }
    if service.updateQueue.contains(game.id) { return HomePlay(title: "QUEUED", symbol: "clock", enabled: false) }
    switch game.install {
    case .installed:
        if service.hasUpdate(game) { return HomePlay(title: "UPDATE", symbol: "arrow.triangle.2.circlepath", enabled: service.canInstall) }
        return HomePlay(title: "PLAY", symbol: "play.fill", enabled: service.canPlay)
    case .downloading: return HomePlay(title: "RESUME", symbol: "arrow.down.to.line", enabled: service.canInstall)
    case .notInstalled: return HomePlay(title: "INSTALL", symbol: "arrow.down.to.line", enabled: service.canInstall)
    }
}

private struct PlayButton: View {
    let play: HomePlay
    let layout: HomeLayout
    let run: () -> Void

    var body: some View {
        let u = layout
        let size = u(CGSize(width: 265, height: 101))
        Button(action: run) {
            HStack(spacing: u(19)) {
                Group {
                    if play.busy {
                        // The system's spinner is 20 points across.
                        ProgressView().tint(.white).scaleEffect(u(31) / 20)
                    } else {
                        Image(systemName: play.symbol)
                            .resizable()
                            .scaledToFit()
                    }
                }
                .frame(width: u(27), height: u(31))
                Text(play.title)
                    .font(.system(size: u(36.5), weight: .bold))
                    .tracking(u(-1.7))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .foregroundStyle(play.enabled ? .white : Palette.secondary)
            .padding(.horizontal, u(24))
            .frame(width: size.width, height: size.height)
            .background {
                if play.enabled {
                    ZStack {
                        BreathingImage(image: HomeArt.playButton(size: size, unit: u.unit, part: .light), low: 0.75)
                        Image(uiImage: HomeArt.playButton(size: size, unit: u.unit, part: .shape)).resizable()
                    }
                    .padding(-u(HomeArt.playReach))
                } else {
                    Glass(shape: RoundedRectangle(cornerRadius: u(21), style: .continuous), rim: u.line(2.5), fill: 0.1)
                        .padding(u(9))
                }
            }
            .contentShape(MinimumHit(reach: 6))
        }
        .buttonStyle(PressStyle())
        .disabled(!play.enabled)
    }
}

func homeInsets(_ safe: EdgeInsets, housing: HousingSide?) -> EdgeInsets {
    let sides = sideMargins(leading: safe.leading, trailing: safe.trailing, housing: housing)
    return EdgeInsets(top: safe.top, leading: sides.leading, bottom: safe.bottom, trailing: sides.trailing)
}

private struct TopBar: View {
    @ObservedObject var service: SteamService
    let layout: HomeLayout
    let downloads: DownloadSummary?
    let openDownloads: () -> Void
    let openSignIn: () -> Void
    let library: () -> Void
    let search: () -> Void
    let menu: () -> Void
    let quick: () -> Void
    let section: HomeSection
    let padConnected: Bool

    // A narrow screen or window gives up what homeBarShapes lists, in its order, rather than overflow.
    var body: some View {
        let u = layout
        ViewThatFits(in: .horizontal) {
            bar(homeBarShapes[0])
            bar(homeBarShapes[1])
            bar(homeBarShapes[2])
            bar(homeBarShapes[3])
            bar(homeBarShapes[4])
            bar(homeBarShapes[5])
        }
        .frame(height: u.barHeight)
        .padding(.leading, u.barLeading)
        .padding(.trailing, u.barTrailing)
        .padding(.top, u.barTop)
    }

    // The mockup's places and gaps, grown with the bar (BarMeasures).
    private func bar(_ shape: HomeBarShape) -> some View {
        let u = layout
        let grow = BarMeasures.grow
        return HStack(spacing: 0) {
            menuButton
            brand(word: shape.word)
                .padding(.leading, u(35.5 * grow))
            BarButton(symbol: "magnifyingglass", icon: 29, label: "Search", fill: 0.22, layout: u,
                      labelShown: shape.labels, action: search)
                .padding(.leading, u(42 * grow))
            BarButton(symbol: "square.grid.2x2", icon: 27.5, label: "Library", fill: 0.12, layout: u,
                      labelShown: shape.labels, action: library)
                .padding(.leading, u(21 * grow))
            Spacer(minLength: u(20 * grow))
            if let downloads, shape.chip != .none {
                downloadsChip(downloads, named: shape.chip == .named)
                    .padding(.trailing, u(21 * grow))
                    .transition(.opacity)
            }
            StatusCapsule(service: service, padConnected: padConnected, layout: u, quick: quick, openSignIn: openSignIn,
                          nameShown: shape.name)
        }
    }

    private var menuButton: some View {
        let u = layout
        let grow = BarMeasures.grow
        return Button {
            menu()
        } label: {
            VStack(spacing: u(4.5 * grow)) {
                ForEach(0..<3, id: \.self) { _ in
                    Capsule().fill(Color(hex: 0xbecad3)).frame(width: u(34 * grow), height: u(3.4 * grow))
                }
            }
            .frame(width: u(77 * grow), height: u.barHeight)
            .background(Glass(shape: Capsule(), rim: u.line(2.5)))
            .contentShape(MinimumHit(reach: 10))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Menu")
    }

    @ViewBuilder
    private func brand(word: Bool) -> some View {
        let u = layout
        let grow = BarMeasures.grow
        if word {
            HStack(spacing: u(25 * grow)) {
                HomeMark()
                    .frame(width: u(46 * grow), height: u(50 * grow))
                brandWord
            }
            .fixedSize()
        } else {
            HomeMark()
                .frame(width: u(46 * grow), height: u(50 * grow))
        }
    }

    // MetalDeck at the bar's words' size, its line of light as long for it as the mockup draws it.
    private var brandWord: some View {
        let u = layout
        let words = BarMeasures.words / 35.5
        return Text("MetalDeck")
            .font(.system(size: u(BarMeasures.words), weight: .semibold))
            .tracking(u(-0.9 * words))
            .foregroundStyle(Color(hex: 0xfcfeff))
            .overlay {
                BarLine(width: u(170 * words), colors: [Color(hex: 0x2fb4ff, opacity: 0), Color(hex: 0x6ff3fc),
                                                        Color(hex: 0x2fb4ff, opacity: 0)],
                        glow: Color(hex: 0x35c8f5), layout: u)
                    .opacity(section == .home ? 1 : 0.25)
                    .offset(y: u(33 * BarMeasures.grow))
            }
    }

    // At the status capsule's size, as it stands beside it; without the download's name where the bar is short of room.
    private func downloadsChip(_ downloads: DownloadSummary, named: Bool) -> some View {
        let u = layout
        let grow = BarMeasures.grow, words = BarMeasures.figures / 29.4
        return Button {
            Feedback.play(.select)
            openDownloads()
        } label: {
            HStack(spacing: u(14 * grow)) {
                Image(systemName: downloads.paused ? "pause.circle.fill" : "arrow.down.circle.fill")
                    .foregroundStyle(downloads.paused ? Palette.waiting : Palette.glow)
                if named {
                    Text(downloads.name ?? "\(downloads.count) downloads").lineLimit(1).frame(maxWidth: u(260 * words))
                }
                if let fraction = downloads.fraction { Text("\(Int((fraction * 100).rounded(.down)))%") }
            }
            .font(.system(size: u(BarMeasures.figures)).monospacedDigit())
            .foregroundStyle(StatusCapsule.textColor)
            .padding(.horizontal, u(30 * grow))
            .frame(height: u.barHeight)
            .background(Glass(shape: Capsule(), rim: u.line(2.5)))
            .contentShape(MinimumHit(reach: 8))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Downloads")
    }
}

// The logo in the bar, its M in brushed metal.
private struct HomeMark: View {
    var body: some View {
        GeometryReader { geometry in
            let unit = geometry.size.width / MarkGeometry.size.width
            let metal = LinearGradient(stops: [.init(color: Color(hex: 0xf4fafd), location: 0),
                                               .init(color: Color(hex: 0xe4f1fb), location: 0.3),
                                               .init(color: Color(hex: 0x9cc6e0), location: 0.65),
                                               .init(color: Color(hex: 0x557fab), location: 1)],
                                       startPoint: .top, endPoint: .bottom)
            ZStack(alignment: .topLeading) {
                MarkHalf(left: true).fill(metal)
                MarkHalf(left: false).fill(metal)
                Circle()
                    .fill(Brand.ball)
                    .frame(width: MarkGeometry.ball * 2 * unit, height: MarkGeometry.ball * 2 * unit)
                    .position(x: MarkGeometry.center.x * unit, y: MarkGeometry.center.y * unit)
            }
        }
        .accessibilityHidden(true)
    }
}

// What just happened, on the dark pill the controller's hints use. `unit` is the screen's unit for mockups 920 high.
private struct NoticeBanner: View {
    let notice: Notice
    let unit: CGFloat

    var body: some View {
        HStack(spacing: unit * 16) {
            Image(systemName: notice.kind == .done ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .resizable()
                .scaledToFit()
                .frame(width: unit * 32, height: unit * 32)
                .foregroundStyle(notice.kind == .done ? Palette.ready : Palette.problem)
            Text(notice.text)
                .font(.system(size: unit * 28, weight: .medium))
                .tracking(-unit * 0.7)
                .foregroundStyle(Color(hex: 0xebf0f8))
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, unit * 28)
        .frame(minHeight: unit * 72)
        .background(Capsule().fill(Color(hex: 0x242830, opacity: 0.96)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.08), lineWidth: max(unit * 1.5, 0.67)))
        .shadow(color: .black.opacity(0.45), radius: unit * 30, y: unit * 10)
    }
}

private struct QuittingView: View {
    var body: some View {
        ZStack {
            Palette.background
            VStack(spacing: 14) {
                ProgressView().tint(Palette.primary)
                Text("Closing MetalDeck…")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.secondary)
            }
        }
        .transition(.opacity)
    }
}

// The home before the first sign-in: the mark, one line and the questions' main answer, ringed for the controller.
private struct SignInPanel: View {
    let layout: HomeLayout
    let padConnected: Bool
    let openSignIn: () -> Void
    @State private var entered = false
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let u = layout
        let shape = RoundedRectangle(cornerRadius: u(26), style: .continuous)
        let button = CGSize(width: u(560), height: u(122))
        VStack(spacing: 0) {
            BrandMark(color: Palette.primary)
                .frame(width: u(118))
                .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: -u(30)), delay: 0, calm: calm))
            Text("Sign in to Steam")
                .font(.system(size: u(66), weight: .bold))
                .tracking(-u(1.3))
                .foregroundStyle(.white)
                .padding(.top, u(44))
                .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: u(30)), delay: 0.04, calm: calm))
            Text("Your games show here once you are signed in.")
                .font(.system(size: u(36)))
                .tracking(-u(0.8))
                .foregroundStyle(Color(hex: 0xb0b2b9))
                .multilineTextAlignment(.center)
                .padding(.top, u(20))
                .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: u(30)), delay: 0.08, calm: calm))
            Button {
                Feedback.play(.confirm)
                openSignIn()
            } label: {
                HStack(spacing: u(20)) {
                    Image(systemName: "person.crop.circle")
                        .font(.system(size: u(42), weight: .semibold))
                    Text("Sign in")
                        .font(.system(size: u(44), weight: .semibold))
                        .tracking(-u(0.44))
                }
                .foregroundStyle(.white)
                .frame(width: button.width, height: button.height)
                .background(shape.fill(Color(hex: 0x1d559f)))
                .overlay(shape.strokeBorder(Color(hex: 0x4a88dc), lineWidth: u.line(1.8)))
                .background {
                    if padConnected {
                        let ring = RoundedRectangle(cornerRadius: u(26 + 13), style: .continuous)
                        ring.fill(Color(hex: 0x050a14, opacity: 0.9))
                            .overlay(ring.strokeBorder(Color(hex: 0x2f80e9), lineWidth: u(6.7)))
                            .padding(-u(13))
                            .transition(.opacity)
                    }
                }
                .contentShape(MinimumHit())
            }
            .buttonStyle(PressStyle())
            .padding(.top, u(64))
            .animation(.easeOut(duration: 0.2), value: padConnected)
            .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: u(40)), delay: 0.12, calm: calm))
        }
        .padding(.horizontal, u.column)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { entered = true }
        .transition(.opacity)
    }
}
