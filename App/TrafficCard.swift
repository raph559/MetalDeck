import SwiftUI

// The graph's colours: the network in the bright blue of what is under way, the disk in the green of what is ready.
enum TrafficColor {
    static let network = Palette.glow
    static let disk = Palette.ready
}

// Downloads' graph: what all the downloads move over the last two minutes, the network and the disk, each with its
// speed now, its peak and its total since MetalDeck opened, and the speed limit as a dashed line while it is on. The
// curves scroll as time passes, and the scale eases to the highest value shown.
struct TrafficCard<Control: View>: View {
    @ObservedObject var traffic: TrafficMonitor
    let layout: SettingsLayout
    let downloading: Bool
    // The speed limit while it is on, in tenths of MB/s.
    let limitTenths: Int?
    @ViewBuilder let control: Control
    @State private var scale = EasedScale(100_000)
    @Environment(\.accessibilityReduceMotion) private var calm

    var body: some View {
        let s = layout
        let history = traffic.history
        let target = history.scale(limit: limitTenths.map { Double(limitBytes(tenths: $0)) })
        VStack(alignment: .leading, spacing: s(22)) {
            HStack(alignment: .top, spacing: s(44)) {
                legend("Network", color: TrafficColor.network, now: history.current.network,
                       peak: history.peak.network, total: history.totals.network, s)
                legend("Disk", color: TrafficColor.disk, now: history.current.disk, peak: history.peak.disk,
                       total: history.totals.disk, s)
                Spacer(minLength: s(20))
                control
            }
            plot(history, s)
                .frame(height: s(170))
        }
        .padding(.horizontal, s(34))
        .padding(.vertical, s(28))
        .cardBackground(s)
        .onAppear { scale = EasedScale(target) }
        .onChange(of: target) { scale.move(to: $0) }
    }

