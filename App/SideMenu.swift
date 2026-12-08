import SwiftUI

extension SideMenuItem {
    var title: String {
        switch self {
        case .resume: return "Resume"
        case .quickSettings: return "Quick settings"
        case .closeGame: return "Close the game"
        case .home: return "Home"
        case .library: return "Library"
        case .downloads: return "Downloads"
        case .settings: return "Settings"
        case .power: return "Power"
        }
    }

    var symbol: String {
        switch self {
        case .resume: return "play.fill"
        case .quickSettings: return "slider.horizontal.3"
        case .closeGame: return "xmark.circle.fill"
        case .home: return "house.fill"
        case .library: return "square.grid.2x2.fill"
        case .downloads: return "arrow.down.circle.fill"
        case .settings: return "gearshape.fill"
        case .power: return "power"
        }
    }
}

extension PowerItem {
    var title: String {
        switch self {
        case .restartRuntime: return "Restart the runtime"
        case .quit: return "Quit MetalDeck"
        case .cancel: return "Cancel"
        }
    }

    var symbol: String {
        switch self {
        case .restartRuntime: return "arrow.clockwise"
        case .quit: return "power"
        case .cancel: return "xmark"
        }
    }
}

// The Power panel's choices now: restarting the runtime only with nothing running, starting or checking.
@MainActor
func currentPowerItems(state: HomeState, service: SteamService, inGame: Bool) -> [PowerItem] {
    let idle = !state.busy && service.playing == nil && service.launching == nil
        && ![.checkingJIT, .stopping].contains(service.engineState)
    return powerItems(inGame: inGame, idle: idle)
}

// A row of the side menu or the Power panel.
struct MenuRow: View {
    let title: String
    let symbol: String
    var detail: String?
    let focused: Bool
    var current = false
    var tint = Palette.accent
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                    .frame(width: 24)
                Text(title)
                    .foregroundStyle(Palette.primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let detail {
                    Text(detail)
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(1)
                }
            }
            .font(.system(size: 16, weight: .semibold))
            .padding(.horizontal, 14)
            .frame(height: 50)
            .background {
                if focused {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Palette.accent.opacity(0.28))
                } else if current {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.07))
                }
            }
            .overlay(alignment: .leading) {
                if focused || current {
                    Capsule()
                        .fill(focused ? Palette.accent : Palette.secondary.opacity(0.6))
                        .frame(width: 3, height: 22)
                        .padding(.leading, 4)
                }
            }
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.15), value: focused)
        }
        .buttonStyle(.plain)
    }
}

// PS: the side menu, from the left. On the home, where to go; over a game, what is drawn over the game.
struct SideMenu: View {
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    let game: Game?
    let inGame: Bool
    let insets: EdgeInsets

