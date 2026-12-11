import SwiftUI

// A question over the screen it came from, blurred and darkened. A question that takes another's place keeps the blur
// and the veil: only the question itself arrives again.
struct PromptPanel: View {
    let prompt: Prompt
    @ObservedObject var state: HomeState
    @ObservedObject var pad: PadInput
    let insets: EdgeInsets
    @State private var entered = false

    // A light blur and a veil that lets the screen it came from be told: its page, not its colours.
    private static let blur: CGFloat = 0.3
    private static let veil: Double = 0.6

    var body: some View {
        ZStack(alignment: .topLeading) {
            MenuBlur(shown: true, delay: 0, strength: Self.blur)
                .allowsHitTesting(false)
            Color(hex: 0x050812, opacity: Self.veil)
                .opacity(entered ? 1 : 0)
                .animation(.easeOut(duration: 0.25), value: entered)
                .contentShape(Rectangle())
                .onTapGesture(perform: cancel)
            PromptCard(prompt: prompt, state: state, pad: pad, insets: insets)
                .id(prompt.id)
                .transition(.asymmetric(insertion: .identity, removal: .opacity))
        }
        .ignoresSafeArea()
        .onAppear { entered = true }
    }

    private func cancel() {
        guard prompt.cancel != nil else { return }
        Feedback.play(.back)
        state.answer(nil)
    }
}

// What the question is about, the question and its answers, side by side or in a list. Sizes are in the units of the
// 2000 by 920 mockup the launch options follow too.
private struct PromptCard: View {
    let prompt: Prompt
    @ObservedObject var state: HomeState
    @ObservedObject var pad: PadInput
    let insets: EdgeInsets
    @State private var entered = false
    @Environment(\.accessibilityReduceMotion) private var calm

    private static let width: CGFloat = 1005
    private static let height: CGFloat = 99.5
    private static let gap: CGFloat = 27
    private static let reach: CGFloat = 10.5

