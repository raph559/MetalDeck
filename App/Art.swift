import CoreText
import ImageIO
import SwiftUI
import UIKit

// Steam's library art, decoded off the main thread at the size it is shown, never at full size.
actor ArtLoader {
    static let shared = ArtLoader()
    // A reflection's picture: the cover drawn this wide, with room beside and above it for its blurred edges.
    static let reflectionWidth = 200
    static let reflectionSide = 24
    static let reflectionTop = 8
    private nonisolated(unsafe) let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 120 << 20
        return cache
    }()

    // NSCache takes calls from any thread: a view shows what is already decoded without waiting a frame for the actor.
    nonisolated func cached(_ url: URL, maxPixel: Int) -> CGImage? {
        cache.object(forKey: "\(url.path)#\(maxPixel)" as NSString)
    }

    nonisolated static func reflectionKey(_ game: Game, focused: Bool) -> String {
        "\(game.art.cover?.path ?? "tile \(game.id) \(game.name)")#reflection\(focused ? " focused" : "")"
    }

    nonisolated func cachedReflection(_ key: String) -> CGImage? {
        cache.object(forKey: key as NSString)
    }

    // How a reflection fades under the foot of its cover, by distance in cover heights: as strong as at the foot over
    // `flat`, then falling on a curve to nothing at `length`. The focused cover's is fainter and shorter.
    private struct Fade {
        let strength: Float
        let flat: Float
        let length: Float

        func alpha(at depth: Float) -> Float {
            depth <= flat ? strength : strength * pow(max(1 - (depth - flat) / (length - flat), 0), 1.5)
        }
    }

    private nonisolated static func fade(focused: Bool) -> Fade {
        focused ? Fade(strength: 0.12, flat: 0.04, length: 0.15) : Fade(strength: 0.28, flat: 0.05, length: 0.29)
    }

    // The blur grows with the distance from the foot, much more down than across, as on a varnished floor: boxes of
    // these sizes in pixels, three passes each, from the foot's to the one at the end of a row cover's reflection.
    private static let reflectionBlurs: [(down: Int, across: Int)] = [(5, 5), (9, 7), (13, 7), (19, 9), (25, 11), (33, 11)]

    // The picture's size in pixels, its cover's foot `reflectionTop` rows from its top. A cover is half again as high as
    // it is wide; another picture says how high it is.
    nonisolated static func reflectionSize(focused: Bool, coverHeight: Int = reflectionWidth * 3 / 2)
        -> (width: Int, height: Int) {
        let length = Int((Float(coverHeight) * fade(focused: focused).length).rounded(.up))
        return (reflectionWidth + 2 * reflectionSide, reflectionTop + length)
    }

    // A cover reflected on the floor under it: mirrored and a little shortened, sharp at its foot and blurring as it
    // goes down, its colours softened, fading out. It is all in the pixels, so nothing is blurred or masked while the
    // row moves. A game without art reflects the tile drawn in its place.
    func reflection(of game: Game, focused: Bool) -> CGImage? {
        let key = Self.reflectionKey(game, focused: focused)
        if let cached = cachedReflection(key) { return cached }
        let width = Self.reflectionWidth, coverHeight = width * 3 / 2
        guard let cover = game.art.cover.flatMap({ image($0, maxPixel: coverHeight) })
                ?? Self.tile(game, width: width, height: coverHeight),
              let image = Self.reflection(of: cover, height: coverHeight, focused: focused) else { return nil }
        cache.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height)
        return image
    }

    // Any picture reflected as a cover is, drawn `reflectionWidth` pixels wide and `coverHeight` high with a cover's
    // corners.
    nonisolated static func reflection(of cover: CGImage, height coverHeight: Int, focused: Bool) -> CGImage? {
        let width = reflectionWidth, top = reflectionTop
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let size = reflectionSize(focused: focused, coverHeight: coverHeight)
        guard let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8,
                                      bytesPerRow: size.width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.interpolationQuality = .high
        context.translateBy(x: CGFloat(reflectionSide), y: CGFloat(size.height - top))
        context.scaleBy(x: 1, y: -0.88)
        let card = CGRect(x: 0, y: 0, width: width, height: coverHeight)
        let corner = CGFloat(width) * 0.075
        context.addPath(CGPath(roundedRect: card, cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.clip()
        // Filled as the cover is: scaled to cover the card, centred.
        let scale = max(card.width / CGFloat(cover.width), card.height / CGFloat(cover.height))
        let drawn = CGSize(width: CGFloat(cover.width) * scale, height: CGFloat(cover.height) * scale)
        context.draw(cover, in: CGRect(x: (card.width - drawn.width) / 2, y: (card.height - drawn.height) / 2,
                                       width: drawn.width, height: drawn.height))
        blurAndFade(data.assumingMemoryBound(to: UInt8.self), width: size.width, height: size.height,
                    rowBytes: context.bytesPerRow, top: top, coverHeight: coverHeight, fade: fade(focused: focused))
        return context.makeImage()
    }

    // Each row takes the blur its distance from the foot calls for, between the two nearest of `reflectionBlurs`.
    // Distances count in cover heights, so the focused and the row pictures blur alike where both reach.
    private static func blurAndFade(_ pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int, rowBytes: Int,
                                    top: Int, coverHeight: Int, fade: Fade) {
        var source = [SIMD4<Float>](repeating: .zero, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let at = y * rowBytes + x * 4
                let pixel = SIMD4<Float>(Float(pixels[at]), Float(pixels[at + 1]), Float(pixels[at + 2]),
                                         Float(pixels[at + 3])) / 255
                let grey = (pixel.x + pixel.y + pixel.z) / 3
                var soft = pixel * 0.88 + SIMD4(repeating: grey * 0.12)
                soft.w = pixel.w
                source[y * width + x] = soft
            }
        }
        let levels = reflectionBlurs.map { box(source, width: width, height: height, down: $0.down, across: $0.across) }
        let sigmas = reflectionBlurs.map { (Float($0.down * $0.down - 1) / 4).squareRoot() }
        let deepest = Self.fade(focused: false).length
        for y in 0..<height {
            let depth = Float(max(y - top, 0)) / Float(coverHeight)
            let sigma = sigmas[0] + (sigmas[sigmas.count - 1] - sigmas[0]) * min(depth / deepest, 1)
            var level = 0
            while level < sigmas.count - 2 && sigmas[level + 1] < sigma { level += 1 }
            let mix = min(max((sigma - sigmas[level]) / (sigmas[level + 1] - sigmas[level]), 0), 1)
            let alpha = fade.alpha(at: depth) * 255
            for x in 0..<width {
                let near = levels[level][y * width + x], far = levels[level + 1][y * width + x]
                let value = (near + (far - near) * mix) * alpha
                // A little noise before rounding keeps the faint fade from banding.
                var hash = UInt32(truncatingIfNeeded: x &* 374_761_393 &+ y &* 668_265_263)
                hash = (hash ^ (hash >> 13)) &* 1_274_126_177
                let noise = Float(hash >> 24) / 256 - 0.5
                let opacity = min(max((value.w + noise).rounded(), 0), 255)
                let at = y * rowBytes + x * 4
                pixels[at] = UInt8(min(max((value.x + noise).rounded(), 0), opacity))
                pixels[at + 1] = UInt8(min(max((value.y + noise).rounded(), 0), opacity))
                pixels[at + 2] = UInt8(min(max((value.z + noise).rounded(), 0), opacity))
                pixels[at + 3] = UInt8(opacity)
            }
        }
    }

    // Three passes of a box `across` pixels wide and `down` pixels tall, close to a Gaussian blur; past the edges the
    // picture goes on as it ends.
    private static func box(_ source: [SIMD4<Float>], width: Int, height: Int, down: Int, across: Int)
        -> [SIMD4<Float>] {
        var values = source
        var line = [SIMD4<Float>](repeating: .zero, count: max(width, height))
        for _ in 0..<3 {
            for y in 0..<height { smooth(&values, start: y * width, stride: 1, count: width, box: across, line: &line) }
            for x in 0..<width { smooth(&values, start: x, stride: width, count: height, box: down, line: &line) }
        }
        return values
    }

    private static func smooth(_ values: inout [SIMD4<Float>], start: Int, stride: Int, count: Int, box: Int,
                               line: inout [SIMD4<Float>]) {
        let reach = box / 2
        for i in 0..<count { line[i] = values[start + i * stride] }
        var sum = SIMD4<Float>.zero
        for step in -reach...reach { sum += line[min(max(step, 0), count - 1)] }
        let scale = 1 / Float(box)
        for i in 0..<count {
            values[start + i * stride] = sum * scale
            sum += line[min(i + reach + 1, count - 1)] - line[max(i - reach, 0)]
        }
    }

    // The tile GeneratedTile draws for a game without art: a dark gradient of its hue, its name at the foot.
    private static func tile(_ game: Game, width: Int, height: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let hue = CGFloat(GeneratedTile.hue(of: game))
        let colors = [UIColor(hue: hue, saturation: 0.55, brightness: 0.42, alpha: 1).cgColor,
                      UIColor(hue: hue, saturation: 0.6, brightness: 0.14, alpha: 1).cgColor]
        if let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: height), end: CGPoint(x: width, y: 0), options: [])
        }
        // GeneratedTile's 15 points of type and 10 of margin, on a cover about 92 points wide.
        let inset = CGFloat(width) * 0.11
        let font = UIFont.systemFont(ofSize: CGFloat(width) * 0.164, weight: .heavy)
        let text = NSAttributedString(string: game.name, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 0.92),
        ])
        let setter = CTFramesetterCreateWithAttributedString(text)
        let room = CGSize(width: CGFloat(width) - 2 * inset, height: CGFloat(height) - 2 * inset)
        let fits = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, room, nil)
        let frame = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: CGRect(
            x: inset, y: inset, width: room.width, height: min(fits.height.rounded(.up), room.height)), transform: nil), nil)
        CTFrameDraw(frame, context)
        return context.makeImage()
    }

    func image(_ url: URL, maxPixel: Int) -> CGImage? {
        let key = "\(url.path)#\(maxPixel)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(maxPixel, 1),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    nonisolated func cachedTrimmed(_ url: URL, maxPixel: Int) -> CGImage? {
        cache.object(forKey: "\(url.path)#\(maxPixel)#trimmed" as NSString)
    }

    // Art without the transparent margins Steam's logos often carry, so the logo itself fills the room it is given.
    func trimmed(_ url: URL, maxPixel: Int) -> CGImage? {
        let key = "\(url.path)#\(maxPixel)#trimmed" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let image = image(url, maxPixel: maxPixel) else { return nil }
        let trimmed = Self.trim(image) ?? image
        cache.setObject(trimmed, forKey: key, cost: trimmed.bytesPerRow * trimmed.height)
        return trimmed
    }

    // The box of the pixels that show, counting a faint glow as margin.
    private static func trim(_ image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var left = width, right = -1, top = height, bottom = -1
        for y in 0..<height {
            for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 20 {
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = max(bottom, y)
            }
        }
        guard right >= left, bottom >= top else { return nil }
        // The first rows in memory are the top of the picture, as cropping counts them.
        return image.cropping(to: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1))
    }

    func empty() {
        cache.removeAllObjects()
    }
}

