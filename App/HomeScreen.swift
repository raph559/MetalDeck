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
            let insets = homeInsets(geometry.safeAreaInsets, housing: state.housing)
            ZStack {
                if state.overlay != nil {
                    MenusOver(state: state, service: service, pad: pad, game: state.overlayGame, inGame: true,
                              insets: insets)
                } else {
                    home(insets: insets, height: geometry.size.height + insets.top + insets.bottom)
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
    private func home(insets: EdgeInsets, height: CGFloat) -> some View {
        ZStack {
            Palette.background
            Backdrop(game: state.focusedGame)
            if state.showsSignIn(service) {
                SignInPanel { state.cover = .signIn }
            } else {
                LibraryRows(state: state, service: service, height: height, insets: insets)
            }
            VStack(spacing: 0) {
                TopBar(service: service, insets: insets,
                       downloads: downloadSummary(library: state.library, service: service),
                       openDownloads: { state.show(.downloads) },
                       openSignIn: { state.cover = .signIn },
                       library: { state.openLibrary() },
                       search: { state.openSearch(withPad: false) },
                       menu: { state.actions?.openMenu() },
                       quick: { state.actions?.openQuick() })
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

    // The panels carry their own hints; the pad's keyboard covers the bar.
    private var showsHints: Bool {
        !(state.menuOpen || state.quickOpen || state.powerOpen || state.prompt != nil)
            && !(state.keyboardOpen && state.libraryOpen && state.page == nil)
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
            if state.showsSignIn(service) { return [(.a, "Sign in"), (.menu, "Menu")] }
            return [(.a, "Open"), (.x, "Library"), (.y, "Search"), (.menu, "Menu")]
        }
    }
}

// The focused game's art behind the whole home, blurred and darkened so the text over it stays readable. While a held
// direction runs through the games it waits for the focus to rest: each change loads and blurs a whole-screen image.
private struct Backdrop: View {
    let game: Game?
    @State private var shown: Game?

    var body: some View {
        ZStack {
            if let game = shown {
                let blurred = game.art.heroBlur != nil
                ArtView(url: game.art.heroBlur ?? game.art.hero ?? game.art.cover, game: game, side: 640,
                        placeholder: false)
                    .blur(radius: blurred ? 0 : 30)
                    .scaleEffect(blurred ? 1 : 1.15)
                    .id(game.id)
                    .transition(.opacity)
            }
            LinearGradient(colors: [Palette.background.opacity(0.35), Palette.background.opacity(0.95)],
                           startPoint: .top, endPoint: .bottom)
            LinearGradient(stops: [.init(color: Palette.background.opacity(0.9), location: 0),
                                   .init(color: Palette.background.opacity(0), location: 0.45)],
                           startPoint: .leading, endPoint: .trailing)
        }
        .clipped()
        .animation(.easeInOut(duration: 0.45), value: shown?.id)
        .allowsHitTesting(false)
        .task(id: game) {
            if shown != nil && game != nil && game?.id != shown?.id { try? await Task.sleep(nanoseconds: 250_000_000) }
            guard !Task.isCancelled else { return }
            shown = game
        }
    }
}

private struct LibraryRows: View {
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    let height: CGFloat
    let insets: EdgeInsets

    var body: some View {
        let rows = state.rows
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    Color.clear.frame(height: insets.top + 46)
                    ForEach(rows.indices, id: \.self) { index in
                        if !rows[index].isEmpty {
                            CoverRow(index: index, games: rows[index], state: state, service: service, height: height,
                                     insets: insets)
                                .id("row\(index)")
                            if index == 0 {
                                let shown = state.focus.row == 0 ? state.focusedGame : rows[0].first
                                FocusCaption(game: shown, download: shown.flatMap { service.downloads[$0.id] })
                                    .padding(.leading, insets.leading + 24)
                                    .padding(.bottom, 8)
                            }
                        }
                    }
                    if state.loaded && rows.allSatisfy(\.isEmpty) {
                        Text("No games in Steam's library yet.")
                            .font(.system(size: 15))
                            .foregroundStyle(Palette.secondary)
                            .padding(.leading, insets.leading + 24)
                    }
                    Color.clear.frame(height: max(insets.bottom, 16) + 24)
                }
            }
            .onChange(of: state.focus.row) { row in
                withAnimation(.spring(response: 0.4, dampingFraction: 0.9)) {
                    proxy.scrollTo("row\(row)", anchor: UnitPoint(x: 0.5, y: row == 0 ? 0 : 0.3))
                }
            }
        }
    }
}