    var body: some View {
        GeometryReader { geometry in
            let fit = questionFit(width: geometry.size.width, height: geometry.size.height, leading: insets.leading,
                                  trailing: insets.trailing, top: insets.top, contentBottom: contentBottom)
            let p = PageLayout(size: geometry.size, insets: insets, unit: CGFloat(fit.unit))
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    heading(p)
                    if let game = prompt.game {
                        cover(game, p)
                    } else if let symbol = prompt.symbol {
                        tile(symbol, p)
                    }
                    if prompt.layout == .list { list(p) } else { answers(p) }
                }
                .offset(x: fit.x, y: fit.y)
                if pad.connected {
                    HintPill(glyphs: pad.glyphs, hints: hints, unit: p.unit)
                        .offset(x: fit.hintX, y: fit.hintY)
                        .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: p(40)), delay: 0.12,
                                           calm: calm))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .onAppear { entered = true }
    }

    // Where the answers end, in the mockup's units: a long list reaches below the cover.
    private var contentBottom: Double {
        guard prompt.layout == .list else { return QuestionMeasures.coverBottom }
        let count = Double(rows.count), tall = rows.count > 5
        let total = count * (tall ? 70 : 84) + max(count - 1, 0) * (tall ? 10 : 14)
        return max(QuestionMeasures.coverBottom, 316 + total)
    }

    private var focused: PromptTarget? {
        guard pad.connected, prompt.targets.indices.contains(state.promptFocus) else { return nil }
        return prompt.targets[state.promptFocus]
    }

    private var hints: [(PadButton, String)] {
        [(.a, "Select")] + (prompt.cancel.map { [(.b, prompt.choices[$0].title)] } ?? [])
    }

    private func answer(_ index: Int) {
        Feedback.play(prompt.choices[index].launches ? .launch : .select)
        state.answer(index)
    }

    // What the question is about, as the launch options say it.
    private func heading(_ p: PageLayout) -> some View {
        VStack(alignment: .leading, spacing: p(9.5)) {
            Text((prompt.eyebrow ?? "").uppercased())
                .font(.system(size: p(28), weight: .semibold))
                .tracking(p(3.2))
                .foregroundStyle(Color(hex: 0x7a9aa8))
                .frame(height: p(33.4))
            Text(prompt.title)
                .font(.system(size: p(54.5), weight: .bold))
                .tracking(-p(1.09))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(width: p(1370), alignment: .leading)
        .offset(x: p(315), y: p(173))
        .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: -p(30)), delay: 0, calm: calm))
    }

    private func cover(_ game: Game, _ p: PageLayout) -> some View {
        let shape = RoundedRectangle(cornerRadius: p(18), style: .continuous)
        return ArtView(url: game.art.cover, game: game, side: p(432))
            .frame(width: p(288), height: p(432))
            .background(LaunchProbe(game: game.id, depth: 3, corner: p(18),
                                    art: LaunchArt(url: game.art.cover, side: p(432))))
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.1), lineWidth: p.line(2)))
            .offset(x: p(316), y: p(316))
            .modifier(Entrance(shown: entered, offset: CGSize(width: -p(60), height: 0), delay: 0.04, calm: calm))
    }

    // A question about no game has a symbol where the game's art would be, on a plate of the same size.
    private func tile(_ symbol: String, _ p: PageLayout) -> some View {
        let shape = RoundedRectangle(cornerRadius: p(18), style: .continuous)
        return ZStack {
            shape.fill(LinearGradient(colors: [Color(hex: 0x1b2d4d), Color(hex: 0x0c1322)],
                                      startPoint: .top, endPoint: .bottom))
            Image(systemName: symbol)
                .font(.system(size: p(118), weight: .medium))
                .foregroundStyle(LinearGradient(colors: [Color(hex: 0xd6ecff), Color(hex: 0x6fb2ff)],
                                                startPoint: .top, endPoint: .bottom))
                .shadow(color: Color(hex: 0x2f80e9, opacity: 0.55), radius: p(28))
        }
        .frame(width: p(288), height: p(432))
        .overlay(shape.strokeBorder(.white.opacity(0.1), lineWidth: p.line(2)))
        .offset(x: p(316), y: p(316))
        .modifier(Entrance(shown: entered, offset: CGSize(width: -p(60), height: 0), delay: 0.04, calm: calm))
    }

    // The question, what it comes to, and the answers side by side: beside the game's art, centred on it.
    private func answers(_ p: PageLayout) -> some View {
        let covered = prompt.hasArt
        let spaced = prompt.layout == .row && prompt.space != nil
        let gap: CGFloat = prompt.question != nil && !prompt.message.isEmpty && !spaced ? 56.8 : 46
        return ZStack(alignment: covered ? .leading : .topLeading) {
            VStack(alignment: .leading, spacing: 0) {
                if let question = prompt.question {
                    Text(question)
                        .font(.system(size: p(44), weight: .bold))
                        .tracking(-p(0.88))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !prompt.message.isEmpty {
                    Text(prompt.message)
                        .font(.system(size: p(31)))
                        .tracking(-p(0.78))
                        .foregroundStyle(prompt.problem ? Palette.problem : Color(hex: 0xb0b2b9))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, prompt.question == nil ? 0 : p(23))
                }
                if spaced, let space = prompt.space {
                    VStack(alignment: .leading, spacing: p(14)) {
                        if let bar = storageBar(space) { StorageBar(bar: bar, fits: space.fits, height: p(25)) }
                        StorageLegend(space: space, layout: p)
                    }
                    .padding(.top, p(36))
                }
                buttons(p).padding(.top, p(gap))
            }
            .frame(width: p(Self.width), alignment: .leading)
        }
        .frame(width: p(Self.width), height: covered ? p(432) : nil, alignment: covered ? .leading : .topLeading)
        .offset(x: p(covered ? 680 : 315), y: p(316))
        .modifier(Entrance(shown: entered, offset: CGSize(width: p(80), height: 0), delay: 0.08, calm: calm))
    }

    private func look(_ index: Int) -> PromptAnswer.Look {
        let choice = prompt.choices[index]
        if choice.role == .destructive { return .destructive }
        if choice.role == .cancel { return .normal }
        return index == prompt.choices.firstIndex(where: { $0.role == .normal }) ? .main : .normal
    }

    // The answers side by side, one ring gliding to the one the controller is on.
    private func buttons(_ p: PageLayout) -> some View {
        let indices = Array(prompt.choices.indices)
        let count = CGFloat(max(indices.count, 1))
        let width = (p(Self.width) - p(Self.gap) * (count - 1)) / count
        let at = indices.firstIndex { focused == .choice($0) }
        return ZStack(alignment: .topLeading) {
            if let at {
                PromptRing(radius: 20 + Self.reach, layout: p)
                    .frame(width: width + 2 * p(Self.reach), height: p(Self.height) + 2 * p(Self.reach))
                    .offset(x: CGFloat(at) * (width + p(Self.gap)) - p(Self.reach), y: -p(Self.reach))
                    .id(calm ? at : -1)
                    .transition(.opacity)
            }
            HStack(spacing: p(Self.gap)) {
                ForEach(indices, id: \.self) { index in
                    PromptAnswer(choice: prompt.choices[index], look: look(index), layout: p) { answer(index) }
                        .frame(width: width, height: p(Self.height))
                }
            }
        }
        .frame(width: p(Self.width), height: p(Self.height), alignment: .topLeading)
        .animation(calm ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.82), value: at)
    }

    // What the controller can stand on, top to bottom: the choices, the checkbox, then the way out.
    private var rows: [PromptTarget] {
        let plain = prompt.choices.indices.filter { prompt.choices[$0].role != .cancel }.map(PromptTarget.choice)
        return plain + (prompt.flag == nil ? [] : [.flag]) + (prompt.cancel.map { [PromptTarget.choice($0)] } ?? [])
    }

    // The answers one under the other, for a question with several: beside the game's art when it has some.
    private func list(_ p: PageLayout) -> some View {
        let rows = self.rows
        let covered = prompt.hasArt
        let tall = rows.count > 5
        let height: CGFloat = tall ? 70 : 84, gap: CGFloat = tall ? 10 : 14
        let total = CGFloat(rows.count) * height + CGFloat(max(rows.count - 1, 0)) * gap
        let at = rows.firstIndex { focused == $0 }
        return ZStack(alignment: .topLeading) {
            if let at {
                PromptRing(radius: 20 + Self.reach, layout: p)
                    .frame(width: p(Self.width) + 2 * p(Self.reach), height: p(height) + 2 * p(Self.reach))
                    .offset(x: -p(Self.reach), y: CGFloat(at) * p(height + gap) - p(Self.reach))
                    .id(calm ? at : -1)
                    .transition(.opacity)
            }
            VStack(spacing: p(gap)) {
                ForEach(rows.indices, id: \.self) { position in
                    switch rows[position] {
                    case .choice(let index):
                        PromptListRow(title: prompt.choices[index].title, symbol: prompt.choices[index].symbol,
                                      quiet: prompt.choices[index].role == .cancel,
                                      enabled: prompt.choices[index].enabled, height: height, room: gap / 2, layout: p) {
                            answer(index)
                        }
                    case .flag:
                        if let flag = prompt.flag {
                            PromptListRow(title: flag.title, symbol: flag.on ? "checkmark.square.fill" : "square",
                                          quiet: true, enabled: true, height: height, room: gap / 2, layout: p) {
                                Feedback.play(.toggle(on: !flag.on))
                                state.toggleFlag()
                            }
                        }
                    }
                }
            }
        }
        .frame(width: p(Self.width), height: p(total), alignment: .topLeading)
        .animation(calm ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.82), value: at)
        .offset(x: p(covered ? 680 : 315), y: p(covered ? 316 + max((432 - total) / 2, 0) : 316))
        .modifier(Entrance(shown: entered, offset: CGSize(width: p(80), height: 0), delay: 0.08, calm: calm))
    }
}

