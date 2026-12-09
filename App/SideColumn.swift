import SwiftUI

// Where the column's places stand, in the Library's pixels: the first one's top, and from one to the next.
private let columnTabTop: CGFloat = 390
private let columnTabStep: CGFloat = 128

// A place in a screen's left column: one of the Library's tabs, one of Settings' categories.
struct ColumnPlace: Equatable {
    let title: String
    let symbol: String
    var count: Int?
}

// The left column of the Library and of Settings, as their mockups draw it: the way back, the name, the places with
// a frame of light on the chosen one, and the screen's own foot. The layout's inset says how far right it stands.
struct SideColumn<Foot: View>: View {
    let layout: LibraryLayout
    let back: String
    let places: [ColumnPlace]
    let selected: Int
    // The controller is in the column.
    let focused: Bool
    let home: () -> Void
    let choose: (Int) -> Void
    @ViewBuilder let foot: Foot

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let m = layout
        let left = m.columnLeft
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [Color(hex: 0x141b29), Color(hex: 0x191f32)], startPoint: .top, endPoint: .bottom)
                .overlay(alignment: .trailing) { Color(hex: 0x2a3245).frame(width: m.line(3)) }
            backButton
                .place(x: left + m(120), y: m(55), width: m(236), height: m(89))
            BrandMark(color: .white)
                .place(x: left + m(125), y: m(223), width: m(68), height: m(74))
            // A gradient for the name's light: a shadow here would be composited again on every frame the rows scroll.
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
            Color(hex: 0x363e50)
                .place(x: left + m(120), y: m(348), width: m(489), height: m.line(3))
            placed(highlight(.light))
            ForEach(places.indices, id: \.self) { row in
                let place = places[row]
                SidebarTab(title: place.title, symbol: place.symbol, count: place.count, lit: row == selected,
                           layout: m) {
                    Feedback.play(.move)
                    choose(row)
                }
                .place(x: left + m(85), y: m(columnTabTop + CGFloat(row) * columnTabStep), width: m(560),
                       height: m(120))
            }
            // The frame's line goes over the places it passes as it slides; its fill and light stay under them.
            placed(highlight(.line))
            foot
        }
        .frame(width: m.sidebarWidth, height: m.size.height, alignment: .topLeading)
    }

    private var backButton: some View {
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
                Text(back)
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
        .accessibilityLabel(back)
    }

    // At the selected place, sliding there; a little larger while the controller is in the column.
    private func placed(_ layer: some View) -> some View {
        let m = layout
        return layer
            .scaleEffect(focused && !reduceMotion ? 1.025 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: focused)
            .place(x: m.columnLeft + m(85), y: m(columnTabTop + CGFloat(selected) * columnTabStep),
                   width: m(560), height: m(120))
            .animation(reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.36, dampingFraction: 0.8),
                       value: selected)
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
            .foregroundStyle(lit ? .white : Color(hex: 0xcdd5e7))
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