// The store's screenshots, kept on disk in Caches under a hash of their URL and decoded like Steam's own art.
actor RemoteImages {
    static let shared = RemoteImages()
    private let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("store/images")
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()
    private var pending: [URL: Task<URL?, Never>] = [:]

    func file(for url: URL) async -> URL? {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in url.absoluteString.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        let file = folder.appendingPathComponent(String(hash, radix: 16) + ".jpg")
        if FileManager.default.fileExists(atPath: file.path) { return file }
        if let task = pending[url] { return await task.value }
        let task = Task<URL?, Never> { [session, folder] in
            guard let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return (try? data.write(to: file, options: .atomic)) == nil ? nil : file
        }
        pending[url] = task
        let result = await task.value
        pending[url] = nil
        return result
    }
}

// A store image over a dark tile until it has loaded.
struct RemoteArtView: View {
    let url: URL
    // The largest side shown, in points.
    let side: CGFloat
    var fit = false
    @State private var image: CGImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        Color.white.opacity(0.06)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: fit ? .fit : .fill)
                        .transition(.opacity)
                } else {
                    ProgressView().tint(Palette.secondary)
                }
            }
            .task(id: url) {
                image = nil
                guard let file = await RemoteImages.shared.file(for: url) else { return }
                let loaded = await ArtLoader.shared.image(file, maxPixel: Int(side * scale))
                withAnimation(.easeOut(duration: 0.25)) { image = loaded }
            }
    }
}

