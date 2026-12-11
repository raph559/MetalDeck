import SwiftUI
import UIKit

extension LibraryLayout {
    init(size: CGSize, insets: EdgeInsets) {
        self.init(size: size, leading: insets.leading, trailing: insets.trailing, top: insets.top)
    }
}

extension SettingsLayout {
    init(size: CGSize, insets: EdgeInsets) {
        self.init(size: size, leading: insets.leading, trailing: insets.trailing, top: insets.top)
    }
}

extension View {
    // At the mockup's place, in a stack aligned to the top left corner.
    func place(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, alignment: Alignment = .center) -> some View {
        frame(width: width, height: height, alignment: alignment).offset(x: x, y: y)
    }

    func place(_ frame: CGRect, alignment: Alignment = .center) -> some View {
        place(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height, alignment: alignment)
    }
}

struct LibraryBackground: View {
    var body: some View {
        GeometryReader { geometry in
            let reach = geometry.size.width
            ZStack {
                Color(hex: 0x0a111f)
                RadialGradient(colors: [Color(hex: 0x0e2c3e), Color(hex: 0x0e2c3e, opacity: 0)],
                               center: UnitPoint(x: 1, y: 0.1), startRadius: 0, endRadius: reach * 0.55)
                LinearGradient(colors: [.clear, Color(hex: 0x080b14, opacity: 0.7)],
                               startPoint: .center, endPoint: .bottom)
            }
        }
    }
}

// The Library's column: its tabs and Settings, and what the games take of the device under them.
struct LibrarySidebar: View {
    let layout: LibraryLayout
    // The tab shown, or the place the controller is on in the column.
    let selected: LibrarySidebarItem
    // The controller is in the column.
    let focused: Bool
    let counts: [LibraryTab: Int]
    let storage: LibraryStorage
    let installed: Int
    let home: () -> Void
    let choose: (LibrarySidebarItem) -> Void

    var body: some View {
        let items = LibrarySidebarItem.all
        SideColumn(layout: layout, back: "Home", places: items.map(place), selected: items.firstIndex(of: selected) ?? 0,
                   focused: focused, home: home, choose: { choose(items[$0]) }) {
            StorageFoot(layout: layout, storage: storage, installed: installed)
        }
    }

    private func place(_ item: LibrarySidebarItem) -> ColumnPlace {
        guard case .tab(let tab) = item else { return ColumnPlace(title: "Settings", symbol: "gearshape.fill") }
        let symbol: String
        switch tab {
        case .all: symbol = "gamecontroller.fill"
        case .installed: symbol = "externaldrive.fill"
        case .runsHere: symbol = "bolt.fill"
        case .favorites: symbol = "star.fill"
        case .collections: symbol = "folder.fill"
        }
        return ColumnPlace(title: tab.title, symbol: symbol, count: counts[tab])
    }
}

// What iOS says is free now, with what the games take at that moment, every few seconds while a screen shows the
// games' storage. Between two readings the games' own writing is counted (gamesStorage).
@MainActor
func readSpaceEvery(_ seconds: UInt64, games: () -> Int64, into reading: (SpaceReading) -> Void) async {
    while !Task.isCancelled {
        // Under a game the screen is hidden and downloads wait, so the space can't change from here.
        if !StoreBridge.gameRunning {
            let taken = games()
            if let free = await deviceFreeSpace() { reading(SpaceReading(free: free, games: taken)) }
        }
        try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
    }
}

// The space left for apps the user installs, as the install question counts it.
@MainActor
func deviceFreeSpace() async -> Int64? {
    let folder: URL = MetalSessionController.engine.supportDirectory()
    return await Task.detached(priority: .utility) { () -> Int64? in
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? $0 : nil }
    }.value
}

// Under the Library's tabs, and Downloads': what the games take of the device, and its bar.
struct StorageFoot: View {
    let layout: LibraryLayout
    let storage: LibraryStorage
    let installed: Int

