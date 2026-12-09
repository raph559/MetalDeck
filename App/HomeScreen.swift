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
                LibraryRows(state: state, service: service, pad: pad, height: height, insets: insets)
            }
            VStack(spacing: 0) {
                TopBar(service: service, insets: insets,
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
            return [(.x, "Details"), (.y, "Search"), (.menu, "Menu")]
        }
    }
}

// The room behind the home: deep blue, the focused game's art faint in it, and a light the colour of its cover falling
// from behind the covers. While a held direction runs through the games it waits for the focus to rest: each change
// loads and blurs a whole-screen image.
private struct Backdrop: View {
    let game: Game?
    @State private var shown: Game?
    @State private var light = Palette.glow

    var body: some View {
        GeometryReader { geometry in
            let reach = max(geometry.size.width, geometry.size.height)
            ZStack {
                LinearGradient(colors: [Color(red: 0.07, green: 0.10, blue: 0.17), Palette.night,
                                        Color(red: 0.03, green: 0.04, blue: 0.07)],
                               startPoint: .top, endPoint: .bottom)
                if let game = shown {
                    let blurred = game.art.heroBlur != nil
                    ArtView(url: game.art.heroBlur ?? game.art.hero ?? game.art.cover, game: game, side: 640,
                            placeholder: false)
                        .blur(radius: blurred ? 0 : 30)
                        .scaleEffect(blurred ? 1 : 1.15)
                        .opacity(0.3)
                        .id(game.id)
                        .transition(.opacity)
                }
                RadialGradient(colors: [light.opacity(0.42), light.opacity(0.12), .clear],
                               center: UnitPoint(x: 0.24, y: 0.3), startRadius: 0, endRadius: reach * 0.5)
                RadialGradient(colors: [.clear, .black.opacity(0.5)], center: UnitPoint(x: 0.45, y: 0.4),
                               startRadius: reach * 0.25, endRadius: reach * 0.75)
                LinearGradient(stops: [.init(color: .clear, location: 0.5),
                                       .init(color: Palette.night.opacity(0.9), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .clipped()
        .animation(.easeInOut(duration: 0.45), value: shown?.id)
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
}

private struct LibraryRows: View {
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    let height: CGFloat
    let insets: EdgeInsets

    var body: some View {
        let rows = state.rows
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    Color.clear.frame(height: insets.top + 52)
                    ForEach(rows.indices, id: \.self) { index in
                        if !rows[index].isEmpty {
                            CoverRow(index: index, games: rows[index], state: state, service: service, height: height,
                                     insets: insets)
                                .id("row\(index)")
                            if index == 0, let shown = state.focus.row == 0 ? state.focusedGame : rows[0].first {
                                HomeInfo(game: shown, state: state, service: service, pad: pad, insets: insets)
                                    .padding(.bottom, 14)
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

// A row's name: the focused row lit with a dot, the others drawn out with a rule.
private struct RowTitle: View {
    let title: String
    let focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(focused ? Palette.primary : Palette.secondary)
            if focused {
                Circle()
                    .fill(Palette.glow)
                    .frame(width: 7, height: 7)
                    .shadow(color: Palette.glow, radius: 4)
                    .transition(.scale.combined(with: .opacity))
                Spacer(minLength: 0)
            } else {
                Rectangle()
                    .fill(.white.opacity(0.1))
                    .frame(height: 1)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: focused)
    }
}

private struct CoverRow: View {
    private static let glowRoom: CGFloat = 40
    let index: Int
    let games: [Game]
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    let height: CGFloat
    let insets: EdgeInsets

    var body: some View {
        let focusedRow = state.focus.row == index
        let first = index == 0
        let base = height * (first ? 0.32 : 0.26)
        let grown = base * (first ? 1.3 : 1.14)
        VStack(alignment: .leading, spacing: 4) {
            RowTitle(title: HomeState.rowTitles[index], focused: focusedRow)
                .padding(.leading, insets.leading + 24)
                .padding(.trailing, insets.trailing + 24)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .center, spacing: 16) {
                        ForEach(Array(games.enumerated()), id: \.element.id) { column, game in
                            let focused = focusedRow && state.focus.column == column
                            CoverCard(game: game, download: service.downloads[game.id], height: focused ? grown : base,
                                      focused: focused, grows: false, badge: focused, reflection: first)
                                .id(game.id)
                                .onTapGesture {
                                    if focused {
                                        Feedback.play(.select)
                                        state.open(row: index, column: column)
                                    } else {
                                        Feedback.play(.move)
                                        state.focus.focus(row: index, column: column)
                                    }
                                }
                        }
                    }
                    .frame(height: grown)
                    .padding(.leading, insets.leading + 24)
                    .padding(.trailing, insets.trailing + 24)
                    .padding(.top, 6 + Self.glowRoom)
                    .padding(.bottom, 6 + Self.glowRoom + (first ? grown * CoverCard.reflectionShare + 6 : 0))
                }
                // The scroll view clips what it holds: the room lets the focused cover's glow fade out inside it,
                // and the row keeps its place.
                .padding(.vertical, -Self.glowRoom)
                .animation(.spring(response: 0.34, dampingFraction: 0.86), value: focusedRow ? state.focus.column : -1)
                .onChange(of: focusedRow ? state.focus.column : nil) { column in
                    guard let column, games.indices.contains(column) else { return }
                    withAnimation(state.focusAnimation) {
                        proxy.scrollTo(games[column].id, anchor: UnitPoint(x: 0.3, y: 0.5))
                    }
                }
            }
            if first {
                PageDots(count: games.count, current: focusedRow ? state.focus.column : 0)
                    .frame(maxWidth: .infinity)
                    .padding(.top, -4)
            }
        }
    }
}

// Where the focus is along the first row, a page of five covers to a dot.
private struct PageDots: View {
    let count: Int
    let current: Int
    private let perPage = 5

    var body: some View {
        let pages = min(max((count + perPage - 1) / perPage, 1), 8)
        let page = min(current / perPage, pages - 1)
        HStack(spacing: 6) {
            ForEach(0..<pages, id: \.self) { index in
                Capsule()
                    .fill(.white.opacity(index == page ? 0.95 : 0.28))
                    .frame(width: index == page ? 20 : 6, height: 6)
            }
        }
        .opacity(pages > 1 ? 1 : 0)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: page)
    }
}

struct CoverCard: View {
    // How much of a cover its reflection shows, below it.
    static let reflectionShare: CGFloat = 0.12
    let game: Game
    var download: StoreDownload?
    let height: CGFloat
    let focused: Bool
    // Lists that keep a fixed size grow the focused cover by scaling it; the home sizes it itself.
    var grows = true
    var badge = false
    var reflection = false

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
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        face(width: width, shape: shape)
            .overlay {
                if focused {
                    shape.strokeBorder(LinearGradient(colors: [Color(red: 0.72, green: 0.9, blue: 1), Palette.glow,
                                                               Color(red: 0.2, green: 0.48, blue: 1)],
                                                      startPoint: .top, endPoint: .bottom), lineWidth: 3)
                } else {
                    shape.strokeBorder(.white.opacity(0.08), lineWidth: 1)
                }
            }
            // One glow, on the focused cover only: a shadow on every cover is redrawn each frame a row scrolls.
            .background {
                if focused {
                    shape.fill(Palette.glow)
                        .blur(radius: 16)
                        .opacity(0.7)
                        .padding(-2)
                }
            }
            .background(alignment: .top) {
                if reflection {
                    face(width: width, shape: shape)
                        .scaleEffect(x: 1, y: -1)
                        .frame(width: width, height: height * Self.reflectionShare, alignment: .top)
                        .clipped()
                        .opacity(0.3)
                        .overlay {
                            LinearGradient(colors: [Palette.night.opacity(0.2), Palette.night], startPoint: .top,
                                           endPoint: .bottom)
                        }
                        .offset(y: height + 6)
                        .allowsHitTesting(false)
                }
            }
            .scaleEffect(grows && focused ? 1.08 : 1, anchor: .bottom)
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: focused)
            .accessibilityLabel(game.name)
    }

    private func face(width: CGFloat, shape: RoundedRectangle) -> some View {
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
            .overlay(alignment: .bottomTrailing) {
                if badge && game.canRunHere {
                    RunsHereBadge()
                        .padding(8)
                        .transition(.opacity)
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
            // Light catching the top of the cover, as on glass.
            .overlay {
                LinearGradient(stops: [.init(color: .white.opacity(0.12), location: 0),
                                       .init(color: .white.opacity(0), location: 0.35)],
                               startPoint: .top, endPoint: .bottom)
            }
            .clipShape(shape)
    }
}

// A game MetalDeck can run: the mark, and what it runs.
private struct RunsHereBadge: View {
    var body: some View {
        HStack(spacing: 5) {
            BrandMark(color: .white)
                .frame(width: 12, height: 13)
            VStack(alignment: .leading, spacing: 0) {
                Text("LINUX")
                    .font(.system(size: 8.5, weight: .bold))
                    .tracking(0.6)
                Text("RUNS HERE")
                    .font(.system(size: 6.5, weight: .semibold))
                    .tracking(0.4)
                    .opacity(0.75)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(Glass(shape: RoundedRectangle(cornerRadius: 7, style: .continuous)))
    }
}

// The focused game under the first row: what it is, and Play.
private struct HomeInfo: View {
    let game: Game
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    let insets: EdgeInsets

    var body: some View {
        let play = homePlay(game, service: service)
        let download = service.downloads[game.id]
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text(game.name)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(Palette.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .shadow(color: .black.opacity(0.45), radius: 8, y: 2)
                HStack(spacing: 8) {
                    Label(formatLastPlayed(game.lastPlayed, now: Date(), calendar: .current), systemImage: "clock")
                    Text("·")
                    Label(formatPlaytime(minutes: game.playtimeMinutes), systemImage: "gamecontroller.fill")
                    Text("·")
                    Label(installStatus(game, download: download), systemImage: statusSymbol(download))
                }
                .labelStyle(InfoLabelStyle())
                .font(.system(size: 14).monospacedDigit())
                .foregroundStyle(Palette.secondary)
                .lineLimit(1)
                let chips = facts
                if !chips.isEmpty {
                    Text(chips.joined(separator: "  •  "))
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(Palette.secondary)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background {
                            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                            shape.fill(.white.opacity(0.05)).overlay(shape.strokeBorder(.white.opacity(0.14), lineWidth: 1))
                        }
                }
            }
            Spacer(minLength: 12)
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    PlayButton(play: play) { state.actions?.primary(game) }
                    Button {
                        Feedback.play(.select)
                        state.page = game.id
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(Palette.primary)
                            .frame(width: 50, height: 50)
                            .background(Glass(shape: RoundedRectangle(cornerRadius: 14, style: .continuous)))
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityLabel("Details")
                }
                if pad.connected && play.enabled {
                    HStack(spacing: 5) {
                        Image(systemName: pad.glyphs[.a] ?? "a.circle")
                        Text(play.title.capitalized)
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.secondary)
                    .padding(.trailing, 62)
                }
            }
        }
        .padding(.leading, insets.leading + 24)
        .padding(.trailing, insets.trailing + 44)
        .animation(nil, value: game.id)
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
    private var facts: [String] {
        var facts: [String] = []
        if case .installed(_, let bytes) = game.install, bytes > 0 { facts.append(formatSize(bytes: bytes)) }
        facts.append(game.canRunHere ? "Linux" : "Windows")
        switch game.details.controller {
        case .full: facts.append("Full controller support")
        case .partial: facts.append("Partial controller support")
        case nil: break
        }
        return facts
    }
}

private struct InfoLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 12, weight: .semibold))
            configuration.title
        }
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
    let run: () -> Void

    var body: some View {
        Button(action: run) {
            HStack(spacing: 10) {
                if play.busy {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: play.symbol).font(.system(size: 17, weight: .black))
                }
                Text(play.title)
                    .font(.system(size: 18, weight: .heavy))
                    .tracking(0.6)
                    .lineLimit(1)
            }
            .foregroundStyle(play.enabled ? .white : Palette.secondary)
            .padding(.horizontal, 26)
            .frame(minWidth: 150, minHeight: 50)
            .background {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                if play.enabled {
                    shape.fill(LinearGradient(colors: [Color(red: 0.38, green: 0.68, blue: 1),
                                                       Color(red: 0.12, green: 0.42, blue: 0.96)],
                                              startPoint: .top, endPoint: .bottom))
                        .overlay {
                            shape.fill(LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0)],
                                                      startPoint: .top, endPoint: .center))
                                .padding(2)
                        }
                        .overlay(shape.strokeBorder(Color(red: 0.74, green: 0.9, blue: 1).opacity(0.9), lineWidth: 1.5))
                        .background {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(Palette.glow.opacity(0.55), lineWidth: 1.5)
                                .padding(-5)
                        }
                        .shadow(color: Palette.glow.opacity(0.6), radius: 14)
                } else {
                    Glass(shape: shape)
                }
            }
        }
        .buttonStyle(PressStyle())
        .disabled(!play.enabled)
        .animation(.easeInOut(duration: 0.2), value: play)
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
    let insets: EdgeInsets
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

