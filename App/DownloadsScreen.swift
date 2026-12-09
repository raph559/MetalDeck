import SwiftUI

// A cancelled download leaves the list at once; its files go behind it.
@MainActor
func downloadEntries(library: Library, service: SteamService) -> [DownloadEntry] {
    downloadEntries(games: withSteamRuntime(library.games), downloads: service.downloads, order: service.downloadOrder,
                    completed: service.completed, updates: service.updateRuns, queued: service.updateQueue)
        .filter { !service.cancelling.contains($0.id) }
}

@MainActor
func downloadSummary(library: Library, service: SteamService) -> DownloadSummary? {
    downloadSummary(downloadEntries(library: library, service: service))
}

extension DownloadEntry {
    // Play waits for the library to read the finished install: until then the game's page would install it again.
    @MainActor
    func canAct(_ service: SteamService) -> Bool {
        switch status {
        case .active: return true
        case .paused: return service.canInstall && game.canRunHere && !service.uninstalling.contains(game.id)
        case .installed:
            return service.canPlay && game.canRunHere && game.isInstalled && !service.uninstalling.contains(game.id)
        }
    }

    var fraction: Double? {
        progress.map { min(max(Double($0.done) / Double($0.total), 0), 1) }
    }
}

// Downloads in the language of Settings: the shared column with the kinds of download and the games' storage, the
// running download large with its game's art, and the others in cards. The controller moves over the column and the
// list; a frame of light glides to the entry it is on.
struct DownloadsScreen: View {
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    let insets: EdgeInsets
    // The parts come in one after the other once the screen is up.
    @State private var entered = false
    @State private var spaceReading: SpaceReading?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var rowLight

    // In Settings' mockup pixels: where the list is cut as it scrolls under the title, and the first header's top.
    private static let listTop: CGFloat = 112
    private static let firstHeader: CGFloat = 149.3

