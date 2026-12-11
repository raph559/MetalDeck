import SwiftUI

extension HomeState {
    var whatsNewContent: WhatsNewContent { .bundled }

    // After an update, once the home is in front.
    func offerWhatsNew(launchedBefore: Bool) {
        let content = whatsNewContent, defaults = UserDefaults.standard, key = "whatsNewShown"
        switch whatsNewOffer(current: content.current, seen: defaults.string(forKey: key), launchedBefore: launchedBefore,
                             hasHighlights: !content.currentHighlights.isEmpty) {
        case .none:
            return
        case .record:
            defaults.set(content.current, forKey: key)
        case .show:
            defaults.set(content.current, forKey: key)
            whatsNew = WhatsNewState(page: .highlights)
        }
    }

    // From About: the highlights of this version when it has some, its notes otherwise.
    func openWhatsNew() {
        let content = whatsNewContent
        guard !content.notes.isEmpty else { return }
        Feedback.play(.select)
        whatsNew = content.currentHighlights.isEmpty ? WhatsNewState(page: .notes, notesOnly: true)
                                                     : WhatsNewState(page: .highlights)
    }

    func closeWhatsNew() {
        Feedback.play(.back)
        whatsNew = nil
    }

    func showReleaseNotes() {
        guard var news = whatsNew else { return }
        Feedback.play(.select)
        news.page = .notes
        news.line = 0
        whatsNew = news
    }

    func backFromNotes() {
        guard var news = whatsNew else { return }
        if news.notesOnly { return closeWhatsNew() }
        Feedback.play(.back)
        news.page = .highlights
        whatsNew = news
    }

    func showRelease(_ index: Int) {
        guard var news = whatsNew, whatsNewContent.notes.indices.contains(index), index != news.release else { return }
        Feedback.play(.move)
        news.release = index
        news.line = 0
        whatsNew = news
    }

    // What the sheet's layout lets the controller do; a list that fits again lets go of the focus in it.
    func whatsNewLayout(scrolls: Bool, stacked: Bool) {
        guard var news = whatsNew, news.listScrolls != scrolls || news.stacked != stacked else { return }
        news.listScrolls = scrolls
        news.stacked = stacked
        if !scrolls { news.item = nil }
        whatsNew = news
    }

    func whatsNewMove(_ direction: Direction) {
        guard var news = whatsNew else { return }
        let step = direction == .up || direction == .left ? -1 : 1
        switch news.page {
        case .highlights:
            // Into the list beside the buttons by going right, or over them by going up from Continue.
            let count = whatsNewContent.currentHighlights.count
            if let item = news.item {
                switch direction {
                case .up: news.item = max(item - 1, 0)
                case .down: news.item = item + 1 < count ? item + 1 : (news.stacked ? nil : item)
                case .left: if !news.stacked { news.item = nil }
                case .right: break
                }
                if news.item != item { Feedback.play(.move) }
            } else if news.listScrolls, count > 0,
                      news.stacked ? direction == .up && news.focus == 0 : direction == .right {
                news.item = news.stacked ? count - 1 : 0
                Feedback.play(.move)
            } else if direction == .up || direction == .down {
                let next = min(max(news.focus + step, 0), 1)
                if next != news.focus { Feedback.play(.move) }
                news.focus = next
            }
        case .notes:
            guard direction == .up || direction == .down else { return }
            news.line = min(max(news.line + step, 0), max(whatsNewContent.rows(news.release) - 1, 0))
        }
        whatsNew = news
    }

    func whatsNewPress(_ button: PadButton) {
        guard var news = whatsNew else { return }
        if news.page == .highlights, news.item != nil {
            if button == .a || button == .b {
                Feedback.play(.back)
                news.item = nil
                whatsNew = news
            }
            return
        }
        switch (news.page, button) {
        case (.highlights, .a):
            if news.focus == 0 {
                Feedback.play(.select)
                whatsNew = nil
            } else {
                showReleaseNotes()
            }
        case (.highlights, .b):
            closeWhatsNew()
        case (.notes, .b):
            backFromNotes()
        case (.notes, .leftShoulder):
            showRelease(news.release - 1)
        case (.notes, .rightShoulder):
            showRelease(news.release + 1)
        default:
            break
        }
    }
}

