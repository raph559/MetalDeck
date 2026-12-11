import Network
import SwiftUI
import UIKit

// What the home's screens draw with. Sizes are in the units of the 2000 by 1125 mockup the home follows. The screen's
// height sets the unit; what the mockup holds to the left or right edge stays there, and a wider screen's extra room
// goes between.
struct HomeLayout {
    let size: CGSize
    let unit: CGFloat
    // Where the content starts from the left edge, and ends from the right one: the housing's room on its side only.
    let column: CGFloat
    let trailingColumn: CGFloat
    // Added above everything where the top of the screen is taken.
    let top: CGFloat
    private let bar: (leading: Double, trailing: Double)

    init(size: CGSize, insets: EdgeInsets) {
        self.size = size
        unit = homeUnit(width: size.width, height: size.height)
        column = sideMargin(room: insets.leading, unit: unit)
        trailingColumn = sideMargin(room: insets.trailing, unit: unit)
        top = max(insets.top - 30 * unit, 0)
        bar = barMargins(leading: insets.leading, trailing: insets.trailing, unit: unit)
    }

    func callAsFunction(_ units: CGFloat) -> CGFloat { units * unit }

    func callAsFunction(_ units: CGSize) -> CGSize {
        CGSize(width: units.width * unit, height: units.height * unit)
    }

    // A rule or a rim, never thinner than two pixels.
    func line(_ units: CGFloat) -> CGFloat { max(units * unit, 0.67) }

    // The top bar: how far down it sits, how high it is (BarMeasures) and its margins to the screen's edges.
    var barTop: CGFloat { 42.3 * unit + top }
    var barHeight: CGFloat { BarMeasures.height * unit }
    var barLeading: CGFloat { bar.leading }
    var barTrailing: CGFloat { bar.trailing }
}

// A part of a screen coming in from `offset` when the screen opens; with Reduce Motion it only fades in.
struct Entrance: ViewModifier {
    let shown: Bool
    let offset: CGSize
    let delay: Double
    let calm: Bool

    func body(content: Content) -> some View {
        content
            .offset(shown || calm ? .zero : offset)
            .opacity(shown ? 1 : 0)
            .animation(calm ? .easeOut(duration: 0.25) : .spring(response: 0.5, dampingFraction: 0.86).delay(delay),
                       value: shown)
    }
}

extension AnyTransition {
    // A screen coming forward over the one it leaves, or going back into it, while that one steps back to 0.94;
    // with Reduce Motion it only fades.
    static func screen(calm: Bool) -> AnyTransition {
        calm ? .opacity : .opacity.combined(with: .scale(scale: 1.04))
    }
}

// The line where a list stands empty, after a turning wheel while what fills the list is still on its way.
struct EmptyListLine: View {
    let text: String
    let loading: Bool
    let size: CGFloat
    let color: Color

    var body: some View {
        HStack(spacing: size * 0.55) {
            if loading {
                ProgressView()
                    .tint(color)
                    .scaleEffect(size / 20)
                    .frame(width: size, height: size)
                    .transition(.opacity)
            }
            Text(text)
                .font(.system(size: size))
                .foregroundStyle(color)
                .id(text)
                .transition(.opacity)
        }
        .animation(.easeInOut(duration: 0.3), value: text)
    }
}

// The controller's buttons and what they do, on a dark pill, as the mockups draw them. `unit` is the screen's
// mockup unit, for mockups 920 high.
struct HintPill: View {
    let glyphs: [PadButton: String]
    let hints: [(PadButton, String)]
    let unit: CGFloat

    var body: some View {
        HStack(spacing: unit * 38) {
            ForEach(hints.indices, id: \.self) { index in
                HStack(spacing: unit * 16) {
                    Image(systemName: glyphs[hints[index].0] ?? "circle")
                        .resizable()
                        .scaledToFit()
                        .frame(width: unit * 32, height: unit * 32)
                    Text(hints[index].1)
                        .font(.system(size: unit * 28, weight: .medium))
                        .tracking(-unit * 0.7)
                }
                .transition(.opacity)
            }
        }
        .foregroundStyle(Color(hex: 0xebf0f8))
        .lineLimit(1)
        .padding(.horizontal, unit * 24)
        .frame(height: unit * 60)
        .background(Capsule().fill(Color(hex: 0x242830, opacity: 0.96)))
        .fixedSize()
        .animation(.easeInOut(duration: 0.2), value: hints.map(\.1))
    }
}