    var body: some View {
        HStack(spacing: 12) {
            Button {
                menu()
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.primary)
                    .frame(width: 34, height: 34)
                    .background(Glass(shape: Circle()))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Menu")
            HStack(spacing: 8) {
                BrandMark(color: Palette.primary)
                    .frame(width: 20, height: 22)
                Text("MetalDeck")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.primary)
            }
            .frame(height: 34)
            .overlay(alignment: .bottom) { SectionLine(active: section == .home, wide: true).offset(y: 5) }
            .padding(.leading, 4)
            .padding(.trailing, 6)
            BarButton(symbol: "magnifyingglass", label: "Search", active: false, action: search)
            BarButton(symbol: "square.grid.2x2", label: "Library", active: section == .library, action: library)
            Spacer()
            if let downloads {
                Button {
                    Feedback.play(.select)
                    openDownloads()
                } label: {
                    Chip {
                        Image(systemName: downloads.paused ? "pause.circle.fill" : "arrow.down.circle.fill")
                            .foregroundStyle(downloads.paused ? Palette.waiting : Palette.glow)
                        Text(downloads.name ?? "\(downloads.count) downloads").lineLimit(1).frame(maxWidth: 140)
                        if let fraction = downloads.fraction { Text("\(Int((fraction * 100).rounded(.down)))%") }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Downloads")
                .transition(.opacity)
            }
            HStack(spacing: 14) {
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
                    HStack(spacing: 12) {
                        TimelineView(.everyMinute) { context in
                            Text(context.date, format: .dateTime.hour().minute())
                        }
                        if battery >= 0 {
                            HStack(spacing: 5) {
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
                        Image(systemName: network.symbol)
                            .foregroundStyle(network.online ? Palette.primary.opacity(0.9) : Palette.problem)
                        if padConnected {
                            Image(systemName: "gamecontroller.fill")
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Quick settings")
            }
            .font(.system(size: 15, weight: .medium).monospacedDigit())
            .foregroundStyle(Palette.primary.opacity(0.92))
            .padding(.leading, 6)
            .padding(.trailing, 16)
            .frame(height: 38)
            .background(Glass(shape: Capsule()))
            .animation(.easeInOut(duration: 0.25), value: padConnected)
        }
        .padding(.leading, edgeRowMargin(insets.leading) + 24)
        .padding(.trailing, edgeRowMargin(insets.trailing) + 24)
        .padding(.top, insets.top + 10)
        .padding(.bottom, 10)
        .background(alignment: .top) {
            LinearGradient(colors: [Palette.night.opacity(0.8), Palette.night.opacity(0)],
                           startPoint: .top, endPoint: .bottom)
                .padding(.bottom, -22)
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

    // The avatar with the engine's state as a dot on it, and the account or what it waits for.
    private var account: some View {
        HStack(spacing: 8) {
            AccountBadge(avatar: service.storeState.isSignedIn ? service.avatar : nil, ring: .clear, size: 26)
                .overlay(alignment: .bottomTrailing) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(Palette.night, lineWidth: 1.5))
                        .shadow(color: statusColor.opacity(0.7), radius: 3)
                }
            Text(statusText)
                .lineLimit(1)
            if let action = statusAction {
                Image(systemName: action.symbol).font(.system(size: 11, weight: .bold))
            }
        }
        .contentShape(Rectangle())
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
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button {
            Feedback.play(.select)
            action()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                Text(label)
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Palette.primary.opacity(active ? 1 : 0.9))
            .padding(.horizontal, 16)
            .frame(height: 34)
            .background(Glass(shape: Capsule(), lit: active))
            .overlay(alignment: .bottom) { SectionLine(active: active, wide: false).offset(y: 5) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

// Under the bar's places: lit under the one shown, faint under the others.
private struct SectionLine: View {
    let active: Bool
    let wide: Bool

    var body: some View {
        Capsule()
            .fill(active ? Palette.glow : .white.opacity(0.16))
            .frame(width: wide ? 64 : 30, height: 2.5)
            .shadow(color: Palette.glow.opacity(active ? 0.9 : 0), radius: 5)
            .animation(.easeInOut(duration: 0.25), value: active)
    }
}

struct Chip<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 6) { content }
            .font(.system(size: 13).monospacedDigit())
            .foregroundStyle(Palette.primary.opacity(0.9))
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Glass(shape: Capsule()))
    }
}

// The connection the bar shows: Wi-Fi, mobile data, a cable, or none.
final class NetworkStatus: ObservableObject {
    @Published private(set) var symbol = "wifi"
    @Published private(set) var online = true
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            let symbol = !online ? "wifi.slash" : path.usesInterfaceType(.wifi) ? "wifi"
                : path.usesInterfaceType(.cellular) ? "cellularbars" : "network"
            DispatchQueue.main.async {
                self?.online = online
                self?.symbol = symbol
            }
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
