import SwiftUI
import UIKit

// The library's measures, in the pixels of its 2991 by 1376 mockup.
struct LibraryLayout {
    static let cover = CGSize(width: 332, height: 482)
    static let coverCorner: CGFloat = 20
    // From a cover to the next one's, across and down.
    static let pitch = CGSize(width: 396, height: 604)
    static let sidebar: CGFloat = 694
    static let hintBar: CGFloat = 122

    let size: CGSize
    // Points to a pixel of the mockup.
    let scale: CGFloat
    // How far everything left of the games' right margin moves right, to clear a Dynamic Island or notch larger than
    // the mockup's.
    let shift: CGFloat

    init(size: CGSize, insets: EdgeInsets) {
        self.size = size
        scale = min(size.height / 1376, size.width / 2991)
        shift = max(0, insets.leading - 8 - 85 * scale)
    }

    func callAsFunction(_ pixels: CGFloat) -> CGFloat { pixels * scale }

    func line(_ pixels: CGFloat) -> CGFloat { max(pixels * scale, 0.67) }

    // SF sets small text wider than the mockup draws it: letters close up by this share of the font's size.
    func closing(_ font: CGFloat, by share: CGFloat = 0.025) -> CGFloat { -font * share * scale }

    var sidebarWidth: CGFloat { Self.sidebar * scale + shift }
}

