import Foundation

// The startup's choreography: every value BootLayers draws, as a function of the seconds since it began. Lengths are
// in the M's widths, the screen's half-diagonal ("reach") or the ball's radius, so the view only scales them.
struct BootFrame {
    // The halves lock, the ball lights and the sound hits.
    static let ignition = 1.05
    // From here on the frame no longer changes.
    static let rest = 2.4
    // Where the hit sits in Startup.caf.
    static let soundHit = 1.0
    static let restHalo = 0.22
    // Where values jump rather than move: the line's flicker and the ignition.
    static let jumps = [0.05, 0.08, ignition]

    let t: Double

    var since: Double { t - Self.ignition }
    var lit: Bool { t >= Self.ignition }
    var charge: Double { progress(t, 0.34, Self.ignition) }

    // The power line, as a share of the screen's width.
    var lineLength: Double { t >= 0.40 ? 0 : 1 - easeIn(progress(t, 0.10, 0.40)) }

    var lineAlpha: Double {
        if t >= 0.40 { return 0 }
        if t < 0.03 { return t / 0.03 }
        return t >= 0.05 && t < 0.08 ? 0.35 : 1
    }

    // Points between its red and cyan copies.
    var lineSplit: Double { 2.5 * (1 - progress(t, 0.10, 0.40)) }
    var lineThickness: Double { 1.5 + 1.5 * progress(t, 0.10, 0.40) }

    var ballAlpha: Double { smooth(progress(t, 0.28, 0.36)) }

    var ballScale: Double {
        if t < 0.28 { return 0 }
        if !lit {
            let grown = 0.05 + 0.55 * easeOut(charge)
            return grown * (1 + 0.05 * charge * sin(2 * .pi * 9 * t))
        }
        if since > 0.8 { return 1 }
        return 1 - 0.40 * exp(-9 * since) * cos(24 * since)
    }

    var heat: Double {
        if !lit { return 0.6 + 0.4 * charge }
        return since > 1 ? 0 : exp(-since / 0.18)
    }

    var haloAlpha: Double {
        if t < 0.30 { return 0 }
        if !lit {
            return smooth(progress(t, 0.30, 0.45)) * (0.35 + 0.45 * charge) * (1 + 0.12 * sin(2 * .pi * 6 * t))
        }
        return Self.restHalo + (1 - Self.restHalo) * (since > 1.3 ? 0 : exp(-since / 0.22))
    }

    // In the ball's radii.
    var haloRadius: Double {
        if !lit { return 1.0 + 1.8 * easeOut(charge) }
        return 1.9 + 0.9 * (since > 1.3 ? 0 : exp(-since / 0.3))
    }

    var halvesAlpha: Double { smooth(progress(t, 0.30, 0.58)) }

    var halvesScale: Double {
        if lit { return since > 0.8 ? 1 : 1 + 0.03 * sin(22 * since) * exp(-8 * since) }
        if t < 0.70 { return 1.32 - 0.24 * easeOut(progress(t, 0.30, 0.70)) }
        if t < 0.93 { return 1.08 + 0.02 * smooth(progress(t, 0.70, 0.93)) }
        return 1.10 - 0.10 * easeIn(progress(t, 0.93, Self.ignition))
    }

    // Each half's shift away from the middle.
    var halvesSpread: Double {
        if lit { return 0 }
        if t < 0.70 { return 0.16 - 0.10 * easeOut(progress(t, 0.30, 0.70)) }
        if t < 0.93 { return 0.06 + 0.025 * smooth(progress(t, 0.70, 0.93)) }
        return 0.085 * (1 - easeIn(progress(t, 0.93, Self.ignition)))
    }

    var halvesBlur: Double { lit ? 0 : 0.05 * (1 - easeOut(progress(t, 0.30, 0.66))) }

    var halvesShudder: Double {
        if lit || t < 0.70 { return 0 }
        return 0.005 * smooth(progress(t, 0.70, 0.93)) * sin(2 * .pi * 31 * t)
    }

    // 0 dark metal, 1 lit silver.
    var metal: Double { lit ? 1 : 0.2 * charge }
    var flash: Double { lit && since < 0.8 ? exp(-since / 0.12) : 0 }

    // The ball's blue on the metal around it.
    var coreLight: Double {
        if !lit { return 0.25 + 0.45 * charge }
        return 0.12 + 0.5 * (since > 1 ? 0 : exp(-since / 0.25))
    }

    // Red and cyan edges on the halves right after the ignition.
    var fringe: Double { lit && since < 0.3 ? 0.022 * exp(-since / 0.07) : 0 }

    // In points.
    var shake: (x: Double, y: Double) {
        guard lit, since < 0.4 else { return (0, 0) }
        let amplitude = 3.5 * exp(-since / 0.08)
        return (amplitude * sin(2 * .pi * 23 * since), 0.7 * amplitude * cos(2 * .pi * 29 * since))
    }

    var shock: Double? { lit && since < 0.7 ? since / 0.7 : nil }
    var echo: Double? { lit && since >= 0.06 && since < 0.96 ? (since - 0.06) / 0.9 : nil }
    var bloom: Double { lit && since < 0.7 ? 0.55 * exp(-since / 0.11) : 0 }

