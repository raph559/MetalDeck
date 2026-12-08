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
        VStack(alignment: .leading, spacing: 0) {
            Text(prompt.title)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(Palette.primary)
            if !prompt.message.isEmpty {
                Text(prompt.message)
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
            if !prompt.details.isEmpty {
                VStack(spacing: 8) {
                    ForEach(prompt.details.indices, id: \.self) { index in
                        let detail = prompt.details[index]
                        HStack {
                            Text(detail.label)
                                .foregroundStyle(Palette.secondary)
                            Spacer(minLength: 12)
                            Text(detail.value)
                                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                                .foregroundStyle(detail.problem ? Palette.problem : Palette.primary)
                        }
                        .font(.system(size: 15))
                    }
                }
                .padding(14)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.top, 16)
            }
            VStack(spacing: 10) {
                ForEach(prompt.choices.indices, id: \.self) { index in
                    PromptButton(title: prompt.choices[index].title,
                                 look: look(index),
                                 focused: pad.connected && state.promptFocus == index) {
                        Haptics.light()
                        state.answer(index)
                    }
                }
            }
            .padding(.top, 22)
            if pad.connected {
                HintBar(pad: pad, hints: prompt.cancel == nil ? [(.a, "Select")] : [(.a, "Select"), (.b, "Cancel")])
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.top, 14)
            }
        }
        .padding(24)
        .frame(width: 460)
        .background(Palette.background.opacity(0.92), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.white.opacity(0.08))
        }
        .shadow(color: .black.opacity(0.55), radius: 40, y: 14)
    }

    // The first answer that isn't Cancel is the main one, drawn like the game page's Play button.
    private func look(_ index: Int) -> PromptButton.Look {
        if prompt.choices[index].role == .cancel { return .quiet }
        return index == prompt.choices.firstIndex { $0.role != .cancel } ? .main : .other
    }
}

struct PromptButton: View {
    enum Look { case main, other, quiet }
    let title: String
    let look: Look
    let focused: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(look == .quiet && !focused ? Palette.secondary : .white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(.white.opacity(focused ? 0.7 : 0), lineWidth: 2)
                }
                .shadow(color: look == .main ? Palette.accent.opacity(focused ? 0.55 : 0.35) : .clear, radius: 14, y: 5)
                .scaleEffect(focused ? 1.02 : 1)
                .animation(.easeOut(duration: 0.12), value: focused)
        }
        .buttonStyle(.plain)
    }

    private var fill: Color {
        switch look {
        case .main: return Palette.accent
        case .other: return Color.white.opacity(focused ? 0.18 : 0.10)
        case .quiet: return Color.white.opacity(focused ? 0.12 : 0)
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
