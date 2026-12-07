import SwiftUI

struct GamePage: View {
    let game: Game
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    let insets: EdgeInsets
    let padConnected: Bool
    @State private var entered = false

    private var store: StoreDetails? { state.store[game.id] }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .topLeading) {
                Palette.background
                hero(size: size)
                LinearGradient(stops: [.init(color: Palette.background.opacity(0.95), location: 0),
                                       .init(color: Palette.background.opacity(0.75), location: 0.4),
                                       .init(color: Palette.background.opacity(0), location: 0.78)],
                               startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [Palette.background.opacity(0), Palette.background.opacity(0.85)],
                               startPoint: UnitPoint(x: 0.5, y: 0.55), endPoint: .bottom)
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 0) {
                            content(size: size)
                                .padding(.leading, insets.leading + 32)
                                .padding(.top, insets.top + 60)
                                .padding(.bottom, max(insets.bottom, 14) + 10)
                                .frame(height: size.height, alignment: .topLeading)
                                .id(PageZone.action)
                            GameSections(game: game, store: store, loading: state.storeLoading.contains(game.id),
                                         state: state, size: size, insets: insets)
                        }
                    }
                    .onChange(of: state.pageFocus.zone) { zone in
                        withAnimation(.spring(response: 0.45, dampingFraction: 0.9)) {
                            proxy.scrollTo(zone, anchor: zone == .action ? .top : UnitPoint(x: 0.5, y: 0.35))
                        }
                    }
                }
                backButton
                    .padding(.leading, insets.leading + 32)
                    .padding(.top, insets.top + 14)
                if let shot = state.viewer, let shots = store?.screenshots, shots.indices.contains(shot) {
                    ScreenshotViewer(shots: shots, index: shot, size: size, insets: insets,
                                     show: { state.showShot($0) }, close: { state.viewer = nil })
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: state.viewer)
        }
        .ignoresSafeArea()
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
            if state.viewer == nil && value.startLocation.x < insets.leading + 30 && value.translation.width > 80
                && abs(value.translation.height) < 60 {
                state.page = nil
            }
        })
        .onAppear {
            withAnimation(.easeOut(duration: 0.6)) { entered = true }
        }
    }

    private var backButton: some View {
        Button {
            Haptics.light()
            state.page = nil
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.backward")
                Text(state.libraryOpen ? "Library" : "Home")
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Palette.primary.opacity(0.85))
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(.ultraThinMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func hero(size: CGSize) -> some View {
        let url = game.art.hero ?? game.art.heroBlur ?? game.art.cover
        let blurred = game.art.hero == nil
        return ArtView(url: url, game: game, side: max(size.width, size.height), placeholder: false)
            .frame(width: size.width, height: size.height)
            .blur(radius: blurred && game.art.heroBlur == nil ? 24 : 0)
            .clipped()
            .scaleEffect(entered ? 1 : 1.04)
    }

    private func content(size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            title(size: size)
            Text(metaLine)
                .font(.system(size: 15))
                .foregroundStyle(Palette.secondary)
                .padding(.top, 10)
            if service.launching == game.id {
                HStack(spacing: 12) {
                    ProgressView().tint(Palette.primary)
                    Text("Starting \(game.name)…")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.primary)
                }
                .frame(height: 52)
                .padding(.top, 18)
                .transition(.opacity)
            } else {
                PrimaryAction(game: game, state: state, service: service,
                              focused: padConnected && state.pageFocus.zone == .action)
                    .padding(.top, 18)
                    .transition(.opacity)
            }
            Spacer(minLength: 12)
            facts
                .opacity(service.launching == game.id ? 0.4 : 1)
            HStack(spacing: 6) {
                Image(systemName: "chevron.down")
                Text("About, screenshots and details")
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Palette.secondary)
            .padding(.top, 14)
        }
        .frame(maxWidth: size.width * 0.5, alignment: .leading)
        .animation(.easeInOut(duration: 0.25), value: service.launching)
    }

    @ViewBuilder
    private func title(size: CGSize) -> some View {
        if let logo = game.art.logo {
            ArtView(url: logo, game: game, side: size.width * 0.45, fit: true, placeholder: false)
                .frame(maxWidth: size.width * 0.42, maxHeight: size.height * 0.28, alignment: .leading)
                .shadow(color: .black.opacity(0.5), radius: 12, y: 4)
        } else {
            Text(game.name)
                .font(.system(size: 34, weight: .heavy))
                .foregroundStyle(Palette.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .shadow(color: .black.opacity(0.5), radius: 8, y: 2)
        }
    }

    private var metaLine: String {
        guard game.canRunHere else { return "Windows only" }
        switch game.install {
        case .installed: return "Linux · runs on MetalDeck"
        case .downloading: return "Linux · downloading"
        case .notInstalled: return "Linux · not installed"
        }
    }

    private var facts: some View {
        HStack(alignment: .top, spacing: 32) {
            Fact(label: "Last played", value: formatLastPlayed(game.lastPlayed, now: Date(), calendar: .current))
            Fact(label: "Playtime", value: formatPlaytime(minutes: game.playtimeMinutes))
            if case .installed(_, let bytes) = game.install, bytes > 0 {
                Fact(label: "Size", value: formatSize(bytes: bytes))
            }
        }
    }
}