// The account's picture, ringed in the session's colour; a plain dot until it has loaded, or without one.
struct AccountBadge: View {
    let avatar: URL?
    let ring: Color
    var size: CGFloat = 20
    @State private var image: CGImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .padding(size * 0.1)
                    .overlay { Circle().strokeBorder(ring, lineWidth: max(1.5, size * 0.06)) }
                    .padding(.leading, size < 30 ? -6 : 0)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            } else {
                let dot: CGFloat = size < 30 ? 7 : 10
                Circle().fill(ring).frame(width: dot, height: dot)
            }
        }
        .task(id: avatar) {
            guard let avatar, let file = await RemoteImages.shared.file(for: avatar) else {
                image = nil
                return
            }
            let loaded = await ArtLoader.shared.image(file, maxPixel: Int(size * scale))
            withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) { image = loaded }
        }
    }
}

enum Palette {
    static let background = Color(red: 0x10 / 255, green: 0x12 / 255, blue: 0x16 / 255)
    static let accent = Color(red: 0x1f / 255, green: 0x6f / 255, blue: 0xd1 / 255)
    // The accent lightened for small text on the dark background.
    static let eyebrow = Color(red: 0.45, green: 0.67, blue: 1.0)
    static let primary = Color(white: 0.94)
    static let secondary = Color(red: 0.62, green: 0.64, blue: 0.69)
    static let ready = Color(red: 0.30, green: 0.76, blue: 0.54)
    static let waiting = Color(red: 0.88, green: 0.64, blue: 0.23)
    static let problem = Color(red: 0.90, green: 0.36, blue: 0.36)
    static let idle = Color(white: 0.5)
    // A brighter, cooler accent for what is under way.
    static let glow = Color(red: 0.32, green: 0.66, blue: 1.0)
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255, opacity: opacity)
    }
}

