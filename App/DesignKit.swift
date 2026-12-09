import Network
import SwiftUI
import UIKit

// What the home's screens draw with. Sizes are in the units of the 2000 by 1125 mockup the home follows. The screen's
// height sets the unit; what the mockup holds to the left or right edge stays there, and a wider screen's extra room
// goes between.
struct HomeLayout {
    let size: CGSize
    let unit: CGFloat
    // Where the content starts and, from the right edge, ends.
    let column: CGFloat
    // Added above everything where the top of the screen is taken.
    let top: CGFloat

    init(size: CGSize, insets: EdgeInsets) {
        self.size = size
        unit = min(size.height / 1125, size.width / 2000)
        column = max(198 * unit, max(insets.leading, insets.trailing) + 4)
        top = max(insets.top - 30 * unit, 0)
    }

    func callAsFunction(_ units: CGFloat) -> CGFloat { units * unit }

    func callAsFunction(_ units: CGSize) -> CGSize {
        CGSize(width: units.width * unit, height: units.height * unit)
    }

    // A rule or a rim, never thinner than two pixels.
    func line(_ units: CGFloat) -> CGFloat { max(units * unit, 0.67) }

    // The top bar: how far down it sits, how high it is and its margins to the screen's edges.
    var barTop: CGFloat { 42.3 * unit + top }
    var barHeight: CGFloat { 73.5 * unit }
    var barLeading: CGFloat { column - 112.5 * unit }
    var barTrailing: CGFloat { column - 115 * unit }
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
struct SelectionFrame: View {
    let cover: CGSize
    let unit: CGFloat

    var body: some View {
        Image(uiImage: HomeArt.selection(cover: cover, unit: unit))
            .resizable()
            .padding(-HomeArt.selectionReach * unit)
            .allowsHitTesting(false)
    }
}

// A glass place in the top bar, with its icon, its name and its line of light.
struct BarButton: View {
    let symbol: String
    let icon: CGFloat
    let label: String
    let fill: Double
    let layout: HomeLayout
    let action: () -> Void

    var body: some View {
        let u = layout
        Button {
            Feedback.play(.select)
            action()
        } label: {
            HStack(spacing: u(19)) {
                Image(systemName: symbol)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.semibold)
                    .frame(width: u(icon), height: u(icon))
                Text(label)
            }
            .font(.system(size: u(31), weight: .medium))
            .foregroundStyle(Color(hex: 0xfefcfb))
            .padding(.horizontal, u(30))
            .frame(height: u.barHeight)
            .background(Glass(shape: Capsule(), rim: u.line(2.5), fill: fill))
            .overlay {
                BarLine(width: u(74), colors: [Color(hex: 0xbec6ca), Color(hex: 0xf4fbff), Color(hex: 0xbec6ca)],
                        glow: Color(hex: 0xdcecf7), layout: u)
                    .offset(y: u(35))
            }
            .contentShape(Rectangle().inset(by: -8))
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
    static let textColor = Color(hex: 0xc5ccda)

    @ObservedObject var service: SteamService
    let padConnected: Bool
    let layout: HomeLayout
    let quick: () -> Void
    let openSignIn: () -> Void
    @StateObject private var network = NetworkStatus()
    @State private var battery = UIDevice.current.batteryLevel
    @State private var charging = false
    // Plugging in pops the battery and lights it once; the first read after the capsule appears doesn't.
    @State private var plugPulse = false
    @State private var batteryRead = false

    var body: some View {
        let u = layout
        HStack(spacing: 0) {
            if let tap = statusTap {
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
            Button {
                quick()
            } label: {
                device
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Quick settings")
        }
        .font(.system(size: u(29.4)).monospacedDigit())
        .foregroundStyle(Self.textColor)
        .padding(.leading, u(10.5))
        .padding(.trailing, u(25))
        .frame(height: u.barHeight)
        .background(Glass(shape: Capsule(), rim: u.line(2.5), fill: 0.13))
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
    }

    private var account: some View {
        let u = layout
        let ready = statusColor == Palette.ready
        return HStack(spacing: u(15)) {
            BarAvatar(avatar: service.storeState.isSignedIn ? service.avatar : nil,
                      ring: ready ? Color(hex: 0x64b59b) : statusColor,
                      dot: ready ? Color(hex: 0x37c657) : statusColor, size: u(53.5))
            Text(statusText)
                .lineLimit(1)
            if let action = statusAction {
                Image(systemName: action.symbol).font(.system(size: u(22), weight: .bold))
            }
        }
        .frame(height: u.barHeight)
        .contentShape(Rectangle().inset(by: -8))
    }

    private var device: some View {
        let u = layout
        return HStack(spacing: 0) {
            TimelineView(.everyMinute) { context in
                Text(context.date, format: .dateTime.hour().minute())
            }
            .padding(.leading, u(36))
            if battery >= 0 {
                batteryIcon
                    .scaleEffect(plugPulse ? 1.18 : 1)
                    .shadow(color: Palette.ready.opacity(plugPulse ? 0.9 : 0), radius: plugPulse ? 6 : 0)
                    .padding(.leading, u(26))
                if charging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: u(22), weight: .bold))
                        .foregroundStyle(Palette.ready)
                        .padding(.leading, u(4))
                        .transition(.scale(scale: 0.1).combined(with: .opacity))
                }
                Text("\(Int((battery * 100).rounded()))%")
                    .padding(.leading, u(13))
            }
            signal
                .padding(.leading, u(24))
            if padConnected {
                Image(systemName: "gamecontroller.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: u(39), height: u(28))
                    .padding(.leading, u(22))
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(height: u.barHeight)
        .contentShape(Rectangle().inset(by: -8))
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
        return HStack(alignment: .bottom, spacing: u(3.4)) {
            ForEach([CGFloat(10), 14.5, 19.5, 24.6], id: \.self) { height in
                RoundedRectangle(cornerRadius: u(1.5))
                    .fill(network.online ? Color(hex: 0xe0e3ea) : Palette.problem.opacity(0.7))
                    .frame(width: u(6), height: u(height))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(network.online ? "Online" : "Offline")
    }

    private func readBattery() {
        battery = UIDevice.current.batteryLevel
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

private struct BarAvatar: View {
    let avatar: URL?
    let ring: Color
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
                    .frame(width: size * 0.86, height: size * 0.86)
                    .clipShape(Circle())
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.45))
                    .foregroundStyle(Palette.secondary)
            }
        }
        .frame(width: size, height: size)
        .overlay(Circle().strokeBorder(ring, lineWidth: size * 0.06))
        .overlay {
            Circle()
                .fill(dot)
                .frame(width: size * 0.25, height: size * 0.25)
                .padding(size * 0.055)
                .background(Circle().fill(Color(hex: 0x252d3b)))
                .offset(x: size * 0.35, y: size * 0.35)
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

// Whether the device is online, for the capsule's signal.
private final class NetworkStatus: ObservableObject {
    @Published private(set) var online = true
    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            DispatchQueue.main.async { self?.online = online }
        }
        monitor.start(queue: DispatchQueue(label: "MetalDeck.network", qos: .utility))
    }

    deinit { monitor.cancel() }
}