private struct Fact: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondary)
            Text(value)
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .foregroundStyle(Palette.primary)
        }
    }
}

// Play or Install, or why neither works now; and Steam's sign-in while the client isn't signed in.
struct PrimaryAction: View {
    let game: Game
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    var focused = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button {
                    state.primary?(game)
                } label: {
                    HStack(spacing: 10) {
                        if waiting { ProgressView().tint(.white) } else { Image(systemName: symbol) }
                        Text(title)
                    }
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(enabled ? .white : Palette.secondary)
                    .padding(.horizontal, 26)
                    .frame(minWidth: 190, minHeight: 52)
                    .background(enabled ? Palette.accent : Color.white.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: enabled ? Palette.accent.opacity(0.45) : .clear, radius: 16, y: 6)
                    .overlay(alignment: .bottom) { progressBar }
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(.white.opacity(focused ? 0.6 : 0), lineWidth: 2)
                    }
                    .animation(.easeOut(duration: 0.15), value: focused)
                }
                .buttonStyle(.plain)
                .disabled(!enabled)
                if let other = secondary {
                    Button {
                        Haptics.medium()
                        other.action()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: other.symbol)
                            Text(other.title)
                        }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 52)
                        .background(Color.white.opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity)
                }
            }
            if let reason {
                Text(reason)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondary)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: service.state)
        .animation(.easeInOut(duration: 0.25), value: service.opening)
        .animation(.easeInOut(duration: 0.25), value: asked)
    }

    // Brings Steam back when it is the reason nothing works, or Steam's own install window when its console
    // didn't start the download.
    private var secondary: (title: String, symbol: String, action: () -> Void)? {
        switch service.state {
        case .notSignedIn: return ("Sign in to Steam", "person.crop.circle", { service.showSteam(reason: .signIn) })
        case .stopped: return ("Start Steam again", "arrow.clockwise", { service.restart() })
        case .signedIn where unanswered && game.install == .notInstalled && !service.opening:
            return ("Install in Steam", "macwindow", {
                state.installAsked = game.id
                service.showSteam(reason: .install(game.id))
            })
        default: return nil
        }
    }

    private var asked: Bool { service.installs[game.id] != nil }
    private var handed: Bool { service.installsHanded.contains(game.id) }
    private var unanswered: Bool { service.installsUnanswered.contains(game.id) }

    private var preparing: Bool {
        if case .downloading(_, 0) = game.install { return true }
        return false
    }

    private var actionable: Bool {
        guard game.canRunHere, !asked else { return false }
        if case .downloading = game.install { return false }
        return true
    }

    private var enabled: Bool { actionable && service.canPlay }

    private var waiting: Bool {
        service.opening || asked || preparing
            || (actionable && [.checkingJIT, .starting, .connecting].contains(service.state))
    }

    private var symbol: String {
        guard game.canRunHere else { return "xmark.octagon" }
        switch game.install {
        case .installed: return "play.fill"
        case .downloading: return "arrow.down"
        case .notInstalled: return "arrow.down.to.line"
        }
    }

    private var title: String {
        guard game.canRunHere else { return "Needs Windows support" }
        if service.opening { return "Opening Steam…" }
        if handed { return "Asking Steam…" }
        if asked { return "Starting download…" }
        switch game.install {
        case .installed: return "Play"
        case .downloading(let done, let total):
            return total > 0 ? "Downloading \(Int(done * 100 / total))%" : "Preparing download…"
        case .notInstalled: return "Install"
        }
    }

    private var reason: String? {
        guard game.canRunHere else { return "Comes with Windows support, later" }
        if handed { return "Up to a minute. Keep MetalDeck on screen meanwhile" }
        if asked || (game.install != .notInstalled && !game.isInstalled) {
            return "Keep MetalDeck on screen: iOS pauses Steam while it's in the background"
        }
        guard actionable, !service.opening else { return nil }
        if service.playing != nil { return "Another game is running" }
        switch service.state {
        case .checkingJIT, .starting, .connecting: return "Connecting to Steam…"
        case .notSignedIn: return "Steam isn't signed in"
        case .stopped: return "Steam stopped"
        case .noJIT: return "Open MetalDeck with Launch with JIT"
        case .notInstalled: return "Steam isn't installed"
        case .stopping: return "Steam is stopping"
        case .signedIn:
            if game.isInstalled { return nil }
            return unanswered ? "Steam didn't start the download" : "Downloads in the background, without Steam's window"
        }
    }

    @ViewBuilder
    private var progressBar: some View {
        if case .downloading(let done, let total) = game.install, total > 0 {
            GeometryReader { geometry in
                Capsule()
                    .fill(Palette.accent)
                    .frame(width: geometry.size.width * CGFloat(done) / CGFloat(total), height: 3)
            }
            .frame(height: 3)
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
    }
}