// A tap area at least 44 points each way around what is drawn, and at least `reach` past it. Rows stacked a short gap
// apart reach no more than `room` up and down, so their areas don't overlap.
struct MinimumHit: Shape {
    var reach: CGFloat = 0
    var room: CGFloat = .infinity

    func path(in rect: CGRect) -> Path {
        let dx = hitPad(Double(rect.width), reach: Double(reach))
        let dy = min(hitPad(Double(rect.height), reach: Double(reach)), Double(room))
        return Path(rect.insetBy(dx: -CGFloat(dx), dy: -CGFloat(dy)))
    }
}

// Buttons sink a little under a finger.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// The focused cover's ring and glow, to put behind a cover of this size. `unit` sets how far off it the ring stands.
// `corner` is the cover's own corner radius, for a ring that follows it, and `colors` run across it from the left.
struct SelectionFrame: View {
    let cover: CGSize
    let unit: CGFloat
    var corner: CGFloat?
    var colors: [UInt32] = []
    // How low a ring in `colors` lets its light fall as it breathes; nil keeps it still. The home's always breathes.
    var breathing: Float?
    // Without its line, for a screen that draws the line above the covers and SelectionLine there.
    var line = true
    // Around glass, which would let the light through.
    var hollow = false

    var body: some View {
        Group {
            if colors.isEmpty || breathing != nil {
                ZStack {
                    BreathingImage(image: HomeArt.selection(cover: cover, unit: unit, corner: corner, colors: colors,
                                                            part: .light, hollow: hollow),
                                   low: colors.isEmpty ? 0.74 : breathing ?? 1)
                    if line {
                        Image(uiImage: HomeArt.selection(cover: cover, unit: unit, corner: corner, colors: colors,
                                                         part: .shape))
                            .resizable()
                    }
                }
            } else {
                Image(uiImage: HomeArt.selection(cover: cover, unit: unit, corner: corner, colors: colors,
                                                 hollow: hollow))
                    .resizable()
            }
        }
        .padding(-HomeArt.selectionReach * unit)
        .allowsHitTesting(false)
    }
}

// A selection ring's line alone, sized as SelectionFrame is: around a cover of `cover`.
struct SelectionLine: View {
    let cover: CGSize
    let unit: CGFloat

    var body: some View {
        Image(uiImage: HomeArt.selection(cover: cover, unit: unit, part: .shape))
            .resizable()
            .padding(-HomeArt.selectionReach * unit)
            .allowsHitTesting(false)
    }
}

// An image whose light rises and falls slowly. Core Animation plays it in the render server: the app does no work
// per frame, and nothing is drawn while the home is hidden behind a game.
struct BreathingImage: UIViewRepresentable {
    let image: UIImage
    var low: Float = 0.68
    var period: CFTimeInterval = 2.6

    func makeUIView(context: Context) -> BreathingView {
        let view = BreathingView(image: image)
        view.contentMode = .scaleToFill
        view.isUserInteractionEnabled = false
        view.low = low
        view.period = period
        return view
    }

    // As a resizable image: it takes the room it is offered.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: BreathingView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: uiView.image?.size ?? .zero)
    }

    func updateUIView(_ view: BreathingView, context: Context) {
        if view.image !== image { view.image = image }
        view.breathe()
    }

    final class BreathingView: UIImageView {
        var low: Float = 0.68
        var period: CFTimeInterval = 2.6

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { breathe() }
        }

        func breathe() {
            guard !UIAccessibility.isReduceMotionEnabled else {
                layer.removeAnimation(forKey: "breathe")
                return
            }
            guard layer.animation(forKey: "breathe") == nil else { return }
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = 1
            animation.toValue = low
            animation.duration = period / 2
            animation.autoreverses = true
            animation.repeatCount = .infinity
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animation.isRemovedOnCompletion = false
            // A slow fade needs no more than 30 frames a second.
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            layer.add(animation, forKey: "breathe")
        }
    }
}

// A glass place in the top bar, with its icon, its name and its line of light.
struct BarButton: View {
    let symbol: String
    let icon: CGFloat
    let label: String
    let fill: Double
    let layout: HomeLayout
    // Its word, which a bar short of room leaves out.
    var labelShown = true
    let action: () -> Void