    var body: some View {
        let m = layout
        let bottom = m.size.height
        let left = m.columnLeft + m(85)
        ZStack(alignment: .topLeading) {
            Color(hex: 0x363e50)
                .place(x: left, y: bottom - m(188), width: m(559), height: m.line(3))
            let line = storageLine(storage, installed: installed)
            Text(line)
                .font(.system(size: m(37)).monospacedDigit())
                .tracking(m.closing(37, by: 0.04))
                .foregroundStyle(Color(hex: 0x9aa3b5))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .contentTransition(.numericText())
                .animation(.easeOut(duration: 0.35), value: line)
                .place(x: left, y: bottom - m(135), width: m(559), height: m(48), alignment: .leading)
            if let fraction = storage.fraction {
                StorageFill(fraction: fraction, layout: m)
                    .place(x: left, y: bottom - m(71), width: m(559), height: m(19))
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.3), value: storage.fraction != nil)
    }
}

// The storage bar: it fills from its start when it first shows, then follows the space the games take.
private struct StorageFill: View {
    let fraction: Double
    let layout: LibraryLayout
    @State private var filled = false

    var body: some View {
        let m = layout
        let width = m(559)
        ZStack(alignment: .leading) {
            Capsule().fill(Color(hex: 0x363c4f))
            if fraction > 0 {
                Capsule()
                    .fill(Color(hex: 0x737c8f))
                    .overlay(Capsule().strokeBorder(Color(hex: 0xc4ccdc), lineWidth: m.line(3)))
                    .frame(width: filled ? max(width * CGFloat(min(fraction, 1)), m(19)) : m(19))
            }
        }
        .frame(width: width, height: m(19), alignment: .leading)
        .animation(.spring(response: 0.6, dampingFraction: 0.9), value: fraction)
        .onAppear {
            withAnimation(.easeOut(duration: 0.8).delay(0.3)) { filled = true }
        }
    }
}

// One layer of a ring of light drawn in two colours: its light, which breathes when asked, or its line. Drawn apart,
// the line can pass over what the ring moves across while the light stays behind it.
struct LibraryRing: View {
    enum Layer { case light, line }
    let layer: Layer
    let cover: CGSize
    let unit: CGFloat
    let corner: CGFloat
    let colors: [UInt32]
    var breathing: Float?

    var body: some View {
        Group {
            switch layer {
            case .light:
                let image = HomeArt.selection(cover: cover, unit: unit, corner: corner, colors: colors, part: .light)
                if let breathing {
                    BreathingImage(image: image, low: breathing)
                } else {
                    Image(uiImage: image).resizable()
                }
            case .line:
                Image(uiImage: HomeArt.selection(cover: cover, unit: unit, corner: corner, colors: colors, part: .shape))
                    .resizable()
            }
        }
        .padding(-HomeArt.selectionReach * unit)
        .allowsHitTesting(false)
    }
}

