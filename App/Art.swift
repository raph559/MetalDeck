import ImageIO
import SwiftUI
import UIKit

// Steam's library art, decoded off the main thread at the size it is shown, never at full size.
actor ArtLoader {
    static let shared = ArtLoader()
    // How much of a cover's height its reflection takes.
    static let reflectionShare: CGFloat = 0.36
    private nonisolated(unsafe) let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 120 << 20
        return cache
    }()

    // NSCache takes calls from any thread: a view shows what is already decoded without waiting a frame for the actor.
    nonisolated func cached(_ url: URL, maxPixel: Int) -> CGImage? {
        cache.object(forKey: "\(url.path)#\(maxPixel)" as NSString)
    }

    nonisolated func cachedReflection(_ url: URL) -> CGImage? {
        cache.object(forKey: "\(url.path)#reflection" as NSString)
    }

    // A cover seen in a pane of glass under it: its foot mirrored and soft, under a milky veil, with the pane's rim
    // around it, fading out. It is all in the pixels, so nothing is blurred or masked while the row moves.
    func reflection(_ url: URL) -> CGImage? {
        if let cached = cachedReflection(url) { return cached }
        // The picture is decoded well under the size it is drawn, which softens it; the rim stays sharp.
        guard let cover = image(url, maxPixel: 108), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let width = 192
        let full = CGRect(x: 0, y: 0, width: CGFloat(width),
                          height: CGFloat(width) * CGFloat(cover.height) / CGFloat(max(cover.width, 1)))
        let height = Int((full.height * Self.reflectionShare).rounded())
        guard height > 0, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                  bytesPerRow: 0, space: space,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let fade = CGGradient(colorsSpace: space, colors: [1, 0.78, 0.33, 0].map {
                  CGColor(red: 0, green: 0, blue: 0, alpha: $0)
              } as CFArray, locations: [0, 0.3, 0.65, 1]) else { return nil }
        context.interpolationQuality = .high
        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        let radius = full.width * 0.075
        let pane = CGPath(roundedRect: full.insetBy(dx: 1, dy: 1), cornerWidth: radius, cornerHeight: radius,
                          transform: nil)
        context.saveGState()
        context.addPath(pane)
        context.clip()
        context.setAlpha(0.2)
        context.draw(cover, in: full)
        context.setAlpha(1)
        context.setFillColor(CGColor(red: 0.76, green: 0.82, blue: 0.96, alpha: 0.055))
        context.fill(full)
        context.restoreGState()
        context.addPath(pane)
        context.setStrokeColor(CGColor(red: 0.85, green: 0.9, blue: 1, alpha: 0.12))
        context.setLineWidth(2)
        context.strokePath()
        context.restoreGState()
        context.setBlendMode(.destinationIn)
        context.drawLinearGradient(fade, start: CGPoint(x: 0, y: height), end: .zero, options: [])
        guard let image = context.makeImage() else { return nil }
        cache.setObject(image, forKey: "\(url.path)#reflection" as NSString, cost: image.bytesPerRow * image.height)
        return image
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
    static func selection(cover: CGSize, unit: CGFloat, corner: CGFloat? = nil, colors: [UInt32] = []) -> UIImage {
        painted("selection \(cover.width) \(cover.height) \(unit) \(corner ?? -1) \(colors)",
                size: CGSize(width: cover.width + 2 * selectionReach * unit,
                             height: cover.height + 2 * selectionReach * unit)) { context, size in
            let inset = (selectionReach - 11 + 2.25) * unit
            let ring = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
            // A given corner is the cover's: the ring turns around it, as far off as its sides are.
            let radius = corner.map { $0 + (11 - 2.25) * unit } ?? 30 * unit
            let path = UIBezierPath(roundedRect: ring, cornerRadius: radius).cgPath
            if colors.count > 1 {
                for (blur, alpha) in [(70.0, 0.75), (24.0, 0.95)] {
                    context.saveGState()
                    context.setShadow(offset: .zero, blur: blur * unit, color: color(colors[1], alpha).cgColor)
                    context.addPath(path)
                    context.setLineWidth(4.5 * unit)
                    context.setStrokeColor(color(colors[0]).cgColor)
                    context.strokePath()
                    context.restoreGState()
                }
                stroke(context, path, width: 4.5 * unit, from: CGPoint(x: ring.minX, y: ring.midY),
                       to: CGPoint(x: ring.maxX, y: ring.midY),
                       colors: colors.enumerated().map { (CGFloat($0) / CGFloat(colors.count - 1), color($1)) })
            } else {
                light(context, around: ring.insetBy(dx: -2.25 * unit, dy: -2.25 * unit), radius: radius + 2.25 * unit,
                      unit: unit)
                stroke(context, path, width: 4.5 * unit, from: CGPoint(x: ring.midX, y: ring.minY),
                       to: CGPoint(x: ring.midX, y: ring.maxY),
                       colors: [(0, color(0x80d6fa)), (0.4, color(0x65cdfc)), (1, color(0x4a8fd8))])
            }
        }
    }

    // The light around the home's ring, falling off as the mockup's does: nested shapes from the outside in, each
    // adding what the ones around it lack. A shadow's blur would not scale with the screen.
    private static func light(_ context: CGContext, around edge: CGRect, radius: CGFloat, unit: CGFloat) {
        let reach = selectionReach - 11
        var covered: CGFloat = 0
        for distance in stride(from: reach, through: 0, by: -1.5) {
            let strength = 0.24 * exp(-distance / 27) * (1 - (distance / reach) * (distance / reach))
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
    static func playButton(size: CGSize, unit: CGFloat) -> UIImage {
        painted("play \(size.width) \(size.height) \(unit)",
                size: CGSize(width: size.width + 2 * playReach * unit,
                             height: size.height + 2 * playReach * unit)) { context, canvas in
            let outer = CGRect(origin: .zero, size: canvas).insetBy(dx: playReach * unit, dy: playReach * unit)
            let outerPath = UIBezierPath(roundedRect: outer, cornerRadius: 28 * unit).cgPath
            context.saveGState()
            context.setShadow(offset: .zero, blur: 44 * unit, color: color(0x1c7fe6, 0.7).cgColor)
            context.addPath(outerPath)
            context.setFillColor(color(0x17486a).cgColor)
            context.fillPath()
            context.restoreGState()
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

extension CGImage {
    // The picture's warm colours, averaged and lit enough to colour the room behind it; its mean colour when it has
    // hardly any.
    var glowColor: Color? {
        let side = 8
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(self, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var warm = [CGFloat](repeating: 0, count: 3), mean = [CGFloat](repeating: 0, count: 3)
        var weight: CGFloat = 0
        for start in stride(from: 0, to: pixels.count, by: 4) {
            let channels = (0..<3).map { CGFloat(pixels[start + $0]) / 255 }
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
            UIColor(red: channels[0], green: channels[1], blue: channels[2], alpha: 1)
                .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
            let isWarm = (hue < 0.16 || hue > 0.94) && saturation > 0.35 && brightness > 0.25
            for channel in 0..<3 {
                mean[channel] += channels[channel] / CGFloat(side * side)
                if isWarm { warm[channel] += channels[channel] * saturation * brightness }
            }
            if isWarm { weight += saturation * brightness }
        }
        let isWarm = weight > CGFloat(side * side) * 0.04
        let picked = isWarm ? warm.map { $0 / weight } : mean
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: picked[0], green: picked[1], blue: picked[2], alpha: 1)
            .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        // A warm light leans to amber, as the mockup's does, rather than to red.
        return Color(hue: isWarm ? (hue + 0.02).truncatingRemainder(dividingBy: 1) : hue,
                     saturation: min(saturation * 1.5, 0.83), brightness: 0.62)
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

    var body: some View {
        let hue = Double((game.id &* 2_654_435_761) % 360) / 360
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
                .padding(10)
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
    @State private var loaded: (url: URL, image: CGImage)?
    @Environment(\.displayScale) private var scale

    var body: some View {
        let image = url.flatMap { url in
            loaded?.url == url ? loaded?.image : ArtLoader.shared.cached(url, maxPixel: Int(side * scale))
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
            guard let url, let image = await ArtLoader.shared.image(url, maxPixel: Int(side * scale)) else { return }
            withAnimation(.easeOut(duration: 0.25)) { loaded = (url, image) }
        }
    }

    private func art(_ image: CGImage?) -> some View {
        ZStack {
            if image == nil && placeholder {
                GeneratedTile(game: game)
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