    var body: some View {
        let u = layout
        let grow = BarMeasures.grow, words = BarMeasures.wordGrow
        Button {
            Feedback.play(.select)
            action()
        } label: {
            HStack(spacing: u(19 * grow)) {
                Image(systemName: symbol)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.semibold)
                    .frame(width: u(icon * words), height: u(icon * words))
                if labelShown { Text(label) }
            }
            .font(.system(size: u(BarMeasures.words), weight: .medium))
            .tracking(u(-0.8 * words))
            .foregroundStyle(Color(hex: 0xfefcfb))
            .padding(.horizontal, u(30 * grow))
            .frame(height: u.barHeight)
            .background(Glass(shape: Capsule(), rim: u.line(2.5), fill: fill))
            .overlay {
                BarLine(width: u(74 * grow), colors: [Color(hex: 0xbec6ca), Color(hex: 0xf4fbff), Color(hex: 0xbec6ca)],
                        glow: Color(hex: 0xdcecf7), layout: u)
                    .offset(y: u(35 * grow))
            }
            .contentShape(MinimumHit(reach: 8))
        }
        .buttonStyle(PressStyle())
        .fixedSize()
        .accessibilityLabel(label)
    }
}

// A line of light under a place in the bar, with its glow.
struct BarLine: View {
    let width: CGFloat
    let colors: [Color]
    let glow: Color
    let layout: HomeLayout

    var body: some View {
        Capsule()
            .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
            .frame(width: width, height: layout.line(3.5))
            .background {
                Ellipse()
                    .fill(EllipticalGradient(colors: [glow.opacity(0.5), glow.opacity(0)]))
                    .frame(width: width, height: layout(26))
            }
            .allowsHitTesting(false)
    }
}

// The top bar's right end: the account with the engine's state on its picture, the time, the battery, the network and
// the controller. The account signs in, reconnects or restarts as its state asks; the rest opens quick settings.
struct StatusCapsule: View {
    // Each screen's mockup draws it its own way.
    // A game's page shows only the time, the battery and the network.
    enum Style { case home, library, page }
    static let textColor = Color(hex: 0xc5ccda)

    @ObservedObject var service: SteamService
    let padConnected: Bool
    let layout: HomeLayout
    let quick: () -> Void
    let openSignIn: () -> Void
    var style = Style.home
    // The account's name beside its picture; a bar short of room keeps only the picture.
    var nameShown = true
    @ObservedObject private var network = NetworkStatus.shared
    @State private var battery = UIDevice.current.batteryLevel
    @State private var charging = false
    // Plugging in pops the battery and lights it once; the first read after the capsule appears doesn't.
    @State private var plugPulse = false
    @State private var batteryRead = false

    private var library: Bool { style == .library }
    private var page: Bool { style == .page }
    private var white: Bool { style != .home }
    private var measures: CapsuleMeasures {
        switch style {
        case .home: return .home
        case .library: return .library
        case .page: return .page
        }
    }
    private var iconColor: Color { library ? Color(hex: 0xd4dfe9) : page ? .white : Self.textColor }

