import GameController
import QuartzCore
import SwiftUI
import UIKit

enum PadButton: Hashable {
    case a, b, x, y, leftShoulder, rightShoulder, menu, guide
}

// The controller for the app's own screens. The engine owns each pad's valueChangedHandler and calls the listener
// after it; the app only reads.
@MainActor
final class PadInput: ObservableObject {
    @Published private(set) var connected = false
    @Published private(set) var glyphs: [PadButton: String] = [:]
    var onDirection: ((Direction) -> Void)?
    var onButton: ((PadButton) -> Void)?
    var onGuide: ((GuideGesture) -> Void)?
    // Once no button is held any more.
    var onRelease: (() -> Void)?

    private var gate = RepeatGate()
    private var held: Direction?
    private var pressed: Set<PadButton> = []
    private var repeating: Task<Void, Never>?
    private var guide = GuidePress()
    private var guideHeld: Task<Void, Never>?

    var buttonsHeld: Bool { !pressed.isEmpty }

    // A direction already held does nothing until it is let go.
    func blockDirection() {
        gate.block()
    }

    func start() {
        pinguin_gamepad_start()
        pinguin_gamepad_set_listener { [weak self] pad, _ in
            guard let self, let pad else { return }
            self.changed(pad)
        }
        pinguin_gamepad_set_guide_handler { [weak self] down in
            self?.guideChanged(down)
        }
        let center = NotificationCenter.default
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
        // iOS takes the controller away with the app: a held PS is never let go.
        center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.cancelGuide() }
        }
        refresh()
    }

    private func refresh() {
        let pad = GCController.controllers().lazy.compactMap(\.extendedGamepad).first
        connected = pad != nil
        if pad == nil { cancelGuide() }
        var symbols: [PadButton: String] = [:]
        if let pad {
            for (button, input) in buttons(pad) { symbols[button] = input.sfSymbolsName }
            symbols[.guide] = pad.buttonHome?.sfSymbolsName
        }
        glyphs = symbols
    }

    // PS: a short press when it is let go, a long one as soon as it has been held long enough.
    private func guideChanged(_ down: Bool) {
        let now = CACurrentMediaTime()
        guideHeld?.cancel()
        guideHeld = nil
        if down {
            guide.press(at: now)
            let wait = UInt64((guide.holdTime + 0.01) * 1e9)
            guideHeld = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: wait)
                guard !Task.isCancelled, let self, let gesture = self.guide.check(at: CACurrentMediaTime()) else { return }
                self.onGuide?(gesture)
            }
        } else if let gesture = guide.release(at: now) {
            onGuide?(gesture)
        }
    }

    func cancelGuide() {
        guideHeld?.cancel()
        guideHeld = nil
        guide.cancel()
    }

    private func changed(_ pad: GCExtendedGamepad) {
        let dpad = pad.dpad
        let direction: Direction? = dpad.up.isPressed ? .up : dpad.down.isPressed ? .down
            : dpad.left.isPressed ? .left : dpad.right.isPressed ? .right
            : stickDirection(x: pad.leftThumbstick.xAxis.value, y: pad.leftThumbstick.yAxis.value)
        if direction != held {
            held = direction
            step()
            repeating?.cancel()
            repeating = nil
            if direction != nil {
                repeating = Task { @MainActor [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 16_000_000)
                        self?.step()
                    }
                }
            }
        }
        let held = buttonsHeld
        for (button, input) in buttons(pad) {
            if input.isPressed {
                if pressed.insert(button).inserted { onButton?(button) }
            } else {
                pressed.remove(button)
            }
        }
        if held && !buttonsHeld { onRelease?() }
    }

    private func step() {
        if let direction = gate.update(held, at: CACurrentMediaTime()) { onDirection?(direction) }
    }

    private func buttons(_ pad: GCExtendedGamepad) -> [(PadButton, GCControllerButtonInput)] {
        [(.a, pad.buttonA), (.b, pad.buttonB), (.x, pad.buttonX), (.y, pad.buttonY),
         (.leftShoulder, pad.leftShoulder), (.rightShoulder, pad.rightShoulder), (.menu, pad.buttonMenu)]
    }
}

// Sends the controller to whatever is in front: the startup, the home's screens, a game page, the side menu, quick
// access and Power, or the guest itself while a game is shown. Touch asks it for the same things (HomeActions).
@MainActor
final class InputRouter: HomeActions {
    let pad: PadInput
    let state: HomeState
    let service: SteamService
    weak var root: RootController?
    private var guestGate = GuestInputGate()
    private var guestApplied: Bool?
    private var overlayClosing = false