    var body: some View {
        let entries = downloadEntries(library: state.library, service: service)
        let place = state.downloadsPlace
        let shown = downloadSections(entries, place.filter).flatMap(\.entries)
        GeometryReader { geometry in
            let s = SettingsLayout(size: geometry.size, insets: insets)
            ZStack(alignment: .topLeading) {
                LibraryBackground()
                list(s, place: place, entries: entries)
                    .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: s(74)), delay: 0.08,
                                       calm: reduceMotion))
                header(s)
                    .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: -s(27)), delay: 0.04,
                                       calm: reduceMotion))
                column(s, place: place, entries: entries)
                    .modifier(Entrance(shown: entered, offset: CGSize(width: -s(100), height: 0), delay: 0,
                                       calm: reduceMotion))
                if pad.connected {
                    PadHints(glyphs: pad.glyphs, hints: hints(place, shown: shown), unit: s.scale)
                        .padding(.trailing, max(edgeRowMargin(insets.trailing), s(28)))
                        .padding(.bottom, max(insets.bottom, s(28)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .allowsHitTesting(false)
                        .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: s(60)), delay: 0.12,
                                           calm: reduceMotion))
                        .transition(.opacity)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .animation(.easeInOut(duration: 0.25), value: pad.connected)
            .onAppear { DispatchQueue.main.async { entered = true } }
        }
        .ignoresSafeArea()
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
            if value.startLocation.x < insets.leading + 30 && value.translation.width > 80
                && abs(value.translation.height) < 60 {
                state.show(.home)
            }
        })
        .task {
            await readSpaceEvery(5, games: { gamesBytes(state.library, downloads: service.downloads) }) {
                spaceReading = $0
            }
        }
        .onAppear { follow(shown) }
        .onChange(of: shown.map(\.id)) { _ in follow(shown) }
    }

    // The focus stays on its entry, or on the one now at its place, and leaves an empty list for the column.
    private func follow(_ shown: [DownloadEntry]) {
        state.downloadsFocus.update(shown.map(\.id))
        state.downloadsPlace.fit(count: shown.count)
    }

    private func column(_ s: SettingsLayout, place: DownloadsPlace, entries: [DownloadEntry]) -> some View {
        let m = s.column
        let places = DownloadsFilter.allCases.map { filter in
            ColumnPlace(title: filter.title, symbol: filter.symbol, count: downloadCount(entries, filter))
        }
        return SideColumn(layout: m, back: "Home", places: places, selected: place.filter.rawValue,
                          focused: pad.connected && place.inColumn,
                          home: { state.show(.home) },
                          choose: { index in
                              if let filter = DownloadsFilter(rawValue: index) { state.downloadsPlace.show(filter) }
                          }) {
            StorageFoot(layout: m,
                        storage: gamesStorage(games: gamesBytes(state.library, downloads: service.downloads),
                                              reading: spaceReading),
                        installed: state.library.installed.count)
        }
    }

    private func header(_ s: SettingsLayout) -> some View {
        let m = s.column
        return ZStack(alignment: .topLeading) {
            Text("Downloads")
                .font(.system(size: m(73), weight: .bold))
                .tracking(m.closing(73, by: 0.01))
                .foregroundStyle(.white)
                .lineLimit(1)
                .place(x: s(588) + s.shift, y: m(55), width: s(600), height: m(89), alignment: .leading)
            StatusCapsule(service: service, padConnected: pad.connected, layout: HomeLayout(size: s.size, insets: insets),
                          quick: { state.actions?.openQuick() }, openSignIn: { state.cover = .signIn }, style: .library)
                .place(x: 0, y: m(55), width: s.size.width - s(84), height: m(89), alignment: .trailing)
        }
        .frame(width: s.size.width, height: m(144), alignment: .topLeading)
    }

    // The filter's downloads. Another filter comes in from the side of the column it lies on.
    private func list(_ s: SettingsLayout, place: DownloadsPlace, entries: [DownloadEntry]) -> some View {
        let left = s.column.sidebarWidth
        let top = s(Self.listTop)
        let width = max(s.size.width - left, 0), height = max(s.size.height - top, 0)
        return ZStack(alignment: .topLeading) {
            filtered(s, place: place, entries: entries, width: width)
                .frame(width: width, height: height, alignment: .topLeading)
                .id(place.filter)
                .transition(filterTransition(s, move: place.move))
        }
        .place(x: left, y: top, width: width, height: height, alignment: .topLeading)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.9),
                   value: place.filter)
    }

    private func filterTransition(_ s: SettingsLayout, move: ShelfMove) -> AnyTransition {
        let removal = AnyTransition.opacity.animation(.easeOut(duration: 0.14))
        guard !reduceMotion else { return .asymmetric(insertion: .opacity, removal: removal) }
        let insertion: AnyTransition = move == .up ? .offset(y: -s(60)) : .offset(y: s(60))
        return .asymmetric(insertion: insertion.combined(with: .opacity), removal: removal)
    }

    @ViewBuilder
    private func filtered(_ s: SettingsLayout, place: DownloadsPlace, entries: [DownloadEntry],
                          width: CGFloat) -> some View {
        let sections = downloadSections(entries, place.filter)
        if sections.isEmpty {
            empty(s, filter: place.filter)
                .transition(.opacity)
        } else {
            // Speeds and times left move on each second.
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                sectionsView(s, sections: sections, place: place, width: width,
                             now: ProcessInfo.processInfo.systemUptime)
            }
            .transition(.opacity)
        }
    }

    private func sectionsView(_ s: SettingsLayout, sections: [(group: DownloadGroup, entries: [DownloadEntry])],
                              place: DownloadsPlace, width: CGFloat, now: TimeInterval) -> some View {
        let shown = sections.flatMap(\.entries)
        let focusedID = pad.connected && !place.inColumn ? state.downloadsFocus.id : nil
        let leading = s(587) + s.shift - s.column.sidebarWidth
        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: s(48.3)) {
                    ForEach(sections, id: \.group) { section in
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(section.group.title.uppercased())
                                    .sectionTitle(s)
                                Spacer(minLength: s(20))
                                if section.group == .downloading {
                                    Text("Keep MetalDeck on screen")
                                        .font(.system(size: s(26)))
                                        .tracking(s.closing(26))
                                        .foregroundStyle(Color(hex: 0x8f97a7))
                                }
                            }
                            .padding(.leading, s(1))
                            .padding(.bottom, s(15.6))
                            entriesView(s, section: section, focusedID: focusedID, now: now)
                        }
                        .id("section \(section.group.title)")
                    }
                }
                .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86), value: focusedID)
                .animation(.easeInOut(duration: 0.3), value: shown.map(\.id))
                .padding(.leading, leading)
                .padding(.trailing, s(136))
                .padding(.top, s(Self.firstHeader - Self.listTop))
                .padding(.bottom, s(150) + insets.bottom)
                .frame(width: width, alignment: .leading)
            }
            .onChange(of: focusedID) { id in
                guard let id else { return }
                // The first entry of a section brings its header into view with it.
                let first = sections.first { $0.entries.first?.id == id }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                    proxy.scrollTo(first.map { "section \($0.group.title)" } ?? AnyHashable(id), anchor: nil)
                }
            }
        }
    }

    // The running download that started first stands large; the others, and the other kinds, sit in a card.
    @ViewBuilder
    private func entriesView(_ s: SettingsLayout, section: (group: DownloadGroup, entries: [DownloadEntry]),
                             focusedID: UInt32?, now: TimeInterval) -> some View {
        let large = section.group == .downloading ? section.entries.first : nil
        let rest = large == nil ? section.entries : Array(section.entries.dropFirst())
        VStack(alignment: .leading, spacing: s(24)) {
            if let large {
                DownloadHero(entry: large, lines: downloadLines(large, rate: service.rate(of: large.id, at: now)),
                             limit: service.downloadLimit, canAct: large.canAct(service),
                             focused: focusedID == large.id, layout: s, light: rowLight, act: { act(large) },
                             cancel: large.cancellable ? { askCancel(large) } : nil, open: { open(large) },
                             options: { options(large) }, setLimit: askLimit)
                    .id(large.id)
                    .transition(.opacity)
            }
            if !rest.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(rest.enumerated()), id: \.element.id) { index, entry in
                        DownloadRow(entry: entry, lines: downloadLines(entry, rate: service.rate(of: entry.id, at: now)),
                                    canAct: entry.canAct(service), focused: focusedID == entry.id, layout: s,
                                    light: rowLight, act: { act(entry) },
                                    cancel: entry.cancellable ? { askCancel(entry) } : nil, open: { open(entry) },
                                    options: { options(entry) })
                            .id(entry.id)
                            .transition(reduceMotion ? .opacity : .settingRow)
                        if index < rest.count - 1 {
                            Rectangle()
                                .fill(Color.white.opacity(0.08))
                                .frame(height: s.line(2))
                                .padding(.horizontal, s(32))
                        }
                    }
                }
                .cardBackground(s)
            }
        }
    }

    private func empty(_ s: SettingsLayout, filter: DownloadsFilter) -> some View {
        let (title, line): (String, String) = {
            switch filter {
            case .all: return ("No downloads", "Games you install show here, with their speed and the time left.")
            case .downloading: return ("Nothing downloading", "Install a game from the Library or from its page.")
            case .paused: return ("Nothing paused", "A download you pause waits here, ready to go on.")
            case .installed: return ("Nothing completed yet", "Games installed since MetalDeck opened show here.")
            }
        }()
        return VStack(spacing: s(22)) {
            Image(systemName: filter.symbol)
                .resizable()
                .scaledToFit()
                .frame(width: s(84), height: s(84))
                .foregroundStyle(Color(hex: 0x40a6f3))
            Text(title)
                .font(.system(size: s(40), weight: .bold))
                .tracking(s.closing(40, by: 0.015))
                .foregroundStyle(.white)
            Text(line)
                .font(.system(size: s(28)))
                .tracking(s.closing(28))
                .foregroundStyle(Color(hex: 0xacb5c2))
                .multilineTextAlignment(.center)
            if filter == .all {
                Button {
                    Feedback.play(.select)
                    state.openLibrary()
                } label: {
                    ValuePill(layout: s, leading: 30, trailing: 30, spacing: 14) {
                        Image(systemName: "square.grid.2x2")
                        Text("Open the Library")
                    }
                }
                .buttonStyle(PressStyle())
                .padding(.top, s(8))
            }
        }
        .padding(.horizontal, s(60))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, s(150))
    }

    private func hints(_ place: DownloadsPlace, shown: [DownloadEntry]) -> [PadHint] {
        let filter = PadHint(buttons: [.leftShoulder, .rightShoulder], label: "Filter")
        let back = PadHint(buttons: [.b], label: "Back")
        guard !place.inColumn, let entry = shown.first(where: { $0.id == state.downloadsFocus.id }) else {
            if downloadEntries(library: state.library, service: service).isEmpty {
                return [PadHint(buttons: [.a], label: "Library"), back, filter]
            }
            return (shown.isEmpty ? [] : [PadHint(buttons: [.a], label: "Select")]) + [back, filter]
        }
        var hints: [PadHint] = entry.hasPage ? [PadHint(buttons: [.a], label: "Details")] : []
        if entry.canAct(service) { hints.append(PadHint(buttons: [.x], label: entry.action.title)) }
        if entry.cancellable { hints.append(PadHint(buttons: [.y], label: "Cancel")) }
        return hints + [PadHint(buttons: [.menu], label: "Options"), back, filter]
    }

    // A tap opens the game's page as A does; Steam's runtime has none.
    private func open(_ entry: DownloadEntry) {
        guard entry.hasPage else { return }
        Feedback.play(.select)
        state.page = entry.id
    }

    private func act(_ entry: DownloadEntry) {
        state.actions?.downloadAction(entry.id)
    }

    private func askCancel(_ entry: DownloadEntry) {
        Feedback.play(.select)
        state.askCancelDownload(entry, service: service)
    }

    private func askLimit() {
        Feedback.play(.select)
        state.askDownloadLimit(service: service)
    }

    private func options(_ entry: DownloadEntry) {
        Feedback.play(.select)
        state.askDownloadOptions(entry, service: service)
    }
}