    var body: some View {
        let u = layout
        let m = measures
        HStack(spacing: 0) {
            if page {
                EmptyView()
            } else if let tap = statusTap {
                Button {
                    Feedback.play(.select)
                    tap()
                } label: {
                    account
                }
                .buttonStyle(.plain)
            } else {
                account
            }
            if library {
                Rectangle()
                    .fill(.white.opacity(0.18))
                    .frame(width: u.line(2), height: u(m.divider))
                    .padding(.leading, u(m.timeGap))
            }
            Button {
                quick()
            } label: {
                device
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Quick settings")
        }
        .font(.system(size: u(m.text), weight: white ? .semibold : .regular).monospacedDigit())
        .foregroundStyle(white ? .white : Self.textColor)
        .padding(.leading, u(m.leading))
        .padding(.trailing, u(m.trailing))
        .frame(height: u(m.height))
        .background(Glass(shape: Capsule(), rim: u.line(2.5), fill: library ? 0.1 : page ? 0.15 : 0.13))
        .fixedSize()
        .animation(.easeInOut(duration: 0.25), value: padConnected)
        .onAppear {
            UIDevice.current.isBatteryMonitoringEnabled = true
            readBattery()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            readBattery()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in
            readBattery()
        }
        .onReceive(PowerSource.minute) { _ in
            readBattery()
        }
    }

    private var account: some View {
        let u = layout
        let m = measures
        let ready = statusColor == Palette.ready
        // The home rings the picture and keeps a dot on it; the library's has only a dot when something is not ready.
        let ring = library ? nil : ready ? Color(hex: 0x64b59b) : statusColor
        let dot = !ready ? statusColor : library ? nil : Color(hex: 0x37c657)
        return HStack(spacing: u(m.nameGap)) {
            BarAvatar(avatar: service.storeState.isSignedIn ? service.avatar : nil, ring: ring, dot: dot,
                      size: u(m.avatar))
            if nameShown {
                Text(statusText)
                    .lineLimit(1)
            }
            if let action = statusAction {
                Image(systemName: action.symbol).font(.system(size: u(22 * m.glyph), weight: .bold))
            }
        }
        .frame(height: u(m.height))
        .contentShape(MinimumHit(reach: 8))
    }

    private var device: some View {
        let u = layout
        let m = measures
        return HStack(spacing: 0) {
            TimelineView(.everyMinute) { context in
                Text(context.date, format: .dateTime.hour().minute())
            }
            .tracking(u(white ? 0 : -0.7 * m.glyph))
            .padding(.leading, u(m.timeGap))
            if battery >= 0 {
                if page { percent.padding(.leading, u(m.percentGap)) }
                batteryIcon
                    .scaleEffect(m.battery * (plugPulse ? 1.18 : 1), anchor: .leading)
                    .frame(width: u(47) * m.battery, alignment: .leading)
                    .shadow(color: Palette.ready.opacity(plugPulse ? 0.9 : 0), radius: plugPulse ? 6 : 0)
                    .padding(.leading, u(m.batteryGap))
                if charging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: u(22 * m.glyph), weight: .bold))
                        .foregroundStyle(Palette.ready)
                        .padding(.leading, u(4))
                        .transition(.scale(scale: 0.1).combined(with: .opacity))
                }
                if !page { percent.padding(.leading, u(m.percentGap)) }
            }
            Group {
                if white {
                    // The system's glyph for the kind of connection; the mockup's is Wi-Fi.
                    Image(systemName: network.symbol)
                        .resizable()
                        .scaledToFit()
                        .frame(width: u(34.4 * m.glyph) * (page ? 1.07 : 1), height: u(28 * m.glyph))
                        .foregroundStyle(network.online ? iconColor : Palette.problem)
                        .accessibilityLabel(network.online ? "Online" : "Offline")
                } else {
                    signal
                }
            }
            .padding(.leading, u(m.networkGap))
            if padConnected {
                Image(systemName: "gamecontroller.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: u(m.padWidth), height: u(28 * m.glyph))
                    .foregroundStyle(iconColor)
                    .padding(.leading, u(m.padGap))
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(height: u(m.height))
        .contentShape(MinimumHit(reach: 8))
    }

    private var percent: some View {
        Text("\(Int((battery * 100).rounded()))%")
            .font(.system(size: layout(measures.percent), weight: page ? .semibold : .regular).monospacedDigit())
            .foregroundStyle(library ? Color(hex: 0x9fa9bb) : page ? .white : Self.textColor)
    }

    private var batteryIcon: some View {
        let u = layout
        let outline = Color(hex: 0x8b94a4)
        return HStack(spacing: u(1.5)) {
            RoundedRectangle(cornerRadius: u(7), style: .continuous)
                .strokeBorder(outline, lineWidth: u.line(2.7))
                .frame(width: u(42), height: u(22))
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: u(3), style: .continuous)
                        .fill(batteryTint)
                        .frame(width: u(34) * CGFloat(min(max(battery, 0.08), 1)), height: u(14))
                        .padding(.leading, u(4))
                }
            Capsule().fill(outline).frame(width: u(3.5), height: u(9))
        }
    }

    // Four bars: iOS gives an app no signal strength, only whether the device is online.
    private var signal: some View {
        let u = layout
        let g = measures.glyph
        return HStack(alignment: .bottom, spacing: u(3.4 * g)) {
            ForEach([CGFloat(10), 14.5, 19.5, 24.6], id: \.self) { height in
                RoundedRectangle(cornerRadius: u(1.5 * g))
                    .fill(network.online ? Color(hex: 0xe0e3ea) : Palette.problem.opacity(0.7))
                    .frame(width: u(6 * g), height: u(height * g))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(network.online ? "Online" : "Offline")
    }

    private func readBattery() {
        let reported = UIDevice.current.batteryLevel
        let source = PowerSource.capacity()
        battery = batteryFraction(reported: reported, current: source?.current, capacity: source?.capacity)
        if !PowerSource.logged {
            PowerSource.logged = true
            let read = source.map { "\($0.current) of \($0.capacity)" } ?? "nothing"
            service.log?("MetalDeck: battery: iOS gives \(Int((reported * 100).rounded())) %, the power source \(read)")
        }
        let now = [.charging, .full].contains(UIDevice.current.batteryState)
        guard batteryRead else {
            charging = now
            batteryRead = true
            return
        }
        guard now != charging else { return }
        if now {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.55)) {
                charging = true
                plugPulse = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                withAnimation(.easeOut(duration: 0.45)) { plugPulse = false }
            }
        } else {
            withAnimation(.easeInOut(duration: 0.3)) { charging = false }
        }
    }

    private var batteryTint: Color {
        switch batteryLevel(battery, charging: charging) {
        case .charging: return Palette.ready
        case .critical: return Palette.problem
        case .lower: return Color(red: 0.98, green: 0.55, blue: 0.18)
        case .low: return Color(red: 0.98, green: 0.82, blue: 0.25)
        case .normal: return Color(hex: 0xd7d9db)
        }
    }

    // Signed in, the account opens it, as Settings' Steam account does.
    private var statusTap: (() -> Void)? {
        statusAction?.run ?? (service.storeState.isSignedIn ? openSignIn : nil)
    }

    private var statusAction: (symbol: String, run: () -> Void)? {
        switch service.storeState {
        case .notSignedIn: return ("chevron.right", openSignIn)
        case .error: return ("arrow.clockwise", { service.connectStore() })
        case .signedIn where service.engineState == .stopped:
            return ("arrow.clockwise", { service.restartEngine() })
        default: return nil
        }
    }

    private var statusText: String {
        switch service.storeState {
        case .connecting: return "Connecting…"
        case .notSignedIn: return "Sign in"
        case .error: return "Steam offline"
        case .signedIn(let account):
            switch service.engineState {
            case .noJIT: return "Launch with JIT"
            case .stopped: return "Runtime stopped"
            case .stopping: return "Stopping…"
            default: return account
            }
        }
    }

    private var statusColor: Color {
        switch service.storeState {
        case .connecting: return Palette.waiting
        case .notSignedIn, .error: return Palette.problem
        case .signedIn:
            switch service.engineState {
            case .ready: return Palette.ready
            case .starting, .checkingJIT: return Palette.waiting
            case .stopped: return Palette.problem
            case .noJIT, .stopping: return Palette.idle
            }
        }
    }
}

