import SwiftUI

@MainActor
func downloadEntries(library: Library, service: SteamService) -> [DownloadEntry] {
    downloadEntries(games: withSteamRuntime(library.games), downloads: service.downloads, order: service.downloadOrder,
                    completed: service.completed)
}

@MainActor
func downloadSummary(library: Library, service: SteamService) -> DownloadSummary? {
    downloadSummary(downloadEntries(library: library, service: service))
}

extension DownloadEntry {
    var action: (title: String, symbol: String) {
        switch status {
        case .active: return ("Cancel", "xmark")
        case .paused: return ("Resume", "arrow.down")
        case .installed: return ("Play", "play.fill")
        }
    }

    // Play waits for the library to read the finished install: until then the game's page would install it again.
    @MainActor
    func canAct(_ service: SteamService) -> Bool {
        switch status {
        case .active: return true
        case .paused: return service.canInstall && game.canRunHere
        case .installed:
            return service.canPlay && game.canRunHere && game.isInstalled && !service.uninstalling.contains(game.id)
        }
    }
}

struct DownloadsScreen: View {
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    let insets: EdgeInsets

    var body: some View {
        let entries = downloadEntries(library: state.library, service: service)
        ZStack(alignment: .topLeading) {
            Palette.background
            LinearGradient(colors: [Palette.accent.opacity(0.12), .clear], startPoint: .top, endPoint: .center)
            ScreenColumn(insets: insets) { width in
                VStack(alignment: .leading, spacing: 0) {
                    header(entries)
                        .headerRow(insets)
                        .padding(.top, insets.top + 10)
                    if entries.isEmpty {
                        empty
                    } else {
                        list(entries, width: width)
                    }
                }
            }
        }
        .ignoresSafeArea()
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
            if value.startLocation.x < insets.leading + 30 && value.translation.width > 80
                && abs(value.translation.height) < 60 {
                state.show(.home)
            }
        })
        .onAppear { state.downloadsFocus.update(entries.map(\.id)) }
        .onChange(of: entries.map(\.id)) { ids in state.downloadsFocus.update(ids) }
    }

    private func header(_ entries: [DownloadEntry]) -> some View {
        HStack(spacing: 12) {
            Button {
                Feedback.play(.back)
                state.show(.home)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.backward")
                    Text("Home")
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.primary.opacity(0.85))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(.ultraThinMaterial, in: Capsule())
            }
            .buttonStyle(.plain)
            Text("Downloads")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Palette.primary)
            Spacer(minLength: 8)
            if let summary = downloadSummary(library: state.library, service: service), !summary.paused {
                Text(summaryText(summary))
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(Palette.secondary)
            }
        }
    }

    private func summaryText(_ summary: DownloadSummary) -> String {
        let games = summary.count == 1 ? "1 game" : "\(summary.count) games"
        guard let fraction = summary.fraction else { return "Downloading \(games)" }
        return "Downloading \(games) · \(Int((fraction * 100).rounded(.down)))% · Keep MetalDeck on screen"
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Palette.secondary)
            Text("No downloads")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Palette.primary)
            Text("Games you install show here, with their speed and the time left.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, max(insets.bottom, 12) + 40)
    }

    private func list(_ entries: [DownloadEntry], width: CGFloat) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            if index == 0 || group(entries[index - 1]) != group(entry) {
                                Text(group(entry))
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Palette.secondary)
                                    .padding(.top, index == 0 ? 4 : 14)
                                    .padding(.leading, 4)
                            }
                            DownloadRow(entry: entry, rate: service.rate(of: entry.id, at: now),
                                        focused: pad.connected && state.downloadsFocus.id == entry.id,
                                        canAct: entry.canAct(service), pad: pad,
                                        open: {
                                            Feedback.play(.select)
                                            state.page = entry.id
                                        },
                                        act: { state.actions?.downloadAction(entry.id) })
                                .id(entry.id)
                        }
                    }
                    .frame(width: width, alignment: .leading)
                    .padding(.top, 16)
                    .padding(.bottom, max(insets.bottom, 16) + 56)
                }
                .frame(width: width)
                .onAppear { follow(with: proxy, animated: false) }
                .onChange(of: pad.connected) { _ in follow(with: proxy, animated: false) }
                .onChange(of: state.downloadsFocus.id) { _ in follow(with: proxy, animated: true) }
                // A finished or resumed download changes group and keeps the focus: the list follows it.
                .onChange(of: entries.firstIndex(where: { $0.id == state.downloadsFocus.id })) { _ in
                    follow(with: proxy, animated: true)
                }
            }
        }
    }

    // With a controller the focused row stays on screen; without one the list stays where the finger left it.
    private func follow(with proxy: ScrollViewProxy, animated: Bool) {
        guard pad.connected, let id = state.downloadsFocus.id else { return }
        if animated {
            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
        } else {
            proxy.scrollTo(id, anchor: .center)
        }
    }

    private func group(_ entry: DownloadEntry) -> String {
        switch entry.status {
        case .active: return "Downloading"
        case .paused: return "Paused"
        case .installed: return "Installed"
        }
    }
}