    var body: some View {
        let items = sideMenuItems(inGame: inGame)
        let current = inGame ? nil : sideMenuItem(for: state.section)
        let bottom = max(insets.bottom, 12) + 8
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 8)
                .padding(.bottom, 16)
            // A landscape phone is shorter than the menu: its rows scroll to the bottom edge, under the hints.
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(items.enumerated()), id: \.element) { index, item in
                            MenuRow(title: item.title, symbol: item.symbol, detail: detail(item),
                                    focused: pad.connected && state.menuFocus == index, current: current == item,
                                    tint: item == .closeGame ? Palette.problem : Palette.accent) {
                                state.actions?.choose(item)
                            }
                            .id(item)
                        }
                    }
                    .padding(.bottom, bottom + (pad.connected ? 46 : 0))
                }
                .fadesAtBottom()
                .onAppear { show(state.menuFocus, of: items, with: proxy, animated: false) }
                .onChange(of: state.menuFocus) { focus in show(focus, of: items, with: proxy, animated: true) }
            }
        }
        .padding(.top, insets.top + 20)
        .padding(.leading, insets.leading + 12)
        .padding(.trailing, 12)
        .overlay(alignment: .bottomLeading) {
            HintBar(pad: pad, hints: [(.a, "Select"), (.b, inGame ? "Resume" : "Close")])
                .padding(.leading, insets.leading + 12)
                .padding(.bottom, bottom)
        }
        .frame(width: 310 + insets.leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Palette.background.opacity(0.94))
        .background(.regularMaterial)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
        }
    }

    @ViewBuilder
    private var header: some View {
        if inGame {
            HStack(spacing: 12) {
                if let game {
                    ArtView(url: game.art.cover, game: game, side: 84)
                        .frame(width: 56, height: 84)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Now playing")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.secondary)
                    Text(game?.name ?? "Game")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(Palette.primary)
                        .lineLimit(2)
                }
            }
        } else {
            HStack(spacing: 10) {
                BrandMark(color: Palette.primary)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text("MetalDeck")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(Palette.primary)
                    Text(service.storeState.accountLine)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func show(_ focus: Int, of items: [SideMenuItem], with proxy: ScrollViewProxy, animated: Bool) {
        guard pad.connected, items.indices.contains(focus) else { return }
        withAnimation(animated ? .easeOut(duration: 0.2) : nil) { proxy.scrollTo(items[focus], anchor: .center) }
    }

    private func detail(_ item: SideMenuItem) -> String? {
        guard item == .downloads, let summary = downloadSummary(library: state.library, service: service),
              !summary.paused else { return nil }
        let percent = summary.fraction.map { "\(Int(($0 * 100).rounded(.down)))%" }
        if summary.count > 1 { return [String(summary.count), percent].compactMap { $0 }.joined(separator: " · ") }
        return percent ?? "…"
    }
}

// Power, over the side menu: works with the controller, unlike a system dialog.
struct PowerPanel: View {
    @ObservedObject var state: HomeState
    @ObservedObject var pad: PadInput
    let items: [PowerItem]
    let inGame: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Power")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(Palette.primary)
                .padding(.horizontal, 14)
            Text(inGame ? "Quitting closes the game first." : "Quitting closes the game session first.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.secondary)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            let focus = powerFocus(state.powerFocus, in: items)
            ForEach(items, id: \.self) { item in
                MenuRow(title: item.title, symbol: item.symbol, focused: pad.connected && focus == item,
                        tint: item == .quit ? Palette.problem : item == .cancel ? Palette.secondary : Palette.accent) {
                    state.actions?.choose(item)
                }
            }
            HintBar(pad: pad, hints: [(.a, "Select"), (.b, "Back")])
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, 10)
        }
        .padding(16)
        .frame(width: 380)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.08))
        }
        .shadow(color: .black.opacity(0.5), radius: 30, y: 10)
    }
}

// A question over the home, answered with the controller or by touch.
struct PromptPanel: View {
    let prompt: Prompt
    @ObservedObject var state: HomeState
    @ObservedObject var pad: PadInput

