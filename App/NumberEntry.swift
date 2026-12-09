import Foundation

// A key of the keypad a number question draws.
enum NumberKey: Hashable {
    case digit(Int), point, erase
}

// The keypad's keys as they are drawn, row by row.
let numberPadRows: [[NumberKey]] = [
    [.digit(7), .digit(8), .digit(9)],
    [.digit(4), .digit(5), .digit(6)],
    [.digit(1), .digit(2), .digit(3)],
    [.point, .digit(0), .erase],
]

// The key the controller starts on, in the middle of the keypad.
let numberPadStart = NumberKey.digit(5)

// What is typed: at most `whole` digits before the point and `decimals` after it, with no leading zero.
struct NumberEntry: Equatable {
    let whole: Int
    let decimals: Int
    private(set) var text = ""

    init(whole: Int, decimals: Int) {
        self.whole = whole
        self.decimals = decimals
    }

    // Whether the key changed what is typed. A key that would break the format does nothing: a second point, a
    // digit past the ones allowed. A point first stands for "0.", and a digit after a lone 0 takes its place.
    @discardableResult
    mutating func press(_ key: NumberKey) -> Bool {
        switch key {
        case .erase:
            guard !text.isEmpty else { return false }
            text.removeLast()
            return true
        case .point:
            guard decimals > 0, !text.contains(".") else { return false }
            text = (text.isEmpty ? "0" : text) + "."
            return true
        case .digit(let digit):
            guard (0...9).contains(digit) else { return false }
            if let point = text.firstIndex(of: ".") {
                guard text[text.index(after: point)...].count < decimals else { return false }
            } else if text == "0" {
                text = String(digit)
                return digit != 0
            } else {
                guard text.count < whole else { return false }
            }
            text += String(digit)
            return true
        }
    }

    // Whether the key would change what is typed, for the keypad to dim the others.
    func accepts(_ key: NumberKey) -> Bool {
        var trial = self
        return trial.press(key)
    }

    // A number other than zero is typed.
    var isPositive: Bool { text.contains { $0 != "0" && $0 != "." } }

    // What is typed times `unit`, counted in whole numbers so a tenth stays exact; nil while nothing is typed.
    func value(times unit: UInt64) -> UInt64? {
        guard !text.isEmpty else { return nil }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        var total = (UInt64(parts[0]) ?? 0) * unit
        var scale = unit
        for digit in parts.dropFirst().joined() {
            scale /= 10
            total += UInt64(String(digit))! * scale
        }
        return total
    }
}

extension Prompt {
    // Where the controller goes on a number question: over the keys, and from the last row down to the way out, under
    // the first column, or to the answer, under the other two.
    func padMove(from target: PromptTarget, _ direction: Direction) -> PromptTarget {
        let out = cancel.map(PromptTarget.choice)
        let done = choices.firstIndex { $0.role == .normal }.map(PromptTarget.choice)
        let last = numberPadRows.count - 1
        if case .key(let key) = target, let row = numberPadRows.firstIndex(where: { $0.contains(key) }),
           let column = numberPadRows[row].firstIndex(of: key) {
            switch direction {
            case .up: return row > 0 ? .key(numberPadRows[row - 1][column]) : target
            case .down: return row < last ? .key(numberPadRows[row + 1][column]) : (column == 0 ? out : done) ?? target
            case .left: return column > 0 ? .key(numberPadRows[row][column - 1]) : target
            case .right: return column < numberPadRows[row].count - 1 ? .key(numberPadRows[row][column + 1]) : target
            }
        }
        if target == out {
            switch direction {
            case .up: return .key(numberPadRows[last][0])
            case .right: return done ?? target
            case .down, .left: return target
            }
        }
        if target == done {
            switch direction {
            case .up: return .key(numberPadRows[last][1])
            case .left: return out ?? target
            case .down, .right: return target
            }
        }
        return target
    }
}