extension View {
    // At the mockup's place, in a stack aligned to the top left corner.
    func place(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, alignment: Alignment = .center) -> some View {
        frame(width: width, height: height, alignment: alignment).offset(x: x, y: y)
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

// The column on the left: back home, the name, the tabs and what the games take of the device.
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

    private static let tabTop: CGFloat = 390
    private static let tabStep: CGFloat = 128
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let m = layout
        let left = m.shift
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [Color(hex: 0x141b29), Color(hex: 0x191f32)], startPoint: .top, endPoint: .bottom)
                .overlay(alignment: .trailing) { Color(hex: 0x2a3245).frame(width: m.line(3)) }
            homeButton
                .place(x: left + m(120), y: m(55), width: m(236), height: m(89))
            BrandMark(color: .white)
                .place(x: left + m(125), y: m(223), width: m(68), height: m(74))
            // A gradient for the name's light: a shadow here would be composited again on every frame the games scroll.
            Text("MetalDeck")
                .font(.system(size: m(60), weight: .bold))
                .tracking(m.closing(60, by: 0.02))
                .foregroundStyle(.white)
                .fixedSize()
                .background {
                    Ellipse()
                        .fill(EllipticalGradient(colors: [Color(hex: 0x1f9ee8, opacity: 0.22), .clear]))
                        .padding(.horizontal, -m(50))
                        .padding(.vertical, -m(26))
                }
                .place(x: left + m(229), y: m(220), width: m(420), height: m(80), alignment: .leading)
            rule.place(x: left + m(120), y: m(348), width: m(489), height: m.line(3))
            placed(highlight(.light))
            ForEach(LibrarySidebarItem.all.indices, id: \.self) { row in
                let item = LibrarySidebarItem.all[row]
                SidebarTab(title: title(item), symbol: symbol(item), count: count(item), lit: item == selected,
                           layout: m) {
                    Feedback.play(.move)
                    choose(item)
                }
                .place(x: left + m(85), y: m(Self.tabTop + CGFloat(row) * Self.tabStep), width: m(560), height: m(120))
            }
            // The frame's line goes over the places it passes as it slides; its fill and light stay under them.
            placed(highlight(.line))
            footer
        }
        .frame(width: m.sidebarWidth, height: m.size.height, alignment: .topLeading)
    }

    private var rule: some View { Color(hex: 0x363e50) }

    private func index(_ item: LibrarySidebarItem) -> Int { LibrarySidebarItem.all.firstIndex(of: item) ?? 0 }

    private var homeButton: some View {
        let m = layout
        return Button {
            Feedback.play(.back)
            home()
        } label: {
            HStack(spacing: m(33)) {
                Image(systemName: "chevron.left")
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.semibold)
                    .frame(width: m(20), height: m(36))
                Text("Home")
                    .font(.system(size: m(39), weight: .semibold))
                    .tracking(m.closing(39))
                    .fixedSize()
            }
            .foregroundStyle(.white)
            .padding(.leading, m(41))
            .frame(width: m(236), height: m(89), alignment: .leading)
            .background(Glass(shape: Capsule(), rim: m.line(3)))
            .contentShape(Rectangle().inset(by: -8))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Home")
    }

    // At the selected place, sliding there; a little larger while the controller is in the column.
    private func placed(_ layer: some View) -> some View {
        let m = layout
        return layer
            .scaleEffect(focused && !reduceMotion ? 1.025 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: focused)
            .place(x: m.shift + m(85), y: m(Self.tabTop + CGFloat(index(selected)) * Self.tabStep),
                   width: m(560), height: m(120))
            .animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.36, dampingFraction: 0.8),
                       value: index(selected))
    }

    // The frame of light on the selected place, drawn so its ring lands on the box's edge: its fill and light, or its
    // line. Like the picked cover's ring, it breathes while the controller is on it.
    private func highlight(_ layer: LibraryRing.Layer) -> some View {
        let m = layout
        let unit = m(4) / 4.5
        let box = CGSize(width: m(560), height: m(120))
        let inner = CGSize(width: box.width - 22 * unit, height: box.height - 22 * unit)
        return ZStack {
            if layer == .light {
                RoundedRectangle(cornerRadius: m(26), style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0x144c60), Color(hex: 0x203f54), Color(hex: 0x1d3856)],
                                         startPoint: .leading, endPoint: .trailing))
            }
            LibraryRing(layer: layer, cover: inner, unit: unit, corner: m(26) - 8.75 * unit,
                        colors: [0x4ff0f8, 0x2f8cf0], breathing: focused ? 0.8 : nil)
                .frame(width: inner.width, height: inner.height)
        }
        .allowsHitTesting(false)
    }

    private func count(_ item: LibrarySidebarItem) -> Int? {
        if case .tab(let tab) = item { return counts[tab] }
        return nil
    }

    private func title(_ item: LibrarySidebarItem) -> String {
        if case .tab(let tab) = item { return tab.title }
        return "Settings"
    }

    private func symbol(_ item: LibrarySidebarItem) -> String {
        guard case .tab(let tab) = item else { return "gearshape.fill" }
        switch tab {
        case .all: return "gamecontroller.fill"
        case .installed: return "externaldrive.fill"
        case .runsHere: return "bolt.fill"
        case .favorites: return "star.fill"
        case .collections: return "folder.fill"
        }
    }

    private var footer: some View {
        let m = layout
        let bottom = m.size.height
        let left = m.shift + m(85)
        return ZStack(alignment: .topLeading) {
            rule.place(x: left, y: bottom - m(188), width: m(559), height: m.line(3))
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

// A place in the column. Its icon springs when it becomes the one chosen, and its count rolls when it changes.
private struct SidebarTab: View {
    let title: String
    let symbol: String
    let count: Int?
    let lit: Bool
    let layout: LibraryLayout
    let action: () -> Void
    @State private var pop: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let m = layout
        Button(action: action) {
            HStack(spacing: 0) {
                Image(systemName: symbol)
                    .resizable()
                    .scaledToFit()
                    .frame(width: m(66), height: m(48))
                    .scaleEffect(pop)
                    .frame(width: m(130 - 34), alignment: .leading)
                    .padding(.leading, m(34))
                Text(title)
                    .font(.system(size: m(49), weight: .medium))
                    .tracking(m.closing(49))
                    .lineLimit(1)
                Spacer(minLength: m(10))
                if let count {
                    Text("\(count)")
                        .font(.system(size: m(43)).monospacedDigit())
                        .foregroundStyle(Color(hex: 0x8993a8))
                        .contentTransition(.numericText())
                        .animation(.easeOut(duration: 0.35), value: count)
                        .padding(.trailing, m(36))
                }
            }
            .foregroundStyle(lit ? .white : Color(hex: 0xc3cbdb))
            .animation(.easeOut(duration: 0.2), value: lit)
            .frame(width: m(560), height: m(120))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(lit ? .isSelected : [])
        .onChange(of: lit) { now in
            guard now, !reduceMotion else { return }
            withAnimation(.easeOut(duration: 0.09)) { pop = 1.18 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.5)) { pop = 1 }
            }
        }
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
    let selected: Bool
    // What the picked cover's button says; nil on the others and on a game that doesn't run here.
    let play: HomePlay?
    let layout: LibraryLayout
    // The mockup's cover is full size; a keyboard on screen makes room by shrinking the grid.
    let fit: CGFloat
    let act: () -> Void

    var body: some View {
        let m = layout
        let size = CGSize(width: m(LibraryLayout.cover.width) * fit, height: m(LibraryLayout.cover.height) * fit)
        VStack(alignment: .leading, spacing: m(19) * fit) {
            LibraryCover(corner: m(LibraryLayout.coverCorner) * fit, selected: selected, layout: m) {
                ArtView(url: game.art.cover, game: game, side: size.height)
                    .frame(width: size.width, height: size.height)
                    .overlay(alignment: .bottomLeading) {
                        if !game.canRunHere {
                            WindowsBadge(layout: m)
                                .scaleEffect(fit, anchor: .bottomLeading)
                                .padding(m(16) * fit)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let fraction = downloaded, play == nil {
                            ZStack(alignment: .leading) {
                                Capsule().fill(.black.opacity(0.6))
                                Capsule().fill(Palette.glow).frame(width: (size.width - m(48)) * fraction)
                            }
                            .frame(width: size.width - m(48), height: m(14))
                            .animation(.easeOut(duration: 0.3), value: fraction)
                            .padding(.bottom, m(24))
                            .transition(.opacity)
                        }
                    }
            }
            .overlay(alignment: .bottomTrailing) {
                if let play {
                    PlayPill(play: play, layout: m, act: act)
                        .scaleEffect(fit, anchor: .bottomTrailing)
                        .padding(m(19) * fit)
                        .transition(.scale(scale: 0.6, anchor: .bottomTrailing).combined(with: .opacity))
                }
            }
            LibraryName(name: game.name, width: size.width, selected: selected, layout: m, fit: fit)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(game.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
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
        .frame(width: m(191), height: m(49))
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
            .frame(minWidth: m(146), minHeight: m(55), maxHeight: m(55))
            .background(LinearGradient(colors: [Color(hex: 0x28aafa), Color(hex: 0x1fcdf8), Color(hex: 0x28e8f0)],
                                       startPoint: .leading, endPoint: .trailing), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.45), lineWidth: m.line(2.5)))
            .opacity(play.enabled || play.busy ? 1 : 0.55)
            .contentShape(Rectangle().inset(by: -10))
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
