import SwiftUI
import UIKit

// What the PS menu and quick settings draw with. Sizes are in pixels of the 2991 by 1376 mockups they follow, a
// landscape phone's shape.
struct MenuLayout {
    let unit: CGFloat
    let insets: EdgeInsets

    init(size: CGSize, insets: EdgeInsets) {
        unit = min(size.height / 1376, size.width / 2991)
        self.insets = insets
    }

    func callAsFunction(_ units: CGFloat) -> CGFloat { units * unit }

    // A rule, never thinner than two pixels.
    func line(_ units: CGFloat) -> CGFloat { max(units * unit, 0.67) }

    // How far the side menu moves right to clear a notch or Dynamic Island wider than the mockup's margin.
    var leadingShift: CGFloat { max(insets.leading + 12 - 254 * unit, 0) }

    // How far quick settings' rows keep from the right edge, for the same reason.
    var trailingMargin: CGFloat { max(insets.trailing + 12, 83 * unit) }

    var sideMenuWidth: CGFloat { 1272 * unit + leadingShift }
    var quickWidth: CGFloat { (1286 + 40) * unit + trailingMargin }
}

// A light blur of what is behind, the game or the home, without the grey tint SwiftUI's materials lay over theirs:
// UIKit's dark blur held part of the way in, its tint views hidden.
struct MenuBlur: UIViewRepresentable {
    let shown: Bool
    // Over a game the home view fades in around it: the blur waits for it.
    let delay: CFTimeInterval
    // How far into UIKit's dark blur: the menus' light blur is 0.11, a question's is the whole of it.
    var strength: CGFloat = 0.11

    func makeUIView(context: Context) -> BlurView { BlurView(strength: strength) }

    func updateUIView(_ view: BlurView, context: Context) {
        view.set(shown: shown, delay: delay)
    }

    final class BlurView: UIView {
        private let strength: CGFloat
        private static let length: CGFloat = 0.2
        private var effectView: UIVisualEffectView?
        private var animator: UIViewPropertyAnimator?
        private var link: CADisplayLink?
        private var shown = false
        private var amount: CGFloat = 0
        private var startsAt: CFTimeInterval = 0
        private var resets = 0

        init(strength: CGFloat) {
            self.strength = strength
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            // A paused animator does not survive the app leaving the screen.
            NotificationCenter.default.addObserver(self, selector: #selector(restore),
                                                   name: UIApplication.didBecomeActiveNotification, object: nil)
        }

        required init?(coder: NSCoder) { nil }

        func set(shown: Bool, delay: CFTimeInterval) {
            guard shown != self.shown else { return }
            self.shown = shown
            resets = 0
            startsAt = CACurrentMediaTime() + (shown ? delay : 0)
            if window != nil { run() }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                tearDown()
            } else if shown {
                run()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            effectView?.frame = bounds
            hideTint()
        }

        @objc private func restore() {
            guard window != nil, effectView != nil else { return }
            tearDown()
            startsAt = CACurrentMediaTime()
            if shown { run() }
        }

        private func run() {
            guard link == nil, shown || effectView != nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(step))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        // Drawn: on screen, and not in or under a view that is hidden or still fading in.
        private var drawn: Bool {
            var view: UIView? = self
            while let current = view {
                if current.isHidden || (current.layer.presentation()?.opacity ?? Float(current.alpha)) < 0.99 {
                    return false
                }
                view = current.superview
            }
            return window != nil
        }

        @objc private func step(_ link: CADisplayLink) {
            guard CACurrentMediaTime() >= startsAt else { return }
            // UIKit finishes at once an animation in a view it is not drawing, which leaves the blur at full strength.
            if shown && effectView == nil {
                if drawn || CACurrentMediaTime() - startsAt > 1.5 { build() }
                return
            }
            let target = shown ? strength : 0
            let move = CGFloat(link.targetTimestamp - link.timestamp) / Self.length * strength
            amount = amount < target ? min(amount + move, target) : max(amount - move, target)
            animator?.fractionComplete = amount
            if let animator, abs(animator.fractionComplete - amount) > 0.05, resets < 3 {
                resets += 1
                fputs("MetalDeck: the menu's blur read \(animator.fractionComplete), not \(amount): built again\n", stderr)
                tearDown()
                run()
                return
            }
            guard amount == target else { return }
            self.link?.invalidate()
            self.link = nil
            if !shown { tearDown() }
        }