// About's way back to the sheet, while the app carries its changelog.
@MainActor
func whatsNewItems(_ state: HomeState) -> [SettingItem] {
    let content = state.whatsNewContent
    guard !content.notes.isEmpty else { return [] }
    return [SettingItem(id: "whatsNew", symbol: "sparkles", title: "What's new",
                        value: .action(releaseName(content.current)) { state.openWhatsNew() })]
}

// What a version brought, over the home blurred: its highlights, and every line of the changelog behind them. Sizes
// are in points of the 874 by 402 mockup, scaled with the screen.
struct WhatsNewSheet: View {
    @ObservedObject var state: HomeState
    @ObservedObject var pad: PadInput
    let insets: EdgeInsets
    @State private var entered = false
    @Environment(\.accessibilityReduceMotion) private var calm

    static let blue = Color(hex: 0x79c8ff)

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let u = min(max(min(size.width / 874, size.height / 402), 0.72), 1.24)
            let left = max(insets.leading, 26 * u), right = max(insets.trailing, 26 * u)
            let top = max(insets.top, 18 * u), bottom = max(insets.bottom, 18 * u)
            let width = min(size.width - left - right, 761 * u), height = min(size.height - top - bottom, 461 * u)
            ZStack {
                MenuBlur(shown: entered, delay: 0, strength: 0.3)
                    .allowsHitTesting(false)
                Color(hex: 0x080a10, opacity: 0.45)
                    .opacity(entered ? 1 : 0)
                    .animation(.easeOut(duration: 0.35), value: entered)
                    .contentShape(Rectangle())
                    .onTapGesture { state.closeWhatsNew() }
                // The sheet rises out of the home, settles, and a light runs along its rim.
                sheet(u: u, width: width, height: height)
                    .frame(width: width, height: height)
                    .scaleEffect(entered || calm ? 1 : 0.9)
                    .offset(y: entered || calm ? 0 : 40 * u)
                    .opacity(entered ? 1 : 0)
                    .animation(calm ? .easeOut(duration: 0.25) : .spring(response: 0.6, dampingFraction: 0.78).delay(0.05),
                               value: entered)
                    .position(x: left + (size.width - left - right) / 2, y: top + (size.height - top - bottom) / 2)
            }
            .frame(width: size.width, height: size.height)
        }
        .ignoresSafeArea()
        .onAppear { entered = true }
    }

    private func sheet(u: CGFloat, width: CGFloat, height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24 * u, style: .continuous)
        return ZStack {
            if let news = state.whatsNew {
                if news.page == .highlights {
                    HighlightsPage(state: state, pad: pad, u: u, narrow: width < 560 * u)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: -24 * u)),
                                                removal: .opacity.combined(with: .offset(x: -24 * u))))
                } else {
                    NotesPage(state: state, pad: pad, news: news, u: u, narrow: width < 560 * u)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 24 * u)),
                                                removal: .opacity.combined(with: .offset(x: 24 * u))))
                }
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.9), value: state.whatsNew?.page)
        .frame(width: width, height: height)
        .background(shape.fill(Color(hex: 0x10141d, opacity: 0.9)))
        .overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
        .overlay(Sweep(delay: 0.4, length: 1.2) { shape.strokeBorder(Color(hex: 0xa8dcff, opacity: 0.9), lineWidth: 1.5 * u) })
        .clipShape(shape)
        .shadow(color: .black.opacity(0.6), radius: 32 * u, y: 24 * u)
    }
}

