import Foundation

// The unit download speeds are shown in: megabytes a second, or megabits. Sizes stay in bytes.
enum SpeedUnit: Int, CaseIterable, Equatable {
    case megabytes, megabits

    var title: String { self == .megabytes ? "MB/s" : "Mbps" }

    // A step of the speed limit's value: a tenth of a MB/s, or a whole Mbps.
    var stepBytes: UInt64 { self == .megabytes ? 100_000 : 125_000 }

    // The limit's value in steps: 0.1 to 999.9 MB/s, or 1 to 7999 Mbps.
    var steps: ClosedRange<Int> { self == .megabytes ? 1...9_999 : 1...7_999 }

    // The value's digits: three and a tenth, or four whole ones.
    var tenths: Bool { self == .megabytes }
}

// A speed as the unit writes it, in formatRate's steps: KB/s or kbps under 1 MB/s or 1 Mbps, one decimal under 100.
func formatSpeed(_ bytesPerSecond: Double, unit: SpeedUnit) -> String {
    guard unit == .megabits else { return formatRate(bytesPerSecond: bytesPerSecond) }
    let bits = bytesPerSecond * 8
    if bits < 1e6 { return "\(Int((bits / 1e3).rounded())) kbps" }
    if bits < 100e6 { return String(format: "%.1f Mbps", bits / 1e6) }
    return "\(Int((bits / 1e6).rounded())) Mbps"
}

// The limit, kept in bytes a second, in the unit's steps, rounded to the nearest; none while no value was ever set.
// Showing it in another unit never changes it.
func limitSteps(_ bytes: UInt64, unit: SpeedUnit) -> Int {
    guard bytes > 0 else { return 0 }
    let steps = Int((Double(bytes) / Double(unit.stepBytes)).rounded())
    return min(max(steps, unit.steps.lowerBound), unit.steps.upperBound)
}

func limitBytes(steps: Int, unit: SpeedUnit) -> UInt64 {
    UInt64(max(steps, 0)) * unit.stepBytes
}

// What a value set in the unit's steps keeps: the limit as it was when the value set is the one shown, so a limit that
// isn't a whole step of the unit stays as it was set until it is changed.
func limitBytes(steps: Int, unit: SpeedUnit, keeping current: UInt64) -> UInt64 {
    current > 0 && steps == limitSteps(current, unit: unit) ? current : limitBytes(steps: steps, unit: unit)
}

// A value in steps as its number is written: 12.5 or 12 in MB/s, 100 in Mbps.
func limitNumber(_ steps: Int, unit: SpeedUnit) -> String {
    guard unit.tenths else { return "\(steps)" }
    return steps % 10 == 0 ? "\(steps / 10)" : "\(steps / 10).\(steps % 10)"
}

// The limit as it is shown, in the unit's steps.
func limitTitle(_ bytes: UInt64, unit: SpeedUnit) -> String {
    "\(limitNumber(limitSteps(bytes, unit: unit), unit: unit)) \(unit.title)"
}

// The setting as it was kept: on or off, and the last value set in bytes a second, which stays when the limit is
// turned off. Build 204 kept the value in tenths of MB/s; builds 201 and 202 kept the limit itself in bytes, on.
func keptLimit(on: Bool?, bytes: Int?, tenths: Int?, legacyBytes: Int) -> (on: Bool, bytes: UInt64) {
    if let bytes { return bytes > 0 ? (on == true, UInt64(bytes)) : (false, 0) }
    if let tenths { return tenths > 0 ? (on == true, UInt64(tenths) * 100_000) : (false, 0) }
    return legacyBytes > 0 ? (true, UInt64(legacyBytes)) : (false, 0)
}

// What the value's field keeps of what is typed: in MB/s, digits with one point or comma, three before it and one
// after; in Mbps, four digits.
func limitFieldText(_ typed: String, unit: SpeedUnit) -> String {
    let digits = { (character: Character) in ("0"..."9").contains(character) }
    guard unit.tenths else { return String(typed.filter(digits).prefix(4)) }
    var whole = "", tenth = ""
    var separator: Character?
    for character in typed {
        if digits(character) {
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

// The value a field's text sets, in the unit's steps, a comma read as a point: nothing, or zero, sets nothing, and
// more Mbps than the most stop at the most.
func limitSteps(field text: String, unit: SpeedUnit) -> Int? {
    let kept = limitFieldText(text, unit: unit).replacingOccurrences(of: ",", with: ".")
    guard kept.contains(where: \.isNumber) else { return nil }
    let parts = kept.split(separator: ".", omittingEmptySubsequences: false)
    let whole = Int(parts[0]) ?? 0
    let steps = unit.tenths ? whole * 10 + (parts.count > 1 ? Int(parts[1]) ?? 0 : 0) : whole
    return steps > 0 ? min(steps, unit.steps.upperBound) : nil
}

// The field as editing starts: the value set, in the unit's steps, if any.
func limitFieldStart(_ bytes: UInt64, unit: SpeedUnit) -> String {
    bytes > 0 ? limitNumber(limitSteps(bytes, unit: unit), unit: unit) : ""
}

// Where the controller is on the limit's controls: the switch, or the value beside it.
enum LimitStop: Equatable {
    case toggle, value
}

// The value set with the controller: four wheels, the one the cross is on, and the unit they count in. In MB/s they
// are hundreds, tens, units and tenths; in Mbps thousands to units, the thousands stopping at 7.
struct LimitWheels: Equatable {
    let unit: SpeedUnit
    private(set) var digits: [Int]
    private(set) var focus: Int
    // Which way a wheel last turned, so it rolls that way.
    private(set) var turn = 0

    init(steps: Int, unit: SpeedUnit) {
        self.unit = unit
        let value = min(max(steps, 0), unit.steps.upperBound)
        digits = [value / 1_000, value / 100 % 10, value / 10 % 10, value % 10]
        focus = unit.tenths ? 2 : 3
    }

    var steps: Int { digits.reduce(0) { $0 * 10 + $1 } }

    // The units' wheel: the last in Mbps, the one before the point in MB/s.
    var units: Int { unit.tenths ? 2 : 3 }

    // Zero can't be set: No limit is the switch's.
    var canSet: Bool { steps > 0 }

    // Up and down roll the wheel the cross is on, round from its highest digit to 0.
    mutating func roll(by step: Int) {
        let count = (unit == .megabits && focus == 0 ? 7 : 9) + 1
        digits[focus] = ((digits[focus] + step) % count + count) % count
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
        index < units && digits[...index].allSatisfy { $0 == 0 }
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
