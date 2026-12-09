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

// What the question is about, the question and its answers, side by side, in a list, or under a keypad. Sizes are in
// the units of the 2000 by 920 mockup the launch options follow too.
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
    // The keypad, beside the title so its keys stay a finger wide, and the field left of it.
    private static let key = CGSize(width: 186, height: 104)
    private static let keyGap: CGFloat = 14
    private static let keypadOrigin = CGPoint(x: 1099, y: 200)
    private static let fieldWidth: CGFloat = 680

    var body: some View {
        GeometryReader { geometry in
            let p = PageLayout(size: geometry.size, insets: insets)
            ZStack(alignment: .topLeading) {
                heading(p)
                if let game = prompt.game { cover(game, p) }
                switch prompt.layout {
                case .list: list(p)
                case .number: if let number = prompt.number { numberQuestion(p, number) }
                case .stacked, .row, .launch: answers(p)
                }
                if pad.connected {
                    HintPill(glyphs: pad.glyphs, hints: hints, unit: p.unit)
                        .offset(x: max(p(28), insets.leading), y: p(832))
                        .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: p(40)), delay: 0.12,
                                           calm: calm))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .onAppear { entered = true }
    }

    private var focused: PromptTarget? {
        guard pad.connected, prompt.targets.indices.contains(state.promptFocus) else { return nil }
        return prompt.targets[state.promptFocus]
    }

    private var hints: [(PadButton, String)] {
        let back = prompt.cancel.map { [(PadButton.b, prompt.choices[$0].title)] } ?? []
        guard prompt.layout == .number, let done = prompt.choices.first(where: { $0.role == .normal }) else {
            return [(.a, "Select")] + back
        }
        return [(.a, "Select"), (.x, "Erase"), (.menu, done.title)] + back
    }

    private func answer(_ index: Int) {
        Feedback.play(.select)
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
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.1), lineWidth: p.line(2)))
            .offset(x: p(316), y: p(316))
            .modifier(Entrance(shown: entered, offset: CGSize(width: -p(60), height: 0), delay: 0.04, calm: calm))
    }

    // The question, what it comes to, and the answers side by side: beside the game's art, centred on it.
    private func answers(_ p: PageLayout) -> some View {
        let covered = prompt.game != nil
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
                        if let bar = storageBar(space) { StorageBar(bar: bar, fits: space.fits) }
                        StorageLegend(space: space)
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
        let covered = prompt.game != nil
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
                                      enabled: prompt.choices[index].enabled, height: height, layout: p) {
                            answer(index)
                        }
                    case .flag:
                        if let flag = prompt.flag {
                            PromptListRow(title: flag.title, symbol: flag.on ? "checkmark.square.fill" : "square",
                                          quiet: true, enabled: true, height: height, layout: p) {
                                Feedback.play(.toggle(on: !flag.on))
                                state.toggleFlag()
                            }
                        }
                    case .key:
                        EmptyView()
                    }
                }
            }
        }
        .frame(width: p(Self.width), height: p(total), alignment: .topLeading)
        .animation(calm ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.82), value: at)
        .offset(x: p(covered ? 680 : 315), y: p(covered ? 316 + max((432 - total) / 2, 0) : 316))
        .modifier(Entrance(shown: entered, offset: CGSize(width: p(80), height: 0), delay: 0.08, calm: calm))
    }

    // A number typed on the question's own keypad: what is typed and what it is for on the left, the keys on the right
    // with the way out and the answer under them. A tap between two keys stays on the keypad.
    private func numberQuestion(_ p: PageLayout, _ number: PromptNumber) -> some View {
        ZStack(alignment: .topLeading) {
            numberField(p, number)
            keypad(p, number)
        }
    }

    private func numberField(_ p: PageLayout, _ number: PromptNumber) -> some View {
        let shape = RoundedRectangle(cornerRadius: p(24), style: .continuous)
        return VStack(alignment: .leading, spacing: p(34)) {
            TypedNumber(text: number.entry.text, unit: number.unit, placeholder: number.placeholder, layout: p,
                        calm: calm)
                .padding(.horizontal, p(40))
                .frame(width: p(Self.fieldWidth), height: p(170), alignment: .leading)
                .background(shape.fill(Color(hex: 0x0c1525)))
                .overlay(shape.strokeBorder(Color(hex: 0x2d4568), lineWidth: p.line(1.5)))
            Text(prompt.message)
                .font(.system(size: p(31)))
                .tracking(-p(0.78))
                .foregroundStyle(Color(hex: 0xb0b2b9))
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: p(Self.fieldWidth), alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {}
        .offset(x: p(315), y: p(316))
        .modifier(Entrance(shown: entered, offset: CGSize(width: -p(60), height: 0), delay: 0.04, calm: calm))
    }

    // Where a keypad target sits, in the keypad's own units: a key in its row and column, the way out under the first
    // column and the answer under the other two.
    private func padFrame(_ target: PromptTarget) -> CGRect? {
        let (width, height, gap) = (Self.key.width, Self.key.height, Self.keyGap)
        switch target {
        case .key(let key):
            guard let row = numberPadRows.firstIndex(where: { $0.contains(key) }),
                  let column = numberPadRows[row].firstIndex(of: key) else { return nil }
            return CGRect(x: CGFloat(column) * (width + gap), y: CGFloat(row) * (height + gap), width: width,
                          height: height)
        case .choice(let index):
            let y = CGFloat(numberPadRows.count) * (height + gap)
            if index == prompt.cancel { return CGRect(x: 0, y: y, width: width, height: height) }
            return CGRect(x: width + gap, y: y, width: 2 * width + gap, height: height)
        case .flag:
            return nil
        }
    }

    // An answer as it can be taken now: the keypad's waits for a number.
    private func live(_ index: Int) -> PromptChoice {
        var choice = prompt.choices[index]
        choice.enabled = prompt.takes(index)
        return choice
    }

    private func keypad(_ p: PageLayout, _ number: PromptNumber) -> some View {
        let (width, height, gap) = (Self.key.width, Self.key.height, Self.keyGap)
        let size = CGSize(width: 3 * width + 2 * gap, height: CGFloat(numberPadRows.count + 1) * (height + gap) - gap)
        let ring = focused.flatMap(padFrame)
        return ZStack(alignment: .topLeading) {
            if let ring {
                PromptRing(radius: 20 + Self.reach, layout: p)
                    .frame(width: p(ring.width + 2 * Self.reach), height: p(ring.height + 2 * Self.reach))
                    .offset(x: p(ring.minX - Self.reach), y: p(ring.minY - Self.reach))
                    .id(calm ? "\(ring)" : "ring")
                    .transition(.opacity)
            }
            ForEach(Array(numberPadRows.joined()), id: \.self) { key in
                let frame = padFrame(.key(key)) ?? .zero
                PadKey(key: key, enabled: number.entry.accepts(key), layout: p) { state.typePrompt(key) }
                    .frame(width: p(frame.width), height: p(frame.height))
                    .offset(x: p(frame.minX), y: p(frame.minY))
            }
            ForEach(prompt.choices.indices, id: \.self) { index in
                let frame = padFrame(.choice(index)) ?? .zero
                PromptAnswer(choice: live(index), look: index == prompt.cancel ? .normal : .main, layout: p) {
                    answer(index)
                }
                .frame(width: p(frame.width), height: p(frame.height))
                .offset(x: p(frame.minX), y: p(frame.minY))
                .animation(.easeOut(duration: 0.2), value: prompt.takes(index))
            }
        }
        .frame(width: p(size.width), height: p(size.height), alignment: .topLeading)
        .contentShape(Rectangle())
        .onTapGesture {}
        .animation(calm ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.82), value: ring)
        .offset(x: p(Self.keypadOrigin.x), y: p(Self.keypadOrigin.y))
        .modifier(Entrance(shown: entered, offset: CGSize(width: p(80), height: 0), delay: 0.08, calm: calm))
    }
}