// The ring the home puts round what the controller is on.
private struct FocusRing: ViewModifier {
    let shown: Bool
    let radius: CGFloat
    let u: CGFloat

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: radius + 4 * u, style: .continuous)
                    .strokeBorder(Color(hex: 0x4fe0fa, opacity: 0.85), lineWidth: 2 * u)
                    .padding(-4 * u)
                    .shadow(color: Color(hex: 0x40aaff, opacity: 0.42), radius: 9 * u)
                    .opacity(shown ? 1 : 0)
                    .animation(.easeOut(duration: 0.18), value: shown)
            }
    }
}

private struct ListHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// A band of light crossing what it draws once, from left to right; nothing with Reduce Motion.
private struct Sweep<Content: View>: View {
    let delay: Double
    var length: Double = 0.9
    @ViewBuilder let content: Content
    @State private var phase: CGFloat = -0.5
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        content
            .mask {
                GeometryReader { geometry in
                    LinearGradient(colors: [.clear, .white, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: geometry.size.width * 0.4)
                        .offset(x: phase * geometry.size.width)
                }
            }
            .opacity(calm || phase >= 1.1 ? 0 : 1)
            .allowsHitTesting(false)
            .onAppear {
                guard !calm else { return }
                withAnimation(.easeInOut(duration: length).delay(delay)) { phase = 1.1 }
            }
    }
}

// The highlights come in one after another as the sheet settles: the logo, the title, each line, then the buttons.
private struct HighlightsPage: View {
    @ObservedObject var state: HomeState
    @ObservedObject var pad: PadInput
    let u: CGFloat
    let narrow: Bool
    @State private var entered = false
    @Environment(\.accessibilityReduceMotion) private var calm

    private func arrive(_ delay: Double, x: CGFloat = 0, y: CGFloat = 0) -> Entrance {
        Entrance(shown: entered, offset: CGSize(width: x * u, height: y * u), delay: delay, calm: calm)
    }

    private var content: WhatsNewContent { state.whatsNewContent }
    private var focus: Int? { pad.connected && state.whatsNew?.item == nil ? state.whatsNew?.focus : nil }