private struct CoverRow: View {
    private static let glowRoom: CGFloat = 36
    let index: Int
    let games: [Game]
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    let height: CGFloat
    let insets: EdgeInsets

    var body: some View {
        let focusedRow = state.focus.row == index
        let coverHeight = height * (index == 0 ? 0.42 : 0.30)
        VStack(alignment: .leading, spacing: 6) {
            Text(HomeState.rowTitles[index])
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(focusedRow ? Palette.primary : Palette.secondary)
                .padding(.leading, insets.leading + 24)
                .animation(.easeInOut(duration: 0.2), value: focusedRow)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .bottom, spacing: 14) {
                        ForEach(Array(games.enumerated()), id: \.element.id) { column, game in
                            let big = index == 0 && column == 0
                            CoverCard(game: game, download: service.downloads[game.id],
                                      height: coverHeight * (big ? 1.2 : 1),
                                      focused: focusedRow && state.focus.column == column)
                                .id(game.id)
                                .onTapGesture {
                                    Feedback.play(.select)
                                    state.open(row: index, column: column)
                                }
                        }
                    }
                    .padding(.leading, insets.leading + 24)
                    .padding(.trailing, insets.trailing + 24)
                    .padding(.top, 14 + Self.glowRoom)
                    .padding(.bottom, 14 + Self.glowRoom)
                }
                // The scroll view clips what it holds: the room lets the focused cover's glow fade out inside it,
                // and the row keeps its place.
                .padding(.vertical, -Self.glowRoom)
                .onChange(of: focusedRow ? state.focus.column : nil) { column in
                    guard let column, games.indices.contains(column) else { return }
                    withAnimation(state.focusAnimation) {
                        proxy.scrollTo(games[column].id, anchor: UnitPoint(x: 0.3, y: 0.5))
                    }
                }
            }
        }
    }
}

struct CoverCard: View {
    let game: Game
    var download: StoreDownload?
    let height: CGFloat
    let focused: Bool

    private var downloadFraction: CGFloat? {
        if let download {
            return download.total > 0 ? min(max(CGFloat(download.done) / CGFloat(download.total), 0), 1) : 0
        }
        if case .downloading(let done, let total) = game.install {
            return total > 0 ? min(max(CGFloat(done) / CGFloat(total), 0), 1) : 0
        }
        return nil
    }

    var body: some View {
        let width = height * 2 / 3
        ArtView(url: game.art.cover, game: game, side: height)
            .frame(width: width, height: height)
            .saturation(game.canRunHere ? 1 : 0.35)
            .brightness(game.canRunHere ? 0 : -0.12)
            .overlay(alignment: .topTrailing) {
                if !game.canRunHere {
                    Text("Windows")
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.6), in: Capsule())
                        .padding(6)
                }
            }
            .overlay(alignment: .bottom) {
                if let fraction = downloadFraction {
                    ZStack(alignment: .leading) {
                        Capsule().fill(.black.opacity(0.55))
                        Capsule().fill(Palette.accent)
                            .frame(width: (width - 16) * fraction)
                    }
                    .frame(width: width - 16, height: 4)
                    .padding(.bottom, 8)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.white.opacity(focused ? 0.35 : 0.06), lineWidth: focused ? 1.5 : 1)
            }
            .shadow(color: focused ? Palette.accent.opacity(0.75) : .black.opacity(0.45),
                    radius: focused ? 18 : 8, y: focused ? 0 : 4)
            .scaleEffect(focused ? 1.08 : 1, anchor: .bottom)
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: focused)
            .accessibilityLabel(game.name)
    }
}

private struct FocusCaption: View {
    let game: Game?
    let download: StoreDownload?

    var body: some View {
        if let game {
            VStack(alignment: .leading, spacing: 3) {
                Text(game.name)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Palette.primary)
                    .lineLimit(1)
                Text(facts(game))
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(Palette.secondary)
            }
            .animation(nil, value: game.id)
        }
    }

    private func facts(_ game: Game) -> String {
        [formatLastPlayed(game.lastPlayed, now: Date(), calendar: .current), formatPlaytime(minutes: game.playtimeMinutes),
         installStatus(game, download: download)].joined(separator: " · ")
    }
}

