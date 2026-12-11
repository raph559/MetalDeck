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
    @State private var spaceReading: SpaceReading?
    // The parts come in one after the other once the screen is up.
    @State private var entered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let keyHeight: CGFloat = 32
    private static let keySpacing: CGFloat = 5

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
            let room = size.height - keyboardTaken - m.shelfTop - m.firstRow - m(70)
            let fit = keyboardTaken > 0 ? min(max(room / m(LibraryLayout.cover.height), 0.45), 1) : 1
            let hintsShown = pad.connected && keyboardTaken == 0
            ZStack(alignment: .topLeading) {
                LibraryBackground()
                ZStack(alignment: .topLeading) {
                    let shelf = m.shelfFrame
                    games(m, width: shelf.width, height: shelf.height, fit: fit, keyboardTaken: keyboardTaken)
                        .place(shelf, alignment: .topLeading)
                        .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: m(110)), delay: 0.08,
                                           calm: reduceMotion))
                    header(m, screen: size)
                        .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: -m(40)), delay: 0.04,
                                           calm: reduceMotion))
                    sidebar(m)
                        .modifier(Entrance(shown: entered, offset: CGSize(width: -m(150), height: 0), delay: 0,
                                           calm: reduceMotion))
                    if hintsShown {
                        LibraryHints(layout: m, glyphs: pad.glyphs, hints: hints)
                            .offset(x: m.sidebarWidth, y: size.height - m(LibraryLayout.hintBar))
                            .allowsHitTesting(false)
                            .modifier(Entrance(shown: entered,
                                               offset: CGSize(width: 0, height: m(LibraryLayout.hintBar)),
                                               delay: 0.12, calm: reduceMotion))
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                // A game's page comes in over the library as the library steps back, and it comes forward again; the
                // background stays, so nothing of the home shows around it.
                .scaleEffect(state.page != nil && !reduceMotion ? 0.94 : 1)
                .animation(.easeInOut(duration: 0.35), value: state.page != nil)
                if state.keyboardOpen {
                    keyboard
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .animation(.easeInOut(duration: 0.25), value: hintsShown)
            .animation(.spring(response: 0.35, dampingFraction: 0.9), value: state.keyboardOpen)
            .onAppear {
                focusFieldIfWanted()
                DispatchQueue.main.async { entered = true }
            }
        }
        .ignoresSafeArea()
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
            if value.startLocation.x < insets.leading + 30 && value.translation.width > 80
                && abs(value.translation.height) < 60 {
                state.closeLibrary()
            }
        })
        .task {
            await readSpaceEvery(5, games: { gamesBytes(state.library, downloads: service.downloads) }) {
                spaceReading = $0
            }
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
        // The covers make room for the iOS keyboard as it rises, and take it back as it goes, at its pace.
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            let top = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)?.minY
            withAnimation(.easeOut(duration: Self.keyboardPace(note))) { systemKeyboardTop = top }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { note in
            withAnimation(.easeOut(duration: Self.keyboardPace(note))) { systemKeyboardTop = nil }
        }
    }

    private static func keyboardPace(_ note: Notification) -> Double {
        (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double).flatMap { $0 > 0 ? $0 : nil }
            ?? 0.25
    }

    private func focusFieldIfWanted() {
        guard state.wantsSearchField else { return }
        state.wantsSearchField = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { searchFocused = true }
    }

    private func sidebar(_ m: LibraryLayout) -> some View {
        let library = state.library
        return LibrarySidebar(layout: m,
                              selected: state.sidebarFocus ?? .tab(state.libraryTab),
                              focused: state.sidebarFocus != nil,
                              counts: [.all: library.all.count, .installed: library.installed.count,
                                       .runsHere: library.all.lazy.filter(\.canRunHere).count],
                              storage: gamesStorage(games: gamesBytes(library, downloads: service.downloads),
                                                    reading: spaceReading),
                              installed: library.installed.count,
                              home: { state.closeLibrary() },
                              choose: { state.chooseSidebar($0) })
    }

    // The title, then the search, the order and the status on one row; without the room for the search there, the
    // title shares its row with the status, and the search and the order take a second one. On one row the screen's
    // width says whether the status keeps the account's name (LibraryLayout.nameShown): a variant chosen by fit would
    // make the search field again and drop its keyboard.
    private func header(_ m: LibraryLayout, screen: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            if m.headerRows == 1 {
                headerTitle(m)
                    .place(m.titleFrame, alignment: .leading)
                HStack(spacing: m(49)) {
                    searchField(m)
                    sortPill(m)
                    status(screen, named: m.nameShown)
                }
                .animation(.spring(response: 0.35, dampingFraction: 0.86), value: state.librarySort)
                .place(m.controlsFrame, alignment: .trailing)
            } else {
                ViewThatFits(in: .horizontal) {
                    titleRow(m, screen: screen, named: true)
                    titleRow(m, screen: screen, named: false)
                }
                .place(m.titleFrame, alignment: .leading)
                HStack(spacing: m(49)) {
                    searchField(m)
                    sortPill(m)
                }
                .animation(.spring(response: 0.35, dampingFraction: 0.86), value: state.librarySort)
                .place(m.controlsFrame, alignment: .leading)
            }
        }
        .frame(width: screen.width, height: m.shelfTop, alignment: .topLeading)
    }

    private func status(_ screen: CGSize, named: Bool) -> some View {
        StatusCapsule(service: service, padConnected: pad.connected, layout: HomeLayout(size: screen, insets: insets),
                      quick: { state.actions?.openQuick() }, openSignIn: { state.cover = .signIn }, style: .library,
                      nameShown: named)
    }

    // On two rows, the title and the status; the account's name goes where the title leaves it no room.
    private func titleRow(_ m: LibraryLayout, screen: CGSize, named: Bool) -> some View {
        HStack(spacing: m(49)) {
            headerTitle(m)
                .layoutPriority(1)
            Spacer(minLength: 0)
            status(screen, named: named)
        }
    }

    private func headerTitle(_ m: LibraryLayout) -> some View {
        let title = state.libraryTab == .collections ? state.extras.opened?.name ?? "Library" : "Library"
        return Text(title)
            .font(.system(size: m(73), weight: .bold))
            .tracking(m.closing(73, by: 0.01))
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .contentTransition(.opacity)
            .animation(.easeInOut(duration: 0.25), value: title)
    }

    // As high as the bar, its words and symbol at the bar's size (BarMeasures), as the order beside it. Their paddings
    // and gaps stay the mockup's: grown too, they would leave the search under 40 points on the iPhones.
    private func searchField(_ m: LibraryLayout) -> some View {
        let grey = Color(hex: 0x9099aa)
        return HStack(spacing: 0) {
            Image(systemName: "magnifyingglass")
                .resizable()
                .scaledToFit()
                .frame(width: m.barWord(40, of: 40), height: m.barWord(40, of: 40))
                .foregroundStyle(grey)
                .padding(.leading, m(38))
                .padding(.trailing, m(25))
            TextField("", text: $state.query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)
                .foregroundStyle(.white)
                .accessibilityLabel("Search games")
                // Its prompt, the longest that fits whole: a narrow field shows a shorter one, or none, never a cut
                // one. Over the field rather than as its prompt, so the field stays the same one and keeps the keyboard.
                .overlay(alignment: .leading) {
                    if state.query.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            Text("Search games…").tracking(-m.barWords * 0.035)
                            Text("Search").tracking(-m.barWords * 0.035)
                            Color.clear.frame(width: 0, height: 0)
                        }
                        .foregroundStyle(grey)
                        .padding(.trailing, m(30))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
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
                .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: state.query.isEmpty)
        .font(.system(size: m.barWords))
        .frame(maxWidth: .infinity)
        .frame(height: m.barHeight)
        .background(Glass(shape: Capsule(), rim: m.line(3), fill: 0.065))
        .overlay {
            Capsule().strokeBorder(Palette.glow.opacity(state.keyboardOpen || searchFocused ? 0.85 : 0),
                                   lineWidth: m.line(4))
                .animation(.easeInOut(duration: 0.2), value: state.keyboardOpen || searchFocused)
        }
        .contentShape(MinimumHit())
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
                    .frame(width: m.barWord(43, of: 40), height: m.barWord(40, of: 40))
                Text(state.librarySort.title)
                    .font(.system(size: m.barWords, weight: .semibold))
                    .tracking(-m.barWords * 0.025)
                    .contentTransition(.opacity)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, m(38))
            .frame(height: m.bar(87))
            .background(Glass(shape: Capsule(), rim: m.line(3), fill: 0.09))
            .overlay(alignment: .topTrailing) {
                if state.extras.controllerOnly {
                    Circle().fill(Palette.glow).frame(width: m(24), height: m(24))
                        .transition(.scale(scale: 0.2).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: state.extras.controllerOnly)
            .contentShape(MinimumHit(reach: 8))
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

    // Another tab or collection replaces the games, coming in from where it lies; within one, the covers move to
    // their new places as the search, the order or the filter changes.
    private func games(_ m: LibraryLayout, width: CGFloat, height: CGFloat, fit: CGFloat,
                       keyboardTaken: CGFloat) -> some View {
        let area = ShelfArea(layout: m, width: width, height: height, fit: fit, keyboardTaken: keyboardTaken)
        let place = "\(state.libraryTab) \(state.extras.openCollection ?? "")"
        return ZStack(alignment: .topLeading) {
            shelfContent(area)
                .frame(width: width, height: height, alignment: .topLeading)
                .id(place)
                .transition(shelfTransition(m))
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.9),
                   value: place)
    }

    private func shelfTransition(_ m: LibraryLayout) -> AnyTransition {
        let removal = AnyTransition.opacity.animation(.easeOut(duration: 0.14))
        guard !reduceMotion else { return .asymmetric(insertion: .opacity, removal: removal) }
        let insertion: AnyTransition
        switch state.shelfMove {
        case .down: insertion = .offset(y: m(90))
        case .up: insertion = .offset(y: -m(90))
        case .into: insertion = .scale(scale: 0.94)
        case .out: insertion = .scale(scale: 1.05)
        }
        return .asymmetric(insertion: insertion.combined(with: .opacity), removal: removal)
    }

    @ViewBuilder
    private func shelfContent(_ area: ShelfArea) -> some View {
        let m = area.layout
        let fit = area.fit
        let focused = state.sidebarFocus == nil && !state.keyboardOpen
        let listing = state.extras.listsCollections(state.libraryTab)
        let listed = listing ? state.extras.shownCollections(query: state.query) : []
        let empty = listing ? listed.isEmpty : state.shelf.isEmpty
        let loading = steamLibraryLoading(filesRead: state.loaded, store: service.storeState,
                                          list: state.steamList.state)
        let waiting = listing
            ? state.extras.collections == nil && service.storeState.isSignedIn && !state.extras.collectionsFailed
            : loading
        ZStack(alignment: .topLeading) {
            if empty && waiting {
                loadingState(area, collections: listing)
                    .transition(.opacity)
            } else if empty {
                emptyText(m, loading: loading)
                    .transition(.opacity)
            } else if listing {
                shelf(listed, in: area, focused: focused) { index, collection in
                    CollectionCell(collection: collection, games: collectionGames(state.library, collection),
                                   selected: focused && index == state.grid.index, layout: m, fit: fit)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            Feedback.play(.select)
                            state.sidebarFocus = nil
                            state.openShelf(index)
                        }
                }
                .transition(.opacity)
            } else {
                shelf(state.shelf, in: area, focused: focused) { index, game in
                    let selected = focused && index == state.grid.index
                    LibraryCell(game: game, download: service.downloads[game.id],
                                update: service.hasUpdate(game) && service.downloads[game.id] == nil, selected: selected,
                                play: selected && game.canRunHere ? homePlay(game, service: service) : nil,
                                layout: m, fit: fit) { state.playFromLibrary(game, service: service) }
                        // The picked cover, for a game started from it to grow from there.
                        .background(alignment: .topLeading) {
                            if selected {
                                let cover = CGSize(width: m(LibraryLayout.cover.width) * fit,
                                                   height: m(LibraryLayout.cover.height) * fit)
                                LaunchProbe(game: game.id, depth: 1, corner: m(LibraryLayout.coverCorner) * fit,
                                            art: LaunchArt(url: game.art.cover, side: cover.height))
                                    .frame(width: cover.width, height: cover.height)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { tap(index) }
                        .onLongPressGesture {
                            Feedback.play(.select)
                            state.sidebarFocus = nil
                            state.grid.focus(index)
                            state.askOptions(game, service: service)
                        }
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeInOut(duration: 0.2), value: empty)
        .animation(.easeInOut(duration: 0.35), value: waiting)
    }

    // While the library or the collections load: the grid's covers as plates, the light running across them, and the
    // state in the middle of the shelf's room.
    private func loadingState(_ area: ShelfArea, collections: Bool) -> some View {
        let m = area.layout
        let grid = m.shelfGrid(width: area.width, fit: area.fit)
        let rows = max(Int((area.height - grid.top) / grid.rowPitch) + 1, 1)
        let name = CGSize(width: grid.cover.width * 0.62, height: m(24) * area.fit)
        let store = service.storeState
        return ZStack(alignment: .topLeading) {
            if !collections {
                VStack(alignment: .leading, spacing: grid.rowPitch - grid.cellHeight) {
                    ForEach(0..<rows, id: \.self) { row in
                        HStack(alignment: .top, spacing: grid.spacing) {
                            ForEach(0..<grid.columns, id: \.self) { column in
                                VStack(alignment: .leading, spacing: m(19) * area.fit) {
                                    SkeletonCover(size: grid.cover, corner: m(LibraryLayout.coverCorner) * area.fit,
                                                  rim: m.line(2), index: row + column)
                                    Capsule()
                                        .fill(Color.white.opacity(0.07))
                                        .frame(width: name.width, height: name.height)
                                }
                                .frame(width: grid.cover.width, height: grid.cellHeight, alignment: .topLeading)
                            }
                        }
                        .opacity(row == 0 ? 1 : 0.55)
                    }
                }
                .padding(.leading, grid.leading)
                .padding(.top, grid.top)
                .frame(width: area.width, height: area.height, alignment: .topLeading)
                .clipped()
                .accessibilityHidden(true)
            }
            LibraryStatus(loading: true, symbol: "",
                          title: collections ? "Loading your collections" : steamLibraryLoadingText,
                          line: collections ? "Getting them from Steam…"
                              : steamLibraryLoadingLine(filesRead: state.loaded, store: store),
                          unit: CGFloat(statusUnit(width: Double(m.size.width), height: Double(m.size.height))))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.leading, grid.leading)
                .padding(.trailing, m(68))
                .padding(.top, grid.top)
                .padding(.bottom, m(LibraryLayout.hintBar + 40))
        }
        .frame(width: area.width, height: area.height, alignment: .topLeading)
        .allowsHitTesting(false)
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

    // The grid of covers or collections; the controller's row is brought to where the first one stands. One ring of
    // light behind the covers glides to the picked one, so a move animates a single picture.
    private func shelf<Item: Identifiable, Cell: View>(_ items: [Item], in area: ShelfArea, focused: Bool,
                                                       @ViewBuilder cell: @escaping (Int, Item) -> Cell) -> some View {
        let m = area.layout
        let grid = m.shelfGrid(width: area.width, fit: area.fit)
        let (cover, columns, cellHeight, rowPitch) = (grid.cover, grid.columns, grid.cellHeight, grid.rowPitch)
        let top = grid.top
        let bottom = area.keyboardTaken > 0 ? area.keyboardTaken + 12 : m(LibraryLayout.hintBar + 40)
        let picked = state.grid.index
        return ScrollViewReader { proxy in
            let bringRow = { (animation: Animation?) in
                let start = state.grid.index / columns * columns
                guard pad.connected, items.indices.contains(start) else { return }
                // A later row stands a little higher, so no sliver of the names above it shows under the header.
                let wanted = start == 0 ? top : max(min(top, rowPitch - cellHeight - 2), 0)
                let anchor = UnitPoint(x: 0.5, y: min(max(wanted / max(area.height - cellHeight, 1), 0), 1))
                withAnimation(animation) { proxy.scrollTo(items[start].id, anchor: anchor) }
            }
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(cover.width), spacing: grid.spacing,
                                                             alignment: .top), count: columns),
                          alignment: .leading, spacing: rowPitch - cellHeight) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        cell(index, item)
                            .frame(width: cover.width, height: cellHeight, alignment: .topLeading)
                            .id(item.id)
                    }
                }
                .frame(width: grid.width, alignment: .topLeading)
                // The ring's light stays behind the covers, as at rest; its line goes over them as it moves.
                .background(alignment: .topLeading) {
                    pickedRing(.light, at: picked, in: items.count, cover: cover, columns: columns,
                               pitch: CGSize(width: grid.pitch, height: rowPitch), layout: m, fit: area.fit,
                               focused: focused)
                }
                .overlay(alignment: .topLeading) {
                    pickedRing(.line, at: picked, in: items.count, cover: cover, columns: columns,
                               pitch: CGSize(width: grid.pitch, height: rowPitch), layout: m, fit: area.fit,
                               focused: focused)
                }
                .animation(reduceMotion ? nil : state.focusAnimation, value: picked)
                .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.86), value: items.map(\.id))
                .padding(.leading, grid.leading)
                .padding(.top, top)
                .padding(.bottom, bottom)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear {
                state.setGridColumns(columns)
                if state.grid.index >= columns { bringRow(nil) }
            }
            .onChange(of: columns) { state.setGridColumns($0) }
            .onChange(of: state.grid.index / columns) { _ in bringRow(reduceMotion ? nil : state.focusAnimation) }
        }
    }

    @ViewBuilder
    private func pickedRing(_ layer: LibraryRing.Layer, at index: Int, in count: Int, cover: CGSize, columns: Int,
                            pitch: CGSize, layout m: LibraryLayout, fit: CGFloat, focused: Bool) -> some View {
        if (0..<count).contains(index) {
            let origin = gridOrigin(index, columns: columns, pitch: pitch)
            LibraryRing(layer: layer, cover: cover, unit: m(16) / 11, corner: m(LibraryLayout.coverCorner) * fit,
                        colors: [0x4af4f4, 0x3db8fc], breathing: 0.8)
                .frame(width: cover.width, height: cover.height)
                .offset(x: origin.x, y: origin.y)
                .opacity(focused ? 1 : 0)
                .animation(.easeOut(duration: 0.18), value: focused)
        }
    }

    private func emptyText(_ m: LibraryLayout, loading: Bool) -> some View {
        Text(libraryEmptyText(state.libraryTab, extras: state.extras, query: state.query, store: service.storeState,
                              list: state.steamList.state, loading: loading))
            .font(.system(size: m(42)))
            .foregroundStyle(Color(hex: 0x9aa3b5))
            .padding(.leading, m(776 - LibraryLayout.sidebar))
            .padding(.top, m.firstRow)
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
        // The hint bar's dark glass: a SwiftUI material would lay a grey veil over the games.
        .background {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            shape.fill(Color(hex: 0x161c28, opacity: 0.96))
                .overlay(Glass(shape: shape, rim: 1, fill: 0.05))
        }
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