private struct DownloadRow: View {
    let entry: DownloadEntry
    let rate: Double?
    let focused: Bool
    let canAct: Bool
    @ObservedObject var pad: PadInput
    let open: () -> Void
    let act: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            ArtView(url: entry.game.art.cover, game: entry.game, side: 96)
                .frame(width: 56, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(entry.game.name)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Palette.primary)
                        .lineLimit(1)
                    Text(phase)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(phaseColor)
                }
                if let fraction {
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.1))
                        GeometryReader { geometry in
                            Capsule()
                                .fill(isPaused ? Palette.secondary : Palette.accent)
                                .frame(width: geometry.size.width * CGFloat(fraction))
                        }
                    }
                    .frame(height: 5)
                    .frame(maxWidth: 420)
                } else if case .active = entry.status {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(Palette.accent)
                        .frame(maxWidth: 420)
                }
                Text(detail)
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            Button {
                act()
            } label: {
                HStack(spacing: 6) {
                    if pad.connected, let glyph = pad.glyphs[.x] { Image(systemName: glyph) }
                    Image(systemName: entry.action.symbol)
                    Text(entry.action.title)
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(canAct ? Palette.primary : Palette.secondary)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(Color.white.opacity(canAct ? 0.12 : 0.05), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canAct)
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(focused ? Palette.accent.opacity(0.22) : Color.white.opacity(0.04))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(focused ? 0.3 : 0.05), lineWidth: focused ? 1.5 : 1)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .animation(.easeOut(duration: 0.15), value: focused)
    }

    private var isPaused: Bool {
        if case .paused = entry.status { return true }
        return false
    }

    private var fraction: Double? {
        entry.progress.map { min(max(Double($0.done) / Double($0.total), 0), 1) }
    }

    private var phase: String {
        switch entry.status {
        case .active(let download):
            switch download.phase {
            case "preparing": return "Preparing"
            case "shared": return "Shared files"
            case "registering": return "Finishing"
            default: return "Downloading"
            }
        case .paused: return "Paused"
        case .installed: return "Installed"
        }
    }

    private var phaseColor: Color {
        switch entry.status {
        case .active: return Palette.accent
        case .paused: return Palette.waiting
        case .installed: return Palette.ready
        }
    }

    private var detail: String {
        switch entry.status {
        case .active(let download):
            guard download.total > 0, download.phase != "preparing" else { return "Connecting to Steam's servers" }
            if download.phase == "registering" { return "Adding the game to the library" }
            var parts = ["\(formatSize(bytes: min(download.done, download.total))) of \(formatSize(bytes: download.total))"]
            if let rate {
                parts.append(formatRate(bytesPerSecond: rate))
                if let left = remainingSeconds(done: download.done, total: download.total, bytesPerSecond: rate) {
                    parts.append(formatRemaining(seconds: left))
                }
            }
            return parts.joined(separator: " · ")
        case .paused:
            guard let progress = entry.progress else { return "Partly downloaded" }
            return "\(formatSize(bytes: min(progress.done, progress.total))) of \(formatSize(bytes: progress.total))"
        case .installed:
            if case .installed(_, let bytes) = entry.game.install, bytes > 0 { return formatSize(bytes: bytes) }
            return "Ready to play"
        }
    }
}
