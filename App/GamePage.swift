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
        if service.downloads[game.id] != nil { return "Linux · downloading" }
        switch game.install {
        case .installed: return "Linux · runs on MetalDeck"
        case .downloading: return "Linux · partial download"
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

// Play, Install, Cancel or Uninstall, driven natively by `Stores/` and Pinguin without any web helper.
struct PrimaryAction: View {
    let game: Game
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    var focused = false
    @State private var confirmUninstall = false

    private var download: StoreDownload? { service.downloads[game.id] }
    private var uninstalling: Bool { service.uninstalling.contains(game.id) }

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
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(Palette.secondary)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: service.storeState)
        .animation(.easeInOut(duration: 0.25), value: service.engineState)
        .animation(.easeInOut(duration: 0.25), value: download != nil)
        .confirmationDialog("Uninstall \(game.name)?", isPresented: $confirmUninstall, titleVisibility: .visible) {
            Button("Uninstall", role: .destructive) { service.uninstall(game) }
        } message: {
            Text("The game files will be removed from this device.")
        }
    }

    private var secondary: (title: String, symbol: String, action: () -> Void)? {
        if download != nil {
            return ("Cancel", "xmark", { service.cancelInstall(game.id) })
        }
        if game.isInstalled && !uninstalling && service.playing != game.id && service.launching != game.id {
            return ("Uninstall", "trash", { confirmUninstall = true })
        }
        if !game.isInstalled && game.canRunHere {
            switch service.storeState {
            case .notSignedIn:
                return ("Sign in to Steam", "person.crop.circle", { state.cover = .signIn })
            case .error:
                return ("Reconnect", "arrow.clockwise", { service.connectStore() })
            default: break
            }
        }
        if game.isInstalled && service.engineState == .stopped {
            return ("Start runtime again", "arrow.clockwise", { service.restartEngine() })
        }
        return nil
    }

    private var enabled: Bool {
        guard game.canRunHere, download == nil, !uninstalling else { return false }
        return game.isInstalled ? service.canPlay : service.canInstall
    }

    private var waiting: Bool {
        if uninstalling { return true }
        if let download {
            return download.total == 0 || download.phase == "preparing" || download.phase == "registering"
        }
        guard game.canRunHere else { return false }
        if game.isInstalled {
            return [.checkingJIT, .starting].contains(service.engineState)
        }
        return service.storeState == .connecting
    }

    private var symbol: String {
        guard game.canRunHere else { return "xmark.octagon" }
        if download != nil { return "arrow.down" }
        return game.isInstalled ? "play.fill" : "arrow.down.to.line"
    }

    private var title: String {
        guard game.canRunHere else { return "Needs Windows support" }
        if uninstalling { return "Uninstalling…" }
        if let download {
            switch download.phase {
            case "preparing": return "Preparing…"
            case "registering": return "Finishing…"
            default:
                return download.total > 0
                    ? "Downloading \(Int(min(download.done, download.total) * 100 / download.total))%"
                    : "Downloading…"
            }
        }
        if game.isInstalled { return "Play" }
        if case .downloading = game.install { return "Resume install" }
        return "Install"
    }

    private var reason: String? {
        guard game.canRunHere else { return "Comes with Windows support, later" }
        if uninstalling { return "Removing game files…" }
        if let download {
            if download.total > 0 {
                return "\(formatSize(bytes: min(download.done, download.total))) / \(formatSize(bytes: download.total)) · Keep MetalDeck on screen"
            }
            return "Connecting to Steam CDN · Keep MetalDeck on screen"
        }
        if game.isInstalled {
            if service.playing != nil { return "Another game is running" }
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
        case .notSignedIn: return "Sign in to Steam to download"
        case .error(let err): return "Steam connection failed: \(err)"
        case .signedIn: return "Downloads directly in MetalDeck, without Steam's web helper"
        }
    }

    @ViewBuilder
    private var progressBar: some View {
        if let download, download.total > 0 {
            let fraction = min(max(CGFloat(download.done) / CGFloat(download.total), 0), 1)
            GeometryReader { geometry in
                Capsule()
                    .fill(Palette.accent)
                    .frame(width: geometry.size.width * fraction, height: 3)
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
