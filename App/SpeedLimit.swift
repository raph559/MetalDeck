import Foundation

// The download speed limit's value, in tenths of MB/s: from 0.1 to 999.9 MB/s, three digits and a tenth.
let limitTenthsRange = 1...9_999

// The limit as it is shown, to the tenth it was set to.
func limitTitle(tenths: Int) -> String {
    tenths % 10 == 0 ? "\(tenths / 10) MB/s" : "\(tenths / 10).\(tenths % 10) MB/s"
}

func limitBytes(tenths: Int) -> UInt64 {
    UInt64(max(tenths, 0)) * 100_000
}

// The setting as it was kept: on or off, and the last value typed, which stays when the limit is turned off. A limit
// that builds 201 and 202 kept in bytes a second is on, at that value.
func keptLimit(on: Bool?, tenths: Int?, legacyBytes: Int) -> (on: Bool, tenths: Int) {
    if let tenths {
        let value = limitTenthsRange.contains(tenths) ? tenths : 0
        return (on == true && value > 0, value)
    }
    guard legacyBytes > 0 else { return (false, 0) }
    return (true, min(max(legacyBytes / 100_000, 1), limitTenthsRange.upperBound))
}

// What the value's field keeps of what is typed: digits with one point or comma, three digits before it and one after.
func limitFieldText(_ typed: String) -> String {
    var whole = "", tenth = ""
    var separator: Character?
    for character in typed {
        if ("0"..."9").contains(character) {
            if separator == nil {
                if whole.count < 3 { whole.append(character) }
            } else if tenth.isEmpty {
                tenth.append(character)
            }
        } else if character == "." || character == ",", separator == nil {
            separator = character
        }
    }
    return whole + (separator.map { String($0) } ?? "") + tenth
}

// The value a field's text sets, in tenths, a comma read as a point; nothing, or zero, sets nothing.
func limitTenths(field text: String) -> Int? {
    let kept = limitFieldText(text).replacingOccurrences(of: ",", with: ".")
    let parts = kept.split(separator: ".", omittingEmptySubsequences: false)
    guard kept.contains(where: \.isNumber) else { return nil }
    let whole = Int(parts[0]) ?? 0
    let tenth = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
    let tenths = whole * 10 + tenth
    return tenths > 0 ? tenths : nil
}

// The field as editing starts: the last value typed, if any.
func limitFieldStart(tenths: Int) -> String {
    guard tenths > 0 else { return "" }
    return tenths % 10 == 0 ? "\(tenths / 10)" : "\(tenths / 10).\(tenths % 10)"
}

// Where the controller is on the limit's controls: the switch, or the value beside it.
enum LimitStop: Equatable {
    case toggle, value
}

// The value set with the controller: four wheels, hundreds, tens, units and tenths, and the one the cross is on.
struct LimitWheels: Equatable {
    private(set) var digits: [Int]
    private(set) var focus = 2
    // Which way a wheel last turned, so it rolls that way.
    private(set) var turn = 0

    init(tenths: Int) {
        let value = min(max(tenths, 0), limitTenthsRange.upperBound)
        digits = [value / 1_000, value / 100 % 10, value / 10 % 10, value % 10]
    }

    var tenths: Int { digits.reduce(0) { $0 * 10 + $1 } }

    // 0.0 can't be set: No limit is the switch's.
    var canSet: Bool { tenths > 0 }

    // Up and down roll the wheel the cross is on, round from 9 to 0.
    mutating func roll(by step: Int) {
        digits[focus] = ((digits[focus] + step) % 10 + 10) % 10
        turn = step > 0 ? 1 : -1
    }

    // Left and right go from wheel to wheel, stopping at the ends.
    @discardableResult
    mutating func move(by step: Int) -> Bool {
        guard digits.indices.contains(focus + step) else { return false }
        focus += step
        return true
    }

    // A zero before the first other digit is dimmed; the units always show.
    func dimmed(_ index: Int) -> Bool {
        index < 2 && digits[...index].allSatisfy { $0 == 0 }
    }

    // The cross: up and down roll, left and right move. Whether anything changed.
    mutating func press(_ direction: Direction) -> Bool {
        switch direction {
        case .up: roll(by: 1)
        case .down: roll(by: -1)
        case .left: return move(by: -1)
        case .right: return move(by: 1)
        }
        return true
    }
}