        private func build() {
            guard effectView == nil else { return }
            let view = UIVisualEffectView(effect: nil)
            view.frame = bounds
            addSubview(view)
            let animator = UIViewPropertyAnimator(duration: 1, curve: .linear) {
                view.effect = UIBlurEffect(style: .dark)
            }
            animator.pausesOnCompletion = true
            animator.pauseAnimation()
            animator.fractionComplete = amount
            effectView = view
            self.animator = animator
            hideTint()
        }

        // Releasing a paused animator is an error: it is stopped first.
        private func tearDown() {
            link?.invalidate()
            link = nil
            animator?.stopAnimation(true)
            animator = nil
            effectView?.removeFromSuperview()
            effectView = nil
            amount = 0
        }

        // The effect view draws its blur in the view whose layer is a backdrop layer; the others colour it.
        private func hideTint() {
            guard let effectView else { return }
            for view in effectView.subviews where view !== effectView.contentView
                && !String(describing: type(of: view.layer)).contains("Backdrop") {
                view.isHidden = true
            }
        }
    }
}

// The aimed row: a blue plate with a short line on its left.
struct FocusPlate: View {
    let colors: [Color]
    // From the plate's left edge to the line.
    let inset: CGFloat
    let layout: MenuLayout

    static let side: [Color] = [Color(hex: 0x1c3259), Color(hex: 0x193057)]
    static let panel: [Color] = [Color(hex: 0x132344), Color(hex: 0x142346)]

    var body: some View {
        let u = layout
        RoundedRectangle(cornerRadius: u(32), style: .continuous)
            .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Color(hex: 0x1c74e3))
                    .frame(width: u(11), height: u(76))
                    .padding(.leading, u(inset))
            }
            .allowsHitTesting(false)
    }
}

// The connected controller's own button symbols and what each does here, in a translucent pill. Each mockup draws it
// its own size and its own light text.
struct MenuHints: View {
    struct Measures {
        let height, leading, trailing, glyph, gap, spacing, text: CGFloat
        let fill: Double
        let ink: UInt32

        static let side = Measures(height: 116, leading: 52, trailing: 50, glyph: 58, gap: 24.5, spacing: 60, text: 45,
                                   fill: 0.09, ink: 0xcdd0d7)
        static let panel = Measures(height: 89, leading: 36, trailing: 36, glyph: 49, gap: 24, spacing: 56.5, text: 41,
                                    fill: 0.11, ink: 0xd9e0e9)
    }

    let glyphs: [PadButton: String]
    let hints: [(PadButton, String)]
    let measures: Measures
    let layout: MenuLayout

    var body: some View {
        let u = layout
        let m = measures
        HStack(spacing: u(m.spacing)) {
            ForEach(hints.indices, id: \.self) { index in
                let (button, label) = hints[index]
                HStack(spacing: u(m.gap)) {
                    Image(systemName: glyphs[button] ?? "circle")
                        .resizable()
                        .scaledToFit()
                        .frame(width: u(m.glyph), height: u(m.glyph))
                    Text(label)
                        .font(.system(size: u(m.text), weight: .medium))
                        .fixedSize()
                        .id(label)
                        .transition(.opacity)
                }
            }
        }
        .foregroundStyle(Color(hex: m.ink))
        .padding(.leading, u(m.leading))
        .padding(.trailing, u(m.trailing))
        .frame(height: u(m.height))
        .background(Capsule().fill(Color(hex: 0xe2e8f6, opacity: m.fill)))
        .animation(.easeOut(duration: 0.2), value: hints.map(\.1))
        .allowsHitTesting(false)
    }
}

// The time and the battery, plain, over the side menu's game.
struct MenuClock: View {
    let layout: MenuLayout
    @State private var battery = UIDevice.current.batteryLevel

    var body: some View {
        let u = layout
        HStack(spacing: u(41.5)) {
            TimelineView(.everyMinute) { context in
                Text(context.date, format: .dateTime.hour().minute())
            }
            if battery >= 0 {
                Circle()
                    .fill(Color(hex: 0xbdbebd))
                    .frame(width: u(11), height: u(11))
                    .offset(y: u(2))
                Text("\(Int((battery * 100).rounded()))%")
            }
        }
        .font(.system(size: u(41), weight: .medium))
        .foregroundStyle(Color(hex: 0xd4d6d9))
        .fixedSize()
        .onAppear {
            UIDevice.current.isBatteryMonitoringEnabled = true
            battery = UIDevice.current.batteryLevel
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in
            battery = UIDevice.current.batteryLevel
        }
        .allowsHitTesting(false)
    }
}

