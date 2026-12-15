import CoreHaptics
import SwiftUI

// A device without a Taptic Engine, as most iPads, has no taps to give: its Taps row is left out, the setting kept.
private let tapsAvailable = CHHapticEngine.capabilitiesForHardware().supportsHaptics

// The on-screen controls' rows: their switch and, over a game, their editor in Quick settings; in Settings, how they
// feel, the two default layouts, and what each installed game plays with.
@MainActor
func touchModeItem() -> SettingItem {
    let touch = TouchControls.shared
    let modes = TouchControlsMode.allCases
    return SettingItem(id: "touchControls", symbol: "hand.point.up.left.fill", title: "On-screen controls",
                       note: "Automatic: shown while no controller is connected",
                       value: .choice(modes.map(\.title), touch.mode.rawValue, modes.map { _ in true }) {
                           touch.mode = TouchControlsMode(rawValue: $0) ?? .automatic
                       })
}

// Over a game: what its on-screen controls press, the controller's buttons or keys and the mouse, changed at once. A
// game with a layout of its own keeps it.
@MainActor
func touchFamilyItem() -> SettingItem? {
    let touch = TouchControls.shared
    guard let game = touch.game else { return nil }
    let id = "touchFamily", title = "Layout", note = "This game's on-screen buttons"
    guard touch.layouts.saved(.game(game)) == nil else {
        return SettingItem(id: id, symbol: "gamecontroller", title: title, note: note, value: .info("Own layout"))
    }
    let families = TouchFamily.allCases
    return SettingItem(id: id, symbol: "gamecontroller", title: title, note: note,
                       value: .choice(families.map(\.choiceTitle), families.firstIndex(of: touch.family) ?? 0,
                                      families.map { _ in true }) { touch.chooseInGame(families[$0]) })
}

// Over a game whose controls show: hidden or shown again by hand, until the game ends.
@MainActor
func touchHideItem() -> SettingItem? {
    let touch = TouchControls.shared
    guard touch.hideOffered else { return nil }
    return SettingItem(id: "touchHide", symbol: "eye.slash", title: "Hide on-screen controls",
                       note: "Until the game ends", value: .toggle(touch.hiddenInGame) { touch.hiddenInGame = $0 })
}

@MainActor
func touchEditItem() -> SettingItem {
    SettingItem(id: "touchEdit", symbol: "square.and.pencil", title: "Edit on-screen controls",
                note: "Move, resize and remap them",
                value: .action(nil) { TouchControls.shared.editRequested?() })
}

@MainActor
func touchSettingItems() -> [SettingItem] {
    let touch = TouchControls.shared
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
    return items
}

private let touchGamePrefix = "touchGame:"

// The installed games, by name as the Library lists them: the family each plays with, Steam's rule unless the player
// chose the other, or the layout of its own.
@MainActor
func touchGameItems(_ library: Library) -> [SettingItem] {
    let touch = TouchControls.shared
    let families = TouchFamily.allCases
    return library.all.filter { $0.isInstalled || $0.updating }.map { game in
        let id = touchGamePrefix + String(game.id)
        guard touch.layouts.saved(.game(game.id)) == nil else {
            return SettingItem(id: id, symbol: "gamecontroller", title: game.name,
                               value: .action("Own layout") { touch.edit(game) })
        }
        return SettingItem(id: id, symbol: "gamecontroller", title: game.name,
                           value: .choice(families.map(\.choiceTitle), families.firstIndex(of: touch.family(of: game)) ?? 0,
                                          families.map { _ in true }) { touch.choose(families[$0], for: game) })
    }
}

func touchGame(_ item: SettingItem, in library: Library) -> Game? {
    guard item.id.hasPrefix(touchGamePrefix), let appid = UInt32(item.id.dropFirst(touchGamePrefix.count)) else {
        return nil
    }
    return library.games[appid]
}

// A game's row: A changes its family and Y opens its layout; on a layout of its own, A opens it.
func touchGameHints(_ item: SettingItem) -> [PadHint] {
    if case .choice = item.value {
        return [PadHint(buttons: [.a], label: "Change"), PadHint(buttons: [.y], label: "Edit")]
    }
    return [PadHint(buttons: [.a], label: "Edit")]
}

@MainActor
func editTouchGame(_ game: Game) {
    Feedback.play(.select)
    TouchControls.shared.edit(game)
}

// A game's cover in place of a setting's icon.
struct TouchGameCover: View {
    let game: Game
    let layout: SettingsLayout

    var body: some View {
        let s = layout
        let size = GameRowMeasures.cover
        let shape = RoundedRectangle(cornerRadius: s(GameRowMeasures.coverCorner), style: .continuous)
        ArtView(url: game.art.cover, game: game, side: s(size.height))
            .frame(width: s(size.width), height: s(size.height))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: s.line(2)))
            .padding(.leading, s(37))
            .padding(.trailing, s(29))
    }
}

// What a game plays with, stepped through, or "Own layout" in the stepper's room so every row's Edit lines up; then
// Edit, which opens the game's layout in the editor.
struct TouchGameControl: View {
    let item: SettingItem
    let layout: SettingsLayout
    let edit: () -> Void

    var body: some View {
        let s = layout
        let names = TouchFamily.allCases.map(\.choiceTitle)
        HStack(spacing: s(16)) {
            if case .choice = item.value {
                SettingsControl(item: item, layout: s, room: names)
            } else {
                SettingsControl(item: SettingItem(id: item.id, symbol: item.symbol, title: item.title,
                                                  value: .choice(names, 0, names.map { _ in true }) { _ in }),
                                layout: s, room: names)
                    .hidden()
                    .overlay(alignment: .trailing) {
                        Text("Own layout")
                            .font(.system(size: s(29)))
                            .tracking(s.closing(29))
                            .foregroundStyle(Color(hex: 0xacb5c2))
                            .lineLimit(1)
                            .padding(.trailing, s(20))
                    }
            }
            Button(action: edit) {
                SettingsControl(item: SettingItem(id: "\(item.id) edit", symbol: "square.and.pencil", title: "Edit",
                                                  value: .action("Edit") {}),
                                layout: s)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Edit")
        }
        .fixedSize()
        .accessibilityAction(named: "Edit", edit)
    }
}
