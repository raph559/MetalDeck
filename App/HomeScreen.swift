import SwiftUI
import UIKit

enum HomeCover: String, Identifiable {
    case diagnostics, logs
    var id: String { rawValue }
}

@MainActor
final class HomeState: ObservableObject {
    @Published private(set) var library = Library()
    @Published var focus = FocusGrid(rowCounts: [0, 0, 0])
    @Published var page: UInt32? { didSet { followDownloads() } }
    @Published var menuOpen = false
    @Published var menuFocus = 0
    // The game whose menu is drawn over it (PS in a game).
    @Published var overlay: UInt32?
    @Published var overlayFocus = 0
    // Diagnostics or Logs over the home, or the Quit question: the controller leaves the home alone meanwhile.
    @Published var cover: HomeCover?
    @Published var confirmQuit = false
    var modalOpen: Bool { cover != nil || confirmQuit }
    @Published private(set) var loaded = false
    var choose: ((MenuPanel.Item) -> Void)?
    var resumeGame: (() -> Void)?
    var closeGame: (() -> Void)?
    // Play or Install, from the page's button or A.
    var primary: ((Game) -> Void)?
    // The game whose install dialog was asked for: its page follows the download that may start.
    var installAsked: UInt32? { didSet { followDownloads() } }
    // Installs asked of Steam's console that haven't shown up in the appmanifests yet.
    var installsPending: (() -> Bool)?
    // Each look at the install states.
    var onInstallStates: ((Library) -> Void)?
    var menuItems: [MenuPanel.Item] { MenuPanel.Item.allCases }
    private var loading = false
    private var again = false
    private var downloads: Task<Void, Never>?
    private let engine = MetalSessionController.engine

    static let rowTitles = ["Recent", "Installed", "Library"]

    var rows: [[Game]] { [library.recent, library.installed, library.all] }

    var focusedGame: Game? {
        let rows = rows
        guard rows.indices.contains(focus.row), rows[focus.row].indices.contains(focus.column) else { return nil }
        return rows[focus.row][focus.column]
    }

    var pageGame: Game? { page.flatMap { library.games[$0] } }
    var overlayGame: Game? { overlay.flatMap { library.games[$0] } }

    private var guestRoot: URL { engine.supportDirectory().appendingPathComponent("NativeRoot") }
    private var steamRoot: URL { guestRoot.appendingPathComponent("home/deck/.local/share/Steam") }

    func reload() {
        guard !loading else {
            again = true
            return
        }
        loading = true
        let (steam, guest) = (steamRoot, guestRoot)
        Task.detached(priority: .utility) { [weak self] in
            let library = try? SteamLibrary.load(steamRoot: steam, guestRoot: guest)
            await self?.apply(library)
        }
    }

    private func apply(_ loaded: Library?) {
        loading = false
        if let loaded {
            replace(with: loaded)
            onInstallStates?(library)
        }
        self.loaded = true
        if again {
            again = false
            reload()
        }
    }

    private func replace(with loaded: Library) {
        guard loaded != library else { return }
        let focused = focusedGame?.id
        library = loaded
        focus.setRowCounts(rows.map(\.count))
        if let focused, focusedGame?.id != focused,
           let column = rows[focus.row].firstIndex(where: { $0.id == focused }) {
            focus.focus(row: focus.row, column: column)
        }
        followDownloads()
    }

