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
// sound's hit, light runs over the metal and the name comes up (BootFrame times it). While held, the settled logo
// stands still instead: the debugger stops the whole process while it authorises Pinguin's code memory, so the
// animation plays once that is over. HomeState owns the deadline and the fade to the home.
struct BootScreen: View {
    static let length: TimeInterval = 3.0
    static let calmLength: TimeInterval = 1.1
    static let fade: TimeInterval = 0.3
    // From the still logo to the animation's dark first frame.
    static let handover: TimeInterval = 0.25
    let held: Bool
    // Whether the startup still runs: a skip ends it, and the sound and taps then never start.
    let running: () -> Bool
    let skip: () -> Void
    @Environment(\.accessibilityReduceMotion) private var calm
    @State private var start: Date?
    @State private var playing = false
    @State private var shown = false

    var body: some View {
        GeometryReader { geometry in
            Group {
                if calm {
                    BootScene(frame: BootFrame(t: BootFrame.rest), size: geometry.size)
                        .opacity(shown ? 1 : 0)
                } else if let start {
                    TimelineView(.animation) { timeline in
                        BootScene(frame: BootFrame(t: timeline.date.timeIntervalSince(start)), size: geometry.size)
                    }
                } else {
                    BootScene(frame: BootFrame(t: BootFrame.rest), size: geometry.size)
                        .opacity(playing ? 0 : 1)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: skip)
        }
        .background(Color.black)
        .ignoresSafeArea()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("MetalDeck")
        .onAppear(perform: run)
        .onChange(of: held) { held in if !held { play() } }
    }

    private func run() {
        StartupClock.mark("first frame")
        if calm {
            withAnimation(.easeOut(duration: 0.4)) { shown = true }
            return
        }
        if !held { play() }
    }

    private func play() {
        guard !calm, !playing else { return }
        StartupFeedback.prepare()
        withAnimation(.easeIn(duration: Self.handover)) { playing = true }
        later(Self.handover) {
            start = Date()
            later(BootFrame.ignition - BootFrame.soundHit, StartupFeedback.start)
            if StartupFeedback.needsFallbackTap { later(BootFrame.ignition) { Feedback.tap(.launch) } }
        }
    }

    private func later(_ delay: TimeInterval, _ effect: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { if running() { effect() } }
    }
}

private struct BootLayout {
    let size: CGSize
    let width: CGFloat
    let height: CGFloat
    let unit: CGFloat
    // The ball's radius.
    let ball: CGFloat
    let fontSize: CGFloat
    // Half the screen's diagonal.
    let reach: CGFloat
    // The ball's.
    let center: CGPoint
    let nameCenter: CGPoint

    init(size: CGSize, lift: Double) {
        self.size = size
        width = min(size.height * 0.32, 170)
        unit = width / MarkGeometry.size.width
        height = MarkGeometry.size.height * unit
        ball = MarkGeometry.ball * unit
        fontSize = max(18, width * 0.19)
        reach = hypot(size.width, size.height) / 2
        let spacing = width * 0.14, nameHeight = fontSize * 1.2
        let settled = (size.height - height - spacing - nameHeight) / 2 + height / 2
        center = CGPoint(x: size.width / 2, y: size.height / 2 + (settled - size.height / 2) * CGFloat(lift))
        nameCenter = CGPoint(x: center.x, y: center.y + height / 2 + spacing + nameHeight / 2)
    }
}

private struct BootScene: View {
    let frame: BootFrame
    let size: CGSize

    var body: some View {
        let layout = BootLayout(size: size, lift: frame.lift)
        let shake = frame.shake
        ZStack {
            Canvas { context, _ in Self.drawBehind(frame, layout, &context) }
            mark(layout)
            ball(layout)
            Canvas { context, _ in Self.drawAbove(frame, layout, &context) }
                .blendMode(.plusLighter)
            name(layout)
        }
        .offset(x: shake.x, y: shake.y)
    }