func homeInsets(_ safe: EdgeInsets, housing: HousingSide?) -> EdgeInsets {
    let sides = sideMargins(leading: safe.leading, trailing: safe.trailing, housing: housing)
    return EdgeInsets(top: safe.top, leading: sides.leading, bottom: safe.bottom, trailing: sides.trailing)
}

private struct TopBar: View {
    @ObservedObject var service: SteamService
    let insets: EdgeInsets
    let downloads: DownloadSummary?
    let openDownloads: () -> Void
    let openSignIn: () -> Void
    let library: () -> Void
    let search: () -> Void
    let menu: () -> Void
    let quick: () -> Void
    @State private var battery = UIDevice.current.batteryLevel
    @State private var charging = false
    // Plugging in pops the battery and lights it once; the first read after the bar appears doesn't.
    @State private var plugPulse = false
    @State private var batteryRead = false

    var body: some View {
        HStack(spacing: 10) {
            Button {
                menu()
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.primary)
                    .frame(width: 36, height: 28)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Menu")
            BrandMark(color: Palette.primary)
                .frame(width: 20)
                .padding(.leading, 4)
            Text("MetalDeck")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.primary)
            BarButton(symbol: "magnifyingglass", label: "Search", action: search)
                .padding(.leading, 8)
            BarButton(symbol: "square.grid.2x2", label: "Library", action: library)
            Spacer()
            if let downloads {
                Button {
                    Feedback.play(.select)
                    openDownloads()
                } label: {
                    Chip {
                        Image(systemName: downloads.paused ? "pause.circle.fill" : "arrow.down.circle.fill")
                            .foregroundStyle(downloads.paused ? Palette.waiting : Palette.accent)
                        Text(downloads.name ?? "\(downloads.count) downloads").lineLimit(1).frame(maxWidth: 140)
                        if let fraction = downloads.fraction { Text("\(Int((fraction * 100).rounded(.down)))%") }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Downloads")
                .transition(.opacity)
            }
            if let tap = statusTap {
                Button {
                    Feedback.play(.select)
                    tap()
                } label: {
                    statusChip
                }
                .buttonStyle(.plain)
            } else {
                statusChip
            }
            Button {
                quick()
            } label: {
                Chip {
                    TimelineView(.everyMinute) { context in
                        Text(context.date, format: .dateTime.hour().minute())
                    }
                    if battery >= 0 {
                        Image(systemName: batterySymbol)
                            .foregroundStyle(batteryTint)
                            .scaleEffect(plugPulse ? 1.18 : 1)
                            .shadow(color: Palette.ready.opacity(plugPulse ? 0.9 : 0), radius: plugPulse ? 6 : 0)
                        if charging {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Palette.ready)
                                .shadow(color: Palette.ready.opacity(plugPulse ? 0.9 : 0), radius: 4)
                                .padding(.leading, -3)
                                .transition(.scale(scale: 0.1).combined(with: .opacity))
                        }
                        Text("\(Int((battery * 100).rounded()))%")
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Quick settings")
        }
        .padding(.leading, edgeRowMargin(insets.leading) + 24)
        .padding(.trailing, edgeRowMargin(insets.trailing) + 24)
        .padding(.top, insets.top + 8)
        .padding(.bottom, 8)
        .background(alignment: .top) {
            LinearGradient(colors: [Palette.background.opacity(0.75), Palette.background.opacity(0)],
                           startPoint: .top, endPoint: .bottom)
                .padding(.bottom, -18)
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
        case .normal: return Palette.primary.opacity(0.9)
        }
    }

    private var batterySymbol: String {
        switch battery {
        case ..<0.13: return "battery.0"
        case ..<0.38: return "battery.25"
        case ..<0.63: return "battery.50"
        case ..<0.88: return "battery.75"
        default: return "battery.100"
        }
    }

    private var statusChip: some View {
        Chip {
            AccountBadge(avatar: service.storeState.isSignedIn ? service.avatar : nil, ring: statusColor)
            Text(statusText)
            if let action = statusAction {
                Image(systemName: action.symbol).font(.system(size: 11, weight: .bold))
            }
        }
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

private struct BarButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button {
            Feedback.play(.select)
            action()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                Text(label)
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Palette.primary.opacity(0.9))
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(.ultraThinMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct Chip<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 6) { content }
            .font(.system(size: 13).monospacedDigit())
            .foregroundStyle(Palette.primary.opacity(0.9))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(.ultraThinMaterial, in: Capsule())
    }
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
