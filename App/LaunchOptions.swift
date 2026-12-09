import SwiftUI

// A way a game starts: its name, what it runs, a play mark and a chevron. The launch options screen's rows and the
// game page's Launch Options tab; lit while it is the one chosen.
struct LaunchRow: View {
    let title: String
    let command: String
    let symbol: String
    let width: CGFloat
    let layout: PageLayout
    let lit: Bool
    // Draws its own lit plate; the launch options screen glides one plate under its rows instead.
    var plate = true
    let action: () -> Void

    var body: some View {
        let p = layout
        let shape = RoundedRectangle(cornerRadius: p(18), style: .continuous)
        Button(action: action) {
            HStack(spacing: 0) {
                Image(systemName: symbol)
                    .resizable()
                    .scaledToFit()
                    .frame(width: p(40), height: p(44))
                    .foregroundStyle(lit ? .white : Color(hex: 0xa6a8ae))
                    .padding(.leading, p(41))
                VStack(alignment: .leading, spacing: p(4)) {
                    Text(title)
                        .font(.system(size: p(35), weight: .semibold))
                        .tracking(-p(0.2))
                        .foregroundStyle(.white)
                    Text(command)
                        .font(.system(size: p(28), design: .monospaced))
                        .tracking(-p(0.36))
                        .foregroundStyle(Color(hex: lit ? 0xabb8cc : 0xaeb2bf))
                }
                .lineLimit(1)
                .padding(.leading, p(39))
                Spacer(minLength: p(20))
                Image(systemName: "chevron.right")
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.semibold)
                    .frame(width: p(14), height: p(25))
                    .foregroundStyle(Color(hex: 0xabbed5).opacity(lit ? 1 : 0.45))
                    .padding(.trailing, p(30))
            }
            .frame(width: width, height: p(118))
            .background {
                if lit && plate {
                    LaunchPlate(width: width, layout: p)
                } else if !lit {
                    shape.fill(Color(hex: 0x21262f, opacity: 0.92))
                        .overlay(shape.strokeBorder(Color(hex: 0x363843), lineWidth: p.line(2)))
                }
            }
            .animation(.easeOut(duration: 0.16), value: lit)
            .contentShape(shape)
        }
        .buttonStyle(PressStyle())
    }
}

// The chosen row's plate: blue glass with a line of light on its left.
struct LaunchPlate: View {
    let width: CGFloat
    let layout: PageLayout

    var body: some View {
        let p = layout
        let shape = RoundedRectangle(cornerRadius: p(18), style: .continuous)
        shape.fill(LinearGradient(colors: [Color(hex: 0x263b54), Color(hex: 0x284863), Color(hex: 0x2b405b)],
                                  startPoint: .leading, endPoint: .trailing))
            .overlay(shape.strokeBorder(Color(hex: 0x2d4b68), lineWidth: p.line(2)))
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Color(hex: 0x1e7ff4))
                    .frame(width: p(4.5), height: p(63))
            }
            .frame(width: width, height: p(118))
    }
}

// "Always start this way": the next choice is kept and Play stops asking.
struct KeepSwitch: View {
    let on: Bool
    let layout: PageLayout
    let focused: Bool
    let toggle: () -> Void

