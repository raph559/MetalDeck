import Foundation

// The on-screen controls' rows: their switch in Quick settings and in Settings, and in Settings how they feel.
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
func touchSettingItems(state: HomeState) -> [SettingItem] {
    let touch = TouchControls.shared
    return [
        touchModeItem(),
        SettingItem(id: "touchHaptics", symbol: "waveform.path", title: "Taps",
                    note: "A light tap of the Taptic Engine as a control is pressed",
                    value: .toggle(touch.haptics) { touch.haptics = $0 }),
    ]
}
