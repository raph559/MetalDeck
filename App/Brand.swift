import SwiftUI

enum Brand {
    static let ball = Color(red: 0x1A / 255, green: 0x9F / 255, blue: 0xFF / 255)
}

// One half of the logo's M, scaled to the frame it is given (the M's own box).
struct MarkHalf: Shape {
    let left: Bool
    private static let leftPoints = MarkGeometry.leftHalf()
    private static let rightPoints = MarkGeometry.rightHalf()

    func path(in rect: CGRect) -> Path {
        let scaleX = rect.width / MarkGeometry.size.width, scaleY = rect.height / MarkGeometry.size.height
        var path = Path()
        path.addLines((left ? Self.leftPoints : Self.rightPoints).map {
            CGPoint(x: rect.minX + $0.x * scaleX, y: rect.minY + $0.y * scaleY)
        })
        path.closeSubpath()
        return path
    }
}

// The logo: the M with its ball. Off the icon its black parts are transparent.
struct BrandMark: View {
    var color = Color.white

    var body: some View {
        GeometryReader { geometry in
            let unit = geometry.size.width / MarkGeometry.size.width
            ZStack(alignment: .topLeading) {
                MarkHalf(left: true).fill(color)
                MarkHalf(left: false).fill(color)
                Circle()
                    .fill(Brand.ball)
                    .frame(width: MarkGeometry.ball * 2 * unit, height: MarkGeometry.ball * 2 * unit)
                    .position(x: MarkGeometry.center.x * unit, y: MarkGeometry.center.y * unit)
            }
        }
        .aspectRatio(MarkGeometry.size.width / MarkGeometry.size.height, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

// MetalDeck opening: the halves of the M slide in, the ball drops through the V into its ring and lands with a soft
// tap, a ripple goes out from it, and the name comes up. HomeState owns the deadline and the fade to the home.
struct BootScreen: View {
    static let length: TimeInterval = 2.3
    static let calmLength: TimeInterval = 1.1
    static let fade: TimeInterval = 0.3
    // Whether the startup still runs: a skip ends it before the ball lands, and the landing's tap then never comes.
    let running: () -> Bool
    let skip: () -> Void
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var halvesIn = false
    @State private var ballIn = false
    @State private var landed = false
    @State private var named = false
    @State private var shown = false

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let width = min(size.height * 0.32, 170)
            let unit = width / MarkGeometry.size.width
            let ball = MarkGeometry.ball * 2 * unit
            let center = CGPoint(x: MarkGeometry.center.x * unit, y: MarkGeometry.center.y * unit)
            ZStack {
                Color.black
                VStack(spacing: width * 0.14) {
                    ZStack(alignment: .topLeading) {
                        MarkHalf(left: true)
                            .fill(.white)
                            .offset(x: halvesIn ? 0 : -(size.width / 2 + width))
                        MarkHalf(left: false)
                            .fill(.white)
                            .offset(x: halvesIn ? 0 : size.width / 2 + width)
                        if landed {
                            Ripple(lineWidth: max(2, 6 * unit))
                                .frame(width: ball, height: ball)
                                .position(center)
                        }
                        Circle()
                            .fill(Brand.ball)
                            .frame(width: ball, height: ball)
                            .position(center)
                            .offset(y: ballIn ? 0 : -(size.height / 2 + center.y + ball))
                    }
                    .frame(width: width, height: MarkGeometry.size.height * unit)
                    Text("MetalDeck")
                        .font(.system(size: max(18, width * 0.19), weight: .semibold))
                        .foregroundStyle(.white)
                        .opacity(named ? 1 : 0)
                        .offset(y: named || calm ? 0 : 10)
                }
                .opacity(shown ? 1 : 0)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: skip)
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("MetalDeck")
        .onAppear(perform: run)
    }

    private func run() {
        if calm {
            halvesIn = true
            ballIn = true
            withAnimation(.easeOut(duration: 0.4)) {
                shown = true
                named = true
            }
            return
        }
        shown = true
        withAnimation(.spring(response: 0.55, dampingFraction: 0.84)) { halvesIn = true }
        withAnimation(.easeIn(duration: 0.38).delay(0.5)) { ballIn = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.88) {
            guard running() else { return }
            Haptics.soft()
            landed = true
        }
        withAnimation(.easeOut(duration: 0.45).delay(1.05)) { named = true }
    }
}

// A ring that goes out from the ball as it lands, once.
private struct Ripple: View {
    let lineWidth: CGFloat
    @State private var out = false

    var body: some View {
        Circle()
            .stroke(Brand.ball, lineWidth: lineWidth)
            .scaleEffect(out ? 2.4 : 1)
            .opacity(out ? 0 : 0.9)
            .onAppear { withAnimation(.easeOut(duration: 0.8)) { out = true } }
    }
}