    // The ball lights at the screen's centre, then the M rises to leave room for the name.
    var lift: Double { easeInOut(progress(t, 1.30, 2.00)) }

    // The light band's centre across the M, 0 at its left edge; held at its ends while it does not show.
    var sweepAt: Double { -0.35 + 1.7 * easeInOut(progress(t, 1.45, 2.05)) }
    var sweep: Double? { t >= 1.45 && t < 2.05 ? sweepAt : nil }
    var glint: Double { t >= 1.92 && t < 2.32 ? sin(.pi * (t - 1.92) / 0.40) : 0 }

    // The edge of the name's reveal from the left; past 1 all of it shows.
    var nameReveal: Double { 1.2 * easeOut(progress(t, 1.60, 2.15)) }
    // In ems.
    var nameTracking: Double { 0.32 * (1 - easeOut(progress(t, 1.60, 2.35))) }
    var nameAlpha: Double { smooth(progress(t, 1.60, 1.90)) }

    // A spark's line along its angle from the ball's centre, in points.
    struct Streak {
        let near: Double
        let far: Double
        let width: Double
        let alpha: Double
        // 1 white, 0 the ball's blue.
        let white: Double
    }

    struct Spark {
        let angle: Double
        let distance: Double
        // Inward sparks from the start, burst sparks from the ignition.
        let start: Double
        let life: Double
        let width: Double
    }

    // Drawn in from the dark while the ball charges.
    static let inward: [Spark] = {
        var random = Scramble(state: 0x4D65_7461_6C44)
        return (0..<46).map { _ in
            let start = 0.36 + 0.48 * random.next()
            return Spark(angle: 2 * .pi * random.next(), distance: 0.45 + 0.5 * random.next(), start: start,
                         life: min(0.22 + 0.18 * random.next(), BootFrame.ignition - 0.01 - start),
                         width: 0.8 + random.next())
        }
    }()

    // Thrown out by the ignition.
    static let burst: [Spark] = {
        var random = Scramble(state: 0x4465_636B)
        return (0..<40).map { index in
            let angle = 2 * .pi * (Double(index) + random.next()) / 40
            return Spark(angle: angle, distance: 0.25 + 0.65 * random.next(), start: 0.03 * random.next(),
                         life: 0.45 + 0.4 * random.next(), width: 1 + 1.4 * random.next())
        }
    }()

    // When a spark shows, in seconds since the startup began.
    static func span(inward spark: Spark) -> ClosedRange<Double> { spark.start...(spark.start + spark.life) }
    static func span(burst spark: Spark) -> ClosedRange<Double> {
        (ignition + spark.start)...(ignition + spark.start + spark.life)
    }

    // Nil while the spark is not shown.
    func inward(_ spark: Spark, reach: Double, ball: Double) -> Streak? {
        let p = (t - spark.start) / spark.life
        guard !lit, p > 0, p < 1 else { return nil }
        return Self.inward(spark, at: p, reach: reach, ball: ball)
    }

    func burst(_ spark: Spark, reach: Double, ball: Double) -> Streak? {
        let age = since - spark.start
        guard lit, since < 1, age > 0, age < spark.life else { return nil }
        return Self.burst(spark, at: age, reach: reach, ball: ball)
    }

    // Where the spark is at a share of its life, shown or not.
    static func inward(_ spark: Spark, at p: Double, reach: Double, ball: Double) -> Streak {
        let far = spark.distance * reach, near = ball * 0.5
        let r = near + (far - near) * (1 - pow(p, 2.2))
        let speed = (far - near) * 2.2 * pow(p, 1.2) / spark.life
        let alpha = smooth(min(p / 0.25, 1)) * (1 - smooth(max((p - 0.85) / 0.15, 0)))
        return Streak(near: r, far: r + 2 + speed * 0.045, width: spark.width, alpha: 0.9 * alpha, white: 0.75)
    }

    // Where the spark is at an age in seconds, shown or not.
    static func burst(_ spark: Spark, at age: Double, reach: Double, ball: Double) -> Streak {
        let drag = 5.0
        let launch = spark.distance * reach * drag
        let r = ball * 1.05 + launch * (1 - exp(-drag * age)) / drag
        let speed = launch * exp(-drag * age)
        let life = age / spark.life
        return Streak(near: r - 1.5 - speed * 0.035, far: r, width: spark.width, alpha: pow(1 - life, 1.4),
                      white: 1 - life)
    }
}

// SplitMix64: the same sparks on every launch.
private struct Scramble {
    var state: UInt64

    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(UInt64(1) << 53)
    }
}

private func progress(_ t: Double, _ from: Double, _ to: Double) -> Double { min(max((t - from) / (to - from), 0), 1) }
private func smooth(_ x: Double) -> Double { x * x * (3 - 2 * x) }
private func easeOut(_ x: Double) -> Double { 1 - pow(1 - x, 3) }
private func easeIn(_ x: Double) -> Double { x * x * x }
private func easeInOut(_ x: Double) -> Double { x < 0.5 ? 4 * x * x * x : 1 - pow(2 - 2 * x, 3) / 2 }