// The home's glass: a faint cool fill and a rim catching light from the upper left. No live blur: it would be drawn
// again on every frame of whatever moves behind it.
struct Glass<S: InsettableShape>: View {
    let shape: S
    let rim: CGFloat
    var fill = 0.12

    var body: some View {
        shape.fill(Color(hex: 0xc4d6f5, opacity: fill))
            .overlay(shape.strokeBorder(LinearGradient(stops: [
                .init(color: .white.opacity(fill + 0.17), location: 0),
                .init(color: .white.opacity(0.07), location: 0.5),
                .init(color: .white.opacity(fill + 0.05), location: 1),
            ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: rim))
    }
}

// The home's lit pieces, painted once into images: showing or moving one costs a layer, with no shadow or blur to
// draw again. Sizes are in the mockup's units, as HomeLayout's.
@MainActor
enum HomeArt {
    // How far the images reach past the cover and past Play, for their light to fade out.
    static let selectionReach: CGFloat = 90
    static let playReach: CGFloat = 50
    private static let cache = NSCache<NSString, UIImage>()

    // The focused cover's frame: a ring of light standing off its edge, glowing both ways. Its colours run down it,
    // or across it when `colors` are given.
    // A piece of a lit image, so its light can rise and fall while the rest stays still.
    enum Part: String { case whole, light, shape }

    // A hollow frame keeps its light off the place it frames: the glass it frames would let it through.
    static func selection(cover: CGSize, unit: CGFloat, corner: CGFloat? = nil, colors: [UInt32] = [],
                          part: Part = .whole, hollow: Bool = false) -> UIImage {
        painted("selection \(cover.width) \(cover.height) \(unit) \(corner ?? -1) \(colors) \(part) \(hollow)",
                size: CGSize(width: cover.width + 2 * selectionReach * unit,
                             height: cover.height + 2 * selectionReach * unit)) { context, size in
            defer {
                if hollow && part != .shape {
                    let place = CGRect(origin: .zero, size: size).insetBy(dx: selectionReach * unit,
                                                                          dy: selectionReach * unit)
                    context.addPath(UIBezierPath(roundedRect: place, cornerRadius: corner ?? 0).cgPath)
                    context.setBlendMode(.clear)
                    context.fillPath()
                }
            }
            let inset = (selectionReach - 11 + 2.25) * unit
            let ring = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
            // A given corner is the cover's: the ring turns around it, as far off as its sides are.
            let radius = corner.map { $0 + (11 - 2.25) * unit } ?? 30 * unit
            let path = UIBezierPath(roundedRect: ring, cornerRadius: radius).cgPath
            if colors.count > 1 {
                // The light's own stroke lies under the shape's, which covers it exactly.
                if part != .shape {
                    for (blur, alpha) in [(70.0, 0.75), (24.0, 0.95)] {
                        context.saveGState()
                        context.setShadow(offset: .zero, blur: blur * unit, color: color(colors[1], alpha).cgColor)
                        context.addPath(path)
                        context.setLineWidth(4.5 * unit)
                        context.setStrokeColor(color(colors[0]).cgColor)
                        context.strokePath()
                        context.restoreGState()
                    }
                }
                if part != .light {
                    stroke(context, path, width: 4.5 * unit, from: CGPoint(x: ring.minX, y: ring.midY),
                           to: CGPoint(x: ring.maxX, y: ring.midY),
                           colors: colors.enumerated().map { (CGFloat($0) / CGFloat(colors.count - 1), color($1)) })
                }
            } else {
                if part != .shape {
                    light(context, around: ring.insetBy(dx: -2.25 * unit, dy: -2.25 * unit),
                          radius: radius + 2.25 * unit, unit: unit)
                }
                if part != .light {
                    stroke(context, path, width: 4.5 * unit, from: CGPoint(x: ring.midX, y: ring.minY),
                           to: CGPoint(x: ring.midX, y: ring.maxY),
                           colors: [(0, color(0x80d6fa)), (0.4, color(0x65cdfc)), (1, color(0x4a8fd8))])
                }
            }
        }
    }

    // The light around the home's ring, falling off as the mockup's does: nested shapes from the outside in, each
    // adding what the ones around it lack. A shadow's blur would not scale with the screen.
    private static func light(_ context: CGContext, around edge: CGRect, radius: CGFloat, unit: CGFloat) {
        let reach = selectionReach - 11
        var covered: CGFloat = 0
        for distance in stride(from: reach, through: 0, by: -1.5) {
            // Above the mockup's 0.24 by as much as the breathing takes off on average.
            let strength = 0.276 * exp(-distance / 27) * (1 - (distance / reach) * (distance / reach))
            let added = max(strength - covered, 0) / (1 - covered)
            covered = max(strength, covered)
            let shape = edge.insetBy(dx: -distance * unit, dy: -distance * unit)
            context.addPath(UIBezierPath(roundedRect: shape, cornerRadius: radius + distance * unit).cgPath)
            context.setFillColor(color(0x4abcff, added).cgColor)
            context.fillPath()
        }
    }

    // Play as drawn in the mockup: a halo, an outer ring, a dark gap, and the button with a glint on its top and
    // bottom edges. `size` is the outer ring's.
    static func playButton(size: CGSize, unit: CGFloat, part: Part = .whole) -> UIImage {
        painted("play \(size.width) \(size.height) \(unit) \(part)",
                size: CGSize(width: size.width + 2 * playReach * unit,
                             height: size.height + 2 * playReach * unit)) { context, canvas in
            let outer = CGRect(origin: .zero, size: canvas).insetBy(dx: playReach * unit, dy: playReach * unit)
            let outerPath = UIBezierPath(roundedRect: outer, cornerRadius: 28 * unit).cgPath
            if part != .shape {
                context.saveGState()
                context.setShadow(offset: .zero, blur: 44 * unit, color: color(0x1c7fe6, 0.8).cgColor)
                context.addPath(outerPath)
                context.setFillColor(color(0x17486a).cgColor)
                context.fillPath()
                context.restoreGState()
            }
            // The halo alone: the button's place is cleared, and the button is drawn over it.
            if part == .light {
                context.addPath(outerPath)
                context.setBlendMode(.clear)
                context.fillPath()
                return
            }
            fill(context, outerPath, from: CGPoint(x: outer.minX, y: outer.minY),
                 to: CGPoint(x: outer.maxX, y: outer.maxY),
                 colors: [(0, color(0x1f6b80)), (0.5, color(0x1a5882)), (1, color(0x1b3d78))])
            let ring = UIBezierPath(roundedRect: outer.insetBy(dx: 1.5 * unit, dy: 1.5 * unit),
                                    cornerRadius: 26.5 * unit).cgPath
            stroke(context, ring, width: 3 * unit, from: outer.origin, to: CGPoint(x: outer.maxX, y: outer.maxY),
                   colors: [(0, color(0x6fd6e8)), (0.5, color(0x4a9fc4)), (1, color(0x5a72cc))])
            let body = outer.insetBy(dx: 9 * unit, dy: 9 * unit)
            let bodyPath = UIBezierPath(roundedRect: body, cornerRadius: 21 * unit).cgPath
            // The gradient's bands run from the lower left corner to the upper right one.
            let reach = body.width * body.height / (body.width * body.width + body.height * body.height)
            let across = CGPoint(x: reach * body.height, y: reach * body.width)
            fill(context, bodyPath, from: CGPoint(x: body.midX - across.x, y: body.midY - across.y),
                 to: CGPoint(x: body.midX + across.x, y: body.midY + across.y),
                 colors: [(0, color(0x40d5e8)), (0.25, color(0x32b6e4)), (0.5, color(0x2e98e0)), (0.75, color(0x2f80df)),
                          (1, color(0x4064e1))])
            let rim = UIBezierPath(roundedRect: body.insetBy(dx: unit, dy: unit), cornerRadius: 20 * unit).cgPath
            stroke(context, rim, width: 2 * unit, from: body.origin, to: CGPoint(x: body.minX, y: body.maxY),
                   colors: [(0, color(0x9aeefa, 0.9)), (0.5, color(0x62c6f4, 0.65)), (1, color(0x7fd8f6, 0.85))])
            glint(context, at: CGPoint(x: body.midX, y: body.minY + 1.5 * unit), width: 74 * unit, height: 5.5 * unit,
                  color: color(0xb4ffff, 0.85))
            glint(context, at: CGPoint(x: body.midX, y: body.maxY - 1.5 * unit), width: 62 * unit, height: 4.5 * unit,
                  color: color(0x9ce6ff, 0.65))
        }
    }

    private static func painted(_ key: String, size: CGSize, draw: (CGContext, CGSize) -> Void) -> UIImage {
        if let image = cache.object(forKey: key as NSString) { return image }
        let image = UIGraphicsImageRenderer(size: size).image { draw($0.cgContext, size) }
        cache.setObject(image, forKey: key as NSString)
        return image
    }

    private static func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }

    private static func gradient(_ colors: [(CGFloat, UIColor)]) -> CGGradient? {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map(\.1.cgColor) as CFArray,
                   locations: colors.map(\.0))
    }