    var body: some View {
        let p = layout
        Button(action: toggle) {
            HStack(spacing: p(20)) {
                ZStack(alignment: on ? .trailing : .leading) {
                    Capsule()
                        .fill(on ? Color(hex: 0x1e7ff4) : Color(hex: 0x313640))
                        .frame(width: p(72), height: p(38))
                    Circle()
                        .fill(on ? .white : Color(hex: 0xa5a6ad))
                        .frame(width: p(30), height: p(30))
                        .padding(.horizontal, p(4.5))
                }
                .overlay(Capsule().strokeBorder(.white.opacity(focused ? 0.9 : 0), lineWidth: p.line(3)).padding(-p(5)))
                Text("Always start this way")
                    .font(.system(size: p(32)))
                    .tracking(-p(0.15))
                    .foregroundStyle(focused ? .white : Color(hex: 0xb5b8be))
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.75), value: on)
            .animation(.easeOut(duration: 0.15), value: focused)
            .contentShape(MinimumHit())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// Play's question for a game that starts in more than one way, as its own screen over what was shown: the game, each
// way it starts with what it runs, and the switch that keeps the choice. B or a tap beside them cancels.
struct LaunchOptionsScreen: View {
    let prompt: Prompt
    @ObservedObject var state: HomeState
    @ObservedObject var pad: PadInput
    let insets: EdgeInsets
    @State private var entered = false
    @Environment(\.accessibilityReduceMotion) private var calm

    private var rows: [Int] { prompt.choices.indices.filter { prompt.choices[$0].role != .cancel } }

    private var target: PromptTarget? {
        prompt.targets.indices.contains(state.promptFocus) ? prompt.targets[state.promptFocus] : nil
    }

    // Where the entries, and the switch under them, end in the mockup's units.
    private var contentBottom: Double {
        let entries = 315 + Double(rows.count) * 139
        return max(QuestionMeasures.coverBottom, prompt.flag == nil ? entries - 21 : entries + 58)
    }

    var body: some View {
        GeometryReader { geometry in
            let fit = questionFit(width: geometry.size.width, height: geometry.size.height, leading: insets.leading,
                                  trailing: insets.trailing, top: insets.top, contentBottom: contentBottom)
            let p = PageLayout(size: geometry.size, insets: insets, unit: CGFloat(fit.unit))
            let rowWidth = p(1005)
            let lit = rows.firstIndex { target == .choice($0) }
            ZStack(alignment: .topLeading) {
                // What it covers, blurred and darkened, without SwiftUI's grey veil.
                BarBlur(shown: true, solid: 1)
                LinearGradient(colors: [Color(hex: 0x0e121a, opacity: 0.95), Color(hex: 0x0e121a, opacity: 0.84)],
                               startPoint: .leading, endPoint: .trailing)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        Feedback.play(.back)
                        state.answer(nil)
                    }
                VStack(alignment: .leading, spacing: p(9.5)) {
                    Text((prompt.eyebrow ?? "Launch options").uppercased())
                        .font(.system(size: p(28), weight: .semibold))
                        .tracking(p(3.2))
                        .foregroundStyle(Color(hex: 0x87a1a9))
                    Text(prompt.title)
                        .font(.system(size: p(54.6), weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .frame(width: p(1370), alignment: .leading)
                .offset(x: fit.x + p(315), y: fit.y + p(173))
                .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: -p(30)), delay: 0, calm: calm))
                if let game = prompt.game {
                    cover(game, p)
                        .offset(x: fit.x + p(316), y: fit.y + p(316))
                        .modifier(Entrance(shown: entered, offset: CGSize(width: -p(60), height: 0), delay: 0.04,
                                           calm: calm))
                }
                ZStack(alignment: .topLeading) {
                    if let lit {
                        LaunchPlate(width: rowWidth, layout: p)
                            .offset(y: CGFloat(lit) * p(139))
                    }
                    ForEach(rows.indices, id: \.self) { position in
                        let index = rows[position]
                        let choice = prompt.choices[index]
                        LaunchRow(title: choice.title, command: choice.detail ?? "", symbol: choice.symbol ?? "play.fill",
                                  width: rowWidth, layout: p, lit: lit == position, plate: false) {
                            Feedback.play(.launch)
                            state.answer(index)
                        }
                        .offset(y: CGFloat(position) * p(139))
                        .modifier(Entrance(shown: entered, offset: CGSize(width: p(80), height: 0),
                                           delay: 0.06 + 0.04 * Double(position), calm: calm))
                    }
                    if let flag = prompt.flag {
                        KeepSwitch(on: flag.on, layout: p, focused: pad.connected && target == .flag) {
                            Feedback.play(.select)
                            state.toggleFlag()
                        }
                        .offset(y: CGFloat(rows.count) * p(139) + p(18))
                        .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: p(30)),
                                           delay: 0.06 + 0.04 * Double(rows.count), calm: calm))
                    }
                }
                .animation(.spring(response: 0.32, dampingFraction: 0.86), value: lit)
                .offset(x: fit.x + p(680), y: fit.y + p(315))
                if pad.connected {
                    HintPill(glyphs: pad.glyphs, hints: [(.a, "Select"), (.b, "Cancel")], unit: p.unit)
                        .offset(x: fit.hintX, y: fit.hintY)
                        .modifier(Entrance(shown: entered, offset: CGSize(width: 0, height: p(40)), delay: 0.1,
                                           calm: calm))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .onAppear { entered = true }
    }

    private func cover(_ game: Game, _ p: PageLayout) -> some View {
        let shape = RoundedRectangle(cornerRadius: p(18), style: .continuous)
        return ArtView(url: game.art.cover, game: game, side: p(432))
            .frame(width: p(288), height: p(432))
            .background(LaunchProbe(game: game.id, depth: 3, corner: p(18),
                                    art: LaunchArt(url: game.art.cover, side: p(432))))
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.1), lineWidth: p.line(2)))
    }
}