    var body: some View {
        if narrow {
            VStack(alignment: .leading, spacing: 16 * u) {
                heading
                scrolling(EdgeInsets(top: 6 * u, leading: 6 * u, bottom: 6 * u, trailing: 6 * u))
                buttons
            }
            .padding(24 * u)
            .onAppear { entered = true }
        } else {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    heading
                    Spacer(minLength: 16 * u)
                    buttons
                }
                .padding(EdgeInsets(top: 26 * u, leading: 30 * u, bottom: 26 * u, trailing: 24 * u))
                .frame(width: 286 * u)
                .frame(maxHeight: .infinity)
                .background(LinearGradient(colors: [Color.white.opacity(0.025), .clear], startPoint: .top,
                                           endPoint: .center))
                Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
                scrolling(EdgeInsets(top: 22 * u, leading: 26 * u, bottom: 20 * u, trailing: 30 * u))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .onAppear { entered = true }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 0) {
            BrandMark()
                .frame(width: 26 * u, height: 28 * u)
                .scaleEffect(entered || calm ? 1 : 0.4)
                .animation(calm ? nil : .spring(response: 0.5, dampingFraction: 0.6).delay(0.2), value: entered)
                .modifier(arrive(0.2))
                .padding(.bottom, 16 * u)
            HStack(spacing: 6 * u) {
                Image(systemName: "sparkle").font(.system(size: 10.5 * u, weight: .semibold))
                    .rotationEffect(.degrees(entered || calm ? 0 : -140))
                    .scaleEffect(entered || calm ? 1 : 0.1)
                    .animation(calm ? nil : .spring(response: 0.7, dampingFraction: 0.55).delay(0.3), value: entered)
                Text("WHAT'S NEW").font(.system(size: 10.5 * u, weight: .semibold)).tracking(2 * u)
                    .overlay(Sweep(delay: 0.75) {
                        Text("WHAT'S NEW").font(.system(size: 10.5 * u, weight: .semibold)).tracking(2 * u)
                            .foregroundStyle(.white)
                    })
            }
            .foregroundStyle(WhatsNewSheet.blue)
            .modifier(arrive(0.26, y: 8))
            Text("MetalDeck \(releaseName(content.current))")
                .font(.system(size: 31 * u, weight: .bold))
                .tracking(-0.7 * u)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.top, 5 * u)
                .modifier(arrive(0.3, y: 12))
            Text("Version \(content.current)")
                .font(.system(size: 11.8 * u, weight: .medium))
                .foregroundStyle(Color(hex: 0x7f8a9e))
                .padding(.top, 8 * u)
                .modifier(arrive(0.36, y: 8))
        }
    }

    private var listFocus: Int? { pad.connected ? state.whatsNew?.item : nil }

    // Centred when it fits; taller than its room it scrolls, by touch or with the controller's focus, and fades out
    // at the bottom.
    private func scrolling(_ padding: EdgeInsets) -> some View {
        GeometryReader { outer in
            ScrollViewReader { reader in
                ScrollView(showsIndicators: false) {
                    list
                        .padding(padding)
                        .background(GeometryReader { inner in
                            Color.clear.preference(key: ListHeight.self, value: inner.size.height)
                        })
                        .frame(minHeight: outer.size.height)
                }
                .onPreferenceChange(ListHeight.self) { height in
                    state.whatsNewLayout(scrolls: height > outer.size.height + 1, stacked: narrow)
                }
                .onChange(of: state.whatsNew?.item) { index in
                    guard let index else { return }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { reader.scrollTo(index, anchor: .center) }
                }
                .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                             .init(color: .black, location: state.whatsNew?.listScrolls == true ? 0.88 : 1),
                                             .init(color: state.whatsNew?.listScrolls == true ? .clear : .black,
                                                   location: 1)],
                                     startPoint: .top, endPoint: .bottom))
            }
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 3 * u) {
            ForEach(Array(content.currentHighlights.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .top, spacing: 13 * u) {
                    Image(systemName: item.symbol)
                        .font(.system(size: 15 * u, weight: .medium))
                        .foregroundStyle(Color(hex: 0x6cc2ff))
                        .frame(width: 32 * u, height: 32 * u)
                        .background(RoundedRectangle(cornerRadius: 9 * u, style: .continuous)
                            .fill(Color(hex: 0x40a6f3, opacity: 0.12)))
                        .overlay(RoundedRectangle(cornerRadius: 9 * u, style: .continuous)
                            .strokeBorder(Color(hex: 0x6ec3ff, opacity: 0.18), lineWidth: 1))
                        .scaleEffect(entered || calm ? 1 : 0.5)
                        .animation(calm ? nil : .spring(response: 0.45, dampingFraction: 0.6).delay(0.4 + 0.08 * Double(index)),
                                   value: entered)
                    VStack(alignment: .leading, spacing: 2.5 * u) {
                        Text(item.title)
                            .font(.system(size: 13.8 * u, weight: .semibold))
                            .foregroundStyle(Color(hex: 0xf5f7fb))
                        Text(item.line)
                            .font(.system(size: 11.6 * u))
                            .foregroundStyle(Color(hex: 0x9da8bc))
                            .lineSpacing(2 * u)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(6 * u)
                .modifier(FocusRing(shown: listFocus == index, radius: 12 * u, u: u))
                .id(index)
                .modifier(arrive(0.38 + 0.08 * Double(index), x: 22))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var buttons: some View {
        VStack(spacing: 9 * u) {
            Button { Feedback.play(.select); state.whatsNew = nil } label: {
                HStack(spacing: 8 * u) {
                    if pad.connected {
                        Image(systemName: pad.glyphs[.a] ?? "a.circle.fill")
                            .font(.system(size: 15 * u, weight: .semibold))
                    }
                    Text("Continue").font(.system(size: 13.8 * u, weight: .bold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 38 * u)
                .background(RoundedRectangle(cornerRadius: 11 * u, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0x3ec0fa), Color(hex: 0x2786f0)], startPoint: .leading,
                                         endPoint: .trailing)))
                .overlay(Sweep(delay: 1.05, length: 0.7) {
                    RoundedRectangle(cornerRadius: 11 * u, style: .continuous).fill(Color.white.opacity(0.4))
                })
                .modifier(FocusRing(shown: focus == 0, radius: 11 * u, u: u))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            Button { state.showReleaseNotes() } label: {
                HStack {
                    Text("Full release notes").font(.system(size: 12.2 * u, weight: .semibold))
                    Spacer(minLength: 8 * u)
                    Image(systemName: "chevron.right").font(.system(size: 11 * u, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x8f9cb3))
                }
                .foregroundStyle(Color(hex: 0xcfd7e6))
                .padding(.horizontal, 12 * u)
                .frame(height: 34 * u)
                .background(RoundedRectangle(cornerRadius: 10 * u, style: .continuous).fill(Color.white.opacity(0.055)))
                .overlay(RoundedRectangle(cornerRadius: 10 * u, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
                .modifier(FocusRing(shown: focus == 1, radius: 10 * u, u: u))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
        }
        .modifier(arrive(0.6, y: 14))
    }
}

private struct NotesPage: View {
    @ObservedObject var state: HomeState
    @ObservedObject var pad: PadInput
    let news: WhatsNewState
    let u: CGFloat
    let narrow: Bool

    private var content: WhatsNewContent { state.whatsNewContent }
    private var release: ReleaseNote? {
        content.notes.indices.contains(news.release) ? content.notes[news.release] : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            notes(release)
            Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1)
            footer
        }
    }

    private var header: some View {
        HStack(spacing: 14 * u) {
            Button { state.backFromNotes() } label: {
                HStack(spacing: 6 * u) {
                    Image(systemName: "chevron.left").font(.system(size: 11 * u, weight: .semibold))
                    Text(news.notesOnly ? "Close" : "What's new").font(.system(size: 12.2 * u, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.leading, 9 * u)
                .padding(.trailing, 12 * u)
                .frame(height: 28 * u)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                .contentShape(MinimumHit())
            }
            .buttonStyle(PressStyle())
            if !narrow {
                Text("Release notes").font(.system(size: 16.5 * u, weight: .bold)).tracking(-0.2 * u).lineLimit(1)
            }
            Spacer(minLength: 8 * u)
            versions
        }
        .padding(.horizontal, 28 * u)
        .frame(height: 54 * u)
        .background(Color.white.opacity(0.02))
    }

    private var versions: some View {
        HStack(spacing: 3 * u) {
            ForEach(Array(content.notes.enumerated()), id: \.offset) { index, note in
                let on = index == news.release
                Text(note.version)
                    .font(.system(size: 11.8 * u, weight: .semibold))
                    .foregroundStyle(on ? .white : Color(hex: 0x8e9ab0))
                    .padding(.horizontal, 12 * u)
                    .frame(maxHeight: .infinity)
                    .background {
                        if on {
                            RoundedRectangle(cornerRadius: 12 * u, style: .continuous)
                                .fill(Color(hex: 0x40a6f3, opacity: 0.24))
                                .overlay(RoundedRectangle(cornerRadius: 12 * u, style: .continuous)
                                    .strokeBorder(Color(hex: 0x6ec3ff, opacity: 0.35), lineWidth: 1))
                                .matchedGeometryEffect(id: "release", in: space)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { state.showRelease(index) }
            }
        }
        .padding(3 * u)
        .frame(height: 30 * u)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: news.release)
    }

    @Namespace private var space

    private func notes(_ release: ReleaseNote?) -> some View {
        ScrollViewReader { reader in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows(release).enumerated()), id: \.offset) { index, row in
                        rowView(row, first: index == 0).id(index)
                    }
                }
                .padding(EdgeInsets(top: 18 * u, leading: 28 * u, bottom: 20 * u, trailing: 38 * u))
                .id(news.release)
                .transition(.opacity)
            }
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.86),
                                         .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .onChange(of: news.line) { line in
                withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { reader.scrollTo(line, anchor: .top) }
            }
            .onChange(of: news.release) { _ in reader.scrollTo(0, anchor: .top) }
        }
        .frame(maxHeight: .infinity)
    }

    private enum Row {
        case section(String)
        case line(ReleaseNote.Line)
    }

    private func rows(_ release: ReleaseNote?) -> [Row] {
        (release?.sections ?? []).flatMap { [Row.section($0.title)] + $0.lines.map(Row.line) }
    }

    @ViewBuilder
    private func rowView(_ row: Row, first: Bool) -> some View {
        switch row {
        case .section(let title):
            VStack(alignment: .leading, spacing: 0) {
                Text(title.uppercased())
                    .font(.system(size: 10.5 * u, weight: .bold))
                    .tracking(1.2 * u)
                    .foregroundStyle(WhatsNewSheet.blue)
                    .padding(.bottom, 7 * u)
                Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
            }
            .padding(.top, first ? 0 : 10 * u)
            .padding(.bottom, 9 * u)
        case .line(let line):
            HStack(alignment: .firstTextBaseline, spacing: 10 * u) {
                Circle().fill(Color(hex: 0x79c8ff, opacity: 0.65)).frame(width: 5 * u, height: 5 * u)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 1.5 * u }
                VStack(alignment: .leading, spacing: 4 * u) {
                    lineText(line)
                    ForEach(Array(line.details.enumerated()), id: \.offset) { _, detail in
                        Text(noteText("– " + detail))
                            .font(.system(size: 11.6 * u))
                            .foregroundStyle(Color(hex: 0x8e9ab0))
                    }
                }
                .lineSpacing(3 * u)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, 8.5 * u)
        }
    }

    private func lineText(_ line: ReleaseNote.Line) -> Text {
        let body = Text(noteText(line.text)).foregroundColor(Color(hex: line.lead == nil ? 0xc9d1de : 0xa4afc2))
        let text = line.lead.map {
            Text($0).fontWeight(.semibold).foregroundColor(Color(hex: 0xf3f6fb))
                + Text("  ·  ").foregroundColor(Color(hex: 0x58657b)) + body
        } ?? body
        return text.font(.system(size: 12.2 * u))
    }

    private var footer: some View {
        HStack(spacing: 16 * u) {
            if let release {
                Text("MetalDeck \(release.version) · \(release.changes) changes").lineLimit(1)
            }
            Spacer(minLength: 8 * u)
            if pad.connected {
                if content.notes.count > 1 {
                    hint(Text("LB / RB").font(.system(size: 10 * u, weight: .bold)).padding(.horizontal, 6 * u)
                        .padding(.vertical, 1 * u)
                        .background(RoundedRectangle(cornerRadius: 5 * u).fill(Color.white.opacity(0.12))), "Version")
                }
                hint(Image(systemName: pad.glyphs[.b] ?? "b.circle.fill").font(.system(size: 15 * u)), "Back")
            }
        }
        .font(.system(size: 11.2 * u, weight: .medium))
        .foregroundStyle(Color(hex: 0x8e9ab0))
        .padding(.horizontal, 28 * u)
        .frame(height: 36 * u)
    }

    private func hint(_ key: some View, _ title: String) -> some View {
        HStack(spacing: 6 * u) {
            key.foregroundStyle(Color(hex: 0xe7edf7))
            Text(title)
        }
    }
}

// The changelog's own marks: links and code spans, and "Settings > Controller" as the app writes paths.
func noteText(_ text: String) -> AttributedString {
    let shown = text.replacingOccurrences(of: " > ", with: " › ")
    return (try? AttributedString(markdown: shown,
                                  options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
        ?? AttributedString(shown)
}
