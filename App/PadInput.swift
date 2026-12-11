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
    var onConnect: (() -> Void)?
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
    // While a held direction repeats: the time until its next move, which the focus's scroll glides over.
    var glide: TimeInterval? { gate.repeating ? gate.nextInterval : nil }

    // A direction already held does nothing until it is let go.
    func blockDirection() {
        gate.block()
    }

    func start() {
        pinguin_gamepad_start()
        pinguin_gamepad_set_rumble(EngineSettings.rumbleOn)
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
        let was = connected
        connected = pad != nil
        if connected && !was { onConnect?() }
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
        pad.onDirection = { [weak self] direction in
            guard let self else { return }
            self.state.glide(self.pad.glide)
            self.move(direction)
        }
        pad.onButton = { [weak self] button in self?.press(button) }
        pad.onGuide = { [weak self] gesture in self?.guide(gesture) }
        pad.onRelease = { [weak self] in self?.updateGuestInput() }
        pad.onConnect = { [weak self] in self?.offerPSButtonHelp() }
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
                     quitting: state.quitting, promptOpen: state.prompt != nil,
                     launchShown: state.launchShow.map { !$0.back } ?? false, editorOpen: TouchControls.shared.editing)
    }

    // The menus speak of the game over a game, and of the one starting while its picture fills the screen, so that
    // Close game stops the start.
    private var menuOverGame: Bool { inGame || state.launchShow.map { !$0.back } == true }
    private var menuItems: [SideMenuItem] { sideMenuItems(inGame: menuOverGame) }
    private var power: [PowerItem] { currentPowerItems(state: state, service: service, inGame: menuOverGame) }
    private var quickItems: [SettingItem] {
        state.settings.quickItems(inGame: menuOverGame, tab: state.quickTab) { [weak self] in self?.showKeyboard() }
    }

    // Said once, the first time a controller is on the home with nothing else asked.
    private func offerPSButtonHelp() {
        let key = "psButtonHelpShown"
        guard pad.connected, screen == .none, !state.booting, !state.bootFading, state.prompt == nil,
              !state.modalOpen, !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        state.ask(psButtonPrompt { openControllerSettings() })
    }

    // A game or a test coming in front takes the place of the home's menus.
    private func screenChanged() {
        Feedback.sessionShown = screen != .none
        if screen == .none { offerPSButtonHelp() }
        if screen != .none && state.overlay == nil {
            state.menuOpen = false
            state.quickOpen = false
            state.powerOpen = false
        }
        updateGuestInput()
    }

    func updateGuestInput() {
        let was = guestGate.on
        let target = inputTarget(context)
        let on = guestGate.update(wanted: target == .guest, buttonsHeld: pad.buttonsHeld)
        let game = service.playing
        TouchControls.shared.gameChanged(free: inGame && target == .guest, game: game,
                                         steam: game.flatMap { state.library.games[$0] }.map { TouchFamily(steam: $0) }
                                             ?? .keyboard)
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
            moveInMenu(direction, rows: menuItems.count, inGame: menuOverGame)
        case .power:
            guard vertical else { break }
            let next = movePowerFocus(state.powerFocus, by: step, in: power)
            if next != powerFocus(state.powerFocus, in: power) { Feedback.play(.move) }
            state.powerFocus = next
        case .prompt:
            if let prompt = state.prompt { moveFocus(&state.promptFocus, by: step, count: prompt.targets.count) }
        case .quick:
            let items = quickItems
            if vertical {
                moveFocus(&state.quickFocus, by: step, count: items.count)
            } else if items.indices.contains(state.quickFocus), items[state.quickFocus].step(by: step) {
                Feedback.play(items[state.quickFocus].cue)
            }
        case .settings:
            moveSettings(direction)
        case .downloads:
            moveDownloads(direction)
        case .home:
            if state.focus.move(direction) { Feedback.play(.move) }
        case .page:
            if let shot = state.viewer {
                if !vertical { state.showShot(shot + step) }
            } else if let menu = state.pageMenu {
                if menu == .manage, vertical, let game = state.pageGame {
                    moveFocus(&state.pageMenuFocus, by: step, count: manageItems(game).count)
                }
            } else if state.pageFocus.move(direction) {
                Feedback.play(.move)
            }
        case .library:
            moveLibrary(direction)
        case .keyboard:
            if state.keyboard.move(direction) {
                Feedback.play(.move)
            } else if direction == .down {
                state.keyboardOpen = false
                pad.blockDirection()
            }
        case .modal:
            if state.whatsNew != nil { state.whatsNewMove(direction) } else { state.signInFlow?.move(direction) }
        case .guest, .ignore, .boot, .signIn, .editor:
            break
        }
    }

    // A focus that may point past a list that got shorter (a row that went) comes back onto it first.
    private func moveFocus(_ index: inout Int, by step: Int, count: Int) {
        guard count > 0 else { return }
        let from = min(max(index, 0), count - 1)
        let next = min(max(from + step, 0), count - 1)
        index = next
        if next != from { Feedback.play(.move) }
    }

    private func press(_ button: PadButton) {
        switch inputTarget(context) {
        case .guest, .ignore:
            break
        case .editor:
            if button == .b { TouchControls.shared.finishEditing() }
        case .boot:
            state.endBoot()
        case .modal:
            if state.consoleOpen {
                state.closeConsole()
            } else if state.whatsNew != nil {
                state.whatsNewPress(button)
            } else if let flow = state.signInFlow {
                flow.press(button)
            } else if button == .b {
                state.cover = nil
            }
        case .prompt:
            switch button {
            case .a:
                Feedback.play(state.prompt?.launches(at: state.promptFocus) == true ? .launch : .select)
                state.pressPrompt()
            case .b:
                if state.prompt?.cancel != nil {
                    Feedback.play(.back)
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
                    items[state.quickFocus].activate()
                    Feedback.play(items[state.quickFocus].cue)
                }
            case .b, .menu: closeQuick()
            case .leftShoulder, .rightShoulder:
                let tab = state.quickTab.moved(by: button == .leftShoulder ? -1 : 1)
                guard tab != state.quickTab else { break }
                Feedback.play(.move)
                state.quickFocus = 0
                state.quickTab = tab
            default: break
            }
        case .menu:
            switch button {
            case .a:
                let items = menuItems
                if items.indices.contains(state.menuFocus) {
                    choose(items[state.menuFocus])
                } else {
                    openMenuCover(rows: items.count, inGame: menuOverGame)
                }
            case .b, .menu: closeMenu()
            default: break
            }
        case .page:
            guard let game = state.pageGame else { return }
            if state.viewer != nil {
                if button == .b { state.viewer = nil }
                return
            }
            if let menu = state.pageMenu {
                switch button {
                case .a:
                    let options = manageItems(game)
                    if menu == .manage, options.indices.contains(state.pageMenuFocus) {
                        state.chooseManage(options[state.pageMenuFocus], for: game)
                    } else {
                        Feedback.play(.back)
                        state.pageMenu = nil
                    }
                case .b:
                    Feedback.play(.back)
                    state.pageMenu = nil
                default: break
                }
                return
            }
            switch button {
            case .a: pressPage(game)
            case .y:
                if game.isInstalled, game.launches.count > 1, service.canPlay {
                    Feedback.play(.select)
                    service.chooseLaunch(game)
                }
            case .b:
                Feedback.play(.back)
                state.page = nil
            case .leftShoulder, .rightShoulder:
                if state.pageFocus.switchTab(by: button == .leftShoulder ? -1 : 1) { Feedback.play(.move) }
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
            pressLibrary(button)
        case .downloads:
            pressDownloads(button)
        case .settings:
            pressSettings(button)
        case .signIn:
            switch button {
            case .a:
                Feedback.play(.confirm)
                state.cover = .signIn
            case .menu: openMenu()
            default: break
            }
        case .home:
            switch button {
            // A plays or installs as the home's Play does; a game it can't start opens on its page, which says why.
            case .a:
                guard let game = state.focusedGame else { break }
                if homePlay(game, service: service).enabled {
                    primary(game)
                } else {
                    Feedback.play(.select)
                    state.page = game.id
                }
            case .x:
                if let game = state.focusedGame {
                    Feedback.play(.select)
                    state.page = game.id
                }
            case .y:
                Feedback.play(.select)
                state.openSearch(withPad: true)
            case .menu: openMenu()
            default: break
            }
        }
    }

    private func switchTab(_ button: PadButton) {
        Feedback.play(.move)
        state.switchTab(button == .leftShoulder ? state.libraryTab.previous : state.libraryTab.next)
    }

    // Directions and PS held through the startup stay with it: the home takes the next ones.
    func startupEnded() {
        pad.blockDirection()
        pad.cancelGuide()
        updateGuestInput()
        offerWhatsNew()
        offerPSButtonHelp()
    }

    // Once the home is in front, a moment after the startup has faded. A launch before this one left its log behind:
    // a first install has nothing new to tell.
    func offerWhatsNew() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, self.screen == .none, !self.state.booting, !self.state.bootFading, self.state.prompt == nil,
                  !self.state.modalOpen, self.state.section == .home, self.state.page == nil else { return }
            let support = MetalSessionController.engine.supportDirectory()
            let previous = support?.appendingPathComponent("MetalDeck.previous.log")
            self.state.offerWhatsNew(launchedBefore: previous.map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
        }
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
        Feedback.play(.select)
        state.quickOpen = false
        state.powerOpen = false
        state.menuFocus = menuOverGame ? 0 : menuItems.firstIndex(of: sideMenuItem(for: state.section)) ?? 0
        state.menuOpen = true
    }

    private func closeMenu() {
        Feedback.play(.back)
        state.menuOpen = false
        state.powerOpen = false
        if inGame && !state.quickOpen { hideOverlay() }
    }

    func openQuick() {
        guard showOverlay() else { return }
        Feedback.play(.panel(open: true))
        state.menuOpen = false
        state.powerOpen = false
        state.quickFocus = 0
        state.quickOpen = true
    }

    private func closeQuick() {
        Feedback.play(.panel(open: false))
        state.quickOpen = false
        if inGame && !state.menuOpen { hideOverlay() }
    }

    func dismissMenus() {
        if state.powerOpen {
            choose(.cancel)
            return
        }
        if state.quickOpen {
            Feedback.play(.panel(open: false))
        } else if state.menuOpen {
            Feedback.play(.back)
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
            Feedback.play(.confirm)
            closeGame()
        case .home, .library, .downloads, .settings:
            Feedback.play(.select)
            state.menuOpen = false
            let section: HomeSection = item == .library ? .library : item == .downloads ? .downloads
                : item == .settings ? .settings : .home
            state.show(section)
        case .power:
            Feedback.play(.select)
            state.powerFocus = power.first ?? .cancel
            state.powerOpen = true
        }
    }

    func choose(_ item: PowerItem) {
        switch item {
        case .restartRuntime:
            Feedback.play(.confirm)
            state.powerOpen = false
            state.menuOpen = false
            service.restartEngine()
        case .quit:
            Feedback.play(.confirm)
            state.powerOpen = false
            state.quitting = true
            updateGuestInput()
            service.quitApp()
        case .cancel:
            Feedback.play(.back)
            state.powerOpen = false
        }
    }

    func primary(_ game: Game) {
        guard game.canRunHere, service.downloads[game.id] == nil, !service.updateInProgress(game.id) else { return }
        switch game.install {
        case .installed:
            if service.hasUpdate(game) {
                guard service.canInstall else { return }
                Feedback.play(.confirm)
                service.update(game)
                return
            }
            guard service.canPlay else { return }
            let asks = (game.launches.count > 1 && service.keptLaunch(for: game) == nil) || service.shortfall != nil
            Feedback.play(asks ? .select : .launch)
            service.play(game)
        case .notInstalled, .downloading:
            guard service.canInstall else { return }
            Feedback.play(.confirm)
            if case .notInstalled = game.install {
                let service = service
                state.ask(installPrompt(game, space: service.installSpace(for: game)) { service.install(game) })
            } else {
                service.install(game)
            }
        }
    }

    // A on a game's page: what the controller stands on.
    private func pressPage(_ game: Game) {
        switch state.pageFocus.target {
        case .play?:
            if pagePlay(game, service: service).opensDownloads {
                Feedback.play(.select)
                state.show(.downloads)
            } else if needsSignIn(game, service: service) {
                Feedback.play(.confirm)
                state.cover = .signIn
            } else {
                primary(game)
            }
        case .tool(let tool)?:
            switch tool {
            case .controller, .manage:
                Feedback.play(.select)
                state.pageMenuFocus = 0
                state.pageMenu = tool == .controller ? .controller : .manage
            case .secondary:
                secondary(game)
            }
        case .tab?:
            if state.pageFocus.move(.down) { Feedback.play(.move) }
        case .change?:
            Feedback.play(.select)
            service.chooseLaunch(game)
        case .shot(let index)?:
            Feedback.play(.select)
            state.viewer = index
        case .allShots?:
            Feedback.play(.move)
            state.pageFocus.show(.media)
        case .moreText?:
            Feedback.play(.select)
            state.aboutOpen.toggle()
        case .launch(let index)?:
            guard game.launches.indices.contains(index), service.canPlay else { return }
            Feedback.play(service.shortfall == nil ? .launch : .select)
            service.play(game, with: game.launches[index], keeping: service.keptLaunch(for: game) != nil)
        case .keep?:
            Feedback.play(.select)
            let kept = service.keptLaunch(for: game)
            service.keepLaunch(kept == nil ? game.launch ?? game.launches.first : nil, for: game)
        case nil:
            break
        }
    }

    func secondary(_ game: Game) {
        guard let action = pageSecondary(game, service: service) else { return }
        Feedback.play(.confirm)
        switch action {
        case .pause: service.cancelInstall(game.id)
        case .uninstall:
            let service = service
            state.ask(uninstallPrompt(game) { service.uninstall(game) })
        case .signIn: state.cover = .signIn
        case .reconnect: service.connectStore()
        case .restartRuntime: service.restartEngine()
        }
    }

    // X on a download: cancel it, resume it, or play the game it installed from its page.
    func downloadAction(_ appid: UInt32) {
        guard let entry = downloadEntries(library: state.library, service: service).first(where: { $0.id == appid }),
              entry.canAct(service) else { return }
        switch entry.status {
        case .active:
            Feedback.play(.confirm)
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