    var body: some View {
        Group {
            if prompt.layout == .stacked { stacked } else { framed }
        }
        .background(Palette.background.opacity(0.95), in: shape)
        .background(.ultraThinMaterial, in: shape)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.white.opacity(0.08)) }
        .shadow(color: .black.opacity(0.55), radius: 40, y: 14)
        .padding(.horizontal, 24)
    }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 22, style: .continuous) }

    private var focused: PromptTarget? {
        guard pad.connected, prompt.targets.indices.contains(state.promptFocus) else { return nil }
        return prompt.targets[state.promptFocus]
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(prompt.title)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Palette.primary)
            if !prompt.message.isEmpty {
                Text(prompt.message)
                    .font(.system(size: 15))
                    .foregroundStyle(prompt.problem ? Palette.problem : Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
            VStack(spacing: 10) {
                ForEach(prompt.choices.indices, id: \.self) { index in
                    button(index, wide: true)
                }
            }
            .padding(.top, 22)
            if pad.connected {
                HintBar(pad: pad, hints: hints)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.top, 14)
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    // The game's art beside the question: its hero fading into the panel over an install, its cover beside both.
    private var framed: some View {
        ZStack(alignment: .top) {
            if hasHero, let game = prompt.game {
                ArtView(url: game.art.hero, game: game, side: 640, placeholder: false)
                    .frame(height: 150)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .mask(LinearGradient(colors: [.black.opacity(0.85), .black.opacity(0.45), .clear],
                                         startPoint: .top, endPoint: .bottom))
                    .allowsHitTesting(false)
            }
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: prompt.layout == .row ? .bottom : .top, spacing: 20) {
                    if let game = prompt.game {
                        ArtView(url: game.art.cover, game: game, side: 150)
                            .frame(width: 96, height: 144)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(.white.opacity(0.12))
                            }
                            .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        heading
                        if prompt.layout == .row { storage } else { entries }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                bottomRow
            }
            .padding(.horizontal, 24)
            .padding(.top, hasHero ? 56 : 24)
            .padding(.bottom, 20)
        }
        .frame(maxWidth: 620)
    }

    private var hasHero: Bool { prompt.layout == .row && prompt.game?.art.hero != nil }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let eyebrow = prompt.eyebrow {
                Text(eyebrow.uppercased())
                    .font(.system(size: 12, weight: .bold))
                    .tracking(1.4)
                    .foregroundStyle(Palette.eyebrow)
            }
            Text(prompt.title)
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(Palette.primary)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .shadow(color: .black.opacity(0.45), radius: 6)
        }
    }

    @ViewBuilder
    private var storage: some View {
        if let space = prompt.space {
            if let bar = storageBar(space) {
                StorageBar(bar: bar, fits: space.fits)
                    .padding(.top, 14)
            }
            StorageLegend(space: space)
                .padding(.top, 10)
        }
        if !prompt.message.isEmpty {
            Text(prompt.message)
                .font(.system(size: 13))
                .foregroundStyle(prompt.problem ? Palette.problem : Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
        }
    }

    private var entries: some View {
        let rows = VStack(spacing: 6) {
            ForEach(prompt.choices.indices.filter { prompt.choices[$0].role != .cancel }, id: \.self) { index in
                PromptRow(choice: prompt.choices[index], focused: focused == .choice(index)) {
                    Feedback.play(.select)
                    state.answer(index)
                }
            }
        }
        return ViewThatFits(in: .vertical) {
            rows
            ScrollView { rows }
        }
        .padding(.top, 14)
    }

    private var bottomRow: some View {
        HStack(spacing: 12) {
            if let flag = prompt.flag {
                PromptCheckbox(title: flag.title, on: flag.on, focused: focused == .flag) {
                    Feedback.play(.toggle(on: !flag.on))
                    state.toggleFlag()
                }
            } else if pad.connected {
                HintBar(pad: pad, hints: hints)
            }
            Spacer(minLength: 12)
            // In a list the entries are the answers; the row under it keeps Cancel.
            ForEach(prompt.choices.indices.filter { prompt.layout != .list || prompt.choices[$0].role == .cancel },
                    id: \.self) { index in
                button(index, wide: false)
            }
        }
    }

    private var hints: [(PadButton, String)] {
        [(.a, "Select")] + (prompt.cancel.map { [(.b, prompt.choices[$0].title)] } ?? [])
    }

    private func button(_ index: Int, wide: Bool) -> some View {
        let choice = prompt.choices[index]
        return PromptButton(title: choice.title, look: look(index), focused: focused == .choice(index), wide: wide,
                            enabled: choice.enabled) {
            Feedback.play(.select)
            state.answer(index)
        }
    }

    // The first answer that isn't Cancel is the main one, drawn like the game page's Play button.
    private func look(_ index: Int) -> PromptButton.Look {
        if prompt.choices[index].role == .cancel { return .quiet }
        return index == prompt.choices.firstIndex { $0.role != .cancel } ? .main : .other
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

// A launch entry in Play's question: what it is and what it runs.
struct PromptRow: View {
    let choice: PromptChoice
    let focused: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: choice.symbol ?? "play.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(focused ? .white : Palette.primary.opacity(0.85))
                    .frame(width: 36, height: 36)
                    .background(focused ? Palette.accent : Color.white.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.primary)
                        .lineLimit(1)
                    if let detail = choice.detail {
                        Text(detail)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(Palette.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.secondary.opacity(focused ? 1 : 0.5))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(focused ? Palette.accent.opacity(0.2) : Color.white.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(alignment: .leading) {
                if focused {
                    Capsule().fill(Palette.accent).frame(width: 3).padding(.vertical, 12)
                }
            }
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.12), value: focused)
        }
        .buttonStyle(.plain)
    }
}