// The answer the controller is on: a ring of light standing off its plate, over a dark gap.
private struct PromptRing: View {
    let radius: CGFloat
    let layout: PageLayout

    var body: some View {
        let p = layout
        let shape = RoundedRectangle(cornerRadius: p(radius), style: .continuous)
        shape
            .fill(Color(hex: 0x050a14, opacity: 0.9))
            .overlay(shape.strokeBorder(Color(hex: 0x2f80e9), lineWidth: p(5.5)))
            .allowsHitTesting(false)
    }
}

private struct PromptAnswer: View {
    enum Look { case normal, main, destructive }
    let choice: PromptChoice
    let look: Look
    let layout: PageLayout
    let action: () -> Void

    var body: some View {
        let p = layout
        let shape = RoundedRectangle(cornerRadius: p(20), style: .continuous)
        Button(action: action) {
            Text(choice.title)
                .font(.system(size: p(36), weight: .semibold))
                .tracking(-p(0.36))
                .foregroundStyle(choice.enabled ? Color.white : Color(hex: 0x8a909c))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(shape.fill(fill))
                .overlay(shape.strokeBorder(rim, lineWidth: p.line(look == .destructive ? 2 : 1.5)))
                .opacity(choice.enabled ? 1 : 0.55)
                .contentShape(MinimumHit())
        }
        .buttonStyle(PressStyle())
        .disabled(!choice.enabled)
    }

