import SwiftUI

enum Brand {
    static let ball = Color(red: 0x1A / 255, green: 0x9F / 255, blue: 0xFF / 255)

    // The ball's blue taken towards white, as while it burns.
    static func ball(heat: Double) -> Color {
        Color(red: (0x1A + 0xE5 * heat) / 255, green: (0x9F + 0x60 * heat) / 255, blue: 1)
    }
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

// Both halves, each moved `spread` of the box's width away from the middle.
struct MarkHalves: Shape {
    var spread: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        var path = MarkHalf(left: true).path(in: rect.offsetBy(dx: -spread * rect.width, dy: 0))
        path.addPath(MarkHalf(left: false).path(in: rect.offsetBy(dx: spread * rect.width, dy: 0)))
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

// MetalDeck's opening: a line of light powers on and draws into a point, the point charges into the ball while the
// halves of the M come out of the dark around it, they snap shut and the ball lights with a shockwave and the startup
// sound's hit, light runs over the metal and the name comes up (BootFrame times it, BootLayers draws it). While held,
// the settled logo stands still instead. HomeState owns the deadline, the sound and the fade to the home.
struct BootScreen: View {
    static let length: TimeInterval = 3.0
    static let calmLength: TimeInterval = 1.1
    static let fade: TimeInterval = 0.3
    // From the still logo to the animation's dark first frame.
    static let handover: TimeInterval = 0.25
    let held: Bool
    // The animation's start in media time, once the render server has it.
    let committed: (CFTimeInterval) -> Void
    let skip: () -> Void
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        ZStack {
            BootLayers(calm: calm, held: held, committed: committed)
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: skip)
        }
        .background(Color.black)
        .ignoresSafeArea()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("MetalDeck")
        .onAppear { StartupClock.mark("first frame") }
    }
}
