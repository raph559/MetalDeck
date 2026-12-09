import Network
import SwiftUI
import UIKit

enum HomeCover: String, Identifiable {
    case signIn, diagnostics, logs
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
    // The side of the screen the notch or Dynamic Island is on, from how the phone is held.
    @Published var housing: HousingSide?
    @Published var focus = FocusGrid(rowCounts: [0, 0, 0])
    @Published var page: UInt32? { didSet { pageChanged(from: oldValue) } }
    @Published var pageFocus = PageFocus(shotCount: 0)
    // The screenshot shown full screen over the page.
    @Published var viewer: Int?
    @Published private(set) var store: [UInt32: StoreDetails] = [:]
    @Published private(set) var storeLoading: Set<UInt32> = []
    @Published private(set) var section = HomeSection.home
    @Published private(set) var libraryTab = LibraryTab.installed
    @Published private(set) var librarySort = LibrarySort.name
    @Published var query = "" { didSet { if query != oldValue { refreshShelf(resetFocus: true) } } }
    @Published var keyboardOpen = false
    @Published var keyboard = PadKeyboard()
    @Published var grid = GridFocus(count: 0, columns: 5)
    @Published private(set) var shelf: [Game] = []
    // Asks the library screen to put the search field's cursor in, for touch.
    @Published var wantsSearchField = false
    // PS: the side menu; PS held: quick access; Power over the side menu.
    @Published var menuOpen = false
    @Published var menuFocus = 0
    @Published var quickOpen = false
    @Published var quickFocus = 0
    @Published var powerOpen = false
    @Published var powerFocus = PowerItem.cancel
    // The game whose menus are drawn over it, until they have faded out.
    @Published var overlay: UInt32?
    @Published var downloadsFocus = ItemFocus<UInt32>()
    @Published var settingsFocus = 0
    // Sign-in, Diagnostics or Logs over the home: the controller leaves the home alone meanwhile.
    @Published var cover: HomeCover?
    var modalOpen: Bool { cover != nil }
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

    // The game's menus go with it; its page shows what changed.
    func gameEnded(_ appid: UInt32) {
        overlay = nil
        menuOpen = false
        quickOpen = false
        powerOpen = false
        page = appid
        reload()
    }

    private var glideAt: (duration: TimeInterval, time: TimeInterval)?

    // The controller's next move comes from a held direction, due after this long.
    func glide(_ duration: TimeInterval?) {
        glideAt = duration.map { ($0, CACurrentMediaTime()) }
    }