    private static func fill(_ context: CGContext, _ path: CGPath, from: CGPoint, to: CGPoint,
                             colors: [(CGFloat, UIColor)]) {
        guard let gradient = gradient(colors) else { return }
        context.saveGState()
        context.addPath(path)
        context.clip()
        context.drawLinearGradient(gradient, start: from, end: to,
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.restoreGState()
    }

    private static func stroke(_ context: CGContext, _ path: CGPath, width: CGFloat, from: CGPoint, to: CGPoint,
                               colors: [(CGFloat, UIColor)]) {
        fill(context, path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1),
             from: from, to: to, colors: colors)
    }

    private static func glint(_ context: CGContext, at center: CGPoint, width: CGFloat, height: CGFloat, color: UIColor) {
        guard let gradient = gradient([(0, color), (1, color.withAlphaComponent(0))]) else { return }
        context.saveGState()
        context.translateBy(x: center.x, y: center.y)
        context.scaleBy(x: 1, y: height / width)
        context.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero,
                                   endRadius: width, options: [])
        context.restoreGState()
    }
}

// The strongest colour in part of a cover, and how much of that part has colour at all.
struct CoverTint: Equatable {
    var hue: CGFloat
    var saturation: CGFloat
    // 0 for a grey or white picture, 1 for a vivid one.
    var colour: CGFloat