// What is typed, each character coming in and going out on its own, with the caret after it and the unit; or what is
// set now, in grey, while nothing is.
private struct TypedNumber: View {
    let text: String
    let unit: String
    let placeholder: String
    let layout: PageLayout
    let calm: Bool

    var body: some View {
        let p = layout
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if text.isEmpty {
                Caret(height: p(70), width: p(6), calm: calm)
                    .padding(.trailing, p(14))
                Text(placeholder)
                    .foregroundStyle(Color(hex: 0x5d6b80))
                    .transition(.opacity)
            } else {
                ForEach(Array(text.enumerated()), id: \.offset) { index, character in
                    Text(String(character))
                        .id("\(index)\(character)")
                        .transition(arrival)
                }
                Caret(height: p(70), width: p(6), calm: calm)
                    .padding(.horizontal, p(10))
                Text(unit)
                    .font(.system(size: p(44), weight: .semibold))
                    .foregroundStyle(Color(hex: 0x8f97a7))
                    .transition(.opacity)
            }
        }
        .font(.system(size: p(92), weight: .bold).monospacedDigit())
        .foregroundStyle(.white)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .animation(calm ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.72), value: text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text.isEmpty ? placeholder : "\(text) \(unit)")
    }

    // A character rises a little as it comes in and sinks as it goes; with Reduce Motion, it only fades.
    private var arrival: AnyTransition {
        guard !calm else { return .opacity }
        return .asymmetric(insertion: .scale(scale: 0.6, anchor: .bottom).combined(with: .opacity),
                           removal: .scale(scale: 0.8, anchor: .bottom).combined(with: .opacity))
    }
}