    // Every 3 s while Steam downloads a game or an install asked of it hasn't started, or while the page of a game
    // sent to Steam's install dialog is open. iOS pauses the guest, and Steam's download with it, once MetalDeck
    // leaves the screen, so the screen stays on meanwhile.
    func followDownloads() {
        let downloading = library.games.values.contains {
            if case .downloading = $0.install { return true }
            return false
        }
        let pending = installsPending?() ?? false
        ScreenAwake.keep(.downloads, downloading || pending)
        guard downloading || pending || (installAsked != nil && page == installAsked) else {
            downloads?.cancel()
            downloads = nil
            return
        }
        guard downloads == nil else { return }
        downloads = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                self?.refreshInstalls()
            }
        }
    }

    private func refreshInstalls() {
        guard !loading else { return }
        let (current, steam, guest) = (library, steamRoot, guestRoot)
        Task.detached(priority: .utility) { [weak self] in
            let refreshed = SteamLibrary.refreshInstalls(current, steamRoot: steam, guestRoot: guest)
            await self?.refreshed(refreshed)
        }
    }

    private func refreshed(_ refreshed: Library) {
        if !loading { replace(with: refreshed) }
        onInstallStates?(library)
        followDownloads()
    }

    // A first sign-in: no library to show yet, and Steam waits for its sign-in window.
    func showsSignIn(_ service: SteamService) -> Bool {
        service.state == .notSignedIn && loaded && library.games.isEmpty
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
    @State private var quitting = false

    var body: some View {
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            ZStack {
                if let game = state.overlayGame {
                    InGameOverlay(game: game, state: state, pad: pad)
                } else {
                    home(insets: insets, height: geometry.size.height + insets.top + insets.bottom)
                }
                if quitting {
                    QuittingView().zIndex(4)
                }
            }
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.35), value: state.page)
            .animation(.spring(response: 0.35, dampingFraction: 0.9), value: state.menuOpen)
            .animation(.easeInOut(duration: 0.3), value: service.notice)
        }
        .preferredColorScheme(.dark)
        .statusBarHidden()
        .fullScreenCover(item: $state.cover) { sheet in
            NavigationStack {
                Group {
                    switch sheet {
                    case .diagnostics: DiagnosticsView(model: model)
                    case .logs: LogView(model: model)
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
        .confirmationDialog("Quit MetalDeck?", isPresented: $state.confirmQuit, titleVisibility: .visible) {
            Button("Quit", role: .destructive) {
                quitting = true
                service.quitApp()
            }
        } message: {
            Text("The game and Steam close first.")
        }
        .onAppear {
            state.reload()
            state.choose = { item in choose(item) }
        }
        .onChange(of: service.state) { newState in
            if newState == .signedIn { state.reload() }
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
            if service.state == .notInstalled {
                InstallSteamPanel(model: model)
            } else if state.showsSignIn(service) {
                SignInPanel(service: service)
            } else {
                LibraryRows(state: state, service: service, height: height, insets: insets)
            }
            VStack(spacing: 0) {
                TopBar(service: service, insets: insets) { open(menu: true) }
                Spacer()
            }
            if let game = state.pageGame {
                GamePage(game: game, state: state, service: service, insets: insets)
                    .transition(.opacity)
                    .zIndex(1)
            }
            HintBar(pad: pad, hints: hints)
                .padding(.trailing, insets.trailing + 24)
                .padding(.bottom, max(insets.bottom, 12) + 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .allowsHitTesting(false)
                .zIndex(1.5)
            if state.menuOpen {
                MenuPanel(items: state.menuItems, focus: pad.connected ? state.menuFocus : nil, insets: insets,
                          close: { open(menu: false) }, choose: choose)
                    .zIndex(2)
            }
            if let notice = service.notice {
                NoticeBanner(text: notice)
                    .padding(.bottom, max(insets.bottom, 12) + 8)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(3)
            }
        }
    }

    private var hints: [(PadButton, String)] {
        if state.menuOpen { return [(.a, "Select"), (.b, "Close")] }
        if let game = state.pageGame {
            if service.state == .notSignedIn { return [(.a, "Sign in"), (.b, "Back")] }
            guard game.canRunHere else { return [(.b, "Back")] }
            switch game.install {
            case .installed: return [(.a, "Play"), (.b, "Back")]
            case .notInstalled:
                return service.installs[game.id] == nil ? [(.a, "Install"), (.b, "Back")] : [(.b, "Back")]
            case .downloading: return [(.b, "Back")]
            }
        }
        if state.showsSignIn(service) { return [(.a, "Sign in"), (.menu, "Menu")] }
        return [(.a, "Open"), (.menu, "Menu")]
    }

    private func open(menu: Bool) {
        Haptics.light()
        state.menuOpen = menu
    }

    private func choose(_ item: MenuPanel.Item) {
        state.menuOpen = false
        switch item {
        case .steam: service.showSteam(reason: .menu)
        case .diagnostics: state.cover = .diagnostics
        case .logs: state.cover = .logs
        case .quit: state.confirmQuit = true
        }
    }
}

// The focused game's art behind the whole home, blurred and darkened so the text over it stays readable.
private struct Backdrop: View {
    let game: Game?

    var body: some View {
        ZStack {
            if let game {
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
        .animation(.easeInOut(duration: 0.45), value: game?.id)
        .allowsHitTesting(false)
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
                            CoverRow(index: index, games: rows[index], state: state, height: height, insets: insets)
                                .id("row\(index)")
                            if index == 0 {
                                FocusCaption(game: state.focus.row == 0 ? state.focusedGame : rows[0].first)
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
    let index: Int
    let games: [Game]
    @ObservedObject var state: HomeState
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
                            CoverCard(game: game, height: coverHeight * (big ? 1.2 : 1),
                                      focused: focusedRow && state.focus.column == column)
                                .id(game.id)
                                .onTapGesture {
                                    Haptics.light()
                                    state.open(row: index, column: column)
                                }
                        }
                    }
                    .padding(.leading, insets.leading + 24)
                    .padding(.trailing, insets.trailing + 24)
                    .padding(.vertical, 14)
                }
                .onChange(of: focusedRow ? state.focus.column : nil) { column in
                    guard let column, games.indices.contains(column) else { return }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
                        proxy.scrollTo(games[column].id, anchor: UnitPoint(x: 0.3, y: 0.5))
                    }
                }
            }
        }
    }
}