// PS in a game: the game keeps running, blurred, under its menu.
struct InGameOverlay: View {
    let game: Game
    @ObservedObject var state: HomeState
    @ObservedObject var pad: PadInput

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay(Color.black.opacity(0.3))
                VStack(spacing: 26) {
                    if let logo = game.art.logo {
                        ArtView(url: logo, game: game, side: size.width * 0.4, fit: true, placeholder: false)
                            .frame(maxWidth: size.width * 0.36, maxHeight: size.height * 0.26)
                            .shadow(color: .black.opacity(0.5), radius: 12, y: 4)
                    } else {
                        Text(game.name)
                            .font(.system(size: 34, weight: .heavy))
                            .foregroundStyle(Palette.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                    HStack(spacing: 14) {
                        OverlayButton(title: "Resume", symbol: "play.fill", primary: true,
                                      focused: pad.connected && state.overlayFocus == 0) { state.resumeGame?() }
                        OverlayButton(title: "Close the game", symbol: "xmark", primary: false,
                                      focused: pad.connected && state.overlayFocus == 1) { state.closeGame?() }
                    }
                }
                HintBar(pad: pad, hints: [(.a, "Select"), (.b, "Resume")])
                    .padding(.trailing, geometry.safeAreaInsets.trailing + 24)
                    .padding(.bottom, max(geometry.safeAreaInsets.bottom, 12) + 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
        .ignoresSafeArea()
        .transition(.opacity)
    }
}

private struct OverlayButton: View {
    let title: String
    let symbol: String
    let primary: Bool
    let focused: Bool
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.light()
            action()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                Text(title)
            }
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 26)
            .frame(minWidth: 180, minHeight: 52)
            .background(primary ? Palette.accent : Color.white.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.white.opacity(focused ? 0.7 : 0), lineWidth: 2)
            }
            .shadow(color: focused ? Palette.accent.opacity(0.6) : .clear, radius: 16)
            .scaleEffect(focused ? 1.05 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.85), value: focused)
        }
        .buttonStyle(.plain)
    }
}