// Where the next digit goes, breathing unless Reduce Motion is on.
private struct Caret: View {
    let height: CGFloat
    let width: CGFloat
    let calm: Bool
    @State private var lit = true

    var body: some View {
        Capsule()
            .fill(Palette.accent)
            .frame(width: width, height: height)
            .opacity(lit ? 1 : 0.2)
            .onAppear {
                guard !calm else { return }
                withAnimation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true)) { lit = false }
            }
    }
}

// A key of the keypad, dimmed when it would do nothing.
private struct PadKey: View {
    let key: NumberKey
    let enabled: Bool
    let layout: PageLayout
    let action: () -> Void

    var body: some View {
        let p = layout
        let shape = RoundedRectangle(cornerRadius: p(20), style: .continuous)
        Button(action: action) {
            label(p)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(shape.fill(Color(hex: 0x172842)))
                .overlay(shape.strokeBorder(Color(hex: 0x2d4568), lineWidth: p.line(1.5)))
                .opacity(enabled ? 1 : 0.4)
                .contentShape(shape)
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .animation(.easeOut(duration: 0.15), value: enabled)
        .accessibilityLabel(name)
    }

    @ViewBuilder
    private func label(_ p: PageLayout) -> some View {
        switch key {
        case .digit(let digit):
            Text(String(digit)).font(.system(size: p(48), weight: .semibold).monospacedDigit())
        case .point:
            Text(".").font(.system(size: p(56), weight: .bold))
        case .erase:
            Image(systemName: "delete.left").font(.system(size: p(40), weight: .semibold))
        }
    }

    private var name: String {
        switch key {
        case .digit(let digit): return String(digit)
        case .point: return "Point"
        case .erase: return "Erase"
        }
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
                .contentShape(shape)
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
            .contentShape(shape)
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
    }
}

// What the device holds, this game and what stays free, with what is missing past the end in red.
struct StorageBar: View {
    let bar: (used: Double, game: Double, missing: Double)
    let fits: Bool
    @State private var shown = false

    var body: some View {
        GeometryReader { geometry in
            let overflow: CGFloat = bar.missing > 0 ? 18 : 0
            let width = max(geometry.size.width - overflow, 0)
            let usedWidth = width * bar.used
            let gameWidth = shown ? max(width * bar.game, bar.game > 0 ? 3 : 0) : 0
            let tint = fits ? Palette.accent : Palette.problem
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(tint.opacity(0.7))
                    .frame(width: gameWidth, height: 10)
                    .blur(radius: 6)
                    .offset(x: usedWidth)
                HStack(spacing: 0) {
                    Rectangle().fill(Color.white.opacity(0.32)).frame(width: usedWidth)
                    Rectangle().fill(tint).frame(width: gameWidth)
                    Spacer(minLength: 0)
                }
                .frame(width: width, height: 10)
                .background(Color.white.opacity(0.09))
                .clipShape(Capsule())
                if bar.missing > 0 && shown {
                    Capsule()
                        .fill(LinearGradient(colors: [Palette.problem, Palette.problem.opacity(0)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: overflow + 8, height: 10)
                        .offset(x: width - 8)
                        .transition(.opacity)
                }
            }
        }
        .frame(height: 10)
        .onAppear {
            withAnimation(.easeOut(duration: 0.6).delay(0.15)) { shown = true }
        }
    }
}

struct StorageLegend: View {
    let space: InstallSpace

    var body: some View {
        HStack(spacing: 14) {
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
        HStack(spacing: 6) {
            dot.frame(width: 8, height: 8)
            Text(label).foregroundStyle(Palette.secondary)
            Text(value)
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(Palette.primary)
        }
        .font(.system(size: 12))
    }
}