private struct CoverCard: View {
    let game: Game
    let height: CGFloat
    let focused: Bool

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
        var parts = [formatLastPlayed(game.lastPlayed, now: Date(), calendar: .current),
                     formatPlaytime(minutes: game.playtimeMinutes)]
        switch game.install {
        case .installed: parts.append(game.canRunHere ? "Installed" : "Needs Windows support")
        case .downloading(let done, let total):
            parts.append(total > 0 ? "Downloading \(Int(done * 100 / total))%" : "Preparing download")
        case .notInstalled: parts.append(game.canRunHere ? "Not installed" : "Needs Windows support")
        }
        return parts.joined(separator: " · ")
    }
}

private struct TopBar: View {
    @ObservedObject var service: SteamService
    let insets: EdgeInsets
    let menu: () -> Void
    @State private var battery = UIDevice.current.batteryLevel

    var body: some View {
        HStack(spacing: 10) {
            Text("M")
                .font(.system(size: 15, weight: .black))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Palette.accent, in: Circle())
            Text("MetalDeck")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.primary)
            Spacer()
            if let action = statusAction {
                Button {
                    Haptics.light()
                    action.run()
                } label: {
                    Chip {
                        Circle().fill(statusColor).frame(width: 7, height: 7)
                        Text(statusText)
                        Image(systemName: action.symbol).font(.system(size: 11, weight: .bold))
                    }
                }
                .buttonStyle(.plain)
            } else {
                Chip {
                    Circle().fill(statusColor).frame(width: 7, height: 7)
                    Text(statusText)
                }
            }
            Chip {
                TimelineView(.everyMinute) { context in
                    Text(context.date, format: .dateTime.hour().minute())
                }
            }
            if battery >= 0 {
                Chip {
                    Image(systemName: batterySymbol)
                    Text("\(Int((battery * 100).rounded()))%")
                }
            }
            Button(action: menu) {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.primary)
                    .frame(width: 32, height: 28)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .accessibilityLabel("Menu")
        }
        .padding(.leading, insets.leading + 24)
        .padding(.trailing, insets.trailing + 24)
        .padding(.top, insets.top + 8)
        .padding(.bottom, 8)
        .background(alignment: .top) {
            LinearGradient(colors: [Palette.background.opacity(0.75), Palette.background.opacity(0)],
                           startPoint: .top, endPoint: .bottom)
                .padding(.bottom, -18)
        }
        .onAppear {
            UIDevice.current.isBatteryMonitoringEnabled = true
            battery = UIDevice.current.batteryLevel
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            battery = UIDevice.current.batteryLevel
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

    private var statusAction: (symbol: String, run: () -> Void)? {
        guard !service.opening else { return nil }
        switch service.state {
        case .notSignedIn: return ("chevron.right", { service.showSteam(reason: .signIn) })
        case .stopped: return ("arrow.clockwise", { service.restart() })
        default: return nil
        }
    }

    private var statusText: String {
        if service.opening { return "Opening Steam…" }
        switch service.state {
        case .notInstalled: return "Steam isn't installed"
        case .checkingJIT, .starting, .connecting: return "Connecting to Steam…"
        case .noJIT: return "Open with Launch with JIT"
        case .signedIn: return "Signed in"
        case .notSignedIn: return "Not signed in"
        case .stopped: return "Steam stopped"
        case .stopping: return "Stopping Steam…"
        }
    }

    private var statusColor: Color {
        if service.opening { return Palette.waiting }
        switch service.state {
        case .signedIn: return Palette.ready
        case .checkingJIT, .starting, .connecting: return Palette.waiting
        case .notSignedIn, .stopped: return Palette.problem
        case .notInstalled, .noJIT, .stopping: return Palette.idle
        }
    }
}

