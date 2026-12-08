import AppKit

/// The app's mark: a railway turnout seen from above. A straight main line (the primary link) and
/// a track that leaves it to the right (the secondary link).
///
/// Drawn by hand rather than taken from SF Symbols, whose licence does not allow use in an app
/// icon. The same geometry serves the menu bar (here) and the app icon: `scripts/appicon.swift`
/// is compiled together with this file, so the two cannot drift apart.
enum SwitchGlyph {
    enum Track { case main, branch }

    /// A point on a track's centre line with the unit normal pointing to its left-hand rail.
    struct Sample {
        var point: CGPoint
        var normal: CGVector
    }

    // Geometry in a unit square, origin bottom-left. The whole figure leans a little to the left so
    // that the straight line and the diverging one balance around the vertical axis.
    private static let lean: CGFloat = 0.20 // radians
    private static let bottom = CGPoint(x: 0.38, y: 0.02)
    private static let top = CGPoint(x: 0.38, y: 0.98)
    private static let split = CGPoint(x: 0.38, y: 0.26)
    // The branch, as on a real turnout: an arc that leaves the main line at a tangent, then straight.
    private static let arcRadius: CGFloat = 0.38
    private static let arcTurn: CGFloat = 52 * .pi / 180
    private static let straight: CGFloat = 0.42

    private static func leaned(_ p: CGPoint) -> CGPoint {
        let c = cos(lean), s = sin(lean), x = p.x - 0.5, y = p.y - 0.5
        return CGPoint(x: 0.5 + x * c - y * s, y: 0.5 + x * s + y * c)
    }

    private static var branchLine: [CGPoint] {
        var pts = (0...24).map { i -> CGPoint in
            let a = arcTurn * CGFloat(i) / 24
            return CGPoint(x: split.x + arcRadius * (1 - cos(a)), y: split.y + arcRadius * sin(a))
        }
        let end = pts[pts.count - 1]
        pts.append(CGPoint(x: end.x + straight * sin(arcTurn), y: end.y + straight * cos(arcTurn)))
        return pts
    }

    /// Where the branch leaves the main line.
    static var junction: CGPoint { leaned(split) }

    /// Centre line of a track as a polyline in the unit square, bottom to top. The main line
    /// includes the shared trunk below the junction; the branch starts at the junction.
    /// `extend` prolongs both ends in a straight line, for artwork that runs off its canvas.
    static func centreLine(_ track: Track, extend: CGFloat = 0) -> [CGPoint] {
        var pts: [CGPoint]
        switch track {
        case .main:
            pts = [bottom, split, top]
        case .branch:
            pts = branchLine
        }
        pts = pts.map(leaned)
        if extend > 0, pts.count >= 2 {
            func prolong(_ from: CGPoint, _ to: CGPoint) -> CGPoint {
                let dx = to.x - from.x, dy = to.y - from.y, len = max(hypot(dx, dy), 0.0001)
                return CGPoint(x: to.x + dx / len * extend, y: to.y + dy / len * extend)
            }
            if track == .main { pts.insert(prolong(pts[1], pts[0]), at: 0) }
            pts.append(prolong(pts[pts.count - 2], pts[pts.count - 1]))
        }
        return pts
    }

    /// Points spaced `step` apart along a polyline, each with the normal to the line there.
    static func samples(along line: [CGPoint], step: CGFloat, offset: CGFloat = 0) -> [Sample] {
        var out: [Sample] = []
        var next = offset, walked: CGFloat = 0
        for i in 1..<line.count {
            let a = line[i - 1], b = line[i]
            let len = hypot(b.x - a.x, b.y - a.y)
            guard len > 0 else { continue }
            let tx = (b.x - a.x) / len, ty = (b.y - a.y) / len
            while next <= walked + len {
                let d = next - walked
                out.append(Sample(point: CGPoint(x: a.x + tx * d, y: a.y + ty * d), normal: CGVector(dx: -ty, dy: tx)))
                next += step
            }
            walked += len
        }
        return out
    }

    /// Maps unit-square points into `rect` and returns them as an open path.
    static func path(_ line: [CGPoint], in rect: CGRect) -> CGPath {
        let p = CGMutablePath()
        p.addLines(between: line.map { CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height) })
        return p
    }

    // MARK: Menu bar

    /// The menu-bar image. Each arm is drawn solid when its link carries traffic and faint when it
    /// does not, so the state reads from the shape and not only from `color`. `blocked` closes the
    /// trunk with a buffer stop: nothing gets through. With `color` nil the image is a template,
    /// tinted by the system to suit the menu bar it sits on.
    static func menuBarImage(mainLive: Bool, branchLive: Bool, blocked: Bool, color: NSColor?) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { bounds in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            // Resolved here, at draw time, so a system colour follows the menu bar's appearance.
            let ink = (color ?? .black).cgColor
            let box = bounds.insetBy(dx: 1, dy: 1)
            let width: CGFloat = 1.8
            let main = centreLine(.main), branch = centreLine(.branch)
            let trunk = Array(main[0...1]), ahead = Array(main[1...2])

            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setLineWidth(width)

            // Faint arms first, solid ones over them.
            let faint = CGMutablePath(), solid = CGMutablePath()
            solid.addPath(path(trunk, in: box))
            (mainLive ? solid : faint).addPath(path(ahead, in: box))
            (branchLive ? solid : faint).addPath(path(branch, in: box))
            if blocked {
                let j = junction, t = centreLine(.main), dx = t[1].x - t[0].x, dy = t[1].y - t[0].y
                let len = hypot(dx, dy), nx = -dy / len * 0.19, ny = dx / len * 0.19
                solid.addPath(path([CGPoint(x: j.x - nx, y: j.y - ny), CGPoint(x: j.x + nx, y: j.y + ny)], in: box))
            }
            ctx.setStrokeColor(ink.copy(alpha: ink.alpha * 0.35) ?? ink)
            ctx.addPath(faint)
            ctx.strokePath()
            ctx.setStrokeColor(ink)
            ctx.addPath(solid)
            ctx.strokePath()
            return true
        }
        image.isTemplate = color == nil
        return image
    }
}
