import SwiftUI

// Every game, in tabs, sorted and searched; the controller moves over the grid and types with its own keyboard.
struct LibraryScreen: View {
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    let insets: EdgeInsets
    @FocusState private var searchFocused: Bool
    // Top of the iOS keyboard, in screen points, while it shows.
    @State private var systemKeyboardTop: CGFloat?

    private static let keyHeight: CGFloat = 32
    private static let keySpacing: CGFloat = 5
    private var keyboardHeight: CGFloat {
        CGFloat(PadKeyboard.rows.count) * Self.keyHeight + CGFloat(PadKeyboard.rows.count - 1) * Self.keySpacing + 20
            + max(insets.bottom, 10)
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let spacing: CGFloat = 14
            let leading = insets.leading + 24, trailing = insets.trailing + 24
            let top = insets.top + 104
            let systemKeyboard = systemKeyboardTop.map { max(0, geometry.frame(in: .global).maxY - $0) } ?? 0
            let keyboardTaken = state.keyboardOpen ? keyboardHeight : systemKeyboard
            let coverHeight = keyboardTaken > 0
                ? min(max(size.height - top - keyboardTaken - 44, 64), 140)
                : min(max(size.height * 0.36, 120), 220)
            let coverWidth = coverHeight * 2 / 3
            let columns = max(3, Int((size.width - leading - trailing + spacing) / (coverWidth + spacing)))
            ZStack(alignment: .bottom) {
                Palette.background
                LinearGradient(colors: [Palette.accent.opacity(0.12), .clear], startPoint: .top, endPoint: .center)
                VStack(alignment: .leading, spacing: 0) {
                    Group {
                        header
                            .padding(.top, insets.top + 10)
                        tabs
                            .padding(.top, 12)
                    }
                    .padding(.leading, edgeRowMargin(insets.leading) + 24)
                    .padding(.trailing, edgeRowMargin(insets.trailing) + 24)
                    grid(columns: columns, coverHeight: coverHeight, spacing: spacing, keyboardTaken: keyboardTaken)
                        .padding(.leading, leading)
                        .padding(.trailing, trailing)
                }
                if state.keyboardOpen {
                    keyboard
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.9), value: state.keyboardOpen)
            .onAppear {
                state.setGridColumns(columns)
                focusFieldIfWanted()
            }
            .onChange(of: columns) { state.setGridColumns($0) }
        }
        .ignoresSafeArea()
        .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
            if value.startLocation.x < insets.leading + 30 && value.translation.width > 80
                && abs(value.translation.height) < 60 {
                state.closeLibrary()
            }
        })
        .onChange(of: state.wantsSearchField) { _ in focusFieldIfWanted() }
        .onChange(of: state.keyboardOpen) { open in if open { searchFocused = false } }
        .onChange(of: searchFocused) { focused in if focused { state.keyboardOpen = false } }
        .onChange(of: state.page) { page in if page != nil { searchFocused = false } }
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

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                Feedback.play(.back)
                state.closeLibrary()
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
            Text("Library")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Palette.primary)
            Spacer(minLength: 8)
            searchField
            Menu {
                ForEach(LibrarySort.allCases, id: \.self) { sort in
                    Button {
                        state.setSort(sort)
                    } label: {
                        if sort == state.librarySort {
                            Label(sort.title, systemImage: "checkmark")
                        } else {
                            Text(sort.title)
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if pad.connected, let glyph = pad.glyphs[.x] { Image(systemName: glyph) }
                    Image(systemName: "arrow.up.arrow.down")
                    Text(state.librarySort.title)
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.primary.opacity(0.9))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(.ultraThinMaterial, in: Capsule())
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Palette.secondary)
            TextField("Search", text: $state.query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)
                .foregroundStyle(Palette.primary)
            if !state.query.isEmpty {
                Button {
                    Feedback.play(.select)
                    state.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear the search")
            } else if pad.connected, let glyph = pad.glyphs[.y] {
                Image(systemName: glyph).foregroundStyle(Palette.secondary)
            }
        }
        .font(.system(size: 15))
        .padding(.horizontal, 12)
        .frame(width: 250, height: 34)
        .background(Color.white.opacity(state.keyboardOpen || searchFocused ? 0.16 : 0.08), in: Capsule())
        .overlay {
            Capsule().strokeBorder(Palette.accent.opacity(state.keyboardOpen ? 0.8 : 0), lineWidth: 1.5)
        }
    }

    private var tabs: some View {
        HStack(spacing: 8) {
            if pad.connected, let glyph = pad.glyphs[.leftShoulder] {
                Image(systemName: glyph).foregroundStyle(Palette.secondary)
            }
            ForEach(LibraryTab.allCases, id: \.self) { tab in
                let selected = tab == state.libraryTab
                Button {
                    Feedback.play(.move)
                    state.switchTab(tab)
                } label: {
                    HStack(spacing: 6) {
                        Text(tab.title)
                        Text("\(count(tab))")
                            .foregroundStyle(selected ? .white.opacity(0.75) : Palette.secondary)
                    }
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(selected ? .white : Palette.primary.opacity(0.85))
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(selected ? Palette.accent : Color.white.opacity(0.07), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            if pad.connected, let glyph = pad.glyphs[.rightShoulder] {
                Image(systemName: glyph).foregroundStyle(Palette.secondary)
            }
        }
        .font(.system(size: 17))
        .animation(.easeOut(duration: 0.2), value: state.libraryTab)
    }

    private func count(_ tab: LibraryTab) -> Int {
        let library = state.library
        switch tab {
        case .installed: return library.installed.count
        case .runsHere: return library.all.lazy.filter(\.canRunHere).count
        case .all: return library.all.count
        }
    }

    @ViewBuilder
    private func grid(columns: Int, coverHeight: CGFloat, spacing: CGFloat, keyboardTaken: CGFloat) -> some View {
        let coverWidth = coverHeight * 2 / 3
        let shelf = state.shelf
        if shelf.isEmpty {
            Text(emptyText)
                .font(.system(size: 15))
                .foregroundStyle(Palette.secondary)
                .padding(.top, 28)
            Spacer()
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(coverWidth), spacing: spacing), count: columns),
                              alignment: .leading, spacing: 16) {
                        ForEach(Array(shelf.enumerated()), id: \.element.id) { index, game in
                            VStack(alignment: .leading, spacing: 6) {
                                CoverCard(game: game, download: service.downloads[game.id], height: coverHeight,
                                          focused: pad.connected && !state.keyboardOpen && index == state.grid.index)
                                Text(game.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Palette.secondary)
                                    .lineLimit(1)
                                    .frame(width: coverWidth, alignment: .leading)
                            }
                            .id(game.id)
                            .contentShape(Rectangle())
                            .onTapGesture { state.openShelf(index) }
                        }
                    }
                    .padding(.top, 16)
                    .padding(.bottom, keyboardTaken > 0 ? keyboardTaken + 12 : max(insets.bottom, 16) + 54)
                }
                .onChange(of: state.grid.index) { index in
                    guard shelf.indices.contains(index) else { return }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
                        proxy.scrollTo(shelf[index].id, anchor: .center)
                    }
                }
            }
        }
    }

    private var emptyText: String {
        if !state.query.trimmingCharacters(in: .whitespaces).isEmpty {
            return "No game in \(state.libraryTab.title) matches \u{201C}\(state.query)\u{201D}."
        }
        switch state.libraryTab {
        case .installed: return "No game is installed yet. Install one from Runs here."
        case .runsHere: return "None of your games has a Linux build yet."
        case .all: return "No games in Steam's library yet."
        }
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
