import Foundation

func formatPlaytime(minutes: Int) -> String {
    if minutes <= 0 { return "Never played" }
    if minutes < 60 { return "\(minutes) min" }
    let hours = minutes / 60, rest = minutes % 60
    return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
}

func formatLastPlayed(_ date: Date?, now: Date, calendar: Calendar) -> String {
    guard let date else { return "Never" }
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                       to: calendar.startOfDay(for: now)).day ?? 0
    if days <= 0 { return "Today" }
    if days == 1 { return "Yesterday" }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_GB")
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    if days < 7 {
        formatter.dateFormat = "EEEE"
    } else if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
        formatter.dateFormat = "d MMM"
    } else {
        formatter.dateFormat = "d MMM yyyy"
    }
    return formatter.string(from: date)
}

func formatSize(bytes: Int64) -> String {
    let value = Double(bytes)
    if value < 1e9 { return "\(Int((value / 1e6).rounded())) MB" }
    if value < 100e9 { return String(format: "%.1f GB", value / 1e9) }
    return "\(Int((value / 1e9).rounded())) GB"
}

enum Direction {
    case up, down, left, right
}

// The controller's place in the home's rows. A row keeps the column it was left at; a row entered for the first
// time takes the current column, as far as it reaches.
struct FocusGrid {
    private(set) var rowCounts: [Int]
    private var columns: [Int]
    private var visited: [Bool]
    private(set) var row: Int

    var column: Int { columns.indices.contains(row) ? columns[row] : 0 }

    init(rowCounts: [Int]) {
        self.rowCounts = rowCounts
        columns = Array(repeating: 0, count: rowCounts.count)
        visited = Array(repeating: false, count: rowCounts.count)
        row = rowCounts.firstIndex { $0 > 0 } ?? 0
        if visited.indices.contains(row) { visited[row] = true }
    }

    mutating func setRowCounts(_ counts: [Int]) {
        rowCounts = counts
        columns = counts.indices.map { index in
            min(columns.indices.contains(index) ? columns[index] : 0, max(counts[index] - 1, 0))
        }
        visited = counts.indices.map { visited.indices.contains($0) ? visited[$0] : false }
        if !counts.indices.contains(row) || counts[row] == 0 {
            row = counts.indices.contains(row) ? nearestRow(to: row) : (counts.firstIndex { $0 > 0 } ?? 0)
        }
    }

    mutating func move(_ direction: Direction) -> Bool {
        guard rowCounts.indices.contains(row), rowCounts[row] > 0 else { return false }
        switch direction {
        case .left:
            guard columns[row] > 0 else { return false }
            columns[row] -= 1
            return true
        case .right:
            guard columns[row] < rowCounts[row] - 1 else { return false }
            columns[row] += 1
            return true
        case .up, .down:
            let step = direction == .up ? -1 : 1
            var next = row + step
            while rowCounts.indices.contains(next) {
                if rowCounts[next] > 0 {
                    if !visited[next] { columns[next] = min(columns[row], rowCounts[next] - 1) }
                    visited[next] = true
                    row = next
                    return true
                }
                next += step
            }
            return false
        }
    }

    mutating func focus(row: Int, column: Int) {
        guard rowCounts.indices.contains(row), rowCounts[row] > 0 else { return }
        self.row = row
        visited[row] = true
        columns[row] = min(max(column, 0), rowCounts[row] - 1)
    }

    private func nearestRow(to index: Int) -> Int {
        for distance in 1..<max(rowCounts.count, 1) {
            for candidate in [index - distance, index + distance]
            where rowCounts.indices.contains(candidate) && rowCounts[candidate] > 0 {
                return candidate
            }
        }
        return index
    }
}

// A held direction moves once at once, again after initialDelay, then every interval.
struct RepeatGate {
    let initialDelay: TimeInterval
    let interval: TimeInterval
    private var held: Direction?
    private var nextAt: TimeInterval = 0

    init(initialDelay: TimeInterval = 0.4, interval: TimeInterval = 0.12) {
        self.initialDelay = initialDelay
        self.interval = interval
    }

    mutating func update(_ direction: Direction?, at time: TimeInterval) -> Direction? {
        guard let direction else {
            held = nil
            return nil
        }
        if direction != held {
            held = direction
            nextAt = time + initialDelay
            return direction
        }
        guard time >= nextAt else { return nil }
        nextAt = time + interval
        return direction
    }
}

func stickDirection(x: Float, y: Float, threshold: Float = 0.5) -> Direction? {
    if abs(x) >= abs(y) {
        guard abs(x) >= threshold else { return nil }
        return x > 0 ? .right : .left
    }
    guard abs(y) >= threshold else { return nil }
    return y > 0 ? .up : .down
}