// The running download: its game's art across the card, its name or logo, its bar, how far and how fast it goes, and
// the speed limit downloads share.
private struct DownloadHero: View {
    let entry: DownloadEntry
    let lines: DownloadLines
    let limit: UInt64
    let canAct: Bool
    let focused: Bool
    let layout: SettingsLayout
    let light: Namespace.ID
    let act: () -> Void
    let cancel: (() -> Void)?
    let open: () -> Void
    let options: () -> Void
    let setLimit: () -> Void

    var body: some View {
        let s = layout
        let game = entry.game
        let shape = RoundedRectangle(cornerRadius: s(26), style: .continuous)
        ZStack(alignment: .bottomLeading) {
            ArtView(url: game.art.hero ?? game.art.heroBlur ?? game.art.cover, game: game, side: s(1280))
            LinearGradient(colors: [Color(hex: 0x0a111f, opacity: 0.94), Color(hex: 0x0a111f, opacity: 0.6),
                                    Color(hex: 0x0a111f, opacity: 0.15)], startPoint: .leading, endPoint: .trailing)
            LinearGradient(colors: [.clear, Color(hex: 0x0a111f, opacity: 0.75)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: s(16)) {
                Text(lines.state.uppercased())
                    .font(.system(size: s(24), weight: .semibold))
                    .tracking(s(1.4))
                    .foregroundStyle(Color(hex: 0x8fe2f6))
                    .contentTransition(.opacity)
                if let logo = game.art.logo {
                    ArtView(url: logo, game: game, side: s(560), fit: true, placeholder: false)
                        .frame(maxWidth: s(520), maxHeight: s(100), alignment: .leading)
                        .accessibilityLabel(game.name)
                } else {
                    Text(game.name)
                        .font(.system(size: s(49), weight: .bold))
                        .tracking(s.closing(49, by: 0.015))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                ProgressLine(fraction: entry.fraction, paused: false, height: s(14))
                    .padding(.top, s(6))
                HStack(spacing: s(20)) {
                    Text(lines.done)
                        .foregroundStyle(.white)
                    Spacer(minLength: s(20))
                    Text(lines.pace)
                        .foregroundStyle(Color(hex: 0xacb5c2))
                    LimitChip(limit: limit, layout: s, choose: setLimit)
                }
                .font(.system(size: s(29), weight: .medium).monospacedDigit())
                .tracking(s.closing(29))
                .lineLimit(1)
            }
            .padding(s(40))
        }
        .frame(maxWidth: .infinity)
        .frame(height: s(340))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: s.line(2)))
        .overlay(alignment: .topTrailing) {
            pills.padding(s(32))
        }
        .background {
            if focused {
                RowLight(layout: s, corner: 33)
                    .padding(-s(7))
                    .matchedGeometryEffect(id: "row light", in: light)
                    .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onLongPressGesture(perform: options)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(focused ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, open)
        .accessibilityActions { pillActions }
    }

    private var pills: some View {
        DownloadPills(action: entry.action, canAct: canAct, layout: layout, act: act, cancel: cancel)
    }

    @ViewBuilder
    private var pillActions: some View {
        if canAct { Button(entry.action.title, action: act) }
        if let cancel { Button("Cancel download", action: cancel) }
        Button(speedLimitLine(limit), action: setLimit)
    }
}

// Another download: its cover, its name, how far it got and how fast it goes, and what X does to it.
private struct DownloadRow: View {
    let entry: DownloadEntry
    let lines: DownloadLines
    let canAct: Bool
    let focused: Bool
    let layout: SettingsLayout
    let light: Namespace.ID
    let act: () -> Void
    let cancel: (() -> Void)?
    let open: () -> Void
    let options: () -> Void

    var body: some View {
        let s = layout
        HStack(spacing: 0) {
            ArtView(url: entry.game.art.cover, game: entry.game, side: s(108))
                .frame(width: s(72), height: s(108))
                .clipShape(RoundedRectangle(cornerRadius: s(10), style: .continuous))
                .padding(.leading, s(32))
                .padding(.trailing, s(28))
            VStack(alignment: .leading, spacing: s(8)) {
                Text(entry.game.name)
                    .font(.system(size: s(32.5), weight: .semibold))
                    .tracking(s.closing(32.5))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text([lines.done, lines.pace].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: s(26)).monospacedDigit())
                    .tracking(s.closing(26))
                    .foregroundStyle(Color(hex: 0xacb5c2))
                    .lineLimit(1)
                if entry.group != .installed {
                    ProgressLine(fraction: entry.fraction, paused: entry.group == .paused, height: s(10))
                        .frame(maxWidth: s(560))
                        .padding(.top, s(6))
                }
            }
            Spacer(minLength: s(24))
            pills.padding(.trailing, s(32))
        }
        .padding(.vertical, s(21))
        .frame(minHeight: s(150))
        .background {
            if focused {
                RowLight(layout: s, corner: 19)
                    .padding(s(7))
                    .matchedGeometryEffect(id: "row light", in: light)
                    .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onLongPressGesture(perform: options)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(focused ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, open)
        .accessibilityActions { pillActions }
    }

    private var pills: some View {
        DownloadPills(action: entry.action, canAct: canAct, layout: layout, act: act, cancel: cancel)
    }

    @ViewBuilder
    private var pillActions: some View {
        if canAct { Button(entry.action.title, action: act) }
        if let cancel { Button("Cancel download", action: cancel) }
    }
}

// What X does and, on a game's download, Cancel: pills a finger can press too.
private struct DownloadPills: View {
    let action: (title: String, symbol: String)
    let canAct: Bool
    let layout: SettingsLayout
    let act: () -> Void
    let cancel: (() -> Void)?

    var body: some View {
        HStack(spacing: layout(16)) {
            ActionPill(title: action.title, symbol: action.symbol, enabled: canAct, layout: layout, act: act)
            if let cancel {
                ActionPill(title: "Cancel", symbol: "xmark", enabled: true, layout: layout, act: cancel)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: cancel == nil)
    }
}

private struct ActionPill: View {
    let title: String
    let symbol: String
    let enabled: Bool
    let layout: SettingsLayout
    let act: () -> Void

    var body: some View {
        let s = layout
        Button(action: act) {
            ValuePill(layout: s, leading: 26, trailing: 28, spacing: 14) {
                Image(systemName: symbol)
                    .resizable()
                    .scaledToFit()
                    .frame(width: s(22), height: s(22))
                Text(title)
                    .contentTransition(.opacity)
            }
            .opacity(enabled ? 1 : 0.45)
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .animation(.easeInOut(duration: 0.2), value: title)
        .accessibilityLabel(title)
    }
}

// The speed limit beside the speed, lit while one is set; a tap chooses another.
private struct LimitChip: View {
    let limit: UInt64
    let layout: SettingsLayout
    let choose: () -> Void

    var body: some View {
        let s = layout
        Button(action: choose) {
            HStack(spacing: s(10)) {
                Image(systemName: "speedometer")
                    .font(.system(size: s(24), weight: .semibold))
                Text(downloadLimitTitle(limit))
                    .font(.system(size: s(24), weight: .semibold).monospacedDigit())
                    .contentTransition(.opacity)
            }
            .foregroundStyle(limit > 0 ? Color(hex: 0x8fe2f6) : Color(hex: 0xacb5c2))
            .padding(.horizontal, s(18))
            .frame(height: s(46))
            .background(Capsule().fill(Color.white.opacity(limit > 0 ? 0.16 : 0.1)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: s.line(1.5)))
            .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .animation(.easeInOut(duration: 0.2), value: limit)
        .accessibilityLabel(speedLimitLine(limit))
    }
}

// A download's bar in the frame's colours, grey once paused; empty while the size is still unknown.
private struct ProgressLine: View {
    let fraction: Double?
    let paused: Bool
    let height: CGFloat

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14))
                if let fraction {
                    Capsule()
                        .fill(paused ? AnyShapeStyle(Color(hex: 0x8b94a6))
                                     : AnyShapeStyle(LinearGradient(colors: [Color(hex: 0x4ff0f8), Color(hex: 0x2f8cf0)],
                                                                    startPoint: .leading, endPoint: .trailing)))
                        .frame(width: max(geometry.size.width * CGFloat(fraction), height))
                }
            }
        }
        .frame(height: height)
        .animation(.easeOut(duration: 0.5), value: fraction)
        .animation(.easeInOut(duration: 0.3), value: paused)
    }
}
