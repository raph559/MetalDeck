import Foundation

// Bytes a second read from the network and written to disk.
struct TrafficRates: Equatable {
    var network: Double
    var disk: Double

    static let zero = TrafficRates(network: 0, disk: 0)
}

struct TrafficTotals: Equatable {
    var network: UInt64
    var disk: UInt64
}

// What the downloads moved over the last `span` seconds, from the counters Stores keeps since MetalDeck opened, read
// about twice a second. Each point is the rate over the two seconds before it, so a chunk written in one go reads as
// what it is over time, not as a spike.
struct TrafficHistory: Equatable {
    struct Point: Equatable {
        let time: TimeInterval
        let rates: TrafficRates
    }

    private struct Reading: Equatable {
        let time: TimeInterval
        let network: UInt64
        let disk: UInt64
    }

    static let window: TimeInterval = 2
    let span: TimeInterval
    private var readings: [Reading] = []
    private(set) var points: [Point] = []
    // The highest rates since MetalDeck opened, and what moved since.
    private(set) var peak = TrafficRates.zero
    private(set) var totals = TrafficTotals(network: 0, disk: 0)

    init(span: TimeInterval = 120) {
        self.span = span
    }

    var current: TrafficRates { points.last?.rates ?? .zero }

    mutating func record(network: UInt64, disk: UInt64, at time: TimeInterval) {
        if let last = readings.last {
            guard time > last.time else { return }
            // A gap in the readings with nothing moved is drawn flat, not as a slope across it.
            if time - last.time > 1.5, network == last.network, disk == last.disk {
                points.append(Point(time: last.time + 0.5, rates: .zero))
                points.append(Point(time: time - 0.5, rates: .zero))
            }
        }
        readings.append(Reading(time: time, network: network, disk: disk))
        let since = readings.last { $0.time <= time - Self.window } ?? readings[0]
        // Until two seconds are read, a rate is spread over two seconds rather than read off half of one.
        let elapsed = max(time - since.time, Self.window)
        let rates = TrafficRates(network: max(Double(network) - Double(since.network), 0) / elapsed,
                                 disk: max(Double(disk) - Double(since.disk), 0) / elapsed)
        points.append(Point(time: time, rates: rates))
        peak = TrafficRates(network: max(peak.network, rates.network), disk: max(peak.disk, rates.disk))
        totals = TrafficTotals(network: network, disk: disk)
        while let first = points.first, first.time < time - span { points.removeFirst() }
        while readings.count > 1, readings[1].time <= time - Self.window { readings.removeFirst() }
    }

    // The rate at the top of the graph: the highest shown, or the limit, with a little room above, rounded up to 1, 2
    // or 5 times a power of ten, and 0.1 MB/s at least.
    func scale(limit: Double?) -> Double {
        let highest = points.reduce(limit ?? 0) { max($0, $1.rates.network, $1.rates.disk) }
        return niceCeiling(max(highest * 1.15, 100_000))
    }
}

// The smallest of 1, 2 and 5 times a power of ten that is at least `value`.
func niceCeiling(_ value: Double) -> Double {
    guard value > 0 else { return 1 }
    let power = pow(10, floor(log10(value)))
    return [1.0, 2, 5, 10].map { $0 * power }.first { $0 >= value * (1 - 1e-9) } ?? 10 * power
}
