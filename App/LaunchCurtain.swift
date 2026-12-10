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

// Over the home and its screens, under the menus, notices and questions. Everything that moves is handed to Core
// Animation in one go, so it runs on the render server however busy the main thread is while the game starts.
struct LaunchCurtain: View {
    let show: LaunchShow
    let game: Game?
    @ObservedObject var service: SteamService
    let openMenu: () -> Void
    // Once it has gone back down.
    let gone: () -> Void
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.displayScale) private var scale
    @State private var pictures: LaunchPictures?

    var body: some View {
        GeometryReader { geometry in
            LaunchStage(show: show, name: game?.name ?? "", pictures: pictures, loading: service.loading, calm: calm,
                        openMenu: openMenu, gone: gone)
                .task(id: show.id) {
                    pictures = await LaunchPictures.load(show: show, game: game, size: geometry.size, scale: scale)
                }
        }
        .ignoresSafeArea()
    }
}

// The images a launch shows, all decoded before anything moves.
struct LaunchPictures {
    // The picture as it stood where the launch started.
    var source: CGImage?
    // The game's wide art, which ends filling the screen.
    var hero: CGImage?
    // Without wide art: the cover, standing over a haze of its own colours.
    var poster: CGImage?
    var haze: CGImage?
    var logo: CGImage?

    static func load(show: LaunchShow, game: Game?, size: CGSize, scale: CGFloat) async -> LaunchPictures {
        @Sendable func image(_ url: URL?, side: CGFloat) async -> CGImage? {
            guard let url else { return nil }
            return await ArtLoader.shared.image(url, maxPixel: Int(side * scale))
        }
        @Sendable func trimmed(_ url: URL?, side: CGFloat) async -> CGImage? {
            guard let url else { return nil }
            return await ArtLoader.shared.trimmed(url, maxPixel: Int(side * scale))
        }
        let sourceURL = show.from?.art.url, sourceSide = show.from?.art.side ?? 0
        let heroURL = game?.art.hero, logoURL = game?.art.logo
        let coverURL = heroURL == nil ? game?.art.cover : nil
        async let source = image(sourceURL, side: sourceSide)
        async let hero = image(heroURL, side: max(size.width, size.height))
        async let poster = image(coverURL, side: size.height * 0.62)
        async let haze = image(coverURL, side: 8)
        async let logo = trimmed(logoURL, side: size.width * 0.84)
        return LaunchPictures(source: await source, hero: await hero, poster: await poster, haze: await haze,
                              logo: await logo)
    }
}

private struct LaunchStage: UIViewRepresentable {
    let show: LaunchShow
    let name: String
    let pictures: LaunchPictures?
    let loading: String?
    let calm: Bool
    let openMenu: () -> Void
    let gone: () -> Void

    func makeUIView(context: Context) -> StageView { StageView() }

    func updateUIView(_ view: StageView, context: Context) {
        view.openMenu = openMenu
        view.gone = gone
        view.setLoading(loading)
        if let pictures { view.open(show: show, name: name, pictures: pictures, calm: calm) }
        if show.back { view.goBack(calm: calm) }
    }

    final class StageView: UIView {
        var openMenu: (() -> Void)?
        var gone: (() -> Void)?
        private var waiting: (show: LaunchShow, name: String, pictures: LaunchPictures, calm: Bool)?
        private var opened = false
        private var leaving = false
        // Where the picture stood, in this view, and how it was drawn there.
        private var from: CGRect?
        private var corner: CGFloat = 0
        private var shaded = false
        private let backdrop = CALayer()
        private let haze = CALayer()
        // The picture as it stood, the game's art over it, and the page's night gradient over both: one card, three
        // layers moved by the same animations.
        private let source = CALayer()
        private let art = CALayer()
        private let veil = CAGradientLayer()
        private let shade = CAGradientLayer()
        private let logo = CALayer()
        private let words = UIView()
        private let name = UILabel()
        private let starting = UILabel()
        private let loading = UILabel()
        private let chrome = UIView()
        private let dots: [CALayer] = (0..<3).map { _ in CALayer() }

