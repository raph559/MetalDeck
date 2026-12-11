import SwiftUI

// The loading state's ring: an arc of the focus ring's light turning on a faint track. With Reduce Motion it stands
// still and breathes.
struct LoadingRing: View {
    let size: CGFloat
    @State private var turning = false
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let line = size * 0.075
        let light = Color(hex: 0x3db8fc)
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.08), lineWidth: line)
            Circle()
                .trim(from: 0, to: 0.32)
                .stroke(AngularGradient(colors: [light.opacity(0), light, Color(hex: 0x4af4f4)], center: .center,
                                        startAngle: .zero, endAngle: .degrees(0.32 * 360)),
                        style: StrokeStyle(lineWidth: line, lineCap: .round))
                .shadow(color: light.opacity(0.7), radius: line * 1.6)
                .rotationEffect(.degrees(!calm && turning ? 360 : 0))
                .opacity(calm && turning ? 0.45 : 1)
                .animation(calm ? .easeInOut(duration: 1.2).repeatForever()
                               : .linear(duration: 1.1).repeatForever(autoreverses: false), value: turning)
        }
        .frame(width: size, height: size)
        // Started after the view's arrival, so the repeating animation doesn't carry its placement.
        .onAppear { DispatchQueue.main.async { turning = true } }
    }
}

// Steam's library on its way, or why there is none: a ring or a symbol, a title and at most one line, in the middle of
// the room it is given. `unit` is statusUnit's.
struct LibraryStatus: View {
    let loading: Bool
    let symbol: String
    let title: String
    let line: String?
    let unit: CGFloat
    @State private var entered = false
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let s = { (units: CGFloat) in units * unit }
        VStack(spacing: 0) {
            ZStack {
                if loading {
                    LoadingRing(size: s(168))
                        .transition(.opacity)
                } else {
                    ZStack {
                        Circle().fill(Color(hex: 0x172842, opacity: 0.8))
                        Circle().strokeBorder(Color(hex: 0x2d4568), lineWidth: max(s(3), 0.67))
                        Image(systemName: symbol)
                            .font(.system(size: s(66), weight: .medium))
                            .foregroundStyle(Color(hex: 0x9cc8ff))
                    }
                    .frame(width: s(168), height: s(168))
                    .transition(.opacity)
                }
            }
            .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: -s(24)), delay: 0, calm: calm))
            Text(title)
                .font(.system(size: s(60), weight: .bold))
                .tracking(-s(1.2))
                .foregroundStyle(.white)
                .padding(.top, s(52))
                .id(title)
                .transition(.opacity)
                .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: s(24)), delay: 0.05, calm: calm))
            if let line {
                Text(line)
                    .font(.system(size: s(36)))
                    .tracking(-s(0.6))
                    .foregroundStyle(Color(hex: 0xb0b2b9))
                    .padding(.top, s(16))
                    .id(line)
                    .transition(.opacity)
                    .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: s(24)), delay: 0.1,
                                       calm: calm))
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: s(1300))
        .padding(.horizontal, s(120))
        .padding(.vertical, s(90))
        // A dark pool under the words, so the covers drawn behind them don't show through.
        .background(
            RadialGradient(colors: [Color(hex: 0x070b14, opacity: 0.92), Color(hex: 0x070b14, opacity: 0)],
                           center: .center, startRadius: 0, endRadius: s(560))
                .scaleEffect(x: 1.5, y: 1)
                .allowsHitTesting(false)
        )
        .animation(.easeInOut(duration: 0.3), value: loading)
        .animation(.easeInOut(duration: 0.3), value: title)
        .animation(.easeInOut(duration: 0.3), value: line)
        .onAppear { entered = true }
        .accessibilityElement(children: .combine)
    }
}

// A cover's place while the library loads: a glass plate whose light runs along the row, each plate a little after
// the one before it. With Reduce Motion it stays lit.
struct SkeletonCover: View {
    let size: CGSize
    let corner: CGFloat
    let rim: CGFloat
    let index: Int
    @State private var lit = false
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [Color(hex: 0x1d2b44), Color(hex: 0x0f1626)],
                                      startPoint: .top, endPoint: .bottom))
            Glass(shape: shape, rim: rim, fill: 0.04)
        }
        .frame(width: size.width, height: size.height)
        .opacity(calm ? 0.7 : lit ? 0.95 : 0.4)
        .animation(calm ? nil : .easeInOut(duration: 0.9).repeatForever().delay(Double(index % 8) * 0.12),
                   value: lit)
        .onAppear { DispatchQueue.main.async { lit = true } }
    }
}