// A status capsule's measures, in mockup units.
private struct CapsuleMeasures {
    let height, leading, trailing, avatar, nameGap, text: CGFloat
    let timeGap, batteryGap, percentGap, percent, networkGap, padGap, padWidth: CGFloat
    // How large the battery is drawn, and the other symbols.
    var battery: CGFloat = 1
    var glyph: CGFloat = 1
    // The line between the account and the time, where there is one.
    var divider: CGFloat = 0

    // A mockup's capsule at the bar's height with the game page's figures (BarMeasures): its places and gaps grow by
    // the height's share, its words and symbols by the words'.
    func grown() -> CapsuleMeasures {
        let g = CGFloat(BarMeasures.height) / height, w = CGFloat(BarMeasures.figures) / text
        return CapsuleMeasures(height: height * g, leading: leading * g, trailing: trailing * g, avatar: avatar * g,
                               nameGap: nameGap * g, text: text * w, timeGap: timeGap * g, batteryGap: batteryGap * g,
                               percentGap: percentGap * g, percent: percent * w, networkGap: networkGap * g,
                               padGap: padGap * g, padWidth: padWidth * w, battery: battery * w, glyph: glyph * w,
                               divider: divider * g)
    }

    static let home = CapsuleMeasures(height: 73.5, leading: 10.5, trailing: 25, avatar: 53.5, nameGap: 15,
                                      text: 29.4, timeGap: 32, batteryGap: 21.5, percentGap: 10, percent: 29.4,
                                      networkGap: 21, padGap: 19, padWidth: 39).grown()
    static let library = CapsuleMeasures(height: 71.4, leading: 9, trailing: 30.8, avatar: 54.8, nameGap: 14,
                                         text: 32.7, timeGap: 25.2, batteryGap: 25.2, percentGap: 11.2, percent: 27.1,
                                         networkGap: 23.8, padGap: 26.3, padWidth: 40, divider: 33.6).grown()
    // The game page's mockup, measured in its own units and given here in the home's (1.2228 to one).
    static let page = CapsuleMeasures(height: 83.1, leading: 31.8, trailing: 39.2, avatar: 0, nameGap: 0, text: 37.9,
                                      timeGap: 0, batteryGap: 8.6, percentGap: 39.1, percent: 37.9, networkGap: 31.8,
                                      padGap: 26.9, padWidth: 47, battery: 1.39)
}

