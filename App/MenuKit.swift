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
    // Over a game the home view fades in around it, and an effect view under a see-through view draws no blur.
    let delay: CFTimeInterval

    func makeUIView(context: Context) -> BlurView { BlurView() }

    func updateUIView(_ view: BlurView, context: Context) {
        view.set(shown: shown, delay: delay)
    }

    final class BlurView: UIView {
        private static let strength: CGFloat = 0.1
        private static let length: CGFloat = 0.2
        private var effectView: UIVisualEffectView?
        private var animator: UIViewPropertyAnimator?
        private var link: CADisplayLink?
        private var shown = false
        private var amount: CGFloat = 0
        private var startsAt: CFTimeInterval = 0

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            // A paused animator does not survive the app leaving the screen.
            NotificationCenter.default.addObserver(self, selector: #selector(restore),
                                                   name: UIApplication.didBecomeActiveNotification, object: nil)
        }

        required init?(coder: NSCoder) { nil }

        func set(shown: Bool, delay: CFTimeInterval) {
            guard shown != self.shown else { return }
            self.shown = shown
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
            if shown {
                amount = Self.strength
                build()
            }
        }

        private func run() {
            if shown { build() }
            guard link == nil, effectView != nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(step))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        @objc private func step(_ link: CADisplayLink) {
            guard CACurrentMediaTime() >= startsAt else { return }
            let target = shown ? Self.strength : 0
            let move = CGFloat(link.targetTimestamp - link.timestamp) / Self.length * Self.strength
            amount = amount < target ? min(amount + move, target) : max(amount - move, target)
            animator?.fractionComplete = amount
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

// The connected controller's own button symbols and what each does here, in a pill. Each mockup draws it its own size.
struct MenuHints: View {
    struct Measures {
        let height, leading, trailing, glyph, gap, spacing, text: CGFloat
        let fill: Double

        static let side = Measures(height: 116, leading: 52, trailing: 50, glyph: 60, gap: 26, spacing: 60, text: 45,
                                   fill: 0.09)
        static let panel = Measures(height: 89, leading: 36, trailing: 36, glyph: 49, gap: 24, spacing: 56, text: 41,
                                    fill: 0.11)
    }

    @ObservedObject var pad: PadInput
    let hints: [(PadButton, String)]
    let measures: Measures
    let layout: MenuLayout

    var body: some View {
        let u = layout
        let m = measures
        if pad.connected {
            HStack(spacing: u(m.spacing)) {
                ForEach(hints.indices, id: \.self) { index in
                    let (button, label) = hints[index]
                    HStack(spacing: u(m.gap)) {
                        Image(systemName: pad.glyphs[button] ?? "circle")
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
            .foregroundStyle(Color(hex: 0xd7dae1))
            .padding(.leading, u(m.leading))
            .padding(.trailing, u(m.trailing))
            .frame(height: u(m.height))
            .background(Capsule().fill(Color(hex: 0xe2e8f6, opacity: m.fill)))
            .animation(.easeOut(duration: 0.2), value: hints.map(\.1))
            .allowsHitTesting(false)
        }
    }
}

// The time and the battery, plain, over the side menu's game.
struct MenuClock: View {
    let layout: MenuLayout
    @State private var battery = UIDevice.current.batteryLevel

    var body: some View {
        let u = layout
        HStack(spacing: u(43)) {
            TimelineView(.everyMinute) { context in
                Text(context.date, format: .dateTime.hour().minute())
            }
            if battery >= 0 {
                Circle()
                    .fill(Color(hex: 0xbdbebd))
                    .frame(width: u(11), height: u(11))
                Text("\(Int((battery * 100).rounded()))%")
            }
        }
        .font(.system(size: u(43), weight: .medium))
        .foregroundStyle(Color(hex: 0xe4e6e9))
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
