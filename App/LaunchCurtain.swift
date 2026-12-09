import SwiftUI
import UIKit

// A game starting: its picture grows from where it stood on screen to the whole screen and stays there, saying it
// starts, until the game's first image. The home then fades away to the game with the picture on it; a start that
// fails or a game that closes first takes the picture back down to where it came from.
struct LaunchShow: Equatable {
    let id = UUID()
    let game: UInt32
    // Where the game's picture stood in the window, and what it showed; nil when none was on screen.
    let from: LaunchPlace?
    var back = false
}

struct LaunchPlace: Equatable {
    let rect: CGRect
    let corner: CGFloat
    let art: LaunchArt
}

struct LaunchArt: Equatable {
    let url: URL?
    // The side the picture is decoded at where it stands, so the same decoded image serves.
    let side: CGFloat
    // Under the game page's night gradient.
    var shaded = false
}

extension HomeState {
    // A launch raises the curtain from the game's picture where it stands. One that stops short takes it back down;
    // one that reached the game leaves it to fade away with the home, then drops it.
    func launchChanged(_ launching: UInt32?, playing: UInt32?) {
        if let launching {
            guard launchShow?.game != launching || launchShow?.back == true else { return }
            launchShow = LaunchShow(game: launching, from: LaunchSources.shared.place(for: launching))
        } else if let show = launchShow, !show.back {
            if playing == show.game {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    if self?.launchShow?.id == show.id { self?.launchShow = nil }
                }
            } else {
                launchShow?.back = true
            }
        }
    }
}

// The pictures a game can start from, each standing where its picture is drawn: the focused cover on the home, the
// picked one in the library, the game page's hero, the launch options' cover. The topmost one shown wins.
@MainActor
final class LaunchSources {
    static let shared = LaunchSources()
    private let probes = NSHashTable<LaunchProbe.ProbeView>.weakObjects()

    func add(_ probe: LaunchProbe.ProbeView) {
        probes.add(probe)
    }

    func place(for game: UInt32) -> LaunchPlace? {
        let shown = probes.allObjects.filter { $0.game == game && $0.window != nil }
        guard let top = shown.max(by: { $0.depth < $1.depth }), let window = top.window else { return nil }
        return LaunchPlace(rect: top.convert(top.bounds, to: window), corner: top.corner, art: top.art)
    }
}

struct LaunchProbe: UIViewRepresentable {
    let game: UInt32
    // Which one wins when the game's picture is drawn in several places: the higher, drawn over the others.
    let depth: Int
    let corner: CGFloat
    let art: LaunchArt

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        LaunchSources.shared.add(view)
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.game = game
        view.depth = depth
        view.corner = corner
        view.art = art
    }

    final class ProbeView: UIView {
        var game: UInt32 = 0
        var depth = 0
        var corner: CGFloat = 0
        var art = LaunchArt(url: nil, side: 0)
    }
}

