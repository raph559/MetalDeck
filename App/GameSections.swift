import SwiftUI

// What a game's page shows under its tabs: how it starts, the store's description, the details and screenshots; all
// its screenshots; or each way it starts. A new tab's content slides in from the side of the tab it comes from.
struct PageContent: View {
    let game: Game
    let store: StoreDetails?
    let loading: Bool
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    let layout: PageLayout
    // A controller is there: its place is drawn.
    let focused: Bool
    let calm: Bool

    static func itemID(_ focus: PageFocus) -> String { "page \(focus.tab) \(focus.item)" }

    private var focus: PageFocus { state.pageFocus }
    private var shots: [StoreScreenshot] { store?.screenshots ?? [] }

    private func on(_ target: PageTarget) -> Bool {
        focused && state.pageMenu == nil && focus.zone == .content && focus.target == target
    }

    var body: some View {
        let p = layout
        let step = CGFloat(focus.tabStep)
        ZStack(alignment: .topLeading) {
            Group {
                switch focus.tab {
                case .info: info(p)
                case .media: media(p)
                case .launch: launches(p)
                }
            }
            .id(focus.tab)
            .transition(calm ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(x: p(80) * step)),
                                                      removal: .opacity.combined(with: .offset(x: -p(80) * step))))
        }
        .frame(width: p.right - p.left, alignment: .topLeading)
        .padding(.leading, p.left)
        .frame(width: p.size.width, alignment: .topLeading)
        .animation(.spring(response: 0.4, dampingFraction: 0.9), value: focus.tab)
    }

    // Game Info: how it starts, what it is and its details on the left; its screenshots two to a row on the right, one
    // where the page is too narrow for two beside the text.
    private func info(_ p: PageLayout) -> some View {
        let launches = game.isInstalled && game.launches.count > 1
        let columns = infoShotColumns(width: Double(p.contentWidth))
        let gridWidth = p(CGFloat(columns) * 422 + CGFloat(columns - 1) * 30)
        let text = max(p.right - p.left - gridWidth - p(48), 0)
        return HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if launches {
                    start(p)
                        .id("page \(PageTab.info) 0")
                        .padding(.bottom, p(27.5))
                }
                about(p)
                details(p, width: text)
                    .padding(.top, p(44))
            }
            .frame(width: text, alignment: .leading)
            Spacer(minLength: 0)
            grid(p, columns: columns, cell: p(422), offset: (launches ? 1 : 0) + (store?.hasMore == true ? 1 : 0), tab: .info,
                 count: infoShotCount(shots.count, columns: columns))
                .frame(width: gridWidth, alignment: .topLeading)
        }
    }

    // More under the summary shows the store's whole text; Less goes back to the summary.
    private func moreButton(_ p: PageLayout, open: Bool) -> some View {
        let lit = on(.moreText)
        return Button {
            Feedback.play(.select)
            state.aboutOpen.toggle()
        } label: {
            HStack(spacing: p(10)) {
                Text(open ? "Less" : "More")
                Image(systemName: "chevron.down")
                    .font(.system(size: p(22), weight: .semibold))
                    .rotationEffect(.degrees(open ? 180 : 0))
            }
            .font(.system(size: p(30), weight: .medium))
            .foregroundStyle(Color(hex: 0x61cbf4))
            .padding(.horizontal, p(14))
            .frame(height: p(56))
            .overlay(Capsule().strokeBorder(.white.opacity(lit ? 0.9 : 0), lineWidth: p.line(3)))
            .animation(.easeOut(duration: 0.15), value: lit)
            .contentShape(MinimumHit())
        }
        .buttonStyle(PressStyle())
        .padding(.leading, -p(14))
        .accessibilityLabel(open ? "Show less" : "Show the whole description")
    }

    private func start(_ p: PageLayout) -> some View {
        let kept = service.keptLaunch(for: game)
        let shape = RoundedRectangle(cornerRadius: p(14), style: .continuous)
        return Button {
            Feedback.play(.select)
            service.chooseLaunch(game)
        } label: {
            HStack(spacing: p(20)) {
                HStack(spacing: p(8)) {
                    Text("Starts with:")
                        .foregroundStyle(Color(hex: 0xacb3bf))
                    Text(kept.map { launchChoiceTitle($0, game: game.name) } ?? "Ask each time")
                        .foregroundStyle(.white)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Text("Change")
                    .fontWeight(.medium)
                    .foregroundStyle(Color(hex: 0x61cbf4))
            }
            .font(.system(size: p(30)))
            .padding(.horizontal, p(28))
            .frame(height: p(76))
            .background(Glass(shape: shape, rim: p.line(2), fill: 0.08))
            .overlay(shape.strokeBorder(.white.opacity(on(.change) ? 0.9 : 0), lineWidth: p.line(3)).padding(-p(5)))
            .animation(.easeOut(duration: 0.15), value: on(.change))
            .contentShape(MinimumHit())
        }
        .buttonStyle(PressStyle())
    }

    @ViewBuilder
    private func about(_ p: PageLayout) -> some View {
        if let store, !store.summary.isEmpty {
            let open = state.aboutOpen && store.hasMore
            VStack(alignment: .leading, spacing: p(16)) {
                Text(open ? store.about : store.summary)
                    .font(.system(size: p(30)))
                    .tracking(-p(0.75))
                    .foregroundStyle(Color(hex: 0xbbc2cd))
                    .lineSpacing(p(4.8))
                    .fixedSize(horizontal: false, vertical: true)
                    .id(open)
                    .transition(.opacity)
                if store.hasMore {
                    moreButton(p, open: open)
                        .id("page \(PageTab.info) \(game.isInstalled && game.launches.count > 1 ? 1 : 0)")
                }
            }
            .animation(calm ? .easeOut(duration: 0.2) : .easeInOut(duration: 0.3), value: open)
        } else if loading {
            HStack(spacing: p(16)) {
                ProgressView().tint(Palette.secondary)
                Text("Loading the store page…")
                    .font(.system(size: p(28)))
                    .foregroundStyle(Palette.secondary)
            }
        }
    }

    // Two to a line, each line as tall as its longer value: a lazy grid measured long values narrower than it drew
    // them, and what came after ran into them.
    private func details(_ p: PageLayout, width: CGFloat) -> some View {
        let rows = detailRows
        let column = max((width - p(40)) / 2, 0)
        return VStack(alignment: .leading, spacing: p(30)) {
            ForEach(Array(stride(from: 0, to: rows.count, by: 2)), id: \.self) { start in
                HStack(alignment: .top, spacing: p(40)) {
                    ForEach(start..<min(start + 2, rows.count), id: \.self) { index in
                        VStack(alignment: .leading, spacing: p(10)) {
                            Text(rows[index].label.uppercased())
                                .font(.system(size: p(22), weight: .semibold))
                                .tracking(p(1.1))
                                .foregroundStyle(Color(hex: 0x9ea6ae))
                            Text(rows[index].value)
                                .font(.system(size: p(29), weight: .medium))
                                .tracking(-p(0.72))
                                .foregroundStyle(.white)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(width: column, alignment: .leading)
                    }
                }
            }
            if let genres = store?.genres, !genres.isEmpty {
                FlowRow(spacing: p(14)) {
                    ForEach(genres, id: \.self) { genre in
                        Text(genre)
                            .font(.system(size: p(25), weight: .medium))
                            .foregroundStyle(Color(hex: 0xd5dae5))
                            .padding(.horizontal, p(22))
                            .frame(height: p(48))
                            .background(Glass(shape: Capsule(), rim: p.line(2), fill: 0.08))
                    }
                }
            }
        }
    }

    // Media: every screenshot, four to a row on the iPhone 16 Pro, more on a wider page.
    @ViewBuilder
    private func media(_ p: PageLayout) -> some View {
        if shots.isEmpty {
            about(p)
        } else {
            let columns = mediaColumns(width: Double(p.contentWidth))
            grid(p, columns: columns, cell: (p.right - p.left - CGFloat(columns - 1) * p(30)) / CGFloat(columns),
                 offset: 0, tab: .media, count: shots.count)
        }
    }

    private func grid(_ p: PageLayout, columns: Int, cell: CGFloat, offset: Int, tab: PageTab, count: Int) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(cell), spacing: p(30), alignment: .topLeading),
                                 count: columns), alignment: .leading, spacing: p(30)) {
            ForEach(0..<min(count, shots.count), id: \.self) { index in
                // Game Info's last cell, when Media has more, shows how many more and opens Media.
                let more = index == count - 1 && shots.count > count ? shots.count - index : 0
                ShotCell(shot: shots[index], width: cell, layout: p,
                         focused: more > 0 ? on(.allShots) : on(.shot(index)), more: more) {
                    if more > 0 {
                        Feedback.play(.move)
                        state.pageFocus.show(.media)
                    } else {
                        Feedback.play(.select)
                        state.showShot(index)
                    }
                }
                .id("page \(tab) \(index + offset)")
            }
        }
    }

    // Launch Options: each way the game starts, and the switch that keeps the one taken.
    private func launches(_ p: PageLayout) -> some View {
        let kept = service.keptLaunch(for: game)
        let width = min(p(1005), p.right - p.left)
        return VStack(alignment: .leading, spacing: p(21)) {
            ForEach(0..<game.launches.count, id: \.self) { index in
                let entry = game.launches[index]
                // With a controller the lit row is its place; by touch, the kept choice.
                LaunchRow(title: launchChoiceTitle(entry, game: game.name), command: launchCommand(entry),
                          symbol: launchSymbol(entry), width: width, layout: p,
                          lit: focused ? on(.launch(index)) : kept == entry) {
                    Feedback.play(service.shortfall == nil ? .launch : .select)
                    service.play(game, with: entry, keeping: kept != nil)
                }
                .id("page \(PageTab.launch) \(index)")
            }
            KeepSwitch(on: kept != nil, layout: p, focused: on(.keep)) {
                Feedback.play(.select)
                service.keepLaunch(kept == nil ? game.launch ?? game.launches.first : nil, for: game)
            }
            .id("page \(PageTab.launch) \(game.launches.count)")
            .padding(.top, p(18))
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
        if game.canRunHere && !game.isInstalled && details.download > 0 {
            rows.append(("Download", "About \(formatSize(bytes: details.download))"))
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

// Views laid out left to right, onto the next line when the line is full.
private struct FlowRow: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                y += line + spacing
                x = 0
                line = 0
            }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += line + spacing
                x = bounds.minX
                line = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

private struct ShotCell: View {
    let shot: StoreScreenshot
    let width: CGFloat
    let layout: PageLayout
    let focused: Bool
    // The screenshots this cell stands for in Media, itself included; 0 for a plain screenshot.
    var more = 0
    let open: () -> Void

    var body: some View {
        let p = layout
        let shape = RoundedRectangle(cornerRadius: p(14), style: .continuous)
        RemoteArtView(url: shot.thumbnail, side: width)
            .frame(width: width, height: width * 9 / 16)
            .overlay {
                if more > 0 {
                    ZStack {
                        Color.black.opacity(0.58)
                        Text("+\(more)")
                            .font(.system(size: p(54), weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                    }
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(focused ? 0.9 : 0.22), lineWidth: p.line(focused ? 3 : 2)))
            .scaleEffect(focused ? 1.04 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.86), value: focused)
            .contentShape(shape)
            .onTapGesture(perform: open)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(more > 0 ? "\(more) more screenshots in Media" : "Screenshot")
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
                            .background(Glass(shape: Circle(), rim: 1, fill: 0.14))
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
                .background(Glass(shape: Circle(), rim: 1, fill: 0.14))
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0)
        .disabled(!enabled)
    }
}