    // A held direction scrolls at an even pace from cover to cover, each move running into the next; a single move
    // or a tap settles on its cover.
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
        let (steam, guest, remote) = (steamRoot, guestRoot, remoteGames)
        Task.detached(priority: .utility) { [weak self] in
            let local = (try? SteamLibrary.load(steamRoot: steam, guestRoot: guest)) ?? Library()
            let merged = SteamLibrary.merge(local: local, remote: remote, steamRoot: steam, guestRoot: guest)
            await self?.apply(merged)
        }
    }

    func applyRemote(_ games: [StoreLibraryGame]) {
        remoteGames = games
        reload()
    }

    private func apply(_ loaded: Library) {
        replace(with: loaded)
        self.loaded = true
        libraryRead?(loaded)
        let next = reloads.finished()
        next.done.forEach { $0() }
        if next.again { read() }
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
        pageFocus = PageFocus(shotCount: page.flatMap { store[$0] }?.screenshots.count ?? 0)
        if let page { loadStore(page) }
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
            if self.page == appid { self.pageFocus.setShotCount(details?.screenshots.count ?? 0) }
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
            if libraryTab == .installed && library.installed.isEmpty { libraryTab = .runsHere }
            refreshShelf(resetFocus: false)
        case .settings:
            if self.section != .settings { settingsFocus = 0 }
        case .home, .downloads:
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

    func switchTab(_ tab: LibraryTab) {
        guard tab != libraryTab else { return }
        libraryTab = tab
        refreshShelf(resetFocus: true)
    }

    func setSort(_ sort: LibrarySort) {
        guard sort != librarySort else { return }
        librarySort = sort
        refreshShelf(resetFocus: true)
    }

    func cycleSort() {
        setSort(librarySort.next)
    }

    func type(_ key: KeyboardKey) {
        Feedback.play(.move)
        query = PadKeyboard.apply(key, to: query)
    }

    func openShelf(_ index: Int) {
        guard shelf.indices.contains(index) else { return }
        grid.focus(index)
        page = shelf[index].id
    }

    func setGridColumns(_ columns: Int) {
        if grid.columns != columns { grid.setColumns(columns) }
    }

    // The library screen's games, the focused one kept across install refreshes.
    private func refreshShelf(resetFocus: Bool) {
        let focused = resetFocus ? nil : shelfGame?.id
        shelf = libraryGames(library, tab: libraryTab, sort: librarySort, query: query)
        grid.setCount(shelf.count)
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
    @ObservedObject var model: HomeModel
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput

    var body: some View {
        GeometryReader { geometry in
            let safe = geometry.safeAreaInsets
            let insets = homeInsets(safe, housing: state.housing)
            ZStack {
                if state.overlay != nil {
                    MenusOver(state: state, service: service, pad: pad, game: state.overlayGame, inGame: true,
                              insets: insets)
                } else {
                    home(insets: insets, size: CGSize(width: geometry.size.width + safe.leading + safe.trailing,
                                                      height: geometry.size.height + safe.top + safe.bottom))
                }
                if state.booting {
                    BootScreen(committed: { state.bootCommitted(start: $0) }) { state.endBoot() }
                        .transition(.opacity)
                        .zIndex(5)
                }
                if state.quitting {
                    QuittingView().zIndex(6)
                }
            }
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.35), value: state.page)
            .animation(.easeInOut(duration: 0.3), value: state.section)
            .animation(.spring(response: 0.35, dampingFraction: 0.9), value: state.menuOpen)
            .animation(.spring(response: 0.35, dampingFraction: 0.9), value: state.quickOpen)
            .animation(.easeOut(duration: 0.2), value: state.powerOpen)
            .animation(.easeOut(duration: 0.2), value: state.prompt?.id)
            .animation(.easeInOut(duration: 0.3), value: service.notice)
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .fullScreenCover(item: $state.cover) { sheet in
            if sheet == .signIn {
                SignInSheet(service: service) { state.cover = nil }
            } else {
                NavigationStack {
                    Group {
                        switch sheet {
                        case .diagnostics: DiagnosticsView(model: model)
                        case .logs: LogView(model: model)
                        case .signIn: EmptyView()
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { state.cover = nil }
                        }
                    }
                }
                .preferredColorScheme(.dark)
            }
        }
        .onAppear { state.reload() }
        .onChange(of: service.storeState) { newState in
            if newState.isSignedIn { state.reload() }
        }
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
            Backdrop(game: state.focusedGame, layout: layout)
            if state.showsSignIn(service) {
                SignInPanel { state.cover = .signIn }
            } else {
                LibraryRows(state: state, service: service, pad: pad, layout: layout)
            }
            VStack(spacing: 0) {
                TopBar(service: service, layout: layout,
                       scrim: state.focus.row > (state.rows.firstIndex { !$0.isEmpty } ?? 0),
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
            switch state.section {
            case .library:
                LibraryScreen(state: state, service: service, pad: pad, insets: insets)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
                    .zIndex(0.8)
            case .downloads:
                DownloadsScreen(state: state, service: service, pad: pad, insets: insets)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
                    .zIndex(0.8)
            case .settings:
                SettingsScreen(state: state, settings: state.settings, service: service, pad: pad, insets: insets)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
                    .zIndex(0.8)
            case .home:
                EmptyView()
            }
            if let game = state.pageGame {
                GamePage(game: game, state: state, service: service, insets: insets, padConnected: pad.connected)
                    .transition(.opacity)
                    .zIndex(1)
            }
            if showsHints {
                HintBar(pad: pad, hints: hints)
                    .padding(.trailing, edgeRowMargin(insets.trailing) + 24)
                    .padding(.bottom, max(insets.bottom, 12) + 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .allowsHitTesting(false)
                    .zIndex(1.5)
            }
            MenusOver(state: state, service: service, pad: pad, game: nil, inGame: false, insets: insets)
                .zIndex(2)
            if let notice = service.notice {
                NoticeBanner(notice: notice)
                    .padding(.bottom, max(insets.bottom, 12) + 8)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(3)
            }
            if let prompt = state.prompt {
                Color.black.opacity(0.45)
                    .onTapGesture { state.answer(nil) }
                    .transition(.opacity)
                    .zIndex(4)
                PromptPanel(prompt: prompt, state: state, pad: pad)
                    .transition(.scale(scale: 0.95).combined(with: .opacity))
                    .zIndex(4.1)
            }
        }
    }

    // The panels carry their own hints; the pad's keyboard covers the bar; the home's games have theirs under Play.
    private var showsHints: Bool {
        !(state.menuOpen || state.quickOpen || state.powerOpen || state.prompt != nil)
            && !(state.keyboardOpen && state.libraryOpen && state.page == nil)
            && !(state.section == .home && state.page == nil && !state.showsSignIn(service))
    }

    private var hints: [(PadButton, String)] {
        if let game = state.pageGame {
            if state.viewer != nil { return [(.b, "Close")] }
            switch state.pageFocus.zone {
            case .screenshots: return [(.a, "View"), (.b, "Back")]
            case .details: return [(.b, "Back")]
            case .action: break
            }
            if state.pageFocus.secondary, let other = pageSecondary(game, service: service) {
                return [(.a, other.title), (.b, "Back")]
            }
            if !game.isInstalled && !service.storeState.isSignedIn { return [(.a, "Sign in"), (.b, "Back")] }
            guard game.canRunHere else { return [(.b, "Back")] }
            if service.downloads[game.id] != nil { return [(.b, "Back")] }
            switch game.install {
            case .installed:
                return game.launches.count > 1 ? [(.a, "Play"), (.y, "Launch options"), (.b, "Back")]
                                               : [(.a, "Play"), (.b, "Back")]
            case .notInstalled, .downloading: return [(.a, "Install"), (.b, "Back")]
            }
        }
        switch state.section {
        case .library:
            if state.keyboardOpen { return [(.a, "Type"), (.x, "Delete"), (.y, "Space"), (.b, "Done")] }
            return [(.a, "Open"), (.y, "Search"), (.x, "Sort"), (.b, "Back")]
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

// Where things go on the home, in the units of the 2000 by 1125 mockup it follows. The screen's height sets the unit;
// what the mockup holds to the left or right edge stays there, and a wider screen's extra room goes between.
struct HomeLayout {
    let size: CGSize
    let unit: CGFloat
    // Where the content starts and, from the right edge, ends.
    let column: CGFloat
    // Added above everything where the top of the screen is taken.
    let top: CGFloat

    init(size: CGSize, insets: EdgeInsets) {
        self.size = size
        unit = min(size.height / 1125, size.width / 2000)
        column = max(198 * unit, max(insets.leading, insets.trailing) + 4)
        top = max(insets.top - 30 * unit, 0)
    }

    func callAsFunction(_ units: CGFloat) -> CGFloat { units * unit }

    func callAsFunction(_ units: CGSize) -> CGSize {
        CGSize(width: units.width * unit, height: units.height * unit)
    }

    // A rule or a rim, never thinner than two pixels.
    func line(_ units: CGFloat) -> CGFloat { max(units * unit, 0.67) }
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
// behind its place. While a held direction runs through the games it waits for the focus to rest.
private struct Backdrop: View {
    let game: Game?
    let layout: HomeLayout
    @State private var shown: Game?
    @State private var light = Color(hex: 0xbf6739)

    var body: some View {
        let u = layout
        ZStack {
            LinearGradient(stops: [.init(color: Color(hex: 0x131b27), location: 0),
                                   .init(color: Color(hex: 0x141a29), location: 0.3),
                                   .init(color: Color(hex: 0x11141e), location: 0.68),
                                   .init(color: Color(hex: 0x0e131d), location: 0.9)],
                           startPoint: .top, endPoint: .bottom)
            glow(Color(hex: 0x1c3c66), 0.55, x: u.size.width - u(450), y: u(300), radius: u(520))
            glow(Color(hex: 0x1d4866), 0.45, x: u.column - u(30), y: u(250), radius: u(380))
            glow(light, 0.46, x: u.column + u(330), y: u(250), radius: u(490))
        }
        .frame(width: u.size.width, height: u.size.height)
        .clipped()
        .allowsHitTesting(false)
        .task(id: game) {
            if shown != nil && game != nil && game?.id != shown?.id { try? await Task.sleep(nanoseconds: 250_000_000) }
            guard !Task.isCancelled else { return }
            shown = game
        }
        .task(id: shown?.id) {
            guard let url = shown?.art.cover ?? shown?.art.hero,
                  let color = await ArtLoader.shared.image(url, maxPixel: 24)?.glowColor, !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.6)) { light = color }
        }
    }

    private func glow(_ color: Color, _ opacity: Double, x: CGFloat, y: CGFloat, radius: CGFloat) -> some View {
        RadialGradient(colors: [color.opacity(opacity), color.opacity(opacity * 0.5), color.opacity(0)],
                       center: .center, startRadius: 0, endRadius: radius)
            .frame(width: radius * 2, height: radius * 2)
            .position(x: x, y: y)
    }
}

private struct LibraryRows: View {
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    let layout: HomeLayout

    var body: some View {
        let u = layout
        let rows = state.rows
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
                    if state.loaded && rows.allSatisfy(\.isEmpty) {
                        Text("No games in Steam's library yet.")
                            .font(.system(size: u(30)))
                            .foregroundStyle(Palette.secondary)
                            .padding(.leading, u.column)
                    }
                    Color.clear.frame(height: max(u.size.height - u(RowHeight.above + RowHeight.open) - u.top, 0))
                }
                .animation(.spring(response: 0.4, dampingFraction: 0.9), value: state.focus.row)
            }
            .onAppear { show(state.focus.row, with: proxy, animation: nil) }
            .onChange(of: state.focus.row) { row in
                show(row, with: proxy, animation: .spring(response: 0.4, dampingFraction: 0.9))
            }
        }
    }

    // The focused row's name comes where the first row's is.
    private func show(_ row: Int, with proxy: ScrollViewProxy, animation: Animation?) {
        let u = layout
        let anchor = (u(RowHeight.above) + u.top) / max(u.size.height - u(RowHeight.open), 1)
        withAnimation(animation) { proxy.scrollTo("row\(row)", anchor: UnitPoint(x: 0.5, y: anchor)) }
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
        .padding(.horizontal, u.column)
        .frame(height: u(RowHeight.title))
        .animation(.easeInOut(duration: 0.2), value: focused)
    }
}

private struct CoverRow: View {
    // Room the scroll view keeps above and below the covers for the light and the reflections it would clip.
    private static let roomAbove: CGFloat = 100
    private static let roomBelow: CGFloat = 140
    let index: Int
    let games: [Game]
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    let layout: HomeLayout
    // The column the row was left on, which it stays at once the focus has gone to another row.
    @State private var kept = 0

    var body: some View {
        let u = layout
        let open = state.focus.row == index
        let column = open ? state.focus.column : nil
        VStack(alignment: .leading, spacing: 0) {
            RowTitle(title: HomeState.rowTitles[index], focused: open, layout: u)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 0) {
                        ForEach(Array(games.enumerated()), id: \.element.id) { position, game in
                            card(game, at: position, open: open, focused: position == column)
                        }
                    }
                    .frame(height: u(open ? RowHeight.openCovers : CoverSize.other.height), alignment: .top)
                    .padding(.leading, leading(open))
                    // The last cover can come to the focused place too.
                    .padding(.trailing, max(u.size.width - leading(open) - slot(open: open, focused: open), 0))
                    .padding(.top, u(Self.roomAbove))
                    .padding(.bottom, u(Self.roomBelow))
                }
                .padding(.top, -u(Self.roomAbove))
                .padding(.bottom, -u(Self.roomBelow))
                .animation(.spring(response: 0.34, dampingFraction: 0.86), value: column)
                .onAppear {
                    kept = column ?? kept
                    scroll(proxy, to: kept, open: open, animation: nil)
                }
                .onChange(of: column) { column in
                    kept = column ?? kept
                    scroll(proxy, to: kept, open: column != nil, animation: state.focusAnimation)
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

    private func leading(_ open: Bool) -> CGFloat { layout.column - layout(open ? 13 : 15.8) }

    private func slot(open: Bool, focused: Bool) -> CGFloat { layout(focused ? 336.7 : open ? 289.7 : 272.6) }

    private func card(_ game: Game, at position: Int, open: Bool, focused: Bool) -> some View {
        let u = layout
        let size = focused ? CoverSize.focused : open ? CoverSize.beside : CoverSize.other
        return HomeCard(game: game, download: service.downloads[game.id], size: u(size), focused: focused,
                        reflects: open, layout: u)
            .padding(.top, u(focused ? 11 : open ? 88.5 : 0))
            .frame(width: slot(open: open, focused: focused), alignment: .top)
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
        let anchor = leading(open) / max(layout.size.width - slot(open: open, focused: open), 1)
        withAnimation(animation) { proxy.scrollTo(games[column].id, anchor: UnitPoint(x: anchor, y: 0.5)) }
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
    let size: CGSize
    let focused: Bool
    let reflects: Bool
    let layout: HomeLayout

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
            .overlay(alignment: .topTrailing) {
                if !game.canRunHere {
                    Text("Windows")
                        .font(.system(size: u(25), weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, u(15))
                        .frame(height: u(43))
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(u(13))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if focused && game.canRunHere {
                    RunsHereBadge(layout: u)
                        .padding(u(15))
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
            .background {
                if focused { SelectionFrame(cover: u(CoverSize.focused), unit: u.unit) }
            }
            .overlay(alignment: .top) {
                if reflects {
                    CoverReflection(url: game.art.cover)
                        .frame(width: size.width, height: size.height * ArtLoader.reflectionShare)
                        .opacity(focused ? 0.4 : 1)
                        .offset(y: size.height + u(focused ? 15 : 6))
                }
            }
            .accessibilityLabel(game.name)
    }
}

private struct SelectionFrame: View {
    let cover: CGSize
    let unit: CGFloat

    var body: some View {
        Image(uiImage: HomeArt.selection(cover: cover, unit: unit))
            .resizable()
            .padding(-HomeArt.selectionReach * unit)
            .allowsHitTesting(false)
    }
}

private struct CoverReflection: View {
    let url: URL?
    @State private var loaded: (url: URL, image: CGImage)?

    var body: some View {
        let image = url.flatMap { loaded?.url == $0 ? loaded?.image : ArtLoader.shared.cachedReflection($0) }
        ZStack {
            Color.clear
            if let image {
                Image(decorative: image, scale: 1).resizable()
            }
        }
        .task(id: url) {
            guard let url, let image = await ArtLoader.shared.reflection(url) else { return }
            loaded = (url, image)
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
                    .font(.system(size: max(u(16), 6), weight: .bold))
                Text("RUNS HERE")
                    .font(.system(size: max(u(12.5), 5)))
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

    var body: some View {
        let u = layout
        let play = homePlay(game, service: service)
        let actions = u.size.width - u.column - u(373)
        ZStack(alignment: .topLeading) {
            PageDots(count: count, current: current, layout: u)
                .frame(width: u.size.width, height: u(10))
                .offset(y: u(17.5))
            Group {
                Text(game.name)
                    .font(.system(size: u(50), weight: .bold))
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
            .animation(nil, value: game.id)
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
                .foregroundStyle(Color(hex: 0x959ead))
                .frame(width: u(265), height: u(30))
                .offset(x: actions, y: u(181.5))
            }
        }
        .frame(width: u.size.width, height: u(RowHeight.detail), alignment: .topLeading)
    }

    private var status: some View {
        let u = layout
        let download = service.downloads[game.id]
        return HStack(spacing: u(13)) {
            fact("clock", width: 24, formatLastPlayed(game.lastPlayed, now: Date(), calendar: .current))
            dot(4.5)
            fact("gamecontroller.fill", width: 30, formatPlaytime(minutes: game.playtimeMinutes))
            dot(4.5)
            fact(statusSymbol(download), width: 26, installStatus(game, download: download))
        }
        .font(.system(size: u(26)).monospacedDigit())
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
            .contentShape(Rectangle().inset(by: -8))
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
        case .installed: return "checkmark.seal.fill"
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
}

@MainActor
func homePlay(_ game: Game, service: SteamService) -> HomePlay {
    if service.launching == game.id { return HomePlay(title: "STARTING", symbol: "play.fill", enabled: false, busy: true) }
    guard game.canRunHere else { return HomePlay(title: "WINDOWS ONLY", symbol: "xmark.octagon", enabled: false) }
    if let download = service.downloads[game.id] {
        let title = download.total > 0 ? "\(Int(min(download.done, download.total) * 100 / download.total))%" : "PREPARING"
        return HomePlay(title: title, symbol: "arrow.down", enabled: false, busy: true)
    }
    switch game.install {
    case .installed: return HomePlay(title: "PLAY", symbol: "play.fill", enabled: service.canPlay)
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
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .foregroundStyle(play.enabled ? .white : Palette.secondary)
            .padding(.horizontal, u(24))
            .frame(width: size.width, height: size.height)
            .background {
                if play.enabled {
                    Image(uiImage: HomeArt.playButton(size: size, unit: u.unit))
                        .resizable()
                        .padding(-u(HomeArt.playReach))
                } else {
                    Glass(shape: RoundedRectangle(cornerRadius: u(21), style: .continuous), rim: u.line(2.5), fill: 0.1)
                        .padding(u(9))
                }
            }
            .contentShape(Rectangle().inset(by: -6))
        }
        .buttonStyle(PressStyle())
        .disabled(!play.enabled)
    }
}

// Buttons sink a little under a finger.
private struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

func homeInsets(_ safe: EdgeInsets, housing: HousingSide?) -> EdgeInsets {
    let sides = sideMargins(leading: safe.leading, trailing: safe.trailing, housing: housing)
    return EdgeInsets(top: safe.top, leading: sides.leading, bottom: safe.bottom, trailing: sides.trailing)
}

private struct TopBar: View {
    @ObservedObject var service: SteamService
    let layout: HomeLayout
    // Darkens behind the bar once rows have scrolled up under it.
    let scrim: Bool
    let downloads: DownloadSummary?
    let openDownloads: () -> Void
    let openSignIn: () -> Void
    let library: () -> Void
    let search: () -> Void
    let menu: () -> Void
    let quick: () -> Void
    let section: HomeSection
    let padConnected: Bool
    @StateObject private var network = NetworkStatus()
    @State private var battery = UIDevice.current.batteryLevel
    @State private var charging = false
    // Plugging in pops the battery and lights it once; the first read after the bar appears doesn't.
    @State private var plugPulse = false
    @State private var batteryRead = false

    private var barText: Color { Color(hex: 0xc5ccda) }

    var body: some View {
        let u = layout
        HStack(spacing: 0) {
            menuButton
            brand
                .padding(.leading, u(35.5))
            BarButton(symbol: "magnifyingglass", icon: 29, label: "Search", fill: 0.22, layout: u, action: search)
                .padding(.leading, u(42))
            BarButton(symbol: "square.grid.2x2", icon: 27.5, label: "Library", fill: 0.12, layout: u, action: library)
                .padding(.leading, u(21))
            Spacer(minLength: u(20))
            if let downloads {
                downloadsChip(downloads)
                    .padding(.trailing, u(21))
                    .transition(.opacity)
            }
            status
        }
        .frame(height: u(73.5))
        .padding(.leading, u.column - u(112.5))
        .padding(.trailing, u.column - u(115))
        .padding(.top, u(42.3) + u.top)
        .background(alignment: .top) {
            LinearGradient(colors: [Color(hex: 0x0d111b, opacity: 0.92), Color(hex: 0x0d111b, opacity: 0)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: u(210) + u.top)
                .opacity(scrim ? 1 : 0)
                .animation(.easeInOut(duration: 0.3), value: scrim)
                .allowsHitTesting(false)
        }
        .onAppear {
            UIDevice.current.isBatteryMonitoringEnabled = true
            readBattery()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            readBattery()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in
            readBattery()
        }
    }

    private var menuButton: some View {
        let u = layout
        return Button {
            menu()
        } label: {
            VStack(spacing: u(4.5)) {
                ForEach(0..<3, id: \.self) { _ in
                    Capsule().fill(Color(hex: 0xbecad3)).frame(width: u(34), height: u(3.4))
                }
            }
            .frame(width: u(77), height: u(74))
            .background(Glass(shape: Capsule(), rim: u.line(2.5)))
            .contentShape(Rectangle().inset(by: -10))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Menu")
    }

    private var brand: some View {
        let u = layout
        return HStack(spacing: u(25)) {
            HomeMark()
                .frame(width: u(46), height: u(50))
            Text("MetalDeck")
                .font(.system(size: u(35.5), weight: .semibold))
                .foregroundStyle(Color(hex: 0xfcfeff))
                .overlay {
                    BarLine(width: u(170), colors: [Color(hex: 0x2fb4ff, opacity: 0), Color(hex: 0x6ff3fc),
                                                    Color(hex: 0x2fb4ff, opacity: 0)],
                            glow: Color(hex: 0x35c8f5), layout: u)
                        .opacity(section == .home ? 1 : 0.25)
                        .offset(y: u(33))
                }
        }
        .fixedSize()
    }

    private func downloadsChip(_ downloads: DownloadSummary) -> some View {
        let u = layout
        return Button {
            Feedback.play(.select)
            openDownloads()
        } label: {
            HStack(spacing: u(14)) {
                Image(systemName: downloads.paused ? "pause.circle.fill" : "arrow.down.circle.fill")
                    .foregroundStyle(downloads.paused ? Palette.waiting : Palette.glow)
                Text(downloads.name ?? "\(downloads.count) downloads").lineLimit(1).frame(maxWidth: u(260))
                if let fraction = downloads.fraction { Text("\(Int((fraction * 100).rounded(.down)))%") }
            }
            .font(.system(size: u(29.4)).monospacedDigit())
            .foregroundStyle(barText)
            .padding(.horizontal, u(30))
            .frame(height: u(73.5))
            .background(Glass(shape: Capsule(), rim: u.line(2.5)))
            .contentShape(Rectangle().inset(by: -8))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Downloads")
    }

    private var status: some View {
        let u = layout
        return HStack(spacing: 0) {
            if let tap = statusTap {
                Button {
                    Feedback.play(.select)
                    tap()
                } label: {
                    account
                }
                .buttonStyle(.plain)
            } else {
                account
            }
            Button {
                quick()
            } label: {
                HStack(spacing: 0) {
                    TimelineView(.everyMinute) { context in
                        Text(context.date, format: .dateTime.hour().minute())
                    }
                    .padding(.leading, u(36))
                    if battery >= 0 {
                        batteryIcon
                            .scaleEffect(plugPulse ? 1.18 : 1)
                            .shadow(color: Palette.ready.opacity(plugPulse ? 0.9 : 0), radius: plugPulse ? 6 : 0)
                            .padding(.leading, u(26))
                        if charging {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: u(22), weight: .bold))
                                .foregroundStyle(Palette.ready)
                                .padding(.leading, u(4))
                                .transition(.scale(scale: 0.1).combined(with: .opacity))
                        }
                        Text("\(Int((battery * 100).rounded()))%")
                            .padding(.leading, u(13))
                    }
                    signal
                        .padding(.leading, u(24))
                    if padConnected {
                        Image(systemName: "gamecontroller.fill")
                            .resizable()
                            .scaledToFit()
                            .frame(width: u(39), height: u(28))
                            .padding(.leading, u(22))
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .frame(height: u(73.5))
                .contentShape(Rectangle().inset(by: -8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Quick settings")
        }
        .font(.system(size: u(29.4)).monospacedDigit())
        .foregroundStyle(barText)
        .padding(.leading, u(10.5))
        .padding(.trailing, u(25))
        .frame(height: u(73.5))
        .background(Glass(shape: Capsule(), rim: u.line(2.5), fill: 0.13))
        .fixedSize()
        .animation(.easeInOut(duration: 0.25), value: padConnected)
    }

    private var batteryIcon: some View {
        let u = layout
        let outline = Color(hex: 0x8b94a4)
        return HStack(spacing: u(1.5)) {
            RoundedRectangle(cornerRadius: u(7), style: .continuous)
                .strokeBorder(outline, lineWidth: u.line(2.7))
                .frame(width: u(42), height: u(22))
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: u(3), style: .continuous)
                        .fill(batteryTint)
                        .frame(width: u(34) * CGFloat(min(max(battery, 0.08), 1)), height: u(14))
                        .padding(.leading, u(4))
                }
            Capsule().fill(outline).frame(width: u(3.5), height: u(9))
        }
    }

    // Four bars: iOS gives an app no signal strength, only whether the device is online.
    private var signal: some View {
        let u = layout
        return HStack(alignment: .bottom, spacing: u(3.4)) {
            ForEach([CGFloat(10), 14.5, 19.5, 24.6], id: \.self) { height in
                RoundedRectangle(cornerRadius: u(1.5))
                    .fill(network.online ? Color(hex: 0xe0e3ea) : Palette.problem.opacity(0.7))
                    .frame(width: u(6), height: u(height))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(network.online ? "Online" : "Offline")
    }

    private func readBattery() {
        battery = UIDevice.current.batteryLevel
        let now = [.charging, .full].contains(UIDevice.current.batteryState)
        guard batteryRead else {
            charging = now
            batteryRead = true
            return
        }
        guard now != charging else { return }
        if now {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.55)) {
                charging = true
                plugPulse = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                withAnimation(.easeOut(duration: 0.45)) { plugPulse = false }
            }
        } else {
            withAnimation(.easeInOut(duration: 0.3)) { charging = false }
        }
    }

    private var batteryTint: Color {
        switch batteryLevel(battery, charging: charging) {
        case .charging: return Palette.ready
        case .critical: return Palette.problem
        case .lower: return Color(red: 0.98, green: 0.55, blue: 0.18)
        case .low: return Color(red: 0.98, green: 0.82, blue: 0.25)
        case .normal: return Color(hex: 0xd7d9db)
        }
    }

    // The avatar with the engine's state as a dot on it, and the account or what it waits for.
    private var account: some View {
        let u = layout
        let ready = statusColor == Palette.ready
        return HStack(spacing: u(15)) {
            BarAvatar(avatar: service.storeState.isSignedIn ? service.avatar : nil,
                      ring: ready ? Color(hex: 0x64b59b) : statusColor,
                      dot: ready ? Color(hex: 0x37c657) : statusColor, size: u(53.5))
            Text(statusText)
                .lineLimit(1)
            if let action = statusAction {
                Image(systemName: action.symbol).font(.system(size: u(22), weight: .bold))
            }
        }
        .frame(height: u(73.5))
        .contentShape(Rectangle().inset(by: -8))
    }

    // Signed in, the chip opens the account, as Settings' Steam account does.
    private var statusTap: (() -> Void)? {
        statusAction?.run ?? (service.storeState.isSignedIn ? openSignIn : nil)
    }

    private var statusAction: (symbol: String, run: () -> Void)? {
        switch service.storeState {
        case .notSignedIn: return ("chevron.right", openSignIn)
        case .error: return ("arrow.clockwise", { service.connectStore() })
        case .signedIn where service.engineState == .stopped:
            return ("arrow.clockwise", { service.restartEngine() })
        default: return nil
        }
    }

    private var statusText: String {
        switch service.storeState {
        case .connecting: return "Connecting…"
        case .notSignedIn: return "Sign in"
        case .error: return "Steam offline"
        case .signedIn(let account):
            switch service.engineState {
            case .noJIT: return "Launch with JIT"
            case .stopped: return "Runtime stopped"
            case .stopping: return "Stopping…"
            default: return account
            }
        }
    }

    private var statusColor: Color {
        switch service.storeState {
        case .connecting: return Palette.waiting
        case .notSignedIn, .error: return Palette.problem
        case .signedIn:
            switch service.engineState {
            case .ready: return Palette.ready
            case .starting, .checkingJIT: return Palette.waiting
            case .stopped: return Palette.problem
            case .noJIT, .stopping: return Palette.idle
            }
        }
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

private struct BarAvatar: View {
    let avatar: URL?
    let ring: Color
    let dot: Color
    let size: CGFloat
    @State private var image: CGImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        ZStack {
            Circle().fill(.white.opacity(0.1))
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size * 0.86, height: size * 0.86)
                    .clipShape(Circle())
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.45))
                    .foregroundStyle(Palette.secondary)
            }
        }
        .frame(width: size, height: size)
        .overlay(Circle().strokeBorder(ring, lineWidth: size * 0.06))
        .overlay {
            Circle()
                .fill(dot)
                .frame(width: size * 0.25, height: size * 0.25)
                .padding(size * 0.055)
                .background(Circle().fill(Color(hex: 0x252d3b)))
                .offset(x: size * 0.35, y: size * 0.35)
        }
        .task(id: avatar) {
            guard let avatar, let file = await RemoteImages.shared.file(for: avatar) else {
                image = nil
                return
            }
            image = await ArtLoader.shared.image(file, maxPixel: Int(size * scale))
        }
    }
}

private struct BarButton: View {
    let symbol: String
    let icon: CGFloat
    let label: String
    let fill: Double
    let layout: HomeLayout
    let action: () -> Void

    var body: some View {
        let u = layout
        Button {
            Feedback.play(.select)
            action()
        } label: {
            HStack(spacing: u(19)) {
                Image(systemName: symbol)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.semibold)
                    .frame(width: u(icon), height: u(icon))
                Text(label)
            }
            .font(.system(size: u(31), weight: .medium))
            .foregroundStyle(Color(hex: 0xfefcfb))
            .padding(.horizontal, u(30))
            .frame(height: u(73.5))
            .background(Glass(shape: Capsule(), rim: u.line(2.5), fill: fill))
            .overlay {
                BarLine(width: u(74), colors: [Color(hex: 0xbec6ca), Color(hex: 0xf4fbff), Color(hex: 0xbec6ca)],
                        glow: Color(hex: 0xdcecf7), layout: u)
                    .offset(y: u(35))
            }
            .contentShape(Rectangle().inset(by: -8))
        }
        .buttonStyle(PressStyle())
        .fixedSize()
        .accessibilityLabel(label)
    }
}

// A line of light under a place in the bar, with its glow.
private struct BarLine: View {
    let width: CGFloat
    let colors: [Color]
    let glow: Color
    let layout: HomeLayout

    var body: some View {
        Capsule()
            .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
            .frame(width: width, height: layout.line(3.5))
            .background {
                Ellipse()
                    .fill(EllipticalGradient(colors: [glow.opacity(0.5), glow.opacity(0)]))
                    .frame(width: width, height: layout(26))
            }
            .allowsHitTesting(false)
    }
}

// Whether the device is online, for the bar's signal.
final class NetworkStatus: ObservableObject {
    @Published private(set) var online = true
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            DispatchQueue.main.async { self?.online = online }
        }
        monitor.start(queue: DispatchQueue(label: "MetalDeck.network", qos: .utility))
    }

    deinit { monitor.cancel() }
}

private struct NoticeBanner: View {
    let notice: Notice

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: notice.kind == .done ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(notice.kind == .done ? Palette.ready : Palette.problem)
            Text(notice.text).foregroundStyle(Palette.primary)
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 16)
        .frame(height: 40)
        .background(.ultraThinMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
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

private struct SignInPanel: View {
    let openSignIn: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            BrandMark(color: Palette.primary)
                .frame(width: 52)
            Text("Sign in to Steam")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Palette.primary)
            Text("Sign in natively with a QR code or your Steam credentials. No web helper is used.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button {
                Feedback.play(.confirm)
                openSignIn()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "person.crop.circle")
                    Text("Sign in to Steam")
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(minWidth: 190, minHeight: 48)
                .background(Palette.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: Palette.accent.opacity(0.45), radius: 16, y: 6)
            }
            .buttonStyle(.plain)
        }
        .transition(.opacity)
    }
}