    init(pad: PadInput, state: HomeState, service: SteamService, root: RootController) {
        self.pad = pad
        self.state = state
        self.service = service
        self.root = root
        pad.onDirection = { [weak self] direction in self?.move(direction) }
        pad.onButton = { [weak self] button in self?.press(button) }
        pad.onGuide = { [weak self] gesture in self?.guide(gesture) }
        pad.onRelease = { [weak self] in self?.updateGuestInput() }
        root.onScreenChange = { [weak self] in self?.screenChanged() }
        state.actions = self
        updateGuestInput()
    }

    private var screen: ScreenContent {
        guard let root, root.screenInFront else { return .none }
        switch root.session.mode {
        case .game: return .game
        default: return .test
        }
    }

    private var inGame: Bool { screen == .game }

    private var context: InputContext {
        InputContext(screen: screen, bootShown: state.booting || state.bootFading, overlayOpen: state.overlay != nil,
                     modalOpen: state.modalOpen, powerOpen: state.powerOpen, quickOpen: state.quickOpen,
                     menuOpen: state.menuOpen, pageOpen: state.page != nil, section: state.section,
                     keyboardOpen: state.keyboardOpen, signInShown: state.showsSignIn(service),
                     quitting: state.quitting, promptOpen: state.prompt != nil)
    }

    private var menuItems: [SideMenuItem] { sideMenuItems(inGame: inGame) }
    private var power: [PowerItem] { currentPowerItems(state: state, service: service, inGame: inGame) }
    private var quickItems: [SettingItem] { state.settings.quickItems(inGame: inGame) { [weak self] in self?.showKeyboard() } }
    private var settingsItems: [SettingItem] { settingsGroups(state: state, service: service).flatMap(\.items) }
    private var downloadIDs: [UInt32] { downloadEntries(library: state.library, service: service).map(\.id) }

    // A game or a test coming in front takes the place of the home's menus.
    private func screenChanged() {
        if screen != .none && state.overlay == nil {
            state.menuOpen = false
            state.quickOpen = false
            state.powerOpen = false
        }
        updateGuestInput()
    }

    func updateGuestInput() {
        let was = guestGate.on
        let on = guestGate.update(wanted: inputTarget(context) == .guest, buttonsHeld: pad.buttonsHeld)
        if was && !on { pad.blockDirection() }
        guard on != guestApplied else { return }
        guestApplied = on
        pinguin_gamepad_set_guest_input(on)
    }

    private func move(_ direction: Direction) {
        let vertical = direction == .up || direction == .down
        let step = direction == .up || direction == .left ? -1 : 1
        switch inputTarget(context) {
        case .menu:
            if vertical { moveFocus(&state.menuFocus, by: step, count: menuItems.count) }
        case .power:
            guard vertical else { break }
            let next = movePowerFocus(state.powerFocus, by: step, in: power)
            if next != powerFocus(state.powerFocus, in: power) { Haptics.light() }
            state.powerFocus = next
        case .prompt:
            if let prompt = state.prompt { moveFocus(&state.promptFocus, by: step, count: prompt.targets.count) }
        case .quick:
            let items = quickItems
            if vertical {
                moveFocus(&state.quickFocus, by: step, count: items.count)
            } else if items.indices.contains(state.quickFocus), items[state.quickFocus].step(by: step) {
                Haptics.light()
            }
        case .settings:
            let items = settingsItems
            if vertical {
                moveFocus(&state.settingsFocus, by: step, count: items.count)
            } else if items.indices.contains(state.settingsFocus), items[state.settingsFocus].step(by: step) {
                Haptics.light()
            }
        case .downloads:
            if vertical && state.downloadsFocus.move(by: step, in: downloadIDs) { Haptics.light() }
        case .home:
            if state.focus.move(direction) { Haptics.light() }
        case .page:
            if let shot = state.viewer {
                if !vertical { state.showShot(shot + step) }
            } else if state.pageFocus.move(direction) {
                Haptics.light()
            }
        case .library:
            if state.grid.move(direction) { Haptics.light() }
        case .keyboard:
            if state.keyboard.move(direction) {
                Haptics.light()
            } else if direction == .down {
                state.keyboardOpen = false
                pad.blockDirection()
            }
        case .guest, .ignore, .boot, .modal, .signIn:
            break
        }
    }

    // A focus that may point past a list that got shorter (a row that went) comes back onto it first.
    private func moveFocus(_ index: inout Int, by step: Int, count: Int) {
        guard count > 0 else { return }
        let from = min(max(index, 0), count - 1)
        let next = min(max(from + step, 0), count - 1)
        index = next
        if next != from { Haptics.light() }
    }