private struct Chip<Content: View>: View {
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

struct MenuPanel: View {
    enum Item: CaseIterable {
        case steam, diagnostics, logs, quit

        var title: String {
            switch self {
            case .steam: return "Steam"
            case .diagnostics: return "Diagnostics"
            case .logs: return "Logs"
            case .quit: return "Quit MetalDeck"
            }
        }

        var symbol: String {
            switch self {
            case .steam: return "macwindow"
            case .diagnostics: return "stethoscope"
            case .logs: return "text.alignleft"
            case .quit: return "power"
            }
        }
    }

    let items: [Item]
    let focus: Int?
    let insets: EdgeInsets
    let close: () -> Void
    let choose: (Item) -> Void

    var body: some View {
        ZStack(alignment: .trailing) {
            Color.black.opacity(0.35)
                .onTapGesture(perform: close)
                .transition(.opacity)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.element) { index, item in
                    Button { choose(item) } label: {
                        HStack(spacing: 14) {
                            Image(systemName: item.symbol)
                                .frame(width: 24)
                                .foregroundStyle(item == .quit ? Palette.problem : Palette.accent)
                            Text(item.title)
                                .foregroundStyle(Palette.primary)
                            Spacer()
                        }
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 16)
                        .frame(height: 48)
                        .background {
                            if focus == index {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Palette.accent.opacity(0.28))
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(Palette.accent).frame(width: 3, height: 22).padding(.leading, 4)
                                    }
                            }
                        }
                        .contentShape(Rectangle())
                        .animation(.easeOut(duration: 0.15), value: focus)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(.top, insets.top + 56)
            .padding(.horizontal, 8)
            .padding(.trailing, insets.trailing)
            .frame(width: 300 + insets.trailing)
            .frame(maxHeight: .infinity)
            .background(.ultraThinMaterial)
            .transition(.move(edge: .trailing))
        }
    }
}

private struct NoticeBanner: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Palette.problem)
            Text(text).foregroundStyle(Palette.primary)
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
                Text("Closing Steam…")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.secondary)
            }
        }
        .transition(.opacity)
    }
}

private struct SignInPanel: View {
    @ObservedObject var service: SteamService

    var body: some View {
        VStack(spacing: 14) {
            Text("M")
                .font(.system(size: 22, weight: .black))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Palette.accent, in: Circle())
            Text("Steam isn't signed in")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Palette.primary)
            Text("Sign in once in Steam's own window. MetalDeck keeps Steam signed in after that.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button {
                Haptics.medium()
                service.showSteam(reason: .signIn)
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

private struct InstallSteamPanel: View {
    @ObservedObject var model: HomeModel

    var body: some View {
        VStack(spacing: 14) {
            Text("M")
                .font(.system(size: 22, weight: .black))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Palette.accent, in: Circle())
            Text("Steam isn't installed yet")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Palette.primary)
            Text(model.busy ? (model.lines.last ?? "Installing…")
                 : "About 650 MB from Valve. Keep MetalDeck open while it downloads.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(maxWidth: 420)
            Button {
                Haptics.medium()
                model.installSteam()
            } label: {
                HStack(spacing: 8) {
                    if model.busy { ProgressView().tint(.white) } else { Image(systemName: "arrow.down") }
                    Text(model.busy ? "Installing" : "Install Steam")
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(minWidth: 190, minHeight: 48)
                .background(Palette.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(model.busy)
        }
    }
}