// A game in the grid: its cover, with Play when it is the one picked, and its name under it.
struct LibraryCell: View {
    let game: Game
    let download: StoreDownload?
    // An update waits for the game: a mark on its cover.
    var update = false
    let selected: Bool
    // What the picked cover's button says; nil on the others and on a game that doesn't run here.
    let play: HomePlay?
    let layout: LibraryLayout
    // The mockup's cover is full size; a keyboard on screen makes room by shrinking the grid.
    let fit: CGFloat
    let act: () -> Void
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let m = layout
        let size = CGSize(width: m(LibraryLayout.cover.width) * fit, height: m(LibraryLayout.cover.height) * fit)
        // A generated cover writes the game's name between what the cell shows over the cover's top and bottom.
        let room = m.coverRoom(overlays, fit: fit)
        VStack(alignment: .leading, spacing: m(19) * fit) {
            LibraryCover(corner: m(LibraryLayout.coverCorner) * fit, selected: selected, layout: m) {
                ArtView(url: game.art.cover, game: game, side: size.height,
                        placeholderReserved: EdgeInsets(top: room.top, leading: 0, bottom: room.bottom, trailing: 0))
                    .frame(width: size.width, height: size.height)
                    // Keyed on the marks, not on the room, which a keyboard's smaller covers change at its own pace.
                    .animation(.spring(response: 0.35, dampingFraction: 0.86), value: overlays)
                    .overlay(alignment: .topTrailing) {
                        if overlays.contains(.update) {
                            UpdateBadge(side: m(LibraryLayout.updateMark))
                                .scaleEffect(fit, anchor: .topTrailing)
                                .padding(m(LibraryLayout.badgeInset) * fit)
                                .transition(.updateBadge(calm: calm, anchor: .topTrailing))
                        }
                    }
                    .animation(.spring(response: 0.4, dampingFraction: 0.85), value: update)
                    .overlay(alignment: .bottomLeading) {
                        if overlays.contains(.windows) {
                            WindowsBadge(layout: m)
                                .scaleEffect(fit, anchor: .bottomLeading)
                                .padding(m(LibraryLayout.badgeInset) * fit)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let fraction = downloaded, overlays.contains(.download) {
                            ZStack(alignment: .leading) {
                                Capsule().fill(.black.opacity(0.6))
                                Capsule().fill(Palette.glow).frame(width: (size.width - m(48)) * fraction)
                            }
                            .frame(width: size.width - m(48), height: m(LibraryLayout.downloadBarHeight))
                            .animation(.easeOut(duration: 0.3), value: fraction)
                            .padding(.bottom, m(LibraryLayout.downloadBarInset))
                            .transition(.opacity)
                        }
                    }
            }
            .overlay(alignment: .bottomTrailing) {
                if let play {
                    PlayPill(play: play, layout: m, act: act)
                        .scaleEffect(fit, anchor: .bottomTrailing)
                        .padding(m(LibraryLayout.playInset) * fit)
                        .transition(.scale(scale: 0.6, anchor: .bottomTrailing).combined(with: .opacity))
                }
            }
            LibraryName(name: game.name, width: size.width, selected: selected, layout: m, fit: fit)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(game.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var overlays: Set<CoverOverlay> {
        var shown: Set<CoverOverlay> = []
        if update && game.canRunHere { shown.insert(.update) }
        if !game.canRunHere { shown.insert(.windows) }
        if downloaded != nil && play == nil { shown.insert(.download) }
        if play != nil { shown.insert(.play) }
        return shown
    }

    private var downloaded: CGFloat? {
        if let download {
            return download.total > 0 ? min(max(CGFloat(download.done) / CGFloat(download.total), 0), 1) : 0
        }
        if case .downloading(let done, let total) = game.install {
            return total > 0 ? min(max(CGFloat(done) / CGFloat(total), 0), 1) : 0
        }
        return nil
    }
}

// One of Steam's collections: its first game's cover, dimmed, with how many it holds.
struct CollectionCell: View {
    let collection: SteamCollection
    let games: [Game]
    let selected: Bool
    let layout: LibraryLayout
    let fit: CGFloat

    var body: some View {
        let m = layout
        let size = CGSize(width: m(LibraryLayout.cover.width) * fit, height: m(LibraryLayout.cover.height) * fit)
        VStack(alignment: .leading, spacing: m(19) * fit) {
            LibraryCover(corner: m(LibraryLayout.coverCorner) * fit, selected: selected, layout: m) {
                ZStack {
                    Color(hex: 0x1b2438)
                    if let first = games.first {
                        ArtView(url: first.art.cover, game: first, side: size.height, placeholder: false)
                            .opacity(0.35)
                    }
                    VStack(spacing: m(24) * fit) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: m(110) * fit))
                        Text(games.count == 1 ? "1 game" : "\(games.count) games")
                            .font(.system(size: m(39) * fit, weight: .medium))
                    }
                    .foregroundStyle(Color(hex: 0xdfe4ee))
                }
                .frame(width: size.width, height: size.height)
            }
            LibraryName(name: collection.name, width: size.width, selected: selected, layout: m, fit: fit)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(collection.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// A cover's shape: rounded with a thin rim, fainter on the picked one.
private struct LibraryCover<Content: View>: View {
    let corner: CGFloat
    let selected: Bool
    let layout: LibraryLayout
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        content
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(selected ? 0.08 : 0.16), lineWidth: layout.line(3)))
    }
}

private struct LibraryName: View {
    let name: String
    let width: CGFloat
    let selected: Bool
    let layout: LibraryLayout
    let fit: CGFloat