        init() {
            super.init(frame: .zero)
            backgroundColor = .clear
            for part in [backdrop, haze, source, art, veil, shade, logo] {
                part.opacity = 0
                layer.addSublayer(part)
            }
            backdrop.backgroundColor = UIColor.black.cgColor
            haze.magnificationFilter = .linear
            haze.contentsGravity = .resizeAspectFill
            haze.masksToBounds = true
            for card in [source, art, veil] {
                card.masksToBounds = true
                card.cornerCurve = .continuous
            }
            source.contentsGravity = .resizeAspectFill
            source.backgroundColor = UIColor(white: 0.1, alpha: 1).cgColor
            art.contentsGravity = .resizeAspectFill
            let night = UIColor(red: 0x0c / 255.0, green: 0x14 / 255.0, blue: 0x1d / 255.0, alpha: 1)
            veil.colors = [night.withAlphaComponent(0).cgColor, night.withAlphaComponent(0.55).cgColor, night.cgColor]
            veil.locations = [0.6, 0.78, 0.95]
            shade.colors = [UIColor.black.withAlphaComponent(0).cgColor, UIColor.black.withAlphaComponent(0.78).cgColor]
            shade.locations = [0.45, 1]
            logo.contentsGravity = .resizeAspect
            words.layer.opacity = 0
            words.isUserInteractionEnabled = false
            name.textColor = .white
            name.textAlignment = .center
            name.numberOfLines = 2
            starting.text = "Starting"
            starting.textColor = .white
            loading.textColor = UIColor(white: 1, alpha: 0.62)
            loading.textAlignment = .center
            loading.lineBreakMode = .byTruncatingTail
            for label in [name, starting, loading] { words.addSubview(label) }
            for dot in dots {
                dot.backgroundColor = UIColor.white.cgColor
                dot.opacity = 0.25
                words.layer.addSublayer(dot)
            }
            addSubview(words)
            chrome.layer.opacity = 0
            addSubview(chrome)
            let button = MetalSessionController.makeMenuButton()
            button.addTarget(self, action: #selector(menu), for: .primaryActionTriggered)
            chrome.addSubview(button)
            MetalSessionController.placeMenuButton(button, in: chrome)
        }

        required init?(coder: NSCoder) { nil }

        @objc private func menu() {
            openMenu?()
        }

        // The words keep the home's unit.
        override func layoutSubviews() {
            super.layoutSubviews()
            let size = bounds.size
            let frames = curtainFrames(width: Double(size.width), height: Double(size.height))
            let u = CGFloat(frames.unit)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for full in [backdrop, haze, shade] { full.frame = bounds }
            logo.frame = CGRect(x: frames.logo.x, y: frames.logo.y, width: frames.logo.width, height: frames.logo.height)
            CATransaction.commit()
            words.frame = bounds
            chrome.frame = bounds
            name.font = .systemFont(ofSize: 70 * u, weight: .bold)
            name.frame = CGRect(x: frames.name.x, y: frames.name.y, width: frames.name.width, height: frames.name.height)
            starting.font = .systemFont(ofSize: 40 * u, weight: .semibold)
            starting.sizeToFit()
            let dotSide = 8 * u, row = starting.bounds.width + 4 * u + dotSide * 5
            starting.frame.origin = CGPoint(x: (size.width - row) / 2, y: size.height * 0.84 - starting.bounds.height / 2)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (index, dot) in dots.enumerated() {
                dot.frame = CGRect(x: starting.frame.maxX + 4 * u + CGFloat(index) * dotSide * 2,
                                   y: starting.frame.minY + starting.font.ascender - dotSide, width: dotSide,
                                   height: dotSide)
                dot.cornerRadius = dotSide / 2
            }
            CATransaction.commit()
            loading.font = .systemFont(ofSize: 25 * u)
            loading.frame = CGRect(x: size.width * 0.1, y: size.height * 0.9 - 18 * u, width: size.width * 0.8,
                                   height: 36 * u)
            if let waiting, !opened {
                self.waiting = nil
                open(show: waiting.show, name: waiting.name, pictures: waiting.pictures, calm: waiting.calm)
            }
        }

        func setLoading(_ text: String?) {
            guard loading.text != text else { return }
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.3
            loading.layer.add(fade, forKey: "text")
            loading.text = text
        }

        // Raised once: the picture as it stood takes the game's art in a blink, then grows with it to the whole
        // screen, or to the poster without one, while the rest goes dark and the words come in.
        func open(show: LaunchShow, name: String, pictures: LaunchPictures, calm: Bool) {
            guard !opened, !leaving else { return }
            guard window != nil, bounds.width > 0 else {
                waiting = (show, name, pictures, calm)
                return
            }
            opened = true
            let start = CACurrentMediaTime()
            let posterOnly = pictures.hero == nil
            let target = posterOnly ? posterRect : bounds
            let targetCorner = posterOnly ? target.width * 0.075 : 0
            from = show.from.map { convert($0.rect, from: nil) }
            corner = show.from?.corner ?? 0
            shaded = show.from?.art.shaded ?? false
            source.contents = pictures.source ?? pictures.poster
            art.contents = pictures.hero ?? pictures.poster
            haze.contents = pictures.haze
            // The poster's cover carries the game's name; over the wide art, its logo or its name.
            logo.contents = posterOnly ? nil : pictures.logo
            self.name.text = pictures.logo == nil && !posterOnly ? name : nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let from, !calm {
                let curve = CAMediaTimingFunction(controlPoints: 0.22, 0.8, 0.2, 1)
                for card in [source, art, veil] {
                    move(card, from: from, corner: corner, to: target, corner: targetCorner, start: start,
                         duration: 0.62, curve: curve)
                }
                fade(source, to: 1, start: start, duration: 0)
                fade(art, to: 1, start: start, duration: 0.16)
                veil.opacity = 0
                if shaded { fade(veil, from: 1, to: 0, start: start, duration: 0.3) }
            } else {
                for card in [source, art, veil] {
                    card.frame = target
                    card.cornerRadius = targetCorner
                }
                fade(art, to: 1, start: start, duration: 0.3)
            }
            fade(backdrop, to: 1, start: start, duration: 0.35)
            if posterOnly { fade(haze, to: 1, start: start + 0.1, duration: 0.4) }
            let later = calm ? start : start + 0.42
            fade(shade, to: 1, start: later, duration: 0.35)
            if logo.contents != nil {
                fade(logo, to: 1, start: later, duration: 0.35)
                if !calm { grow(logo, from: 0.96, start: later, duration: 0.45) }
            }
            fade(words.layer, to: 1, start: later, duration: 0.35)
            fade(chrome.layer, to: 1, start: start, duration: 0.3)
            pulse(start: later + 0.2)
            CATransaction.commit()
        }

        // Back down to where the picture stood, from wherever it is now, the picture it started from returning as
        // it lands; without a place to go back to, it fades.
        func goBack(calm: Bool) {
            guard !leaving else { return }
            leaving = true
            guard opened else {
                gone?()
                return
            }
            let start = CACurrentMediaTime()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let from, !calm {
                let curve = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
                for card in [source, art, veil] {
                    let now = card.presentation()
                    move(card, from: now?.frame ?? card.frame, corner: now?.cornerRadius ?? card.cornerRadius,
                         to: from, corner: corner, start: start, duration: 0.5, curve: curve)
                }
                fade(art, to: 0, start: start + 0.3, duration: 0.2)
                if shaded { fade(veil, to: 1, start: start + 0.25, duration: 0.25) }
            } else {
                for card in [source, art, veil] { fade(card, to: 0, start: start, duration: 0.3) }
            }
            for part in [backdrop, haze] { fade(part, to: 0, start: start, duration: 0.4) }
            for part in [shade, logo, words.layer, chrome.layer] { fade(part, to: 0, start: start, duration: 0.15) }
            CATransaction.commit()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.52) { [weak self] in self?.gone?() }
        }

