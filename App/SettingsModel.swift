import Foundation

// Settings' column, in the mockup's order.
enum SettingsCategory: Int, CaseIterable, Equatable {
    case general, performance, controller, system, about

    var title: String {
        switch self {
        case .general: return "General"
        case .performance: return "Performance"
        case .controller: return "Controller"
        case .system: return "System"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .performance: return "gauge.with.dots.needle.67percent"
        case .controller: return "gamecontroller.fill"
        case .system: return "wrench.fill"
        case .about: return "info.circle.fill"
        }
    }
}

// What a row does with the controller's left and right: a choice steps, the others leave them to the column. `back`
// says whether the choice can still step left. A pair is a switch with a value beside it, shown while it is on: right
// goes from the switch to the value.
enum SettingsRowKind: Equatable {
    case toggle, choice(back: Bool), action, info, pair(second: Bool)

    var steps: Bool {
        if case .choice = self { return true }
        return false
    }
}

enum SettingsMoveResult: Equatable {
    case none, moved, step(Int)
}

// Where the controller is on Settings: in the column, or on a row of the category shown.
struct SettingsPlace: Equatable {
    private(set) var category = SettingsCategory.general
    private(set) var row = 0
    private(set) var inColumn = true
    // Which way the last change of category went, for the rows' transition.
    private(set) var move = ShelfMove.down
    // On the value of a pair rather than its switch.
    private(set) var onValue = false
    // The value typed with the controller, while it is.
    var wheels: LimitWheels?

    mutating func show(_ next: SettingsCategory) {
        guard next != category else { return }
        move = next.rawValue > category.rawValue ? .down : .up
        category = next
        row = 0
        onValue = false
    }

    // LB and RB: round the categories, onto the first row.
    mutating func cycle(by step: Int) {
        let all = SettingsCategory.allCases
        show(all[((category.rawValue + step) % all.count + all.count) % all.count])
        row = 0
    }

    // Into the rows from the column, when the category has any.
    @discardableResult
    mutating func enter(rows: Int) -> Bool {
        guard rows > 0 else { return false }
        inColumn = false
        row = min(row, rows - 1)
        return true
    }

    mutating func focusRow(_ index: Int) {
        inColumn = false
        row = max(index, 0)
        onValue = false
    }

    mutating func toColumn() {
        inColumn = true
        onValue = false
    }

    // Back on the pair's switch, as its value goes when the switch is turned off.
    mutating func toSwitch() {
        onValue = false
    }

    // The rows changed under the focus: it stays on the last one, or goes back to the column when none is left.
    mutating func fit(rows: Int) {
        row = min(row, max(rows - 1, 0))
        if rows == 0 { inColumn = true }
    }

    // In the column, up and down show the categories and right goes into the rows. In the rows, up and down move
    // between them; left and right step a choice, and left from any other row goes back to the column. So does a first
    // press of left on a choice at its first value; one held from stepping down stops there.
    mutating func move(_ direction: Direction, rows: [SettingsRowKind], held: Bool = false) -> SettingsMoveResult {
        if inColumn {
            switch direction {
            case .up, .down:
                let next = category.rawValue + (direction == .up ? -1 : 1)
                guard let category = SettingsCategory(rawValue: next) else { return .none }
                show(category)
                return .moved
            case .right:
                return enter(rows: rows.count) ? .moved : .none
            case .left:
                return .none
            }
        }
        fit(rows: rows.count)
        guard rows.indices.contains(row) else { return .none }
        switch direction {
        case .up, .down:
            let next = row + (direction == .up ? -1 : 1)
            guard rows.indices.contains(next) else { return .none }
            row = next
            onValue = false
            return .moved
        case .left:
            if onValue {
                onValue = false
                return .moved
            }
            if rows[row] == .choice(back: true) { return .step(-1) }
            if held && rows[row].steps { return .none }
            inColumn = true
            return .moved
        case .right:
            if rows[row] == .pair(second: true), !onValue {
                onValue = true
                return .moved
            }
            return rows[row].steps ? .step(1) : .none
        }
    }
}

// Settings' Performance sections from the games' settings, by id. A setting Settings doesn't place yet goes under
// Other, so none is lost; rumble belongs to Controller.
func performanceSections(_ ids: [String]) -> [(title: String, ids: [String])] {
    let groups: [(title: String, ids: [String])] = [("Frame generation", ["generation", "multiplier"]),
                                                    ("Display", ["limit", "scale", "fullscreen"]),
                                                    ("Overlay", ["hud"])]
    let placed = Set(groups.flatMap(\.ids) + ["rumble"])
    var sections = groups.map { group in (title: group.title, ids: ids.filter { group.ids.contains($0) }) }
    sections.append((title: "Other", ids: ids.filter { !placed.contains($0) }))
    return sections.filter { !$0.ids.isEmpty }
}

func versionLine(_ version: String) -> String {
    "MetalDeck  •  \(version)"
}