    init(hue: CGFloat, saturation: CGFloat, colour: CGFloat) {
        self.hue = hue
        self.saturation = saturation
        self.colour = colour
    }

    // The hue with the most vivid pixels, in twelve bins each with its neighbours, averaged over those pixels.
    init<Pixels: Collection>(_ pixels: Pixels) where Pixels.Element == (CGFloat, CGFloat, CGFloat) {
        let hsv = pixels.map { pixel -> (hue: CGFloat, saturation: CGFloat, brightness: CGFloat) in
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
            UIColor(red: pixel.0, green: pixel.1, blue: pixel.2, alpha: 1)
                .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
            return (hue, saturation, brightness)
        }
        let bin = { (hue: CGFloat) in Int(hue * 12) % 12 }
        var bins = [CGFloat](repeating: 0, count: 12)
        var lit: CGFloat = 0
        for pixel in hsv {
            bins[bin(pixel.hue)] += pow(pixel.saturation * pixel.brightness, 2)
            lit += pixel.brightness
        }
        let spread = bins.indices.map { bins[$0] + 0.5 * (bins[($0 + 11) % 12] + bins[($0 + 1) % 12]) }
        let peak = spread.indices.max { spread[$0] < spread[$1] } ?? 0
        var sum = [CGFloat](repeating: 0, count: 3)
        var weight: CGFloat = 0
        for (pixel, value) in zip(pixels, hsv) {
            let distance = abs(bin(value.hue) - peak)
            guard min(distance, 12 - distance) <= 1 else { continue }
            let strength = pow(value.saturation * value.brightness, 2)
            sum[0] += pixel.0 * strength
            sum[1] += pixel.1 * strength
            sum[2] += pixel.2 * strength
            weight += strength
        }
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        if weight > 0 {
            UIColor(red: sum[0] / weight, green: sum[1] / weight, blue: sum[2] / weight, alpha: 1)
                .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        }
        self.init(hue: hue, saturation: saturation, colour: min(spread[peak] / max(lit, 0.0001) / 0.08, 1))
    }

