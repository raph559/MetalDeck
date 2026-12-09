import ImageIO
import SwiftUI
import UIKit

// Steam's library art, decoded off the main thread at the size it is shown, never at full size.
actor ArtLoader {
    static let shared = ArtLoader()
    private let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 120 << 20
        return cache
    }()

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
    // The light of a focused cover and of Play: a brighter, cooler accent.
    static let glow = Color(red: 0.32, green: 0.66, blue: 1.0)
    static let night = Color(red: 0x0b / 255, green: 0x10 / 255, blue: 0x1c / 255)
}

// The home's glass: a dark see-through fill, a rim lit from above and a soft shadow under it.
struct Glass<S: InsettableShape>: View {
    let shape: S
    var lit = false

    var body: some View {
        shape.fill(.ultraThinMaterial)
            .overlay(shape.fill(Palette.night.opacity(0.42)))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(lit ? 0.42 : 0.2), .white.opacity(0.03)],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

extension CGImage {
    // The picture's mean colour, brightened and saturated enough to light the room behind it.
    var glowColor: Color? {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(self, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
            .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return Color(hue: hue, saturation: min(saturation * 1.5, 0.95), brightness: max(brightness, 0.75))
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
    @State private var image: CGImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        Group {
            if fit {
                art
            } else {
                // Filled art covers the size it is offered without asking for more, which would widen its container.
                Color.clear.overlay { art }
            }
        }
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            let loaded = await ArtLoader.shared.image(url, maxPixel: Int(side * scale))
            withAnimation(.easeOut(duration: 0.25)) { image = loaded }
        }
    }

    @ViewBuilder
    private var art: some View {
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
