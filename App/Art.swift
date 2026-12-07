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

enum Palette {
    static let background = Color(red: 0x10 / 255, green: 0x12 / 255, blue: 0x16 / 255)
    static let accent = Color(red: 0x1f / 255, green: 0x6f / 255, blue: 0xd1 / 255)
    static let primary = Color(white: 0.94)
    static let secondary = Color(red: 0.62, green: 0.64, blue: 0.69)
    static let ready = Color(red: 0.30, green: 0.76, blue: 0.54)
    static let waiting = Color(red: 0.88, green: 0.64, blue: 0.23)
    static let problem = Color(red: 0.90, green: 0.36, blue: 0.36)
    static let idle = Color(white: 0.5)
}

enum Haptics {
    static func light() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func medium() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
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
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            let loaded = await ArtLoader.shared.image(url, maxPixel: Int(side * scale))
            withAnimation(.easeOut(duration: 0.25)) { image = loaded }
        }
    }
}