struct PromptCheckbox: View {
    let title: String
    let on: Bool
    let focused: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .font(.system(size: 19))
                    .foregroundStyle(on ? Palette.accent : Palette.secondary)
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Palette.primary.opacity(0.9))
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 42)
            .background(Color.white.opacity(focused ? 0.12 : 0),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.white.opacity(focused ? 0.6 : 0), lineWidth: 2)
            }
            .animation(.easeOut(duration: 0.12), value: focused)
        }
        .buttonStyle(.plain)
    }
}

struct PromptButton: View {
    enum Look { case main, other, quiet }
    let title: String
    let look: Look
    let focused: Bool
    var wide = true
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(textColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, wide ? 18 : 22)
                .frame(maxWidth: wide ? .infinity : nil, minHeight: wide ? 50 : 44)
                .frame(minWidth: wide ? nil : 112)
                .background(fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(.white.opacity(focused ? 0.7 : 0), lineWidth: 2)
                }
                .shadow(color: look == .main && enabled ? Palette.accent.opacity(focused ? 0.55 : 0.35) : .clear,
                        radius: 14, y: 5)
                .scaleEffect(focused ? 1.02 : 1)
                .animation(.easeOut(duration: 0.12), value: focused)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private var textColor: Color {
        if !enabled { return Palette.secondary.opacity(0.6) }
        return look == .quiet && !focused ? Palette.secondary : .white
    }

    private var fill: Color {
        if !enabled { return Color.white.opacity(0.06) }
        switch look {
        case .main: return Palette.accent
        case .other: return Color.white.opacity(focused ? 0.18 : 0.10)
        case .quiet: return Color.white.opacity(focused ? 0.16 : wide ? 0 : 0.08)
        }
    }
}

// The side menu, quick access and Power over what is under them: the home, dimmed, or the game, blurred.
struct MenusOver: View {
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    let game: Game?
    let inGame: Bool
    let insets: EdgeInsets

    var body: some View {
        ZStack {
            if inGame {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay(Color.black.opacity(0.3))
                    .onTapGesture { state.actions?.dismissMenus() }
            } else if state.menuOpen || state.quickOpen {
                Color.black.opacity(0.4)
                    .onTapGesture { state.actions?.dismissMenus() }
                    .transition(.opacity)
            }
            if state.menuOpen {
                SideMenu(state: state, service: service, pad: pad, game: game, inGame: inGame, insets: insets)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .transition(.move(edge: .leading))
            }
            if state.quickOpen {
                QuickAccessPanel(state: state, settings: state.settings, pad: pad, inGame: inGame, insets: insets)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .transition(.move(edge: .trailing))
            }
            if state.powerOpen {
                Color.black.opacity(0.35)
                    .onTapGesture { state.actions?.choose(.cancel) }
                    .transition(.opacity)
                PowerPanel(state: state, pad: pad, items: currentPowerItems(state: state, service: service, inGame: inGame),
                           inGame: inGame)
                    .transition(.scale(scale: 0.95).combined(with: .opacity))
            }
        }
    }
}
