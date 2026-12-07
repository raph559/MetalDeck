import Foundation

// The logo's M, as tools/icon.py drew the app icon (removed in eebcf822): on its 512 canvas, the even-odd polygon
// (96,84) (190,84) (256,178) (322,84) (416,84) (416,428) (326,428) (326,250) (256,330) (186,250) (186,428) (96,428)
// with a ring of radius 112 around (256,256) cut out of it, and a ball of radius 86 inside. Here in the M's own box,
// 320 by 344, split into its two mirror halves.
enum MarkGeometry {
    static let size = CGSize(width: 320, height: 344)
    static let center = CGPoint(x: 160, y: 172)
    static let ring: CGFloat = 112
    static let ball: CGFloat = 86

    // The left half's outline: the top of the left leg, down the V to the ring, around the ring's left side to the
    // inner edge of the leg, and down it.
    static func leftHalf(arcSteps: Int = 48) -> [CGPoint] {
        let top = CGPoint(x: 94, y: 0), apex = CGPoint(x: 160, y: 94)
        let entry = ringEntry(from: top, to: apex)
        let legX: CGFloat = 90
        let exit = CGPoint(x: legX, y: center.y + (ring * ring - (center.x - legX) * (center.x - legX)).squareRoot())
        let start = atan2(entry.y - center.y, entry.x - center.x)
        var end = atan2(exit.y - center.y, exit.x - center.x)
        // Around the left side, through angle pi: the angle falls from start to end.
        while end > start { end -= 2 * .pi }
        var points = [CGPoint(x: 0, y: 0), top, entry]
        for step in 1..<arcSteps {
            let angle = start + (end - start) * CGFloat(step) / CGFloat(arcSteps)
            points.append(CGPoint(x: center.x + ring * cos(angle), y: center.y + ring * sin(angle)))
        }
        points += [exit, CGPoint(x: legX, y: size.height), CGPoint(x: 0, y: size.height)]
        return points
    }

    static func rightHalf(arcSteps: Int = 48) -> [CGPoint] {
        leftHalf(arcSteps: arcSteps).reversed().map { CGPoint(x: size.width - $0.x, y: $0.y) }
    }

    // Where the line from a outside the ring towards b first meets it.
    private static func ringEntry(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        let fx = a.x - center.x, fy = a.y - center.y
        let qa = dx * dx + dy * dy, qb = 2 * (fx * dx + fy * dy), qc = fx * fx + fy * fy - ring * ring
        let t = (-qb - (qb * qb - 4 * qa * qc).squareRoot()) / (2 * qa)
        return CGPoint(x: a.x + t * dx, y: a.y + t * dy)
    }
}