    private func press(_ button: PadButton) {
        switch inputTarget(context) {
        case .guest, .ignore:
            break
        case .boot:
            state.endBoot()
        case .modal:
            if button == .b { state.cover = nil }
        case .prompt:
            switch button {
            case .a:
                Haptics.light()
                state.pressPrompt()
            case .b:
                if state.prompt?.cancel != nil {
                    Haptics.light()
                    state.answer(nil)
                }
            default: break
            }
        case .power:
            switch button {
            case .a: choose(powerFocus(state.powerFocus, in: power))
            case .b: choose(.cancel)
            default: break
            }
        case .quick:
            switch button {
            case .a:
                let items = quickItems
                if items.indices.contains(state.quickFocus) {
                    Haptics.light()
                    items[state.quickFocus].activate()
                }
            case .b, .menu: closeQuick()
            default: break
            }
        case .menu:
            switch button {
            case .a:
                let items = menuItems
                if items.indices.contains(state.menuFocus) { choose(items[state.menuFocus]) }
            case .b, .menu: closeMenu()
            default: break
            }
        case .page:
            guard let game = state.pageGame else { return }
            if state.viewer != nil {
                if button == .b { state.viewer = nil }
                return
            }
            switch button {
            case .a:
                switch pageCommand(state.pageFocus, notSignedIn: !game.isInstalled && !service.storeState.isSignedIn) {
                case .primary:
                    primary(game)
                case .signIn:
                    Haptics.medium()
                    state.cover = .signIn
                case .openShot(let index):
                    Haptics.light()
                    state.viewer = index
                case .none:
                    break
                }
            case .y:
                if state.pageFocus.zone == .action, game.isInstalled, game.launches.count > 1, service.canPlay {
                    Haptics.light()
                    service.chooseLaunch(game)
                }
            case .b: state.page = nil
            case .menu: openMenu()
            default: break
            }
        case .keyboard:
            switch button {
            case .a: state.type(state.keyboard.key)
            case .x: state.type(.delete)
            case .y: state.type(.space)
            case .b: state.keyboardOpen = false
            case .leftShoulder, .rightShoulder: switchTab(button)
            case .menu: openMenu()
            default: break
            }
        case .library:
            switch button {
            case .a:
                Haptics.light()
                state.openShelf(state.grid.index)
            case .b: state.closeLibrary()
            case .x:
                Haptics.light()
                state.cycleSort()
            case .y: state.keyboardOpen = true
            case .leftShoulder, .rightShoulder: switchTab(button)
            case .menu: openMenu()
            default: break
            }
        case .downloads:
            switch button {
            case .a:
                if let id = focusedDownload() {
                    Haptics.light()
                    state.page = id
                }
            case .x:
                if let id = focusedDownload() { downloadAction(id) }
            case .b:
                Haptics.light()
                state.show(.home)
            case .menu: openMenu()
            default: break
            }
        case .settings:
            switch button {
            case .a:
                let items = settingsItems
                if items.indices.contains(state.settingsFocus) {
                    Haptics.light()
                    items[state.settingsFocus].activate()
                }
            case .b:
                Haptics.light()
                state.show(.home)
            case .menu: openMenu()
            default: break
            }
        case .signIn:
            switch button {
            case .a:
                Haptics.medium()
                state.cover = .signIn
            case .menu: openMenu()
            default: break
            }
        case .home:
            switch button {
            case .a:
                if let game = state.focusedGame {
                    Haptics.light()
                    state.page = game.id
                }
            case .x:
                Haptics.light()
                state.openLibrary()
            case .y:
                Haptics.light()
                state.openSearch(withPad: true)
            case .menu: openMenu()
            default: break
            }
        }
    }

    private func focusedDownload() -> UInt32? {
        let ids = downloadIDs
        state.downloadsFocus.update(ids)
        return state.downloadsFocus.id
    }

    private func switchTab(_ button: PadButton) {
        Haptics.light()
        state.switchTab(button == .leftShoulder ? state.libraryTab.previous : state.libraryTab.next)
    }

    // Directions and PS held through the startup stay with it: the home takes the next ones.
    func startupEnded() {
        pad.blockDirection()
        pad.cancelGuide()
        updateGuestInput()
    }

    private func guide(_ gesture: GuideGesture) {
        switch guideAction(context, gesture) {
        case .skipBoot: state.endBoot()
        case .openMenu: openMenu()
        case .closeMenu: closeMenu()
        case .openQuick: openQuick()
        case .closeQuick: closeQuick()
        case .none: break
        }
    }