    // The light this colour gives: as bright as asked, a grey picture's fainter and greyer.
    func light(brightness: CGFloat, maxSaturation: CGFloat) -> (red: CGFloat, green: CGFloat, blue: CGFloat) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(hue: hue, saturation: min(saturation * colour * 1.25, maxSaturation),
                brightness: brightness * (0.55 + 0.45 * colour), alpha: 1)
            .getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return (red, green, blue)
    }
}

// The lights the focused game casts on the home: one on its cover in the colour of the cover's upper half, one
// beside it in the colour of its lower half, and the room's far light, the upper colour in the dark mixed with night
// blue. Upload Labs comes within a few levels of the mockup's.
struct CoverLight: Hashable {
    var key: Color
    var accent: Color
    var ambient: Color

    static let mockup = CoverLight(key: Color(hex: 0x259edc), accent: Color(hex: 0x9e551b), ambient: Color(hex: 0x173668))

    init(key: Color, accent: Color, ambient: Color) {
        self.key = key
        self.accent = accent
        self.ambient = ambient
    }

    init(top: CoverTint, foot: CoverTint) {
        let key = top.light(brightness: 0.86, maxSaturation: 0.83)
        let accent = foot.light(brightness: 0.62, maxSaturation: 0.83)
        let far = top.light(brightness: 0.41, maxSaturation: 0.78)
        self.key = Color(.sRGB, red: key.red, green: key.green, blue: key.blue)
        self.accent = Color(.sRGB, red: accent.red, green: accent.green, blue: accent.blue)
        ambient = Color(.sRGB, red: (far.red + 0x17 / 255) / 2, green: (far.green + 0x36 / 255) / 2,
                        blue: (far.blue + 0x68 / 255) / 2)
    }

    // A game without art lights the room in its tile's hue.
    init(tileOf game: Game) {
        let hue = CGFloat(GeneratedTile.hue(of: game))
        self.init(top: CoverTint(hue: hue, saturation: 0.55, colour: 1), foot: CoverTint(hue: hue, saturation: 0.6, colour: 1))
    }
}