    private func mark(_ layout: BootLayout) -> some View {
        let spread = CGFloat(frame.halvesSpread)
        let fringe = CGFloat(frame.fringe) * layout.width
        return ZStack {
            if fringe > 0.05 {
                MarkHalves(spread: spread).fill(Color(red: 1, green: 0.2, blue: 0.35).opacity(0.8)).offset(x: -fringe)
                MarkHalves(spread: spread).fill(Color(red: 0.2, green: 0.85, blue: 1).opacity(0.8)).offset(x: fringe)
            }
            ZStack {
                LinearGradient(colors: [Self.metal(dark: (0.20, 0.27, 0.38), lit: (0.97, 0.97, 0.98), frame.metal),
                                        Self.metal(dark: (0.08, 0.10, 0.15), lit: (0.78, 0.80, 0.84), frame.metal)],
                               startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Brand.ball.opacity(frame.coreLight), .clear], center: .center,
                               startRadius: layout.ball * 1.1, endRadius: layout.ball * 3.4)
                Color(red: 0.86, green: 0.94, blue: 1).opacity(frame.flash)
                if let sweep = frame.sweep {
                    LinearGradient(colors: [.clear, .white.opacity(0.95), .clear],
                                   startPoint: UnitPoint(x: sweep - 0.2, y: 0.3),
                                   endPoint: UnitPoint(x: sweep + 0.2, y: 0.7))
                }
            }
            .mask { MarkHalves(spread: spread) }
        }
        .frame(width: layout.width, height: layout.height)
        .scaleEffect(frame.halvesScale)
        .blur(radius: CGFloat(frame.halvesBlur) * layout.width)
        .opacity(frame.halvesAlpha)
        .position(x: layout.center.x + CGFloat(frame.halvesShudder) * layout.width, y: layout.center.y)
    }

    private func ball(_ layout: BootLayout) -> some View {
        let radius = max(layout.ball * CGFloat(frame.ballScale), 0.5)
        return Circle()
            .fill(RadialGradient(colors: [Brand.ball(heat: frame.heat), Brand.ball], center: .center,
                                 startRadius: 0, endRadius: radius))
            .frame(width: radius * 2, height: radius * 2)
            .position(layout.center)
            .opacity(frame.ballAlpha)
    }

    private func name(_ layout: BootLayout) -> some View {
        let edge = frame.nameReveal
        return Text("MetalDeck")
            .font(.system(size: layout.fontSize, weight: .semibold))
            .tracking(layout.fontSize * CGFloat(frame.nameTracking))
            .foregroundStyle(.white)
            .fixedSize()
            .mask {
                LinearGradient(stops: [Gradient.Stop(color: .black, location: min(max(edge - 0.2, 0), 1)),
                                       Gradient.Stop(color: .clear, location: min(edge, 1))],
                               startPoint: .leading, endPoint: .trailing)
            }
            .opacity(frame.nameAlpha)
            .position(layout.nameCenter)
    }

    private static func metal(dark: (Double, Double, Double), lit: (Double, Double, Double), _ x: Double) -> Color {
        Color(red: dark.0 + (lit.0 - dark.0) * x, green: dark.1 + (lit.1 - dark.1) * x, blue: dark.2 + (lit.2 - dark.2) * x)
    }

    // Under the M: the ball's halo, the power line, the sparks drawn in, the shockwave's echo.
    private static func drawBehind(_ frame: BootFrame, _ layout: BootLayout, _ context: inout GraphicsContext) {
        context.blendMode = .plusLighter
        let center = layout.center
        if frame.haloAlpha > 0 {
            let radius = layout.ball * CGFloat(frame.haloRadius), alpha = frame.haloAlpha
            context.fill(circle(center, radius), with: .radialGradient(Gradient(stops: [
                Gradient.Stop(color: Brand.ball.opacity(alpha), location: 0),
                Gradient.Stop(color: Brand.ball.opacity(alpha * 0.3), location: 0.5),
                Gradient.Stop(color: .clear, location: 1),
            ]), center: center, startRadius: 0, endRadius: radius))
        }
        if frame.lineAlpha > 0 {
            let length = layout.size.width * 0.92 * CGFloat(frame.lineLength)
            let thickness = CGFloat(frame.lineThickness), split = CGFloat(frame.lineSplit)
            let copies: [(CGFloat, Color)] = [(-split, Color(red: 1, green: 0.2, blue: 0.3)),
                                              (split, Color(red: 0.2, green: 0.9, blue: 1)), (0, .white)]
            for (offset, color) in copies {
                let rect = CGRect(x: center.x - length / 2, y: center.y + offset - thickness / 2, width: length,
                                  height: thickness)
                context.fill(Path(rect), with: .linearGradient(
                    Gradient(colors: [.clear, color.opacity(frame.lineAlpha), .clear]),
                    startPoint: CGPoint(x: rect.minX, y: 0), endPoint: CGPoint(x: rect.maxX, y: 0)))
            }
        }
        frame.inwardStreaks(reach: Double(layout.reach), ball: Double(layout.ball)) { streak in
            stroke(streak, around: center, in: &context)
        }
        if let echo = frame.echo {
            let radius = layout.ball + layout.reach * 0.75 * CGFloat(1 - pow(1 - echo, 3))
            context.stroke(circle(center, radius), with: .color(Brand.ball.opacity(0.25 * pow(1 - echo, 2))),
                           lineWidth: 16 * CGFloat(1 - echo) + 1)
        }
    }