    // Over a game the menus come in over it, blurred; the game keeps running under them.
    private func showOverlay() -> Bool {
        guard inGame else { return true }
        if state.overlay != nil { return !overlayClosing }
        guard let playing = service.playing else { return false }
        state.overlay = playing
        pad.blockDirection()
        root?.showHomeOverScreen(true)
        updateGuestInput()
        return true
    }

    // The menus fade out over the game before they go, so the home never shows through.
    private func hideOverlay() {
        guard state.overlay != nil, !overlayClosing else { return }
        overlayClosing = true
        root?.showHomeOverScreen(false) { [weak self] in
            guard let self else { return }
            self.overlayClosing = false
            self.state.overlay = nil
            self.updateGuestInput()
        }
        updateGuestInput()
    }

    func openMenu() {
        guard showOverlay() else { return }
        Haptics.light()
        state.quickOpen = false
        state.powerOpen = false
        state.menuFocus = inGame ? 0 : menuItems.firstIndex(of: sideMenuItem(for: state.section)) ?? 0
        state.menuOpen = true
    }

    private func closeMenu() {
        Haptics.light()
        state.menuOpen = false
        state.powerOpen = false
        if inGame && !state.quickOpen { hideOverlay() }
    }

    func openQuick() {
        guard showOverlay() else { return }
        Haptics.light()
        state.menuOpen = false
        state.powerOpen = false
        state.quickFocus = 0
        state.quickOpen = true
    }

    private func closeQuick() {
        Haptics.light()
        state.quickOpen = false
        if inGame && !state.menuOpen { hideOverlay() }
    }

    func dismissMenus() {
        if state.powerOpen {
            choose(.cancel)
            return
        }
        state.menuOpen = false
        state.quickOpen = false
        if inGame { hideOverlay() }
    }

    func choose(_ item: SideMenuItem) {
        switch item {
        case .resume:
            closeMenu()
        case .quickSettings:
            openQuick()
        case .closeGame:
            Haptics.medium()
            closeGame()
        case .home, .library, .downloads, .settings:
            Haptics.light()
            state.menuOpen = false
            let section: HomeSection = item == .library ? .library : item == .downloads ? .downloads
                : item == .settings ? .settings : .home
            state.show(section)
        case .power:
            Haptics.light()
            state.powerFocus = power.first ?? .cancel
            state.powerOpen = true
        }
    }

    func choose(_ item: PowerItem) {
        switch item {
        case .restartRuntime:
            Haptics.medium()
            state.powerOpen = false
            state.menuOpen = false
            service.restartEngine()
        case .quit:
            Haptics.medium()
            state.powerOpen = false
            state.quitting = true
            updateGuestInput()
            service.quitApp()
        case .cancel:
            Haptics.light()
            state.powerOpen = false
        }
    }

    func primary(_ game: Game) {
        guard game.canRunHere, service.downloads[game.id] == nil else { return }
        switch game.install {
        case .installed:
            guard service.canPlay else { return }
            Haptics.medium()
            service.play(game)
        case .notInstalled, .downloading:
            guard service.canInstall else { return }
            Haptics.medium()
            if case .notInstalled = game.install {
                let service = service
                state.ask(installPrompt(game, space: service.installSpace(for: game)) { service.install(game) })
            } else {
                service.install(game)
            }
        }
    }

    // X on a download: cancel it, resume it, or play the game it installed from its page.
    func downloadAction(_ appid: UInt32) {
        guard let entry = downloadEntries(library: state.library, service: service).first(where: { $0.id == appid }),
              entry.canAct(service) else { return }
        switch entry.status {
        case .active:
            Haptics.medium()
            service.cancelInstall(appid)
        case .paused:
            primary(entry.game)
        case .installed:
            state.page = appid
            primary(entry.game)
        }
    }

    func showKeyboard() {
        MetalSessionController.shared.toggleKeyboard()
        dismissMenus()
    }

    func closeGame() {
        state.menuOpen = false
        state.quickOpen = false
        state.powerOpen = false
        hideOverlay()
        service.closeGame()
    }
}

// Button glyphs as the connected controller draws them, with what each does here.
struct HintBar: View {
    @ObservedObject var pad: PadInput
    let hints: [(PadButton, String)]

    var body: some View {
        if pad.connected {
            HStack(spacing: 16) {
                ForEach(hints.indices, id: \.self) { index in
                    let (button, label) = hints[index]
                    HStack(spacing: 6) {
                        Image(systemName: pad.glyphs[button] ?? "circle")
                            .font(.system(size: 17))
                        Text(label)
                    }
                }
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Palette.primary.opacity(0.85))
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(.ultraThinMaterial, in: Capsule())
        }
    }
}