    var body: some View {
        Text(name)
            .font(.system(size: max(layout(39) * fit, 9)))
            .tracking(layout.closing(39, by: 0.04) * fit)
            .foregroundStyle(Color(hex: 0xdfe4ee))
            .lineLimit(1)
            .frame(width: width, alignment: .leading)
            .offset(y: selected ? layout(4) : 0)
    }
}

private struct WindowsBadge: View {
    let layout: LibraryLayout

    var body: some View {
        let m = layout
        HStack(spacing: m(12)) {
            VStack(spacing: m(2.5)) {
                ForEach(0..<2, id: \.self) { _ in
                    HStack(spacing: m(2.5)) {
                        ForEach(0..<2, id: \.self) { _ in
                            Rectangle().frame(width: m(11.75), height: m(11.75))
                        }
                    }
                }
            }
            Text("Windows")
                .font(.system(size: m(31), weight: .medium))
                .tracking(m.closing(31, by: 0.04))
                .fixedSize()
        }
        .foregroundStyle(.white)
        .frame(width: m(LibraryLayout.windowsBadge.width), height: m(LibraryLayout.windowsBadge.height))
        .background(Color(hex: 0x1c1b20, opacity: 0.86), in: RoundedRectangle(cornerRadius: m(10), style: .continuous))
    }
}

private struct PlayPill: View {
    let play: HomePlay
    let layout: LibraryLayout
    let act: () -> Void

    var body: some View {
        let m = layout
        let shape = RoundedRectangle(cornerRadius: m(14), style: .continuous)
        Button(action: act) {
            HStack(spacing: m(12)) {
                Image(systemName: play.symbol)
                    .resizable()
                    .scaledToFit()
                    .frame(width: m(24), height: m(24))
                Text(play.title)
                    .font(.system(size: m(32), weight: .bold))
                    .tracking(m.closing(32, by: 0.035))
                    .fixedSize()
            }
            .foregroundStyle(Color(hex: 0x0b1830))
            .padding(.horizontal, m(20))
            .frame(minWidth: m(146), minHeight: m(LibraryLayout.playHeight), maxHeight: m(LibraryLayout.playHeight))
            .background(LinearGradient(colors: [Color(hex: 0x28aafa), Color(hex: 0x1fcdf8), Color(hex: 0x28e8f0)],
                                       startPoint: .leading, endPoint: .trailing), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.45), lineWidth: m.line(2.5)))
            .opacity(play.enabled || play.busy ? 1 : 0.55)
            .contentShape(MinimumHit(reach: 10))
        }
        .buttonStyle(PressStyle())
        .disabled(!play.enabled)
        .accessibilityLabel(play.title)
    }
}

// The bar across the bottom of the games, with the connected controller's own button symbols.
struct LibraryHints: View {
    let layout: LibraryLayout
    let glyphs: [PadButton: String]
    let hints: [(PadButton, String)]

    var body: some View {
        let m = layout
        let items = hints.map { HintItem(button: $0.0, label: $0.1) }
        HStack(spacing: m(56)) {
            ForEach(items) { hint in
                let (button, label) = (hint.button, hint.label)
                HStack(spacing: m(22)) {
                    Image(systemName: filled(glyphs[button] ?? "circle"))
                        .resizable()
                        .scaledToFit()
                        .frame(width: m(51), height: m(51))
                        .foregroundStyle(Color(hex: 0xcfd5e0))
                    Text(label)
                        .font(.system(size: m(42), weight: .medium))
                        .tracking(m.closing(42))
                        .foregroundStyle(Color(hex: 0xd5dae5))
                }
                .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .trailing)))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: items.map(\.id))
        .padding(.trailing, m(68))
        .frame(width: max(m.size.width - m.sidebarWidth, 0), height: m(LibraryLayout.hintBar), alignment: .trailing)
        .background(Color(hex: 0x161c28, opacity: 0.96))
        .overlay(alignment: .top) { Color.white.opacity(0.11).frame(height: m.line(3)) }
    }

    private struct HintItem: Identifiable {
        let button: PadButton
        let label: String
        var id: String { label }
    }

    private func filled(_ symbol: String) -> String {
        UIImage(systemName: symbol + ".fill") == nil ? symbol : symbol + ".fill"
    }
}
