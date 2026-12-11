import SwiftUI

// Where things go on a game's page and its launch options, in the units of their 2000 by 920 mockups, which have the
// phone's proportions. What the mockups hold to an edge keeps clear of the sensor housing there.
struct PageLayout {
    let size: CGSize
    let unit: CGFloat
    // The content's left and right edges.
    let left: CGFloat
    let right: CGFloat
    // The home's units for this screen, for the parts it shares with the home.
    let home: HomeLayout

    // A question screen gives the unit its block fits with.
    init(size: CGSize, insets: EdgeInsets, unit: CGFloat? = nil) {
        self.size = size
        self.unit = unit ?? CGFloat(pageUnit(width: Double(size.width), height: Double(size.height)))
        let unit = self.unit
        left = max(103 * unit, insets.leading + 6)
        right = min(size.width - 103 * unit, size.width - insets.trailing - 6)
        home = HomeLayout(size: size, insets: insets)
    }

    func callAsFunction(_ units: CGFloat) -> CGFloat { units * unit }

    func callAsFunction(_ units: CGSize) -> CGSize { CGSize(width: units.width * unit, height: units.height * unit) }

    // A rule or a rim, never thinner than two pixels.
    func line(_ units: CGFloat) -> CGFloat { max(units * unit, 0.67) }

    // Between the content's edges, in units.
    var contentWidth: CGFloat { (right - left) / unit }
}

enum PageMenu: Equatable {
    case controller, manage
}

struct GamePage: View {
    // Where the page's parts start, top to bottom.
    private static let tabsTop: CGFloat = 625
    private static let contentTop: CGFloat = 729
    private static let night = Color(hex: 0x0c141d)

    let game: Game
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    let insets: EdgeInsets
    let padConnected: Bool
    @State private var entered = false
    @State private var risen = false
    @Environment(\.accessibilityReduceMotion) private var calm

    private var store: StoreDetails? { state.store[game.id] }
    private var focus: PageFocus { state.pageFocus }
    // The controller's place shows only while a controller is there to move it.
    private var shown: PageTarget? { padConnected && state.pageMenu == nil ? focus.target : nil }