extension CGImage {
    var coverLight: CoverLight? {
        let width = 12, height = 18
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        // The first rows in memory are the top of the picture.
        var colours: [(CGFloat, CGFloat, CGFloat)] = []
        for start in stride(from: 0, to: pixels.count, by: 4) {
            let red = CGFloat(pixels[start]) / 255, green = CGFloat(pixels[start + 1]) / 255
            colours.append((red, green, CGFloat(pixels[start + 2]) / 255))
        }
        let half = colours.count / 2
        return CoverLight(top: CoverTint(colours[..<half]), foot: CoverTint(colours[half...]))
    }
}

// A full-screen page's column, inside the safe area, starting at the home's margin.
struct ScreenColumn<Content: View>: View {
    let insets: EdgeInsets
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width - insets.leading - insets.trailing - 48, 0)
            content(width)
                .frame(width: width, alignment: .topLeading)
                .padding(.leading, insets.leading + 24)
        }
    }
}

extension View {
    // A list that runs to the bottom of the screen fades out there: a row cut by the edge reads as more to scroll.
    func fadesAtBottom() -> some View {
        mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 32)
            }
        }
    }

    func headerRow(_ insets: EdgeInsets) -> some View {
        padding(.leading, edgeRowMargin(insets.leading) - insets.leading)
            .padding(.trailing, edgeRowMargin(insets.trailing) - insets.trailing)
    }
}

// A game with no art in Steam's cache: a dark gradient of its own hue, with its name.
struct GeneratedTile: View {
    let game: Game
    // The room kept at the top and at the bottom for what the cover shows over them, badges or a bar: the name stands
    // between.
    var reserved = EdgeInsets()

    nonisolated static func hue(of game: Game) -> Double { Double((game.id &* 2_654_435_761) % 360) / 360 }

    var body: some View {
        let hue = Self.hue(of: game)
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [Color(hue: hue, saturation: 0.55, brightness: 0.42),
                                    Color(hue: hue, saturation: 0.6, brightness: 0.14)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(game.name)
                .font(.system(size: 15, weight: .heavy))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(4)
                .minimumScaleFactor(0.7)
                .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                .padding(.horizontal, 10)
                .padding(.top, max(10, reserved.top))
                .padding(.bottom, max(10, reserved.bottom))
        }
    }
}

// An image from Steam's cache, over a tile that stands in until it has loaded or when there is none.
struct ArtView: View {
    let url: URL?
    let game: Game
    // The largest side shown, in points.
    let side: CGFloat
    var fit = false
    var placeholder = true
    // Without its transparent margins, decoded twice as large for the margins it loses.
    var trimmed = false
    // The tile's room for what is drawn over the art (GeneratedTile.reserved).
    var placeholderReserved = EdgeInsets()
    @State private var loaded: (url: URL, image: CGImage)?
    @Environment(\.displayScale) private var scale

    var body: some View {
        let pixels = Int(side * scale * (trimmed ? 2 : 1))
        let image = url.flatMap { url in
            loaded?.url == url ? loaded?.image
                : trimmed ? ArtLoader.shared.cachedTrimmed(url, maxPixel: pixels)
                : ArtLoader.shared.cached(url, maxPixel: pixels)
        }
        Group {
            if fit {
                art(image)
            } else {
                // Filled art covers the size it is offered without asking for more, which would widen its container.
                Color.clear.overlay { art(image) }
            }
        }
        .task(id: url) {
            guard let url else {
                await LibraryArt.shared.prefer(game.id)
                return
            }
            let image = trimmed ? await ArtLoader.shared.trimmed(url, maxPixel: pixels)
                : await ArtLoader.shared.image(url, maxPixel: pixels)
            guard let image else { return }
            withAnimation(.easeOut(duration: 0.25)) { loaded = (url, image) }
        }
    }

    private func art(_ image: CGImage?) -> some View {
        ZStack {
            if image == nil && placeholder {
                GeneratedTile(game: game, reserved: placeholderReserved)
            }
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: fit ? .fit : .fill)
                    .transition(.opacity)
            }
        }
    }
}
