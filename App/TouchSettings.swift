import CoreHaptics
import Foundation

// A device without a Taptic Engine, as most iPads, has no taps to give: its Taps row is left out, the setting kept.
private let tapsAvailable = CHHapticEngine.capabilitiesForHardware().supportsHaptics

// The on-screen controls' rows: their switch and, over a game, their editor in Quick settings; in Settings, how they
// feel and the layouts kept.
@MainActor
func touchModeItem() -> SettingItem {
    let touch = TouchControls.shared
    let modes = TouchControlsMode.allCases
    return SettingItem(id: "touchControls", symbol: "hand.point.up.left.fill", title: "On-screen controls",
                       note: "A controller drawn over the game. Automatic shows it while no controller is connected",
                       value: .choice(modes.map(\.title), touch.mode.rawValue, modes.map { _ in true }) {
                           touch.mode = TouchControlsMode(rawValue: $0) ?? .automatic
                       })
}

@MainActor
func touchEditItem() -> SettingItem {
    SettingItem(id: "touchEdit", symbol: "square.and.pencil", title: "Edit on-screen controls",
                note: "Move, resize and remap them, for this game or every game like it",
                value: .action(nil) { TouchControls.shared.editRequested?() })
}

@MainActor
func touchSettingItems(state: HomeState) -> [SettingItem] {
    let touch = TouchControls.shared
    let own = touch.layouts.ownLayouts
    var items = [touchModeItem()]
    if tapsAvailable {
        items.append(SettingItem(id: "touchHaptics", symbol: "waveform.path", title: "Taps",
                                 note: "A light tap of the Taptic Engine as a control is pressed",
                                 value: .toggle(touch.haptics) { touch.haptics = $0 }))
    }
    items += [
        SettingItem(id: "touchControllerGames", symbol: "gamecontroller.fill", title: TouchFamily.controller.title,
                    note: "The layout for games Steam lists with controller support",
                    value: .action("Edit") { touch.edit(.controller) }),
        SettingItem(id: "touchKeyboardGames", symbol: "keyboard", title: TouchFamily.keyboard.title,
                    note: "The layout for the others: its controls press keys and the mouse",
                    value: .action("Edit") { touch.edit(.keyboard) }),
    ]
    let note = own == 1 ? "1 game has a layout of its own, made over it" : "\(own) games have a layout of their own, made over them"
    items.append(own == 0
        ? SettingItem(id: "touchGameLayouts", symbol: "square.stack.3d.up.fill", title: "Games' own layouts",
                      note: "Made over a game, from Quick settings", value: .info("None"))
        : SettingItem(id: "touchGameLayouts", symbol: "square.stack.3d.up.fill", title: "Games' own layouts", note: note,
                      value: .action("Reset") { state.ask(resetLayoutsPrompt(own)) }))
    return items
}

@MainActor
private func resetLayoutsPrompt(_ count: Int) -> Prompt {
    Prompt(title: "Games' own layouts",
           message: count == 1 ? "The game goes back to the layout of the games like it."
               : "These \(count) games go back to the layout of the games like them.",
           choices: [PromptChoice(title: "Reset", role: .destructive) { TouchControls.shared.resetGames() },
                     PromptChoice(title: "Cancel", role: .cancel) {}],
           focus: 1)
}