    var body: some View {
        GeometryReader { geometry in
            let p = PageLayout(size: geometry.size, insets: insets)
            ZStack(alignment: .topLeading) {
                Self.night
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            top(p)
                                .id("top")
                            PageContent(game: game, store: store, loading: state.storeLoading.contains(game.id),
                                        state: state, service: service, layout: p, focused: padConnected,
                                        calm: calm)
                                .padding(.bottom, p(60) + insets.bottom)
                                .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: p(60)), delay: 0.12,
                                                   calm: calm))
                        }
                    }
                    .modifier(TracksRise(risen: $risen, threshold: p(30)))
                    .onChange(of: focus.zone) { _ in reveal(proxy) }
                    .onChange(of: focus.item) { _ in reveal(proxy) }
                    .onChange(of: focus.tab) { _ in reveal(proxy) }
                }
                // Whole down to the bar's foot, 104 units down, then fading out: halfway through it reaches as far
                // below the bar as the bar's 35 units above it.
                BarBlur(shown: risen, solid: 104 / 174)
                    .frame(height: p(174))
                    .allowsHitTesting(false)
                bar(p)
                if let menu = state.pageMenu {
                    Color.black.opacity(0.001)
                        .onTapGesture { closeMenu() }
                    PageMenuPanel(menu: menu, game: game, state: state, service: service, layout: p,
                                  top: toolsRaised(p) ? 475.5 : 600,
                                  focusShown: padConnected)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
                        .zIndex(1)
                }
                if let shot = state.viewer, let shots = store?.screenshots, shots.indices.contains(shot) {
                    ScreenshotViewer(shots: shots, index: shot, size: geometry.size, insets: insets,
                                     show: { state.showShot($0) }, close: { state.viewer = nil })
                        .transition(.opacity)
                        .zIndex(2)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: state.viewer)
            .animation(.spring(response: 0.3, dampingFraction: 0.86), value: state.pageMenu)
            .onAppear { state.pageFocus.update(focusItems(p)) }
            .onChange(of: focusItems(p)) { state.pageFocus.update($0) }
        }
        .ignoresSafeArea()
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
            if state.viewer == nil && value.startLocation.x < insets.leading + 30 && value.translation.width > 80
                && abs(value.translation.height) < 60 {
                Feedback.play(.back)
                state.page = nil
            }
        })
        .onAppear {
            withAnimation(.easeOut(duration: 0.6)) { entered = true }
        }
    }

    // What the controller can stand on, from what the page knows of the game.
    // With the screenshots to a row the page's width gives Game Info and Media.
    private func focusItems(_ p: PageLayout) -> PageItems {
        var items = self.items
        items.infoColumns = infoShotColumns(width: Double(p.contentWidth))
        items.mediaColumns = mediaColumns(width: Double(p.contentWidth))
        return items
    }

    private var items: PageItems {
        let secondary = pageSecondary(game, service: service)
        let launches = game.isInstalled && game.launches.count > 1 ? game.launches.count : 0
        let shots = store?.screenshots.count ?? 0
        return PageItems(tools: [.controller, .manage] + (secondary != nil ? [.secondary] : []),
                         tabs: [.info] + (shots > 0 ? [.media] : []) + (launches > 0 ? [.launch] : []),
                         change: launches > 0, more: store?.hasMore ?? false, shots: shots, launches: launches)
    }

    // The page scrolls to keep the controller's place in sight: back to the top for Play and the tabs.
    private func reveal(_ proxy: ScrollViewProxy) {
        // By touch the finger scrolls the page itself.
        guard padConnected else { return }
        let animation = Animation.spring(response: 0.45, dampingFraction: 0.9)
        switch focus.zone {
        case .actions, .tabs:
            withAnimation(animation) { proxy.scrollTo("top", anchor: .top) }
        case .content:
            withAnimation(animation) { proxy.scrollTo(PageContent.itemID(focus), anchor: UnitPoint(x: 0.5, y: 0.62)) }
        }
    }

    private func closeMenu() {
        Feedback.play(.back)
        state.pageMenu = nil
    }

    // The fixed bar: back to the screen the page came from, and the time and battery.
    private func bar(_ p: PageLayout) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Button {
                Feedback.play(.back)
                state.page = nil
            } label: {
                HStack(spacing: p(15)) {
                    Image(systemName: "chevron.backward")
                        .resizable()
                        .scaledToFit()
                        .fontWeight(.semibold)
                        .frame(width: p(19), height: p(31))
                    Text(state.section.title)
                        .font(.system(size: p(34), weight: .medium))
                        .tracking(-p(0.68))
                }
                .foregroundStyle(.white)
                .padding(.leading, p(25))
                .padding(.trailing, p(27))
                .frame(height: p(69))
                .background(Glass(shape: Capsule(), rim: p.line(2.5), fill: 0.14))
                .contentShape(MinimumHit(reach: 8))
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Back")
            Spacer(minLength: 0)
            StatusCapsule(service: service, padConnected: padConnected, layout: p.home,
                          quick: { state.actions?.openQuick() }, openSignIn: { state.cover = .signIn }, style: .page)
                .padding(.top, p(1))
        }
        .padding(.leading, p.left)
        .padding(.trailing, p.size.width - p.right)
        .padding(.top, p(35))
        .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: -p(30)), delay: 0, calm: calm))
    }

    // The hero, the game's logo and state, Play and the facts, the tools, and the tabs.
    private func top(_ p: PageLayout) -> some View {
        let heroHeight = CGFloat(pageHeroHeight(width: Double(p.size.width), height: Double(p.size.height)))
        return ZStack(alignment: .topLeading) {
            hero(p, height: heroHeight)
            title(p)
                .frame(width: p(338), height: p(154), alignment: .bottomLeading)
                .offset(x: p.left, y: p(198))
                .modifier(Entrance(shown: entered, offset: CGSize(width: -p(60), height: 0), delay: 0.03, calm: calm))
            badge(p)
                .offset(x: p.left, y: p(389))
                .modifier(Entrance(shown: entered, offset: CGSize(width: -p(60), height: 0), delay: 0.06, calm: calm))
            PagePlay(game: game, state: state, service: service, layout: p,
                     focused: shown == .play)
                .offset(x: p.left - p(8), y: p(487))
                .modifier(Entrance(shown: entered, offset: CGSize(width: -p(60), height: 0), delay: 0.09, calm: calm))
            // A text's frame starts about a quarter of its size above its capitals.
            facts(p)
                .offset(x: p.left + p(400), y: p(502))
                .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: p(30)), delay: 0.12, calm: calm))
            // Raised, their middle stands on the badge's.
            tools(p)
                .frame(width: p.right - p.left, alignment: .trailing)
                .offset(x: p.left, y: p(toolsRaised(p) ? 372.5 : 497))
                .modifier(Entrance(shown: entered, offset: CGSize(width: p(60), height: 0), delay: 0.12, calm: calm))
            PageTabs(tabs: items.tabs, selected: focus.tab, focused: shown.flatMap { target -> PageTab? in
                if case .tab(let tab) = target { return tab }
                return nil
            }, layout: p) { tab in
                Feedback.play(.move)
                state.pageFocus.show(tab)
            }
            .offset(x: p.left, y: p(Self.tabsTop))
            .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: p(40)), delay: 0.15, calm: calm))
        }
        .frame(width: p.size.width, height: p(Self.contentTop), alignment: .topLeading)
    }

    private func hero(_ p: PageLayout, height: CGFloat) -> some View {
        let url = game.art.hero ?? game.art.heroBlur ?? game.art.cover
        let soft = game.art.hero == nil && game.art.heroBlur == nil
        return ArtView(url: url, game: game, side: p.size.width, placeholder: false)
            .frame(width: p.size.width, height: height)
            .background(LaunchProbe(game: game.id, depth: 2, corner: 0,
                                    art: LaunchArt(url: url, side: p.size.width, shaded: true)))
            .blur(radius: soft ? 24 : 0)
            .clipped()
            .scaleEffect(entered || calm ? 1 : 1.04, anchor: .top)
            // Fitted to the mockup: the picture gives way to the page's night blue under the facts.
            .overlay {
                LinearGradient(stops: [.init(color: Self.night.opacity(0), location: 0.6),
                                       .init(color: Self.night.opacity(0.55), location: 0.78),
                                       .init(color: Self.night, location: 0.95)],
                               startPoint: .top, endPoint: .bottom)
            }
            .frame(width: p.size.width, height: max(height, p(610)), alignment: .top)
    }

    @ViewBuilder
    private func title(_ p: PageLayout) -> some View {
        if let logo = game.art.logo {
            ArtView(url: logo, game: game, side: p(338), fit: true, placeholder: false, trimmed: true)
                .frame(maxWidth: p(338), maxHeight: p(154), alignment: .bottomLeading)
        } else {
            Text(game.name)
                .font(.system(size: p(54), weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .frame(width: p(700), height: p(154), alignment: .bottomLeading)
        }
    }

    private func badge(_ p: PageLayout) -> some View {
        HStack(spacing: p(17)) {
            Circle()
                .fill(game.canRunHere ? Color(hex: 0x44e2fe) : Color(hex: 0x8b94a4))
                .frame(width: p(20), height: p(20))
            Text(stateLine)
                .font(.system(size: p(31)))
                .tracking(-p(0.78))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .padding(.leading, p(17))
        .padding(.trailing, p(18))
        .frame(height: p(52))
        .background(Glass(shape: RoundedRectangle(cornerRadius: p(13), style: .continuous), rim: p.line(2), fill: 0.1))
        .fixedSize()
        .animation(.easeInOut(duration: 0.25), value: stateLine)
    }

    private var stateLine: String {
        guard game.canRunHere else { return "Windows only" }
        if service.downloads[game.id] != nil { return service.updateRuns.contains(game.id) ? "Linux · updating" : "Linux · downloading" }
        if service.updateQueue.contains(game.id) { return "Linux · update queued" }
        switch game.install {
        case .installed: return service.hasUpdate(game) ? "Linux · update available" : "Linux · runs on MetalDeck"
        case .downloading: return game.updating ? "Linux · update paused" : "Linux · partial download"
        case .notInstalled: return "Linux · not installed"
        }
    }

    private static let playedFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "d MMM yyyy"
        return formatter
    }()

    private func facts(_ p: PageLayout) -> some View {
        var facts = [("LAST PLAYED", game.lastPlayed.map { Self.playedFormat.string(from: $0) } ?? "Never"),
                     ("PLAY TIME", formatPlaytime(minutes: game.playtimeMinutes))]
        if case .installed(_, let bytes) = game.install, bytes > 0 {
            facts.append(("SIZE", formatSize(bytes: bytes)))
        } else if game.details.disk > 0 {
            facts.append(("SIZE", formatSize(bytes: game.details.disk)))
        }
        return HStack(alignment: .top, spacing: 0) {
            ForEach(facts.indices, id: \.self) { index in
                if index > 0 {
                    Rectangle()
                        .fill(.white.opacity(0.18))
                        .frame(width: p.line(2), height: p(70))
                        .padding(.horizontal, p(40))
                        .padding(.top, p(3))
                }
                VStack(alignment: .leading, spacing: p(2.8)) {
                    Text(facts[index].0)
                        .font(.system(size: p(25.5), weight: .semibold))
                        .tracking(p(0.4))
                        .foregroundStyle(Color(hex: 0x9ea6ae))
                    Text(facts[index].1)
                        .font(.system(size: p(37), weight: .semibold).monospacedDigit())
                        .tracking(-p(0.74))
                        .foregroundStyle(.white)
                }
                .lineLimit(1)
            }
        }
        .fixedSize()
    }

    private func toolsRaised(_ p: PageLayout) -> Bool {
        pageToolsRaised(left: Double(p.left / p.unit), right: Double(p.right / p.unit), tools: items.tools.count)
    }

    private func tools(_ p: PageLayout) -> some View {
        HStack(spacing: p(25)) {
            ForEach(items.tools.indices, id: \.self) { index in
                let tool = items.tools[index]
                PageToolButton(symbol: symbol(tool), size: iconSize(tool), label: label(tool), layout: p,
                               focused: shown == .tool(tool), lit: menu(tool).map { state.pageMenu == $0 } ?? false) {
                    press(tool)
                }
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: items.tools)
    }

    private func symbol(_ tool: PageTool) -> String {
        switch tool {
        case .controller: return "gamecontroller.fill"
        case .manage: return "gearshape.fill"
        case .secondary: return pageSecondary(game, service: service).map(toolSymbol) ?? "trash"
        }
    }

    private func toolSymbol(_ secondary: PageSecondary) -> String {
        secondary == .uninstall ? "trash" : secondary.symbol
    }

    private func iconSize(_ tool: PageTool) -> CGSize {
        switch tool {
        case .controller: return CGSize(width: 55, height: 37)
        case .manage: return CGSize(width: 41, height: 41)
        case .secondary: return CGSize(width: 37, height: 42)
        }
    }

    private func label(_ tool: PageTool) -> String {
        switch tool {
        case .controller: return "Controller support"
        case .manage: return "Options"
        case .secondary: return pageSecondary(game, service: service)?.title ?? "Uninstall"
        }
    }

    private func menu(_ tool: PageTool) -> PageMenu? {
        switch tool {
        case .controller: return .controller
        case .manage: return .manage
        case .secondary: return nil
        }
    }

    private func press(_ tool: PageTool) {
        switch tool {
        case .controller, .manage:
            Feedback.play(.select)
            state.pageMenuFocus = 0
            state.pageMenu = menu(tool)
        case .secondary:
            state.actions?.secondary(game)
        }
    }
}

// Play on a game's page signs in first when the game is still to install and no one is signed in.
@MainActor
func needsSignIn(_ game: Game, service: SteamService) -> Bool {
    !game.isInstalled && game.canRunHere && service.downloads[game.id] == nil && service.storeState == .notSignedIn
}

// What Play does on a game's page, as the home's Play would, in the page's case; Sign in before an install.
@MainActor
func pagePlay(_ game: Game, service: SteamService) -> HomePlay {
    if service.launching == game.id { return HomePlay(title: "Starting", symbol: "play.fill", enabled: false, busy: true) }
    guard game.canRunHere else { return HomePlay(title: "Windows only", symbol: "xmark.octagon", enabled: false) }
    if service.uninstalling.contains(game.id) {
        return HomePlay(title: "Uninstalling…", symbol: "trash", enabled: false, busy: true)
    }
    if let download = service.downloads[game.id] {
        let title = download.total > 0 ? "\(Int(min(download.done, download.total) * 100 / download.total))%" : "Preparing"
        return HomePlay(title: title, symbol: "arrow.down", enabled: false, busy: true, opensDownloads: true)
    }
    if service.updateQueue.contains(game.id) {
        return HomePlay(title: "Queued", symbol: "clock", enabled: false, opensDownloads: true)
    }
    switch game.install {
    case .installed:
        if service.hasUpdate(game) { return HomePlay(title: "Update", symbol: "arrow.triangle.2.circlepath", enabled: service.canInstall) }
        return HomePlay(title: "Play", symbol: "play.fill", enabled: service.canPlay)
    case .downloading: return HomePlay(title: "Resume", symbol: "arrow.down.to.line", enabled: service.canInstall)
    case .notInstalled:
        if needsSignIn(game, service: service) {
            return HomePlay(title: "Sign in", symbol: "person.crop.circle", enabled: true)
        }
        return HomePlay(title: "Install", symbol: "arrow.down.to.line", enabled: service.canInstall)
    }
}

// Play on a game's page: the home's button, at the page's size, and under it why it waits when it does.
private struct PagePlay: View {
    let game: Game
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    let layout: PageLayout
    let focused: Bool

    var body: some View {
        let p = layout
        let play = pagePlay(game, service: service)
        // The home's button is drawn in the home's units; this one is 8.5 of the page's units from ring to body.
        let unit = p.unit * 0.944
        let size = p(CGSize(width: 364, height: 104))
        VStack(alignment: .leading, spacing: p(4)) {
            Button {
                if play.opensDownloads {
                    Feedback.play(.select)
                    state.show(.downloads)
                } else if needsSignIn(game, service: service) {
                    Feedback.play(.confirm)
                    state.cover = .signIn
                } else {
                    state.actions?.primary(game)
                }
            } label: {
                HStack(spacing: p(20)) {
                    Group {
                        if play.busy {
                            ProgressView().tint(.white).scaleEffect(p(33) / 20)
                        } else {
                            Image(systemName: play.symbol).resizable().scaledToFit()
                        }
                    }
                    .frame(width: p(28), height: p(33))
                    Text(play.title)
                        .font(.system(size: p(38), weight: .semibold))
                        .tracking(-p(0.76))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
                .foregroundStyle(play.enabled ? .white : Palette.secondary)
                .padding(.horizontal, p(28))
                .frame(width: size.width, height: size.height)
                .background {
                    if play.enabled {
                        ZStack {
                            BreathingImage(image: HomeArt.playButton(size: size, unit: unit, part: .light), low: 0.75)
                            Image(uiImage: HomeArt.playButton(size: size, unit: unit, part: .shape)).resizable()
                        }
                        .padding(-HomeArt.playReach * unit)
                    } else {
                        Glass(shape: RoundedRectangle(cornerRadius: p(18), style: .continuous), rim: p.line(2.5),
                              fill: 0.1)
                            .padding(p(8))
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: p(30), style: .continuous)
                        .strokeBorder(.white.opacity(focused ? 0.9 : 0), lineWidth: p.line(3))
                        .padding(-p(6))
                }
                .scaleEffect(focused ? 1.03 : 1)
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: focused)
                .contentShape(MinimumHit(reach: 6))
            }
            .buttonStyle(PressStyle())
            .disabled(!play.enabled && !play.opensDownloads)
            if let reason {
                Text(reason)
                    .font(.system(size: p(21)).monospacedDigit())
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
                    .padding(.leading, p(10))
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: play)
        .animation(.easeInOut(duration: 0.25), value: reason)
    }

    // Only what keeps Play from working; the page says nothing while all is well.
    private var reason: String? {
        guard game.canRunHere, !service.uninstalling.contains(game.id) else { return nil }
        if let download = service.downloads[game.id] {
            guard download.total > 0 else { return "Connecting to Steam CDN · keep MetalDeck on screen" }
            return "\(formatSize(bytes: min(download.done, download.total))) / \(formatSize(bytes: download.total))"
                + " · keep MetalDeck on screen"
        }
        if game.isInstalled {
            if service.playing != nil && service.playing != game.id { return "Another game is running" }
            switch service.engineState {
            case .checkingJIT, .starting: return "Starting runtime…"
            case .noJIT: return "Open MetalDeck with Launch with JIT"
            case .stopped: return "Runtime stopped"
            case .stopping: return "Runtime is stopping"
            case .ready: return nil
            }
        }
        switch service.storeState {
        case .connecting: return "Connecting to Steam…"
        case .error(let error): return "Steam connection failed: \(error)"
        case .notSignedIn, .signedIn: return nil
        }
    }
}

// A square glass button right of Play.
private struct PageToolButton: View {
    let symbol: String
    let size: CGSize
    let label: String
    let layout: PageLayout
    let focused: Bool
    // Its panel is open.
    let lit: Bool
    let action: () -> Void

    var body: some View {
        let p = layout
        let shape = RoundedRectangle(cornerRadius: p(18), style: .continuous)
        Button(action: action) {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .foregroundStyle(Color(hex: 0xe6e7e9))
                .frame(width: p(size.width), height: p(size.height))
                .frame(width: p(85), height: p(85))
                .background(Glass(shape: shape, rim: p.line(2.5), fill: lit ? 0.22 : 0.12))
                .overlay(shape.strokeBorder(.white.opacity(focused ? 0.9 : 0), lineWidth: p.line(3)).padding(-p(5)))
                .scaleEffect(focused ? 1.06 : 1)
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: focused)
                .contentShape(MinimumHit(reach: 6))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
    }
}

// The page's tabs: the shown one has a line of light under it that glides to the next; with the controller on the
// tabs, the line brightens and glows.
private struct PageTabs: View {
    let tabs: [PageTab]
    let selected: PageTab
    // The tab the controller is on, while it is on the tabs.
    let focused: PageTab?
    let layout: PageLayout
    let choose: (PageTab) -> Void
    @Namespace private var glide

    var body: some View {
        let p = layout
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(.white.opacity(0.045))
                .frame(width: p.right - p.left, height: p.line(2))
                .offset(y: p(64))
            HStack(spacing: p(9)) {
                ForEach(tabs, id: \.self) { tab in
                    let on = tab == selected
                    let lit = focused == tab
                    Button {
                        choose(tab)
                    } label: {
                        Text(tab.title)
                            .font(.system(size: p(32), weight: .medium))
                            .tracking(-p(0.8))
                            .foregroundStyle(on ? .white.opacity(lit ? 1 : 0.92) : Color(hex: 0x9ca8b1))
                            .padding(.horizontal, p(28))
                            .frame(height: p(58))
                            .overlay(alignment: .bottom) {
                                if on {
                                    Capsule()
                                        .fill(Color(hex: lit ? 0x8fe4ff : 0x4fb3e0))
                                        .frame(height: p(lit ? 5.5 : 4.5))
                                        .background {
                                            EllipticalGradient(colors: [Color(hex: 0x4fd0f6, opacity: 0.5),
                                                                        Color(hex: 0x4fd0f6, opacity: 0)])
                                                .frame(height: p(30))
                                                .padding(.horizontal, -p(18))
                                                .opacity(lit ? 1 : 0)
                                        }
                                        .offset(y: p(8))
                                        .matchedGeometryEffect(id: "line", in: glide)
                                }
                            }
                            .contentShape(MinimumHit())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: selected)
        .animation(.easeOut(duration: 0.15), value: focused)
    }
}

// The panel over a tool: Steam's word on the game's controllers, or the game's options.
private struct PageMenuPanel: View {
    let menu: PageMenu
    let game: Game
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    let layout: PageLayout
    // Under the tools, in units.
    let top: CGFloat
    let focusShown: Bool

    var body: some View {
        let p = layout
        let shape = RoundedRectangle(cornerRadius: p(22), style: .continuous)
        VStack(alignment: .leading, spacing: p(10)) {
            switch menu {
            case .controller: controller
            case .manage: manage
            }
        }
        .padding(p(14))
        .frame(width: p(560), alignment: .leading)
        .background(shape.fill(Color(hex: 0x161c28, opacity: 0.97)))
        .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: p.line(2)))
        .offset(x: p.right - p(560), y: p(top))
    }

    private var controller: some View {
        let p = layout
        let support = game.details.controller
        return HStack(alignment: .top, spacing: p(22)) {
            Image(systemName: "gamecontroller.fill")
                .resizable()
                .scaledToFit()
                .frame(width: p(52), height: p(36))
                .foregroundStyle(support == nil ? Palette.secondary : Color(hex: 0x44e2fe))
                .padding(.top, p(4))
            VStack(alignment: .leading, spacing: p(8)) {
                Text(support == .full ? "Full controller support" : support == .partial ? "Partial controller support"
                     : "No controller support listed")
                    .font(.system(size: p(32), weight: .semibold))
                    .foregroundStyle(.white)
                Text(support == .full ? "Steam lists it as fully playable with a controller."
                     : support == .partial ? "Steam lists some of it as playable with a controller; some parts need touch or a keyboard."
                     : "Steam says nothing about controllers for this game.")
                    .font(.system(size: p(25)))
                    .foregroundStyle(Color(hex: 0xaeb5bf))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(p(18))
    }

    private var manage: some View {
        let options = manageItems(game)
        return ForEach(options.indices, id: \.self) { index in
            row(options[index], focused: focusShown && state.pageMenuFocus == index)
        }
    }

    private func row(_ item: ManageItem, focused: Bool) -> some View {
        let p = layout
        let favorite = state.extras.favorites.contains(game.id)
        let shape = RoundedRectangle(cornerRadius: p(16), style: .continuous)
        return Button {
            choose(item)
        } label: {
            HStack(spacing: p(22)) {
                Image(systemName: item == .launchOptions ? "list.bullet" : favorite ? "star.slash" : "star")
                    .resizable()
                    .scaledToFit()
                    .frame(width: p(32), height: p(32))
                    .foregroundStyle(focused ? .white : Color(hex: 0xaeb5bf))
                Text(item == .launchOptions ? "Launch options" : favorite ? "Remove from Favorites" : "Add to Favorites")
                    .font(.system(size: p(31), weight: .medium))
                    .foregroundStyle(.white)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, p(22))
            .frame(height: p(76))
            .background(shape.fill(focused ? Color(hex: 0x27405a) : .clear))
            .contentShape(MinimumHit(room: p(5)))
        }
        .buttonStyle(.plain)
    }

    private func choose(_ item: ManageItem) {
        Feedback.play(.select)
        state.pageMenu = nil
        switch item {
        case .launchOptions: state.pageFocus.show(.launch)
        case .favorite: state.extras.toggleFavorite(game.id)
        }
    }
}

// The button beside Play or Install, which touch and the controller both press through HomeActions.secondary.
enum PageSecondary: Equatable {
    case pause, uninstall, signIn, reconnect, restartRuntime

    var title: String {
        switch self {
        case .pause: return "Pause"
        case .uninstall: return "Uninstall"
        case .signIn: return "Sign in to Steam"
        case .reconnect: return "Reconnect"
        case .restartRuntime: return "Start runtime again"
        }
    }

    var symbol: String {
        switch self {
        case .pause: return "pause.fill"
        case .uninstall: return "trash"
        case .signIn: return "person.crop.circle"
        case .reconnect, .restartRuntime: return "arrow.clockwise"
        }
    }
}

@MainActor
func pageSecondary(_ game: Game, service: SteamService) -> PageSecondary? {
    if service.downloads[game.id] != nil || service.updateQueue.contains(game.id) { return .pause }
    // An update stopped part way can still be removed, whole.
    if (game.isInstalled || game.updating) && !service.uninstalling.contains(game.id) && service.playing != game.id
        && service.launching != game.id {
        return .uninstall
    }
    if !game.isInstalled && game.canRunHere, case .error = service.storeState { return .reconnect }
    if game.isInstalled && service.engineState == .stopped { return .restartRuntime }
    return nil
}