// The account's picture, with the runtime's state on it.
private struct MenuAvatar: View {
    let avatar: URL?
    let dot: Color
    let size: CGFloat
    @State private var image: CGImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        ZStack {
            Circle().fill(.white.opacity(0.1))
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .transition(.opacity)
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.45))
                    .foregroundStyle(Color(hex: 0x91969f))
            }
        }
        .frame(width: size, height: size)
        .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: max(size * 0.02, 0.67)))
        .overlay(alignment: .bottomTrailing) {
            Circle()
                .fill(dot)
                .frame(width: size * 0.24, height: size * 0.24)
                .padding(size * 0.05)
                .background(Circle().fill(Color(hex: 0x12161f)))
                .offset(x: size * 0.03, y: size * 0.03)
        }
        .task(id: avatar) {
            guard let avatar, let file = await RemoteImages.shared.file(for: avatar) else {
                image = nil
                return
            }
            let loaded = await ArtLoader.shared.image(file, maxPixel: Int(size * scale))
            withAnimation(.easeOut(duration: 0.25)) { image = loaded }
        }
    }
}

// Away from a game the side menu opens on the account: its picture, its name and what the runtime is doing. A touch
// signs in, reconnects, restarts the runtime or opens the account, as the top bar's account does.
struct MenuAccount: View {
    @ObservedObject var service: SteamService
    let layout: MenuLayout
    let action: () -> Void

    var body: some View {
        let u = layout
        let line = status
        Button(action: action) {
            HStack(spacing: u(35)) {
                MenuAvatar(avatar: service.storeState.isSignedIn ? service.avatar : nil, dot: line.color, size: u(116))
                VStack(alignment: .leading, spacing: u(2)) {
                    Text(name)
                        .font(.system(size: u(54), weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(line.text)
                        .font(.system(size: u(41)))
                        .foregroundStyle(Color(hex: 0x91969f))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .frame(width: u(896), height: u(120), alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .animation(.easeOut(duration: 0.2), value: line.text)
    }

    private var name: String {
        switch service.storeState {
        case .signedIn(let account): return account
        case .notSignedIn: return "Not signed in"
        case .connecting, .error: return "Steam"
        }
    }

    private var status: (text: String, color: Color) {
        switch service.storeState {
        case .connecting: return ("Connecting…", Palette.waiting)
        case .notSignedIn: return ("Sign in to Steam", Palette.problem)
        case .error: return ("Offline · tap to reconnect", Palette.problem)
        case .signedIn:
            switch service.engineState {
            case .ready: return ("Online · runtime ready", Palette.ready)
            case .starting, .checkingJIT: return ("Starting the runtime…", Palette.waiting)
            case .noJIT: return ("Launch with JIT", Palette.idle)
            case .stopped: return ("Runtime stopped · tap to restart", Palette.problem)
            case .stopping: return ("Stopping the runtime…", Palette.idle)
            }
        }
    }
}

struct MenuStatusItem {
    let label: String
    let value: String
    var tint: Color?
}

// Real figures under the rows, where the hint pill stands when no controller is connected: they are read again every
// few seconds.
struct MenuStatus: View {
    let items: () -> [MenuStatusItem]
    let layout: MenuLayout

    var body: some View {
        let u = layout
        TimelineView(.periodic(from: .now, by: 3)) { _ in
            let list = items()
            HStack(spacing: 0) {
                ForEach(list.indices, id: \.self) { index in
                    if index > 0 {
                        Rectangle().fill(.white.opacity(0.1)).frame(width: u.line(2), height: u(56))
                    }
                    VStack(alignment: .leading, spacing: u(3)) {
                        Text(list[index].label.uppercased())
                            .font(.system(size: u(31), weight: .semibold))
                            .tracking(u(2.2))
                            .foregroundStyle(Color(hex: 0x7d8393))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Text(list[index].value)
                            .font(.system(size: u(44), weight: .semibold))
                            .foregroundStyle(list[index].tint ?? Color(hex: 0xe3e6eb))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .padding(.leading, u(index == 0 ? 52 : 34))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(width: u(977), height: u(116))
            .background(Capsule().fill(Color(hex: 0xe2e8f6, opacity: 0.09)))
        }
        .allowsHitTesting(false)
    }
}