// Over the home and its screens, under the menus, notices and questions.
struct LaunchCurtain: View {
    let show: LaunchShow
    let game: Game?
    @ObservedObject var service: SteamService
    // Once it has gone back down.
    let gone: () -> Void
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.displayScale) private var scale
    @State private var source: CGImage?
    @State private var hero: CGImage?
    @State private var poster: CGImage?
    @State private var haze: CGImage?
    @State private var logo: CGImage?
    @State private var open = false

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let origin = geometry.frame(in: .global).origin
            let from = show.from.map { $0.rect.offsetBy(dx: -origin.x, dy: -origin.y) }
            let u = HomeLayout(size: size, insets: EdgeInsets())
            ZStack(alignment: .topLeading) {
                Color.black
                    .opacity(open ? 1 : 0)
                    .animation(.easeOut(duration: open ? 0.35 : 0.3), value: open)
                picture(size)
                if let from, let place = show.from, !calm {
                    card(place, from: from, size: size)
                }
                words(size, u)
            }
            .frame(width: size.width, height: size.height)
            .task(id: show.id) { await raise(size) }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture {}
        .onChange(of: show.back) { back in
            guard back else { return }
            withAnimation(calm ? .easeOut(duration: 0.3) : .spring(response: 0.5, dampingFraction: 1)) { open = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { gone() }
        }
    }

    private var posterMode: Bool { hero == nil && game?.art.hero == nil }

    // The picture it shows once open: the game's hero, or its cover standing over a haze of its own colours.
    @ViewBuilder
    private func picture(_ size: CGSize) -> some View {
        Group {
            if let hero {
                Image(decorative: hero, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } else if posterMode {
                ZStack(alignment: .topLeading) {
                    if let haze {
                        Image(decorative: haze, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: size.width, height: size.height)
                    }
                    Color.black.opacity(0.45)
                    if let poster {
                        let card = posterRect(size)
                        Image(decorative: poster, scale: 1)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: card.width, height: card.height)
                            .clipShape(RoundedRectangle(cornerRadius: card.width * 0.075, style: .continuous))
                            .offset(x: card.minX, y: card.minY)
                    }
                }
            }
        }
        .scaleEffect(open || calm ? 1 : 1.06)
        .opacity(open ? 1 : 0)
        .animation(open ? .easeOut(duration: 0.45).delay(calm ? 0 : 0.2) : .easeIn(duration: 0.25), value: open)
    }

    // The game's picture as it stood, growing to cover the screen, or to the poster's cover, then giving way.
    private func card(_ place: LaunchPlace, from: CGRect, size: CGSize) -> some View {
        let toPoster = posterMode && from.height > from.width
        let target = toPoster ? posterRect(size) : CGRect(x: 0, y: 0, width: size.width, height: size.height)
        let grow = toPoster ? target.height / max(from.height, 1)
            : max(size.width / max(from.width, 1), size.height / max(from.height, 1)) * 1.02
        let given = open && (hero != nil || (toPoster && poster != nil))
        return ZStack {
            if let source {
                Image(decorative: source, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if place.art.url == nil, let game {
                GeneratedTile(game: game)
            }
            if place.art.shaded {
                LinearGradient(stops: [.init(color: Self.night.opacity(0), location: 0.6),
                                       .init(color: Self.night.opacity(0.55), location: 0.78),
                                       .init(color: Self.night, location: 0.95)],
                               startPoint: .top, endPoint: .bottom)
                    .opacity(open ? 0 : 1)
            }
        }
        .frame(width: from.width, height: from.height)
        .clipShape(RoundedRectangle(cornerRadius: place.corner, style: .continuous))
        .opacity(given ? 0 : 1)
        .animation(.easeOut(duration: 0.25).delay(open ? 0.4 : 0), value: given)
        .scaleEffect(open ? grow : 1)
        .offset(x: from.minX + (open ? target.midX - from.midX : 0), y: from.minY + (open ? target.midY - from.midY : 0))
    }

    // The logo, or the name, then Starting and what the game is doing, all over a shade at the foot.
    private func words(_ size: CGSize, _ u: HomeLayout) -> some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(stops: [.init(color: .black.opacity(0), location: 0.45),
                                   .init(color: .black.opacity(0.78), location: 1)],
                           startPoint: .top, endPoint: .bottom)
            if !posterMode {
                Group {
                    if let logo {
                        Image(decorative: logo, scale: 1)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: size.width * 0.42, maxHeight: size.height * 0.26)
                    } else if game?.art.logo == nil, let game {
                        Text(game.name)
                            .font(.system(size: u(70), weight: .bold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .frame(maxWidth: size.width * 0.6)
                    }
                }
                .position(x: size.width / 2, y: size.height * 0.4)
            }
            HStack(alignment: .lastTextBaseline, spacing: u(4)) {
                Text("Starting")
                    .font(.system(size: u(40), weight: .semibold))
                    .foregroundStyle(.white)
                StartingDots(diameter: u(8), gap: u(8))
                    .frame(width: u(40), height: u(8))
            }
            .position(x: size.width / 2, y: size.height * 0.84)
            if let line = service.loading {
                Text(line)
                    .font(.system(size: u(25)))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: size.width * 0.8)
                    .contentTransition(.opacity)
                    .animation(.easeOut(duration: 0.3), value: line)
                    .position(x: size.width / 2, y: size.height * 0.9)
                    .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height)
        .opacity(open ? 1 : 0)
        .animation(open ? .easeOut(duration: 0.35).delay(calm ? 0 : 0.45) : .easeIn(duration: 0.15), value: open)
    }

    // The poster's cover: two thirds of the screen high, a little above the middle.
    private func posterRect(_ size: CGSize) -> CGRect {
        let height = size.height * 0.62, width = height * 2 / 3
        return CGRect(x: (size.width - width) / 2, y: size.height * 0.42 - height / 2, width: width, height: height)
    }

    private static let night = Color(hex: 0x0c141d)

    // The picture it grows from first, so it starts from the very image on screen; the rest as it comes.
    private func raise(_ size: CGSize) async {
        let pixels = { (side: CGFloat) in Int(side * scale) }
        if let place = show.from, let url = place.art.url {
            source = await ArtLoader.shared.image(url, maxPixel: pixels(place.art.side))
        }
        withAnimation(calm ? .easeOut(duration: 0.3) : .spring(response: 0.6, dampingFraction: 0.92)) { open = true }
        guard let game else { return }
        if let url = game.art.hero {
            let image = await ArtLoader.shared.image(url, maxPixel: pixels(max(size.width, size.height)))
            withAnimation(.easeOut(duration: 0.35)) { hero = image }
        } else if let url = game.art.cover {
            let image = await ArtLoader.shared.image(url, maxPixel: pixels(size.height * 0.62))
            let blur = await ArtLoader.shared.image(url, maxPixel: 24)
            withAnimation(.easeOut(duration: 0.35)) {
                poster = image
                haze = blur
            }
        }
        if let url = game.art.logo {
            let image = await ArtLoader.shared.trimmed(url, maxPixel: pixels(size.width * 0.42 * 2))
            withAnimation(.easeOut(duration: 0.35)) { logo = image }
        }
    }
}

// Three dots that light up one after the other, on the render server, so they keep their pace while the game loads.
private struct StartingDots: UIViewRepresentable {
    let diameter: CGFloat
    let gap: CGFloat

    func makeUIView(context: Context) -> DotsView {
        DotsView(diameter: diameter, gap: gap)
    }

    func updateUIView(_ view: DotsView, context: Context) {}

    final class DotsView: UIView {
        private let dots: [CALayer]

        init(diameter: CGFloat, gap: CGFloat) {
            dots = (0..<3).map { index in
                let dot = CALayer()
                dot.frame = CGRect(x: CGFloat(index) * (diameter + gap), y: 0, width: diameter, height: diameter)
                dot.cornerRadius = diameter / 2
                dot.backgroundColor = UIColor.white.cgColor
                dot.opacity = 0.25
                return dot
            }
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            dots.forEach(layer.addSublayer)
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            let start = CACurrentMediaTime()
            for (index, dot) in dots.enumerated() {
                let pulse = CAKeyframeAnimation(keyPath: "opacity")
                pulse.values = [0.25, 1, 0.25, 0.25]
                pulse.keyTimes = [0, 0.2, 0.5, 1]
                pulse.duration = 1.2
                pulse.beginTime = start + Double(index) * 0.2
                pulse.repeatCount = .infinity
                pulse.isRemovedOnCompletion = false
                dot.add(pulse, forKey: "pulse")
            }
        }
    }
}
