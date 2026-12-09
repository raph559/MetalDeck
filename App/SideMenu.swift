import os
import SwiftUI

extension SideMenuItem {
    var title: String {
        switch self {
        case .resume: return "Resume"
        case .quickSettings: return "Quick settings"
        case .closeGame: return "Close game"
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

// A row of the side menu or of Power, which opens in it.
private struct MenuRow: View {
    let title: String
    let symbol: String
    var tint = Color.white
    var detail: String?
    let layout: MenuLayout
    let action: () -> Void

    static let height: CGFloat = 170.5
    static let spacing: CGFloat = 14.17
    static let pitch = height + spacing
    static let width: CGFloat = 977

    var body: some View {
        let u = layout
        Button(action: action) {
            HStack(spacing: 0) {
                Image(systemName: symbol)
                    .font(.system(size: u(55), weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: u(178))
                Text(title)
                    .font(.system(size: u(55), weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: u(20))
                if let detail {
                    Text(detail)
                        .font(.system(size: u(43), weight: .medium).monospacedDigit())
                        .foregroundStyle(Color(hex: 0x91969f))
                        .lineLimit(1)
                        .padding(.trailing, u(41))
                }
            }
            .frame(width: u(Self.width), height: u(Self.height))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
    }
}

// Rows with one plate that glides to the aimed one; with Reduce Motion it fades from one to the next.
private struct MenuRows<Item: Hashable, Row: View>: View {
    let items: [Item]
    let focus: Int?
    // The home's section on screen, marked more faintly than the aimed row.
    var current: Int?
    // False while the rows come in, so the plate does not show before its row.
    var lit = true
    let layout: MenuLayout
    @ViewBuilder let row: (Int, Item) -> Row
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let u = layout
        VStack(alignment: .leading, spacing: u(MenuRow.spacing)) {
            ForEach(Array(items.enumerated()), id: \.element) { index, item in
                row(index, item)
            }
        }
        .background(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                if let current, current != focus {
                    RoundedRectangle(cornerRadius: u(32), style: .continuous)
                        .fill(.white.opacity(0.055))
                        .frame(width: u(MenuRow.width), height: u(MenuRow.height))
                        .offset(y: u(MenuRow.pitch) * CGFloat(current))
                }
                if let focus {
                    FocusPlate(colors: FocusPlate.side, inset: 13.5, layout: u)
                        .frame(width: u(MenuRow.width), height: u(MenuRow.height))
                        .offset(y: u(MenuRow.pitch) * CGFloat(focus))
                        .id(calm ? focus : 0)
                        .transition(.opacity)
                }
            }
            .animation(calm ? .easeOut(duration: 0.18) : .spring(response: 0.28, dampingFraction: 0.82), value: focus)
            .opacity(lit ? 1 : 0)
            .animation(.easeOut(duration: 0.25).delay(0.14), value: lit)
        }
    }
}

// PS: the side menu, from the left, over a game or over the home. Power opens in it.
struct SideMenu: View {
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    let game: Game?
    let inGame: Bool
    let layout: MenuLayout
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let u = layout
        let items = sideMenuItems(inGame: inGame)
        // Over a game the rows follow the game; on the home, with no header, they end where those do.
        let top: CGFloat = inGame ? 397.75 : 1122.25 - CGFloat(items.count) * MenuRow.pitch + MenuRow.spacing
        ZStack(alignment: .topLeading) {
            Color.clear
            if inGame {
                header.modifier(entrance(delay: 0.03))
            } else {
                account.modifier(entrance(delay: 0.03))
            }
            ZStack(alignment: .topLeading) {
                if state.powerOpen {
                    power.transition(page(from: 140))
                } else {
                    menu(items).transition(page(from: -140))
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.86), value: state.powerOpen)
            .offset(x: u(254), y: u(top))
        }
        .offset(x: u.leadingShift)
        .overlay(alignment: .bottomLeading) {
            // The controller's buttons, or without one real figures: the bottom is never empty.
            ZStack(alignment: .bottomLeading) {
                if pad.connected {
                    MenuHints(glyphs: pad.glyphs,
                              hints: [(.a, "Select"), (.b, state.powerOpen ? "Back" : inGame ? "Resume" : "Close")],
                              measures: .side, layout: u)
                        .transition(.opacity)
                } else {
                    MenuStatus(items: inGame ? gameStatus : awayStatus, layout: u)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.2), value: pad.connected)
            .modifier(Entrance(shown: shown, offset: CGSize(width: 0, height: u(50)), delay: 0.12, calm: calm))
            .padding(.leading, u(254) + u.leadingShift)
            .padding(.bottom, u(97))
        }
        .frame(width: u.sideMenuWidth)
        .frame(maxHeight: .infinity)
        .background(Color(hex: 0x111418, opacity: 0.95))
        .overlay(alignment: .trailing) {
            Color(hex: 0xb4d6ff, opacity: 0.145).frame(width: u.line(3))
        }
        .onAppear { shown = true }
    }

    private func entrance(delay: Double) -> Entrance {
        Entrance(shown: shown, offset: CGSize(width: -layout(70), height: 0), delay: delay, calm: calm)
    }

    private func page(from units: CGFloat) -> AnyTransition {
        calm ? .opacity : .offset(x: layout(units)).combined(with: .opacity)
    }

    private func menu(_ items: [SideMenuItem]) -> some View {
        let current = inGame ? nil : items.firstIndex(of: sideMenuItem(for: state.section))
        let focus = pad.connected && items.indices.contains(state.menuFocus) ? state.menuFocus : nil
        return MenuRows(items: items, focus: focus, current: current, lit: shown, layout: layout) { index, item in
            MenuRow(title: item.title, symbol: item.symbol,
                    tint: item == .closeGame ? Color(hex: 0xf67270) : .white, detail: detail(item), layout: layout) {
                state.actions?.choose(item)
            }
            .modifier(entrance(delay: 0.06 + 0.03 * Double(index)))
        }
    }

    private var power: some View {
        let u = layout
        let items = currentPowerItems(state: state, service: service, inGame: inGame)
        let focus = pad.connected ? items.firstIndex(of: powerFocus(state.powerFocus, in: items)) : nil
        return VStack(alignment: .leading, spacing: u(40)) {
            MenuRows(items: items, focus: focus, layout: u) { _, item in
                MenuRow(title: item.title, symbol: item.symbol,
                        tint: item == .quit ? Color(hex: 0xf67270) : item == .cancel ? Color(hex: 0x91969f) : .white,
                        layout: u) {
                    state.actions?.choose(item)
                }
            }
            Text(inGame ? "Quitting closes the game first." : "Quitting closes the game session first.")
                .font(.system(size: u(43)))
                .foregroundStyle(Color(hex: 0x91969f))
                .frame(width: u(MenuRow.width - 178), alignment: .leading)
                .padding(.leading, u(178))
        }
    }

    // The game being played, its cover and for how long.
    private var header: some View {
        let u = layout
        let cover = RoundedRectangle(cornerRadius: u(20), style: .continuous)
        return ZStack(alignment: .topLeading) {
            if let game {
                ArtView(url: game.art.cover, game: game, side: u(284))
                    .frame(width: u(192), height: u(284))
                    .clipShape(cover)
                    .shadow(color: .black.opacity(0.4), radius: u(12), y: u(4))
                    .offset(x: u(281), y: u(70))
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("NOW PLAYING")
                    .font(.system(size: u(41), weight: .medium))
                    .foregroundStyle(Color(hex: 0x91969f))
                    .frame(height: u(50))
                Text(game?.name ?? "Game")
                    .font(.system(size: u(59), weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .padding(.top, u(13))
                if let since = service.playingSince {
                    TimelineView(.periodic(from: since, by: 60)) { context in
                        Text(playingLine(seconds: context.date.timeIntervalSince(since)))
                    }
                    .font(.system(size: u(43)))
                    .foregroundStyle(Color(hex: 0x91969f))
                    .frame(height: u(52))
                    .padding(.top, u(10))
                }
            }
            .frame(width: u(game == nil ? 896 : 663), alignment: .leading)
            .offset(x: u(game == nil ? 281 : 514), y: u(112))
            Color.white.opacity(0.115)
                .frame(width: u(896), height: u.line(3.4))
                .offset(x: u(281), y: u(393.3))
        }
        .allowsHitTesting(false)
    }

    // Away from a game: the account at the top, where the game stands in one.
    private var account: some View {
        let u = layout
        return ZStack(alignment: .topLeading) {
            MenuAccount(service: service, layout: u, action: openAccount)
                .offset(x: u(281), y: u(50))
            Color.white.opacity(0.115)
                .frame(width: u(896), height: u.line(3.4))
                .offset(x: u(281), y: u(193))
        }
    }

    private func openAccount() {
        switch service.storeState {
        case .error:
            service.connectStore()
        case .signedIn where service.engineState == .stopped:
            service.restartEngine()
        default:
            state.actions?.dismissMenus()
            state.cover = .signIn
        }
    }

    private func detail(_ item: SideMenuItem) -> String? {
        switch item {
        case .downloads:
            guard let summary = downloadSummary(library: state.library, service: service), !summary.paused else {
                return nil
            }
            let percent = summary.fraction.map { "\(Int(($0 * 100).rounded(.down)))%" }
            if summary.count > 1 { return [String(summary.count), percent].compactMap { $0 }.joined(separator: " · ") }
            return percent ?? "…"
        case .library:
            let count = state.library.all.count
            return count > 0 ? "\(count) games" : nil
        case .quickSettings:
            let session = MetalSessionController.shared
            let rate = session.frameLimit == 0 ? session.fastestRate : session.frameLimit
            guard session.generating else { return "\(rate) fps" }
            return "\(rate) fps · x\(session.multiplier == 0 ? session.autoFactor : session.multiplier)"
        case .resume, .closeGame, .home, .settings, .power:
            return nil
        }
    }

    // Over a game: how it is made to run, and how the phone bears it.
    private func gameStatus() -> [MenuStatusItem] {
        let session = MetalSessionController.shared
        let thermal: (String, Color?) = {
            switch ProcessInfo.processInfo.thermalState {
            case .nominal: return ("Nominal", nil)
            case .fair: return ("Fair", nil)
            case .serious: return ("Serious", Palette.waiting)
            case .critical: return ("Critical", Palette.problem)
            @unknown default: return ("Unknown", nil)
            }
        }()
        let generation = session.generating
            ? "x\(session.multiplier == 0 ? session.autoFactor : session.multiplier)" : "Off"
        return [MenuStatusItem(label: "Generation", value: generation),
                MenuStatusItem(label: "Thermal", value: thermal.0, tint: thermal.1),
                MenuStatusItem(label: "Memory left", value: formatSize(bytes: Int64(os_proc_available_memory())))]
    }

    // Away from a game: the downloads, the room left for games, and what runs.
    private func awayStatus() -> [MenuStatusItem] {
        let downloads: String = {
            guard let summary = downloadSummary(library: state.library, service: service) else { return "None" }
            if summary.paused { return "Paused" }
            let percent = summary.fraction.map { "\(Int(($0 * 100).rounded(.down)))%" }
            return [summary.count > 1 ? "\(summary.count)" : nil, percent].compactMap { $0 }.joined(separator: " · ")
        }()
        let key = URLResourceKey.volumeAvailableCapacityForImportantUsageKey
        let free = (try? MetalSessionController.engine.supportDirectory().resourceValues(forKeys: [key]))?
            .volumeAvailableCapacityForImportantUsage
        return [MenuStatusItem(label: "Downloads", value: downloads),
                MenuStatusItem(label: "Storage", value: free.map { "\(formatSize(bytes: $0)) free" } ?? "Unknown"),
                MenuStatusItem(label: "MetalDeck", value: appVersion())]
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

// The side menu and quick settings over what is under them, the game or the home, blurred and dimmed.
struct MenusOver: View {
    @ObservedObject var state: HomeState
    @ObservedObject var service: SteamService
    @ObservedObject var pad: PadInput
    let game: Game?
    let inGame: Bool
    let insets: EdgeInsets
    // Over a game this comes in with its menu already open: the menu waits to be on screen to come in.
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        GeometryReader { geometry in
            let layout = MenuLayout(size: geometry.size, insets: insets)
            let menu = appeared && state.menuOpen
            let quick = appeared && state.quickOpen
            ZStack {
                MenuBlur(shown: menu || quick, delay: inGame ? 0.28 : 0)
                    .allowsHitTesting(false)
                Color(hex: 0x04070c, opacity: 0.64)
                    .opacity(menu || quick ? 1 : 0)
                    .onTapGesture { state.actions?.dismissMenus() }
                    .allowsHitTesting(menu || quick)
                if menu {
                    SideMenu(state: state, service: service, pad: pad, game: game, inGame: inGame, layout: layout)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .transition(calm ? .opacity : .offset(x: -layout.sideMenuWidth))
                }
                // The home's top bar already has the time and the battery.
                if menu && inGame {
                    MenuClock(layout: layout)
                        .frame(height: layout(60))
                        .padding(.top, layout(66.5))
                        .padding(.trailing, layout(279))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .transition(.opacity)
                }
                if quick {
                    QuickAccessPanel(state: state, settings: state.settings, pad: pad, inGame: inGame, layout: layout)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                        .transition(calm ? .opacity : .offset(x: layout.quickWidth))
                }
                if quick && pad.connected {
                    MenuHints(glyphs: pad.glyphs, hints: [(.a, "Select"), (.b, "Close")], measures: .panel, layout: layout)
                        .padding(.leading, layout(41))
                        .padding(.bottom, layout(42))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .transition(calm ? .opacity : .opacity.combined(with: .offset(y: layout(50))))
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.9), value: menu)
            .animation(.spring(response: 0.35, dampingFraction: 0.9), value: quick)
        }
        .onAppear { appeared = true }
    }
}
