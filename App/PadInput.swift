import GameController
import QuartzCore
import SwiftUI

enum PadButton: Hashable {
    case a, b, menu, guide
}

// The controller for the app's own screens. The engine owns each pad's valueChangedHandler and calls the listener
// after it; the app only reads.
@MainActor
final class PadInput: ObservableObject {
    @Published private(set) var connected = false
    @Published private(set) var glyphs: [PadButton: String] = [:]
    var onDirection: ((Direction) -> Void)?
    var onButton: ((PadButton) -> Void)?

    private var gate = RepeatGate()
    private var held: Direction?
    private var pressed: Set<PadButton> = []
    private var repeating: Task<Void, Never>?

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
            symbols[.a] = pad.buttonA.sfSymbolsName
            symbols[.b] = pad.buttonB.sfSymbolsName
            symbols[.menu] = pad.buttonMenu.sfSymbolsName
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
        for (button, input) in [(PadButton.a, pad.buttonA), (.b, pad.buttonB), (.menu, pad.buttonMenu)] {
            if input.isPressed {
                if pressed.insert(button).inserted { onButton?(button) }
            } else {
                pressed.remove(button)
            }
        }
    }

    private func step() {
        if let direction = gate.update(held, at: CACurrentMediaTime()) { onDirection?(direction) }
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

    init(pad: PadInput, state: HomeState, service: SteamService, root: RootController) {
        self.pad = pad
        self.state = state
        self.service = service
        self.root = root
        pad.onDirection = { [weak self] direction in self?.move(direction) }
        pad.onButton = { [weak self] button in self?.press(button) }
        root.onScreenChange = { [weak self] in self?.updateGuestInput() }
        state.resumeGame = { [weak self] in self?.resume() }
        state.closeGame = { [weak self] in self?.closeGame() }
        state.primary = { [weak self] game in self?.primary(game) }
        updateGuestInput()
    }

    private var guestHasInput: Bool { root?.screenInFront == true && state.overlay == nil }

    func updateGuestInput() {
        pinguin_gamepad_set_guest_input(guestHasInput)
    }

    private func move(_ direction: Direction) {
        guard !guestHasInput else { return }
        if state.overlay != nil {
            if direction == .up || direction == .left { moveFocus(&state.overlayFocus, by: -1, count: 2) }
            if direction == .down || direction == .right { moveFocus(&state.overlayFocus, by: 1, count: 2) }
        } else if state.menuOpen {
            if direction == .up { moveFocus(&state.menuFocus, by: -1, count: state.menuItems.count) }
            if direction == .down { moveFocus(&state.menuFocus, by: 1, count: state.menuItems.count) }
        } else if state.page == nil {
            if state.focus.move(direction) { Haptics.light() }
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
        guard !guestHasInput else { return }
        if state.overlay != nil {
            switch button {
            case .a: state.overlayFocus == 0 ? resume() : closeGame()
            case .b: resume()
            default: break
            }
        } else if state.menuOpen {
            switch button {
            case .a: state.choose?(state.menuItems[state.menuFocus])
            case .b, .menu: state.menuOpen = false
            default: break
            }
        } else if let game = state.pageGame {
            switch button {
            case .a:
                if service.state == .notSignedIn {
                    Haptics.medium()
                    service.showSteam(reason: .signIn)
                } else {
                    primary(game)
                }
            case .b: state.page = nil
            case .menu: openMenu()
            default: break
            }
        } else if state.showsSignIn(service) {
            switch button {
            case .a:
                Haptics.medium()
                service.showSteam(reason: .signIn)
            case .menu: openMenu()
            default: break
            }
        } else {
            switch button {
            case .a:
                if let game = state.focusedGame {
                    Haptics.light()
                    state.page = game.id
                }
            case .menu: openMenu()
            default: break
            }
        }
    }

    func primary(_ game: Game) {
        guard game.canRunHere, service.canPlay else { return }
        switch game.install {
        case .installed:
            Haptics.medium()
            service.play(game)
        case .notInstalled:
            Haptics.medium()
            state.installAsked = game.id
            service.showSteam(reason: .install(game.id))
        case .downloading:
            break
        }
    }

    private func openMenu() {
        Haptics.light()
        state.menuFocus = 0
        state.menuOpen = true
    }

    // PS: over a game, its menu; in Steam's window, back home; on the home, the menu panel.
    private func guide() {
        guard let root else { return }
        if root.screenInFront {
            if let playing = service.playing {
                if state.overlay == nil {
                    Haptics.light()
                    state.overlayFocus = 0
                    state.overlay = playing
                    root.showHomeOverScreen(true)
                } else {
                    resume()
                }
            } else {
                service.leaveSteam()
            }
            updateGuestInput()
        } else if state.menuOpen {
            state.menuOpen = false
        } else {
            openMenu()
        }
    }

    func resume() {
        state.overlay = nil
        root?.showHomeOverScreen(false)
        updateGuestInput()
    }

    func closeGame() {
        state.overlay = nil
        root?.showHomeOverScreen(false)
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
