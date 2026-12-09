import SwiftUI

// What the controller does on Settings: it moves over the column and the rows, steps and changes settings, and goes
// round the categories with LB and RB.
extension InputRouter {
    private var settingsRows: [SettingItem] {
        settingsSections(state.settingsPlace.category, state: state, service: service).flatMap(\.items)
    }

    func moveSettings(_ direction: Direction) {
        let rows = settingsRows
        switch state.settingsPlace.move(direction, rows: rows.map(settingsRowKind), held: pad.glide != nil) {
        case .none:
            break
        case .moved:
            Feedback.play(.move)
        case .step(let step):
            let row = state.settingsPlace.row
            guard rows.indices.contains(row), rows[row].step(by: step) else { return }
            Feedback.play(rows[row].cue)
        }
    }

    func pressSettings(_ button: PadButton) {
        switch button {
        case .a:
            let rows = settingsRows
            if state.settingsPlace.inColumn {
                if state.settingsPlace.enter(rows: rows.count) { Feedback.play(.move) }
                return
            }
            state.settingsPlace.fit(rows: rows.count)
            let row = state.settingsPlace.row
            guard rows.indices.contains(row), settingsRowKind(rows[row]) != .info else { return }
            rows[row].activate()
            Feedback.play(rows[row].cue)
        case .b:
            Feedback.play(.back)
            state.leaveSettings()
        case .leftShoulder, .rightShoulder:
            Feedback.play(.move)
            state.settingsPlace.cycle(by: button == .leftShoulder ? -1 : 1)
        case .menu:
            openMenu()
        case .x, .y, .guide:
            break
        }
    }
}