        // 62 hundredths of the iPhone 16 Pro's height, times the screen's scale.
        private var posterRect: CGRect {
            let height = 0.62 * 402 * CGFloat(screenScale(width: Double(bounds.width), height: Double(bounds.height)))
            let width = height * 2 / 3
            return CGRect(x: (bounds.width - width) / 2, y: bounds.height * 0.42 - height / 2, width: width,
                          height: height)
        }

        private func move(_ layer: CALayer, from: CGRect, corner: CGFloat, to: CGRect, corner end: CGFloat,
                          start: CFTimeInterval, duration: CFTimeInterval, curve: CAMediaTimingFunction) {
            layer.removeAnimation(forKey: "bounds")
            layer.removeAnimation(forKey: "position")
            layer.removeAnimation(forKey: "cornerRadius")
            let changes: [(String, Any, Any)] = [
                ("bounds", NSValue(cgRect: CGRect(origin: .zero, size: from.size)),
                 NSValue(cgRect: CGRect(origin: .zero, size: to.size))),
                ("position", NSValue(cgPoint: CGPoint(x: from.midX, y: from.midY)),
                 NSValue(cgPoint: CGPoint(x: to.midX, y: to.midY))),
                ("cornerRadius", corner, end),
            ]
            for (key, first, last) in changes {
                let animation = CABasicAnimation(keyPath: key)
                animation.fromValue = first
                animation.toValue = last
                animation.beginTime = start
                animation.duration = duration
                animation.timingFunction = curve
                animation.fillMode = .backwards
                layer.add(animation, forKey: key)
            }
            layer.frame = to
            layer.cornerRadius = end
        }

        private func fade(_ layer: CALayer, from first: Float? = nil, to last: Float, start: CFTimeInterval,
                          duration: CFTimeInterval) {
            let now = first ?? layer.presentation()?.opacity ?? layer.opacity
            layer.removeAnimation(forKey: "opacity")
            layer.opacity = last
            guard duration > 0 else { return }
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = now
            animation.toValue = last
            animation.beginTime = start
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animation.fillMode = .backwards
            layer.add(animation, forKey: "opacity")
        }

        private func grow(_ layer: CALayer, from scale: CGFloat, start: CFTimeInterval, duration: CFTimeInterval) {
            let animation = CABasicAnimation(keyPath: "transform.scale")
            animation.fromValue = scale
            animation.toValue = 1
            animation.beginTime = start
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            animation.fillMode = .backwards
            layer.add(animation, forKey: "grow")
        }

        // Three dots lighting up one after the other, for as long as it shows.
        private func pulse(start: CFTimeInterval) {
            for (index, dot) in dots.enumerated() {
                let light = CAKeyframeAnimation(keyPath: "opacity")
                light.values = [0.25, 1, 0.25, 0.25]
                light.keyTimes = [0, 0.2, 0.5, 1]
                light.duration = 1.2
                light.beginTime = start + Double(index) * 0.2
                light.repeatCount = .infinity
                light.isRemovedOnCompletion = false
                dot.add(light, forKey: "pulse")
            }
        }
    }
}