    private var fill: Color {
        switch look {
        case .normal: return Color(hex: 0x172842)
        case .main: return Color(hex: 0x1d559f)
        case .destructive: return Color(hex: 0x39141f)
        }
    }

    private var rim: Color {
        switch look {
        case .normal: return Color(hex: 0x2d4568)
        case .main: return Color(hex: 0x4a88dc)
        case .destructive: return Color(hex: 0x5d2230)
        }
    }
}

// One line of a list of answers, or its checkbox.
private struct PromptListRow: View {
    let title: String
    let symbol: String?
    let quiet: Bool
    let enabled: Bool
    let height: CGFloat
    // Half the gap to the next row: how far its tap area may reach up and down.
    let room: CGFloat
    let layout: PageLayout
    let action: () -> Void

    var body: some View {
        let p = layout
        let shape = RoundedRectangle(cornerRadius: p(20), style: .continuous)
        Button(action: action) {
            HStack(spacing: p(22)) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: p(32), weight: .semibold))
                        .frame(width: p(46))
                        .foregroundStyle(quiet ? Color(hex: 0x9aa3b2) : Color(hex: 0xcfd9ea))
                }
                Text(title)
                    .font(.system(size: p(36), weight: .semibold))
                    .tracking(-p(0.36))
                    .foregroundStyle(enabled ? (quiet ? Color(hex: 0xcdd3df) : Color.white) : Color(hex: 0x8a909c))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, p(34))
            .frame(width: p(1005), height: p(height), alignment: .leading)
            .background(shape.fill(Color(hex: quiet ? 0x121b2c : 0x172842)))
            .overlay(shape.strokeBorder(Color(hex: quiet ? 0x243551 : 0x2d4568), lineWidth: p.line(1.5)))
            .opacity(enabled ? 1 : 0.55)
            .contentShape(MinimumHit(room: p(room)))
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
    }
}

// What the device holds, this game and what stays free, with what is missing past the end in red.
struct StorageBar: View {
    let bar: (used: Double, game: Double, missing: Double)
    let fits: Bool
    let height: CGFloat
    @State private var shown = false

    var body: some View {
        GeometryReader { geometry in
            let overflow: CGFloat = bar.missing > 0 ? height * 1.8 : 0
            let width = max(geometry.size.width - overflow, 0)
            let usedWidth = width * bar.used
            let gameWidth = shown ? max(width * bar.game, bar.game > 0 ? 3 : 0) : 0
            let tint = fits ? Palette.accent : Palette.problem
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(tint.opacity(0.7))
                    .frame(width: gameWidth, height: height)
                    .blur(radius: height * 0.6)
                    .offset(x: usedWidth)
                HStack(spacing: 0) {
                    Rectangle().fill(Color.white.opacity(0.32)).frame(width: usedWidth)
                    Rectangle().fill(tint).frame(width: gameWidth)
                    Spacer(minLength: 0)
                }
                .frame(width: width, height: height)
                .background(Color.white.opacity(0.09))
                .clipShape(Capsule())
                if bar.missing > 0 && shown {
                    Capsule()
                        .fill(LinearGradient(colors: [Palette.problem, Palette.problem.opacity(0)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: overflow + height * 0.8, height: height)
                        .offset(x: width - height * 0.8)
                        .transition(.opacity)
                }
            }
        }
        .frame(height: height)
        .onAppear {
            withAnimation(.easeOut(duration: 0.6).delay(0.15)) { shown = true }
        }
    }
}

struct StorageLegend: View {
    let space: InstallSpace
    let layout: PageLayout

    var body: some View {
        HStack(spacing: layout(35)) {
            item(Circle().fill(space.fits ? Palette.accent : Palette.problem), "This game",
                 space.needed > 0 ? formatSize(bytes: space.needed) : "Size unknown")
            if let free = space.free {
                item(Circle().strokeBorder(Color.white.opacity(0.4)), space.fits ? "Free after" : "Free",
                     formatSize(bytes: space.fits ? free - space.needed : free))
            }
            if let total = space.total {
                item(Circle().fill(Color.white.opacity(0.32)), UIDevice.current.model, formatSize(bytes: total))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private func item(_ dot: some View, _ label: String, _ value: String) -> some View {
        let p = layout
        return HStack(spacing: p(15)) {
            dot.frame(width: p(20), height: p(20))
            Text(label).foregroundStyle(Palette.secondary)
            Text(value)
                .font(.system(size: p(30), weight: .semibold).monospacedDigit())
                .foregroundStyle(Palette.primary)
        }
        .font(.system(size: p(30)))
    }
}
