import SwiftUI

// What the controller does on Settings: it moves over the column and the rows, steps and changes settings, rolls the
// speed limit's value, scrolls a log open in Diagnostics, and goes round the categories with LB and RB.
extension InputRouter {
    private var settingsRows: [SettingItem] {
        settingsSections(state.settingsPlace.category, state: state, service: service).flatMap(\.items)
    }

    func moveSettings(_ direction: Direction) {
        if state.settingsPlace.wheels != nil {
            rollLimit(&state.settingsPlace.wheels, direction)
            return
        }
        if state.settingsPlace.log != nil {
            moveInLog(direction)
            return
        }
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
        if state.settingsPlace.wheels != nil {
            pressLimitWheels(&state.settingsPlace.wheels, button)
            return
        }
        // In an open log B goes back to the rows, LB and RB and the menu do as anywhere, and A has nothing to do.
        if state.settingsPlace.log != nil {
            switch button {
            case .b:
                Feedback.play(.back)
                state.settingsPlace.closeLog()
                return
            case .a, .x, .y, .guide:
                return
            case .leftShoulder, .rightShoulder, .menu:
                break
            }
        }
        switch button {
        case .a:
            let rows = settingsRows
            if state.settingsPlace.inColumn {
                if state.settingsPlace.enter(rows: rows.count) { Feedback.play(.move) }
                return
            }
            state.settingsPlace.fit(rows: rows.count)
            let row = state.settingsPlace.row
            if rows.indices.contains(row), rows[row].id == "version" {
                state.versionTapped()
                return
            }
            guard rows.indices.contains(row), settingsRowKind(rows[row]) != .info else { return }
            if rows[row].id == limitSettingID {
                // A value turned off by touch is gone: the controller is on the switch.
                let stop: LimitStop = state.settingsPlace.onValue && service.limitOn ? .value : .toggle
                if pressLimit(stop, wheels: &state.settingsPlace.wheels) { state.settingsPlace.toSwitch() }
                return
            }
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
        case .y:
            // A game's row in Controller: its layout in the editor.
            let rows = settingsRows, row = state.settingsPlace.row
            guard !state.settingsPlace.inColumn, rows.indices.contains(row),
                  let game = touchGame(rows[row], in: state.library) else { return }
            editTouchGame(game)
        case .x, .guide:
            break
        }
    }

    // Up and down a dozen lines at a time; left goes back to the rows.
    private func moveInLog(_ direction: Direction) {
        let before = state.settingsPlace.logLine
        switch direction {
        case .up, .down:
            state.settingsPlace.scrollLog(by: direction == .up ? -12 : 12, count: Diagnostics.shared.shownLog.count)
            if state.settingsPlace.logLine != before { Feedback.play(.move) }
        case .left:
            Feedback.play(.back)
            state.settingsPlace.closeLog()
        case .right:
            break
        }
    }
}
