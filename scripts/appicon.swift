// Renders the app icon: a railway turnout (white rails on sleepers) on a blue tile.
//
// Compiled together with the glyph geometry the menu bar uses, so both show the same switch:
//   swiftc -parse-as-library scripts/appicon.swift Sources/aiguillage-menubar/SwitchGlyph.swift -o appicon
//   ./appicon AppIcon.iconset      # every size iconutil expects, each drawn at its own pixel size
//   ./appicon preview.png [pixels] # one PNG (1024 by default)
import AppKit
import SwiftUI

@main
enum AppIcon {
    static func main() {
        let args = CommandLine.arguments
        guard args.count > 1 else {
            fail("usage: appicon <out.iconset> | <out.png> [pixels]")
        }
        let out = args[1]
        if out.hasSuffix(".iconset") {
            try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
            for points in [16, 32, 128, 256, 512] {
                write(render(pixels: points), to: "\(out)/icon_\(points)x\(points).png")
                write(render(pixels: points * 2), to: "\(out)/icon_\(points)x\(points)@2x.png")
            }
        } else {
            write(render(pixels: args.count > 2 ? Int(args[2]) ?? 1024 : 1024), to: out)
        }
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
        exit(1)
    }

    static func write(_ rep: NSBitmapImageRep, to path: String) {
        guard let png = rep.representation(using: .png, properties: [:]),
              (try? png.write(to: URL(fileURLWithPath: path))) != nil else {
            fail("icon render failed: \(path)")
        }
    }

    /// One square bitmap of exactly `pixels` pixels, whatever the screen of the machine that builds it.
    static func render(pixels: Int) -> NSBitmapImageRep {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let gfx = NSGraphicsContext(bitmapImageRep: rep) else {
            fail("icon render failed: no bitmap context")
        }
        let ctx = gfx.cgContext
        let size = CGFloat(pixels)

        // The macOS icon grid: the tile takes 824 of 1024 units, centred, with a soft shadow below.
        // macOS 14 and 15 draw the file as it is, so the margin is what keeps the icon the same size
        // as its neighbours; macOS 26 and later re-mask it and are happy with either. The margin is
        // rounded to whole pixels so the tile's edges stay sharp at 16 and 32 px.
        let margin = (size * 100 / 1024).rounded()
        let tile = CGRect(x: margin, y: margin, width: size - 2 * margin, height: size - 2 * margin)
        let shape = RoundedRectangle(cornerRadius: tile.width * 0.225, style: .continuous).path(in: tile).cgPath

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -size * 10 / 1024), blur: size * 10 / 1024,
                      color: CGColor(gray: 0, alpha: 0.3))
        ctx.setFillColor(CGColor(red: 0.10, green: 0.36, blue: 0.80, alpha: 1))
        ctx.addPath(shape)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()
        let colors = [CGColor(red: 0.20, green: 0.55, blue: 0.98, alpha: 1), // #338CFA
                      CGColor(red: 0.04, green: 0.20, blue: 0.56, alpha: 1)] // #0A338F
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: CGPoint(x: tile.midX, y: tile.maxY),
                               end: CGPoint(x: tile.midX, y: tile.minY), options: [])
        if pixels >= 128 {
            drawTracks(ctx, in: tile)
        } else {
            drawLines(ctx, in: tile)
        }
        ctx.restoreGState()
        return rep
    }

    /// Full artwork: two rails per track on sleepers, running off the tile's edges.
    static func drawTracks(_ ctx: CGContext, in tile: CGRect) {
        let unit = tile.width
        let gauge = 0.115 * unit, rail = 0.027 * unit
        let sleeperLength = 0.20 * unit, sleeperWidth = 0.030 * unit, spacing: CGFloat = 0.074
        let lines = [SwitchGlyph.centreLine(.main, extend: 0.3), SwitchGlyph.centreLine(.branch, extend: 0.5)]
        func place(_ p: CGPoint) -> CGPoint { CGPoint(x: tile.minX + p.x * unit, y: tile.minY + p.y * unit) }

        // Sleepers, all in one layer so that the ones that touch do not add up. Where the two tracks
        // are still close, one long timber under the main line carries both, as on a real turnout;
        // the branch gets sleepers of its own once it has moved clear.
        let branchFine = SwitchGlyph.samples(along: lines[1], step: 0.004)
        let clear = sleeperLength / unit * 1.05
        func gap(_ s: SwitchGlyph.Sample, to other: [SwitchGlyph.Sample]) -> CGFloat? {
            // Distance, measured along this sleeper's axis towards the right, to the other track.
            var best: (along: CGFloat, across: CGFloat)?
            for o in other {
                let dx = o.point.x - s.point.x, dy = o.point.y - s.point.y
                let along = abs(dx * s.normal.dy - dy * s.normal.dx), across = -(dx * s.normal.dx + dy * s.normal.dy)
                if best == nil || along < best!.along { best = (along, across) }
            }
            guard let b = best, b.along < 0.01 else { return nil }
            return b.across
        }
        let mainFine = SwitchGlyph.samples(along: lines[0], step: 0.004)
        ctx.saveGState()
        ctx.setAlpha(0.42)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setStrokeColor(.white)
        ctx.setLineCap(.round)
        ctx.setLineWidth(sleeperWidth)
        let h = sleeperLength / 2
        for s in SwitchGlyph.samples(along: lines[0], step: spacing, offset: 0.012) {
            let c = place(s.point)
            var right = h
            if let g = gap(s, to: branchFine), g > 0, g < clear { right = h + g * unit }
            ctx.move(to: CGPoint(x: c.x + s.normal.dx * h, y: c.y + s.normal.dy * h))
            ctx.addLine(to: CGPoint(x: c.x - s.normal.dx * right, y: c.y - s.normal.dy * right))
        }
        for s in SwitchGlyph.samples(along: lines[1], step: spacing, offset: 0.012) {
            // Left of the branch is the main line: skip while it is within a timber's reach.
            if let g = gap(s, to: mainFine), -g < clear { continue }
            let c = place(s.point)
            ctx.move(to: CGPoint(x: c.x - s.normal.dx * h, y: c.y - s.normal.dy * h))
            ctx.addLine(to: CGPoint(x: c.x + s.normal.dx * h, y: c.y + s.normal.dy * h))
        }
        ctx.strokePath()
        ctx.endTransparencyLayer()
        ctx.restoreGState()

        // Rails: the centre line moved half a gauge to each side.
        ctx.setStrokeColor(.white)
        ctx.setLineCap(.butt)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(rail)
        for line in lines {
            let fine = SwitchGlyph.samples(along: line, step: 0.004)
            for side in [-1.0, 1.0] {
                let pts = fine.map { s -> CGPoint in
                    let c = place(s.point)
                    return CGPoint(x: c.x + s.normal.dx * gauge / 2 * side, y: c.y + s.normal.dy * gauge / 2 * side)
                }
                ctx.addLines(between: pts)
            }
        }
        ctx.strokePath()
    }

    /// Small sizes (the 16 and 32 pt slots): rails and sleepers would turn to mush, so each track
    /// becomes one bold line, the same figure as in the menu bar.
    static func drawLines(_ ctx: CGContext, in tile: CGRect) {
        let box = tile.insetBy(dx: tile.width * 0.17, dy: tile.width * 0.17)
        ctx.setStrokeColor(.white)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(max(tile.width * 0.105, 1.5))
        ctx.addPath(SwitchGlyph.path(SwitchGlyph.centreLine(.main), in: box))
        ctx.addPath(SwitchGlyph.path(SwitchGlyph.centreLine(.branch), in: box))
        ctx.strokePath()
    }
}