private struct BarAvatar: View {
    let avatar: URL?
    let ring: Color?
    let dot: Color?
    let size: CGFloat
    @State private var image: CGImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        ZStack {
            // Inside a ring, a dark gap keeps the picture off it.
            Circle().fill(ring == nil ? .white.opacity(0.1) : Color(hex: 0x10362f))
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size * (ring == nil ? 1 : 0.8), height: size * (ring == nil ? 1 : 0.8))
                    .clipShape(Circle())
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.45))
                    .foregroundStyle(Palette.secondary)
            }
        }
        .frame(width: size, height: size)
        .overlay {
            if let ring { Circle().strokeBorder(ring, lineWidth: size * 0.07) }
        }
        .overlay {
            if let dot {
                Circle()
                    .fill(dot)
                    .frame(width: size * 0.25, height: size * 0.25)
                    .padding(size * 0.055)
                    .background(Circle().fill(Color(hex: 0x252d3b)))
                    .offset(x: size * 0.35, y: size * 0.35)
            }
        }
        .task(id: avatar) {
            guard let avatar, let file = await RemoteImages.shared.file(for: avatar) else {
                image = nil
                return
            }
            image = await ArtLoader.shared.image(file, maxPixel: Int(size * scale))
        }
    }
}

// Whether the device is online, for the capsule's signal and Play's question.
final class NetworkStatus: ObservableObject {
    static let shared = NetworkStatus()
    @Published private(set) var online = true
    @Published private(set) var symbol = "wifi"
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            let symbol = !online ? "wifi.slash" : path.usesInterfaceType(.wifi) ? "wifi"
                : path.usesInterfaceType(.cellular) ? "cellularbars" : "network"
            DispatchQueue.main.async {
                self?.online = online
                self?.symbol = symbol
            }
        }
        monitor.start(queue: DispatchQueue(label: "MetalDeck.network", qos: .utility))
    }

    deinit { monitor.cancel() }
}

// The battery as the status bar shows it, from IOKit's power sources, which iOS leaves out of its SDK.
@MainActor
enum PowerSource {
    private typealias CopyInfo = @convention(c) () -> Unmanaged<CFTypeRef>?
    private typealias CopyList = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias Describe = @convention(c) (CFTypeRef, CFTypeRef) -> Unmanaged<CFDictionary>?

    private static let functions: (info: CopyInfo, list: CopyList, describe: Describe)? = {
        guard let kit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
              let info = dlsym(kit, "IOPSCopyPowerSourcesInfo"),
              let list = dlsym(kit, "IOPSCopyPowerSourcesList"),
              let describe = dlsym(kit, "IOPSGetPowerSourceDescription")
        else { return nil }
        return (unsafeBitCast(info, to: CopyInfo.self), unsafeBitCast(list, to: CopyList.self),
                unsafeBitCast(describe, to: Describe.self))
    }()

    // iOS only sends a level change every 5 %, so the capsule reads the source once a minute as well.
    static let minute = Timer.publish(every: 60, on: .main, in: .common).autoconnect()
    static var logged = false

    static func capacity() -> (current: Int, capacity: Int)? {
        guard let functions, let info = functions.info()?.takeRetainedValue(),
              let sources = functions.list(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in sources {
            guard let description = functions.describe(info, source)?.takeUnretainedValue() as? [String: Any],
                  let current = description["Current Capacity"] as? Int,
                  let capacity = description["Max Capacity"] as? Int
            else { continue }
            return (current, capacity)
        }
        return nil
    }
}
