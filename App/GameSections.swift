import SwiftUI

// Below a game's page: the store's description and screenshots, and what appinfo says about the game.
struct GameSections: View {
    let game: Game
    let store: StoreDetails?
    let loading: Bool
    @ObservedObject var state: HomeState
    let size: CGSize
    let insets: EdgeInsets

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            about
            if let shots = store?.screenshots, !shots.isEmpty {
                screenshots(shots)
                    .id(PageZone.screenshots)
            }
            details
                .id(PageZone.details)
        }
        .padding(.leading, insets.leading + 32)
        .padding(.trailing, insets.trailing + 32)
        .padding(.top, 30)
        .padding(.bottom, max(insets.bottom, 16) + 60)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.background.opacity(0.96))
    }

    @ViewBuilder
    private var about: some View {
        if let store, !store.summary.isEmpty || !store.genres.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle("About")
                if !store.summary.isEmpty {
                    Text(store.summary)
                        .font(.system(size: 15))
                        .foregroundStyle(Palette.primary.opacity(0.9))
                        .lineSpacing(3)
                        .frame(maxWidth: 720, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !store.genres.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(store.genres, id: \.self) { genre in
                                Text(genre)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(Palette.primary.opacity(0.85))
                                    .padding(.horizontal, 12)
                                    .frame(height: 28)
                                    .background(Color.white.opacity(0.08), in: Capsule())
                            }
                        }
                    }
                }
            }
        } else if loading {
            HStack(spacing: 10) {
                ProgressView().tint(Palette.secondary)
                Text("Loading the store page…")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.secondary)
            }
        }
    }

    private func screenshots(_ shots: [StoreScreenshot]) -> some View {
        let width = min(size.width * 0.3, 320)
        let focusedShot = state.pageFocus.zone == .screenshots ? state.pageFocus.shot : nil
        return VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Screenshots")
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(shots.indices, id: \.self) { index in
                            RemoteArtView(url: shots[index].thumbnail, side: width)
                                .frame(width: width, height: width * 9 / 16)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(.white.opacity(focusedShot == index ? 0.7 : 0.06),
                                                      lineWidth: focusedShot == index ? 2 : 1)
                                }
                                .scaleEffect(focusedShot == index ? 1.04 : 1)
                                .animation(.spring(response: 0.3, dampingFraction: 0.86), value: focusedShot)
                                .padding(.vertical, 6)
                                .id(index)
                                .onTapGesture {
                                    Feedback.play(.select)
                                    state.showShot(index)
                                }
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .onChange(of: focusedShot) { shot in
                    guard let shot else { return }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
                        proxy.scrollTo(shot, anchor: UnitPoint(x: 0.3, y: 0.5))
                    }
                }
            }
        }
    }

    private var details: some View {
        let rows = detailRows
        return VStack(alignment: .leading, spacing: 14) {
            SectionTitle("Details")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 340), spacing: 24, alignment: .topLeading)],
                      alignment: .leading, spacing: 16) {
                ForEach(rows.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(rows[index].label)
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.secondary)
                        Text(rows[index].value)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Palette.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private static let releaseFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "d MMM yyyy"
        return formatter
    }()

    private var detailRows: [(label: String, value: String)] {
        let details = game.details
        var rows: [(String, String)] = []
        if let developer = details.developer ?? store?.developers.first { rows.append(("Developer", developer)) }
        if let publisher = details.publisher ?? store?.publishers.first, publisher != rows.first?.1 || rows.isEmpty {
            rows.append(("Publisher", publisher))
        }
        if let released = store?.released ?? details.released.map({ Self.releaseFormat.string(from: $0) }) {
            rows.append(("Released", released))
        }
        if let review = details.review {
            rows.append(("Reviews", review.percent > 0 ? "\(review.summary) · \(review.percent)%" : review.summary))
        }
        if let metacritic = details.metacritic { rows.append(("Metacritic", "\(metacritic)")) }
        switch details.controller {
        case .full: rows.append(("Controller", "Full controller support"))
        case .partial: rows.append(("Controller", "Partial controller support"))
        case nil: break
        }
        rows.append(("Runs on", game.canRunHere ? "Linux, on MetalDeck" : "Windows only, not yet on MetalDeck"))
        if game.canRunHere && !game.isInstalled {
            if details.download > 0 { rows.append(("Download", "About \(formatSize(bytes: details.download))")) }
            if details.disk > 0 { rows.append(("Space needed", "About \(formatSize(bytes: details.disk))")) }
        }
        if !details.languages.isEmpty {
            let languages = details.languages
            rows.append(("Languages", languages.count <= 3 ? languages.joined(separator: ", ")
                         : "\(languages.prefix(3).joined(separator: ", ")) and \(languages.count - 3) more"))
        }
        if let categories = store?.categories, !categories.isEmpty {
            rows.append(("Features", categories.prefix(6).joined(separator: ", ")))
        }
        return rows
    }
}

private struct SectionTitle: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(Palette.primary)
    }
}

// A screenshot at full size over the page; arrows, taps on its sides or a swipe go to the next one.
struct ScreenshotViewer: View {
    let shots: [StoreScreenshot]
    let index: Int
    let size: CGSize
    let insets: EdgeInsets
    let show: (Int) -> Void
    let close: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.94)
            RemoteArtView(url: shots[index].full, side: max(size.width, size.height), fit: true)
                .frame(width: size.width - insets.leading - insets.trailing - 120, height: size.height - 40)
                .id(index)
                .transition(.opacity)
            HStack {
                arrow("chevron.backward", enabled: index > 0) { show(index - 1) }
                Spacer()
                arrow("chevron.forward", enabled: index < shots.count - 1) { show(index + 1) }
            }
            .padding(.leading, insets.leading + 16)
            .padding(.trailing, insets.trailing + 16)
            VStack {
                HStack {
                    Text("\(index + 1) / \(shots.count)")
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(Palette.secondary)
                    Spacer()
                    Button {
                        Feedback.play(.back)
                        close()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Palette.primary)
                            .frame(width: 36, height: 36)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }
                Spacer()
            }
            .padding(.leading, edgeRowMargin(insets.leading) + 24)
            .padding(.trailing, edgeRowMargin(insets.trailing) + 24)
            .padding(.top, insets.top + 14)
        }
        .animation(.easeInOut(duration: 0.2), value: index)
        .gesture(DragGesture(minimumDistance: 30).onEnded { value in
            guard abs(value.translation.width) > abs(value.translation.height) else { return }
            if value.translation.width < -60 { show(index + 1) }
            if value.translation.width > 60 { show(index - 1) }
        })
    }

    private func arrow(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Feedback.play(.move)
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Palette.primary)
                .frame(width: 44, height: 44)
                .background(.ultraThinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0)
        .disabled(!enabled)
    }
}
