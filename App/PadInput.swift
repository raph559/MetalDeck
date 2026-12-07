import GameController
import QuartzCore
import SwiftUI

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
    // Once no button is held any more.
    var onRelease: (() -> Void)?

    private var gate = RepeatGate()
    private var held: Direction?
    private var pressed: Set<PadButton> = []
    private var repeating: Task<Void, Never>?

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
            if down { self?.onButton?(.guide) }
        }
        let center = NotificationCenter.default
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
        refresh()
    }

    private func refresh() {
        let pad = GCController.controllers().lazy.compactMap(\.extendedGamepad).first
        connected = pad != nil
        var symbols: [PadButton: String] = [:]
        if let pad {
            for (button, input) in buttons(pad) { symbols[button] = input.sfSymbolsName }
        }
        glyphs = symbols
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

// Sends the controller to whatever is in front: the home, a game page, the menu panel, the in-game menu, or the
// guest itself while a game or Steam's window is shown.
@MainActor
final class InputRouter {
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
        pad.onRelease = { [weak self] in self?.updateGuestInput() }
        root.onScreenChange = { [weak self] in self?.updateGuestInput() }
        state.resumeGame = { [weak self] in self?.resume() }
        state.closeGame = { [weak self] in self?.closeGame() }
        state.primary = { [weak self] game in self?.primary(game) }
        updateGuestInput()
    }

    private var screen: ScreenContent {
        guard let root, root.screenInFront else { return .none }
        switch root.session.mode {
        case .game: return .game
        case .steam: return .steam
        default: return .test
        }
    }

    private var context: InputContext {
        InputContext(screen: screen, overlayOpen: state.overlay != nil, modalOpen: state.modalOpen,
                     menuOpen: state.menuOpen, pageOpen: state.page != nil, libraryOpen: state.libraryOpen,
                     keyboardOpen: state.keyboardOpen, signInShown: state.showsSignIn(service))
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
        switch inputTarget(context) {
        case .overlay:
            if direction == .up || direction == .left { moveFocus(&state.overlayFocus, by: -1, count: 2) }
            if direction == .down || direction == .right { moveFocus(&state.overlayFocus, by: 1, count: 2) }
        case .menu:
            if direction == .up { moveFocus(&state.menuFocus, by: -1, count: state.menuItems.count) }
            if direction == .down { moveFocus(&state.menuFocus, by: 1, count: state.menuItems.count) }
        case .home:
            if state.focus.move(direction) { Haptics.light() }
        case .page:
            if let shot = state.viewer {
                if direction == .left || direction == .right {
                    state.showShot(shot + (direction == .left ? -1 : 1))
                }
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
        case .guest, .modal, .signIn:
            break
        }
    }

    private func moveFocus(_ index: inout Int, by step: Int, count: Int) {
        let next = min(max(index + step, 0), count - 1)
        guard next != index else { return }
        index = next
        Haptics.light()
    }

    private func press(_ button: PadButton) {
        if button == .guide {
            guide()
            return
        }
        switch inputTarget(context) {
        case .guest:
            break
        case .overlay:
            switch button {
            case .a: state.overlayFocus == 0 ? resume() : closeGame()
            case .b: resume()
            default: break
            }
        case .modal:
            if button == .b {
                state.cover = nil
                state.confirmQuit = false
            }
        case .menu:
            switch button {
            case .a: state.choose?(state.menuItems[state.menuFocus])
            case .b, .menu: state.menuOpen = false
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
                switch pageCommand(state.pageFocus, notSignedIn: service.state == .notSignedIn) {
                case .primary:
                    primary(game)
                case .signIn:
                    Haptics.medium()
                    service.showSteam(reason: .signIn)
                case .openShot(let index):
                    Haptics.light()
                    state.viewer = index
                case .none:
                    break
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
        case .signIn:
            switch button {
            case .a:
                Haptics.medium()
                service.showSteam(reason: .signIn)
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

    private func switchTab(_ button: PadButton) {
        Haptics.light()
        state.switchTab(button == .leftShoulder ? state.libraryTab.previous : state.libraryTab.next)
    }

    func primary(_ game: Game) {
        guard game.canRunHere, service.canPlay, service.installs[game.id] == nil else { return }
        switch game.install {
        case .installed:
            Haptics.medium()
            service.play(game)
        case .notInstalled:
            Haptics.medium()
            service.install(game)
            state.followDownloads()
        case .downloading:
            break
        }
    }

    private func openMenu() {
        Haptics.light()
        state.menuFocus = 0
        state.menuOpen = true
    }

    private func guide() {
        switch guideAction(context) {
        case .openOverlay:
            guard let playing = service.playing, !overlayClosing else { return }
            Haptics.light()
            state.overlayFocus = 0
            state.overlay = playing
            pad.blockDirection()
            root?.showHomeOverScreen(true)
        case .closeOverlay:
            resume()
        case .leaveSteam:
            service.leaveSteam()
        case .openMenu:
            openMenu()
        case .closeMenu:
            state.menuOpen = false
        case .none:
            break
        }
        updateGuestInput()
    }

    // The menu fades out over the game before it goes, so the library never shows through.
    private func hideOverlay() {
        guard state.overlay != nil, !overlayClosing else { return }
        overlayClosing = true
        root?.showHomeOverScreen(false) { [weak self] in
            guard let self else { return }
            self.overlayClosing = false
            self.state.overlay = nil
            self.updateGuestInput()
        }
    }

    func resume() {
        hideOverlay()
    }

    func closeGame() {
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
