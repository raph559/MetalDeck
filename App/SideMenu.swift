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
        case .resume, .quickSettings, .closeGame, .home, .settings, .power:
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
                // The home's status capsule, where it stands on the home: over a game it only shows.
                if menu {
                    let home = HomeLayout(size: geometry.size, insets: insets)
                    StatusCapsule(service: service, padConnected: pad.connected, layout: home,
                                  quick: { state.actions?.openQuick() },
                                  openSignIn: {
                                      state.actions?.dismissMenus()
                                      state.cover = .signIn
                                  })
                        .allowsHitTesting(!inGame)
                        .padding(.top, home.barTop)
                        .padding(.trailing, home.barTrailing)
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