    private func legend(_ name: String, color: Color, now: Double, peak: Double, total: UInt64,
                        _ s: SettingsLayout) -> some View {
        VStack(alignment: .leading, spacing: s(6)) {
            HStack(spacing: s(10)) {
                Circle()
                    .fill(color)
                    .frame(width: s(14), height: s(14))
                Text(name.uppercased())
                    .font(.system(size: s(22), weight: .semibold))
                    .tracking(s(1.2))
                    .foregroundStyle(Color(hex: 0x8f97a7))
            }
            Text(formatRate(bytesPerSecond: now))
                .font(.system(size: s(38), weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .contentTransition(.opacity)
            Text("Peak \(formatRate(bytesPerSecond: peak)) · \(formatSize(bytes: Int64(clamping: total)))")
                .font(.system(size: s(22)).monospacedDigit())
                .foregroundStyle(Color(hex: 0x8f97a7))
                .contentTransition(.opacity)
        }
        .lineLimit(1)
        .animation(.easeInOut(duration: 0.2), value: now)
        .accessibilityElement(children: .combine)
    }

    // Under Reduce Motion the curves move a reading at a time instead of scrolling; with nothing moving, they rest.
    private func plot(_ history: TrafficHistory, _ s: SettingsLayout) -> some View {
        let resting = !downloading && history.points.allSatisfy { $0.rates == .zero }
        return TimelineView(.animation(minimumInterval: calm ? 0.5 : 1.0 / 30, paused: resting)) { _ in
            Canvas { canvas, size in
                let uptime = ProcessInfo.processInfo.systemUptime
                let now = calm ? history.points.last?.time ?? uptime : uptime
                draw(history, in: canvas, size: size, now: now, top: scale.value(at: uptime, calm: calm), s)
            }
        }
        .clipped()
        .overlay(alignment: .topLeading) {
            Text(formatRate(bytesPerSecond: scale.target))
                .font(.system(size: s(20)).monospacedDigit())
                .foregroundStyle(Color(hex: 0x6f7889))
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.3), value: scale.target)
                .allowsHitTesting(false)
        }
        .overlay {
            if !downloading {
                Text("Nothing downloading")
                    .font(.system(size: s(28), weight: .semibold))
                    .tracking(s.closing(28))
                    .foregroundStyle(Color(hex: 0xacb5c2))
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: downloading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(downloading ? "Download speeds over the last two minutes" : "Nothing downloading")
    }

    private func draw(_ history: TrafficHistory, in canvas: GraphicsContext, size: CGSize, now: TimeInterval,
                      top: Double, _ s: SettingsLayout) {
        // The newest reading comes in at the right edge as the one after it is read.
        let end = now - 0.5
        let x = { (time: TimeInterval) in size.width * CGFloat(1 - (end - time) / history.span) }
        let y = { (rate: Double) in size.height * CGFloat(1 - min(rate / max(top, 1), 1.04)) }
        var floor = Path()
        floor.move(to: CGPoint(x: 0, y: size.height - s.line(1)))
        floor.addLine(to: CGPoint(x: size.width, y: size.height - s.line(1)))
        canvas.stroke(floor, with: .color(.white.opacity(0.12)), lineWidth: s.line(2))
        if let first = history.points.first, let last = history.points.last {
            let curves = [(\TrafficRates.disk, TrafficColor.disk), (\TrafficRates.network, TrafficColor.network)]
            for (rate, color) in curves {
                var line = Path()
                line.move(to: CGPoint(x: x(first.time), y: y(first.rates[keyPath: rate])))
                for point in history.points.dropFirst() {
                    line.addLine(to: CGPoint(x: x(point.time), y: y(point.rates[keyPath: rate])))
                }
                var fill = line
                fill.addLine(to: CGPoint(x: x(last.time), y: size.height))
                fill.addLine(to: CGPoint(x: x(first.time), y: size.height))
                fill.closeSubpath()
                canvas.fill(fill, with: .linearGradient(Gradient(colors: [color.opacity(0.3), color.opacity(0)]),
                                                        startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                canvas.stroke(line, with: .color(color),
                              style: StrokeStyle(lineWidth: s(4), lineCap: .round, lineJoin: .round))
            }
        }
        if let limitTenths {
            let level = y(Double(limitBytes(tenths: limitTenths)))
            var dashes = Path()
            dashes.move(to: CGPoint(x: 0, y: level))
            dashes.addLine(to: CGPoint(x: size.width, y: level))
            canvas.stroke(dashes, with: .color(.white.opacity(0.55)),
                          style: StrokeStyle(lineWidth: s(2.5), dash: [s(12), s(10)]))
            let label = canvas.resolve(Text("Limit \(limitTitle(tenths: limitTenths))")
                .font(.system(size: s(20), weight: .semibold).monospacedDigit())
                .foregroundColor(.white.opacity(0.75)))
            canvas.draw(label, at: CGPoint(x: size.width - s(6), y: level - s(6)), anchor: .bottomTrailing)
        }
    }
}

// The graph's scale, easing from the old one to a new one in a little over half a second, so the curves grow or settle
// instead of jumping; under Reduce Motion it changes at once.
struct EasedScale: Equatable {
    private var from: Double
    private(set) var target: Double
    private var since: TimeInterval = 0

    init(_ value: Double) {
        from = value
        target = value
    }

    mutating func move(to next: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        from = value(at: now, calm: false)
        target = next
        since = now
    }

    func value(at now: TimeInterval, calm: Bool) -> Double {
        let progress = calm ? 1 : min(max((now - since) / 0.6, 0), 1)
        return from + (target - from) * progress * progress * (3 - 2 * progress)
    }
}

// The running download's speeds, in the graph's colours: what it reads from the network and writes to disk, then the
// time left.
struct HeroSpeeds: View {
    @ObservedObject var traffic: TrafficMonitor
    let appid: UInt32
    let left: String?
    let layout: SettingsLayout

    var body: some View {
        let s = layout
        let rates = traffic.games[appid]?.current ?? .zero
        HStack(spacing: s(22)) {
            speed(rates.network, color: TrafficColor.network, s)
            speed(rates.disk, color: TrafficColor.disk, s)
            if let left {
                Text(left)
                    .foregroundStyle(Color(hex: 0xacb5c2))
                    .contentTransition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: rates)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Network \(formatRate(bytesPerSecond: rates.network)), disk "
                            + "\(formatRate(bytesPerSecond: rates.disk))" + (left.map { ", \($0)" } ?? ""))
    }

    private func speed(_ rate: Double, color: Color, _ s: SettingsLayout) -> some View {
        HStack(spacing: s(9)) {
            Circle()
                .fill(color)
                .frame(width: s(13), height: s(13))
            Text(formatRate(bytesPerSecond: rate))
                .foregroundStyle(.white)
                .contentTransition(.opacity)
        }
    }
}