    // Over everything, adding light: the bloom, the burning core, the shockwave, the burst, the glint.
    private static func drawAbove(_ frame: BootFrame, _ layout: BootLayout, _ context: inout GraphicsContext) {
        let center = layout.center
        if frame.bloom > 0 {
            let radius = layout.reach * 0.9
            context.fill(circle(center, radius), with: .radialGradient(Gradient(stops: [
                Gradient.Stop(color: .white.opacity(frame.bloom), location: 0),
                Gradient.Stop(color: Brand.ball.opacity(frame.bloom * 0.45), location: 0.22),
                Gradient.Stop(color: .clear, location: 1),
            ]), center: center, startRadius: 0, endRadius: radius))
        }
        if frame.heat > 0.01 {
            let radius = layout.ball * CGFloat(frame.ballScale) * 1.5
            context.fill(circle(center, radius), with: .radialGradient(
                Gradient(colors: [.white.opacity(frame.heat * 0.6), .clear]),
                center: center, startRadius: 0, endRadius: radius))
        }
        if let shock = frame.shock {
            let radius = layout.ball * 1.1 + layout.reach * CGFloat(1 - pow(1 - shock, 3))
            context.stroke(circle(center, radius), with: .color(Brand.ball(heat: 1 - shock).opacity(pow(1 - shock, 1.5))),
                           lineWidth: 5 * CGFloat(1 - shock) + 0.75)
        }
        frame.burstStreaks(reach: Double(layout.reach), ball: Double(layout.ball)) { streak in
            stroke(streak, around: center, in: &context)
        }
        if frame.glint > 0 {
            let spot = CGPoint(x: center.x - layout.width / 2 + 306 * layout.unit,
                               y: center.y - layout.height / 2 + 8 * layout.unit)
            let length = layout.width * 0.16 * CGFloat(frame.glint)
            context.fill(circle(spot, length * 0.45), with: .radialGradient(
                Gradient(colors: [.white.opacity(0.7 * frame.glint), .clear]),
                center: spot, startRadius: 0, endRadius: length * 0.45))
            context.fill(star(spot, length), with: .color(.white.opacity(frame.glint)))
        }
    }

    private static func stroke(_ streak: BootFrame.Streak, around center: CGPoint, in context: inout GraphicsContext) {
        var path = Path()
        path.move(to: CGPoint(x: center.x + streak.from.x, y: center.y + streak.from.y))
        path.addLine(to: CGPoint(x: center.x + streak.to.x, y: center.y + streak.to.y))
        context.stroke(path, with: .color(Brand.ball(heat: streak.white).opacity(streak.alpha)),
                       style: StrokeStyle(lineWidth: streak.width, lineCap: .round))
    }

    private static func circle(_ center: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    // A four-pointed sparkle, its upright arms shorter.
    private static func star(_ spot: CGPoint, _ length: CGFloat) -> Path {
        let thin = length * 0.07, upright = length * 0.7
        var path = Path()
        path.addLines([CGPoint(x: spot.x - length, y: spot.y), CGPoint(x: spot.x, y: spot.y - thin),
                       CGPoint(x: spot.x + length, y: spot.y), CGPoint(x: spot.x, y: spot.y + thin)])
        path.closeSubpath()
        path.addLines([CGPoint(x: spot.x, y: spot.y - upright), CGPoint(x: spot.x + thin, y: spot.y),
                       CGPoint(x: spot.x, y: spot.y + upright), CGPoint(x: spot.x - thin, y: spot.y)])
        path.closeSubpath()
        return path
    }
}
