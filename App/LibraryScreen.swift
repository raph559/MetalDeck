import SwiftUI

// Every game, from the column's tabs, sorted, filtered and searched; the controller moves over the column and the
// grid, and types with its own keyboard.
struct LibraryScreen: View {
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    let insets: EdgeInsets
    @FocusState private var searchFocused: Bool
    // Top of the iOS keyboard, in screen points, while it shows.
    @State private var systemKeyboardTop: CGFloat?
    @State private var freeSpace: Int64?

    private static let keyHeight: CGFloat = 32
    private static let keySpacing: CGFloat = 5
    // In the mockup's pixels: where the scrolled games are cut under the header, and where the first row stands.
    private static let shelfTop: CGFloat = 150
    private static let firstRow: CGFloat = 222

    private var keyboardHeight: CGFloat {
        CGFloat(PadKeyboard.rows.count) * Self.keyHeight + CGFloat(PadKeyboard.rows.count - 1) * Self.keySpacing + 20
            + max(insets.bottom, 10)
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let m = LibraryLayout(size: size, insets: insets)
            let systemKeyboard = systemKeyboardTop.map { max(0, geometry.frame(in: .global).maxY - $0) } ?? 0
            let keyboardTaken = state.keyboardOpen ? keyboardHeight : systemKeyboard
            // With a keyboard up the covers shrink, so a row with its names stays above it.
            let fit = keyboardTaken > 0
                ? min(max((size.height - keyboardTaken - m(Self.firstRow + 70)) / m(LibraryLayout.cover.height), 0.45), 1)
                : 1
            ZStack(alignment: .topLeading) {
                LibraryBackground()
                games(m, width: size.width - m.sidebarWidth, height: size.height - m(Self.shelfTop), fit: fit,
                      keyboardTaken: keyboardTaken)
                    .place(x: m.sidebarWidth, y: m(Self.shelfTop), width: size.width - m.sidebarWidth,
                           height: size.height - m(Self.shelfTop), alignment: .topLeading)
                header(m, screen: size)
                sidebar(m)
                if pad.connected && keyboardTaken == 0 {
                    LibraryHints(layout: m, glyphs: pad.glyphs, hints: hints)
                        .offset(x: m.sidebarWidth, y: size.height - m(LibraryLayout.hintBar))
                        .allowsHitTesting(false)
                }
                if state.keyboardOpen {
                    keyboard
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .animation(.spring(response: 0.35, dampingFraction: 0.9), value: state.keyboardOpen)
            .onAppear { focusFieldIfWanted() }
        }
        .ignoresSafeArea()
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
            if value.startLocation.x < insets.leading + 30 && value.translation.width > 80
                && abs(value.translation.height) < 60 {
                state.closeLibrary()
            }
        })
        .task(id: [installedBytes(state.library), Int64(service.downloads.count)]) {
            freeSpace = await Self.deviceFreeSpace()
        }
        .task(id: service.storeState.account) {
            await state.readCollections(signedIn: service.storeState.isSignedIn)
        }
        .onChange(of: state.wantsSearchField) { _ in focusFieldIfWanted() }
        .onChange(of: state.keyboardOpen) { open in if open { searchFocused = false } }
        .onChange(of: searchFocused) { focused in
            if focused {
                state.keyboardOpen = false
                state.sidebarFocus = nil
            }
        }
        .onChange(of: state.page) { page in if page != nil { searchFocused = false } }
        .onChange(of: state.prompt?.id) { prompt in if prompt != nil { searchFocused = false } }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            systemKeyboardTop = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)?.minY
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            systemKeyboardTop = nil
        }
    }

    private func focusFieldIfWanted() {
        guard state.wantsSearchField else { return }
        state.wantsSearchField = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { searchFocused = true }
    }

    // The space left for apps the user installs, as the install question counts it.
    private static func deviceFreeSpace() async -> Int64? {
        let folder: URL = MetalSessionController.engine.supportDirectory()
        return await Task.detached(priority: .utility) { () -> Int64? in
            let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            return values?.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? $0 : nil }
        }.value
    }

    private func sidebar(_ m: LibraryLayout) -> some View {
        let library = state.library
        return LibrarySidebar(layout: m,
                              selected: state.sidebarFocus ?? .tab(state.libraryTab),
                              counts: [.all: library.all.count, .installed: library.installed.count,
                                       .runsHere: library.all.lazy.filter(\.canRunHere).count],
                              storage: LibraryStorage(games: installedBytes(library), free: freeSpace),
                              installed: library.installed.count,
                              home: { state.closeLibrary() },
                              choose: { state.chooseSidebar($0) })
    }

    private func header(_ m: LibraryLayout, screen: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            Text(state.libraryTab == .collections ? state.extras.opened?.name ?? "Library" : "Library")
                .font(.system(size: m(73), weight: .bold))
                .tracking(m.closing(73, by: 0.01))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .place(x: m(776) + m.shift, y: m(55), width: m(375), height: m(89), alignment: .leading)
            HStack(spacing: m(49)) {
                searchField(m)
                sortPill(m)
                StatusCapsule(service: service, padConnected: pad.connected,
                              layout: HomeLayout(size: screen, insets: insets),
                              quick: { state.actions?.openQuick() }, openSignIn: { state.cover = .signIn },
                              style: .library)
            }
            .place(x: m(1179) + m.shift, y: m(55), width: max(screen.width - m(1179 + 121) - m.shift, 0),
                   height: m(89), alignment: .trailing)
        }
        .frame(width: screen.width, height: m(144), alignment: .topLeading)
    }

    private func searchField(_ m: LibraryLayout) -> some View {
        let grey = Color(hex: 0x9099aa)
        return HStack(spacing: 0) {
            Image(systemName: "magnifyingglass")
                .resizable()
                .scaledToFit()
                .frame(width: m(40), height: m(40))
                .foregroundStyle(grey)
                .padding(.leading, m(38))
                .padding(.trailing, m(25))
            TextField("", text: $state.query,
                      prompt: Text("Search games…").tracking(m.closing(40, by: 0.035)).foregroundColor(grey))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)
                .foregroundStyle(.white)
            if !state.query.isEmpty {
                Button {
                    Feedback.play(.select)
                    state.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(grey)
                        .padding(.horizontal, m(30))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear the search")
            }
        }
        .font(.system(size: m(40)))
        .frame(maxWidth: .infinity)
        .frame(height: m(89))
        .background(Glass(shape: Capsule(), rim: m.line(3), fill: 0.065))
        .overlay {
            Capsule().strokeBorder(Palette.glow.opacity(state.keyboardOpen || searchFocused ? 0.85 : 0),
                                   lineWidth: m.line(4))
        }
        .contentShape(Capsule())
        .onTapGesture { searchFocused = true }
    }

    // The order in use; it opens Filter's panel, and a dot says when the filter hides games.
    private func sortPill(_ m: LibraryLayout) -> some View {
        Button {
            Feedback.play(.select)
            state.askFilter()
        } label: {
            HStack(spacing: m(20)) {
                Image(systemName: "arrow.up.arrow.down")
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.semibold)
                    .frame(width: m(43), height: m(40))
                Text(state.librarySort.title)
                    .font(.system(size: m(40), weight: .semibold))
                    .tracking(m.closing(40))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, m(38))
            .frame(height: m(87))
            .background(Glass(shape: Capsule(), rim: m.line(3), fill: 0.09))
            .overlay(alignment: .topTrailing) {
                if state.extras.controllerOnly {
                    Circle().fill(Palette.glow).frame(width: m(24), height: m(24))
                }
            }
            .contentShape(Rectangle().inset(by: -8))
        }
        .buttonStyle(PressStyle())
        .fixedSize()
        .accessibilityLabel("Sort and filter")
    }

    private var hints: [(PadButton, String)] {
        if state.sidebarFocus != nil { return [(.a, "Select"), (.b, "Back")] }
        var hints: [(PadButton, String)] = [(.a, "Select"), (.b, "Back"), (.x, "Filter"), (.y, "Search")]
        if state.shelfGame != nil { hints.append((.menu, "Options")) }
        return hints
    }

    @ViewBuilder
    private func games(_ m: LibraryLayout, width: CGFloat, height: CGFloat, fit: CGFloat,
                       keyboardTaken: CGFloat) -> some View {
        let area = ShelfArea(layout: m, width: width, height: height, fit: fit, keyboardTaken: keyboardTaken)
        let focused = state.sidebarFocus == nil && !state.keyboardOpen
        if state.extras.listsCollections(state.libraryTab) {
            let listed = state.extras.shownCollections(query: state.query)
            if listed.isEmpty {
                emptyText(m)
            } else {
                shelf(listed, in: area) { index, collection in
                    CollectionCell(collection: collection, games: collectionGames(state.library, collection),
                                   selected: focused && index == state.grid.index, layout: m, fit: fit)
                        .zIndex(focused && index == state.grid.index ? 1 : 0)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            Feedback.play(.select)
                            state.sidebarFocus = nil
                            state.openShelf(index)
                        }
                }
            }
        } else if state.shelf.isEmpty {
            emptyText(m)
        } else {
            shelf(state.shelf, in: area) { index, game in
                let selected = focused && index == state.grid.index
                LibraryCell(game: game, download: service.downloads[game.id], selected: selected,
                            play: selected && game.canRunHere ? homePlay(game, service: service) : nil,
                            layout: m, fit: fit) { state.playFromLibrary(game, service: service) }
                    .zIndex(selected ? 1 : 0)
                    .contentShape(Rectangle())
                    .onTapGesture { tap(index) }
                    .onLongPressGesture {
                        Feedback.play(.select)
                        state.sidebarFocus = nil
                        state.grid.focus(index)
                        state.askOptions(game, service: service)
                    }
            }
        }
    }

    // A first tap picks a cover; a tap on the picked one opens its page.
    private func tap(_ index: Int) {
        searchFocused = false
        if state.sidebarFocus == nil && !state.keyboardOpen && state.grid.index == index {
            Feedback.play(.select)
            state.openShelf(index)
        } else {
            Feedback.play(.move)
            state.keyboardOpen = false
            state.sidebarFocus = nil
            state.grid.focus(index)
        }
    }

    private struct ShelfArea {
        let layout: LibraryLayout
        let width: CGFloat
        let height: CGFloat
        let fit: CGFloat
        let keyboardTaken: CGFloat
    }

    // The grid of covers or collections; the controller's row is brought to where the first one stands.
    private func shelf<Item: Identifiable, Cell: View>(_ items: [Item], in area: ShelfArea,
                                                       @ViewBuilder cell: @escaping (Int, Item) -> Cell) -> some View {
        let m = area.layout
        let coverWidth = m(LibraryLayout.cover.width) * area.fit
        let pitch = m(LibraryLayout.pitch.width) * area.fit
        let leading = m(776 - LibraryLayout.sidebar)
        let columns = max(1, Int((area.width - leading - m(68) + pitch - coverWidth) / pitch))
        // A cover, the gap to its name and the name's line.
        let cellHeight = m(LibraryLayout.cover.height + 19) * area.fit + max(m(39) * area.fit, 9) * 1.2
        let rowSpacing = max(m(LibraryLayout.pitch.height) * area.fit - cellHeight, 6)
        let top = m(Self.firstRow - Self.shelfTop)
        let bottom = area.keyboardTaken > 0 ? area.keyboardTaken + 12 : m(LibraryLayout.hintBar + 40)
        return ScrollViewReader { proxy in
            let bringRow = { (animation: Animation?) in
                let start = state.grid.index / columns * columns
                guard pad.connected, items.indices.contains(start) else { return }
                // A later row stands a little higher, so no sliver of the names above it shows under the header.
                let wanted = start == 0 ? top : max(min(top, rowSpacing - 2), 0)
                let anchor = UnitPoint(x: 0.5, y: min(max(wanted / max(area.height - cellHeight, 1), 0), 1))
                withAnimation(animation) { proxy.scrollTo(items[start].id, anchor: anchor) }
            }
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(coverWidth), spacing: pitch - coverWidth,
                                                             alignment: .top), count: columns),
                          alignment: .leading, spacing: rowSpacing) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        cell(index, item).id(item.id)
                    }
                }
                .padding(.leading, leading)
                .padding(.top, top)
                .padding(.bottom, bottom)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear {
                state.setGridColumns(columns)
                if state.grid.index >= columns { bringRow(nil) }
            }
            .onChange(of: columns) { state.setGridColumns($0) }
            .onChange(of: state.grid.index / columns) { _ in bringRow(state.focusAnimation) }
        }
        // Another tab or collection starts from its top.
        .id("\(state.libraryTab) \(state.extras.openCollection ?? "")")
    }

    private func emptyText(_ m: LibraryLayout) -> some View {
        Text(libraryEmptyText(state.libraryTab, extras: state.extras, query: state.query,
                              signedIn: service.storeState.isSignedIn))
            .font(.system(size: m(42)))
            .foregroundStyle(Color(hex: 0x9aa3b5))
            .padding(.leading, m(776 - LibraryLayout.sidebar))
            .padding(.top, m(Self.firstRow - Self.shelfTop))
            .padding(.trailing, m(68))
    }

    private var keyboard: some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(spacing: Self.keySpacing) {
                ForEach(PadKeyboard.rows.indices, id: \.self) { row in
                    HStack(spacing: Self.keySpacing) {
                        ForEach(PadKeyboard.rows[row].indices, id: \.self) { slot in
                            let item = PadKeyboard.rows[row][slot]
                            KeyCap(key: item.key, width: 42 * CGFloat(item.width) + Self.keySpacing * CGFloat(item.width - 1),
                                   height: Self.keyHeight, focused: state.keyboard.isFocused(row: row, slot: slot))
                                .onTapGesture { state.type(item.key) }
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                let hints: [(PadButton, String)] = [(.a, "Type"), (.x, "Delete"), (.y, "Space"), (.b, "Done")]
                ForEach(hints.indices, id: \.self) { index in
                    let (button, label) = hints[index]
                    HStack(spacing: 6) {
                        Image(systemName: pad.glyphs[button] ?? "circle").font(.system(size: 17))
                        Text(label)
                    }
                }
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Palette.primary.opacity(0.85))
        }
        .padding(10)
        .padding(.horizontal, 6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.bottom, max(insets.bottom, 10))
    }
}

private struct KeyCap: View {
    let key: KeyboardKey
    let width: CGFloat
    let height: CGFloat
    let focused: Bool

    var body: some View {
        Group {
            switch key {
            case .character(let character): Text(String(character).uppercased())
            case .space: Image(systemName: "space")
            case .delete: Image(systemName: "delete.left")
            }
        }
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(focused ? .white : Palette.primary)
        .frame(width: width, height: height)
        .background(focused ? Palette.accent : Color.white.opacity(0.1),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .scaleEffect(focused ? 1.06 : 1)
        .animation(.easeOut(duration: 0.12), value: focused)
    }
}
