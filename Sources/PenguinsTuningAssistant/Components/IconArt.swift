import SwiftUI
import AppKit
import CoreGraphics

/// The app icon, drawn by hand as flat vector shapes: a retro cream badge with a penguin and three sine waves
/// (terracotta, sage, mustard) across its face. The same geometry is in Resources/AppIcon.svg.
/// Small sizes (16/32 px) use thicker, simpler waves so they don't blur.
enum IconArt {
    static let charcoal = CGColor(red: 0x22 / 255, green: 0x26 / 255, blue: 0x2C / 255, alpha: 1)
    static let cream = CGColor(red: 0xF3 / 255, green: 0xE6 / 255, blue: 0xCF / 255, alpha: 1)
    static let terracotta = CGColor(red: 0xD9 / 255, green: 0x77 / 255, blue: 0x4F / 255, alpha: 1)
    static let sage = CGColor(red: 0x7F / 255, green: 0xA8 / 255, blue: 0x8C / 255, alpha: 1)
    static let mustard = CGColor(red: 0xE3 / 255, green: 0xB4 / 255, blue: 0x48 / 255, alpha: 1)
    static let ink = CGColor(red: 0x1E / 255, green: 0x22 / 255, blue: 0x28 / 255, alpha: 1)
    static let white = CGColor(red: 1, green: 0.99, blue: 0.97, alpha: 1)
    static let beak = CGColor(red: 0xEE / 255, green: 0x9B / 255, blue: 0x3A / 255, alpha: 1)

    /// Draws into a context whose origin is top-left (y down) and size `s`.
    static func draw(_ ctx: CGContext, size s: CGFloat) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
        let small = s < 48

        // Tile (macOS-style rounded square with a little margin)
        let inset = s * 0.06
        let tile = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
        ctx.addPath(CGPath(roundedRect: tile, cornerWidth: tile.width * 0.225, cornerHeight: tile.width * 0.225, transform: nil))
        ctx.setFillColor(charcoal)
        ctx.fillPath()

        // Cream badge with a terracotta ring
        let badge = CGRect(x: s * 0.13, y: s * 0.13, width: s * 0.74, height: s * 0.74)
        ctx.setFillColor(cream)
        ctx.fillEllipse(in: badge)
        if !small {
            ctx.setStrokeColor(terracotta)
            ctx.setLineWidth(s * 0.014)
            ctx.strokeEllipse(in: badge.insetBy(dx: s * 0.028, dy: s * 0.028))
        }

        ctx.saveGState()
        ctx.addEllipse(in: badge)
        ctx.clip()

        // Penguin body: broad shoulders and a flat-ish base (less egg-shaped)
        let body = CGMutablePath()
        body.move(to: p(0.5, 0.215))
        body.addCurve(to: p(0.675, 0.40), control1: p(0.60, 0.215), control2: p(0.668, 0.29))
        body.addCurve(to: p(0.705, 0.74), control1: p(0.684, 0.52), control2: p(0.712, 0.64))
        body.addCurve(to: p(0.5, 0.875), control1: p(0.698, 0.84), control2: p(0.61, 0.875))
        body.addCurve(to: p(0.295, 0.74), control1: p(0.39, 0.875), control2: p(0.302, 0.84))
        body.addCurve(to: p(0.325, 0.40), control1: p(0.288, 0.64), control2: p(0.316, 0.52))
        body.addCurve(to: p(0.5, 0.215), control1: p(0.332, 0.29), control2: p(0.40, 0.215))
        body.closeSubpath()
        ctx.addPath(body)
        ctx.setFillColor(ink)
        ctx.fillPath()

        // Flippers
        for side in [-1.0, 1.0] as [CGFloat] {
            let f = CGMutablePath()
            f.move(to: p(0.5 + side * 0.17, 0.47))
            f.addCurve(to: p(0.5 + side * 0.245, 0.69), control1: p(0.5 + side * 0.235, 0.52), control2: p(0.5 + side * 0.255, 0.62))
            f.addCurve(to: p(0.5 + side * 0.185, 0.62), control1: p(0.5 + side * 0.225, 0.69), control2: p(0.5 + side * 0.195, 0.66))
            f.closeSubpath()
            ctx.addPath(f)
            ctx.setFillColor(ink)
            ctx.fillPath()
        }

        // White face mask + belly
        ctx.setFillColor(white)
        ctx.fillEllipse(in: CGRect(x: s * 0.385, y: s * 0.295, width: s * 0.125, height: s * 0.13))
        ctx.fillEllipse(in: CGRect(x: s * 0.49, y: s * 0.295, width: s * 0.125, height: s * 0.13))
        let belly = CGMutablePath()
        belly.move(to: p(0.5, 0.37))
        belly.addCurve(to: p(0.635, 0.66), control1: p(0.60, 0.37), control2: p(0.64, 0.52))
        belly.addCurve(to: p(0.5, 0.85), control1: p(0.632, 0.79), control2: p(0.58, 0.85))
        belly.addCurve(to: p(0.365, 0.66), control1: p(0.42, 0.85), control2: p(0.368, 0.79))
        belly.addCurve(to: p(0.5, 0.37), control1: p(0.36, 0.52), control2: p(0.40, 0.37))
        belly.closeSubpath()
        ctx.addPath(belly)
        ctx.fillPath()

        // Eyes
        ctx.setFillColor(ink)
        ctx.fillEllipse(in: CGRect(x: s * 0.428, y: s * 0.338, width: s * 0.04, height: s * 0.044))
        ctx.fillEllipse(in: CGRect(x: s * 0.532, y: s * 0.338, width: s * 0.04, height: s * 0.044))
        if !small {
            ctx.setFillColor(white)
            ctx.fillEllipse(in: CGRect(x: s * 0.447, y: s * 0.345, width: s * 0.012, height: s * 0.012))
            ctx.fillEllipse(in: CGRect(x: s * 0.551, y: s * 0.345, width: s * 0.012, height: s * 0.012))
        }

        // Beak
        let beakPath = CGMutablePath()
        beakPath.move(to: p(0.468, 0.395)); beakPath.addLine(to: p(0.532, 0.395)); beakPath.addLine(to: p(0.5, 0.44)); beakPath.closeSubpath()
        ctx.addPath(beakPath)
        ctx.setFillColor(beak)
        ctx.fillPath()

        // Feet
        ctx.fillEllipse(in: CGRect(x: s * 0.40, y: s * 0.845, width: s * 0.09, height: s * 0.04))
        ctx.fillEllipse(in: CGRect(x: s * 0.51, y: s * 0.845, width: s * 0.09, height: s * 0.04))

        // Three sine waves across the face, bigger then smaller going down, each with its own phase.
        let waves: [(y: CGFloat, amp: CGFloat, phase: CGFloat, cycles: CGFloat, color: CGColor)] = [
            (0.505, 0.020, 0.0, 2.0, terracotta),
            (0.585, 0.038, 1.3, 2.0, sage),
            (0.665, 0.024, 2.6, 2.0, mustard),
        ]
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for w in (small ? Array(waves.prefix(3)) : waves) {
            let path = CGMutablePath()
            let x0: CGFloat = 0.20, x1: CGFloat = 0.80
            let steps = 120
            for i in 0...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let x = x0 + (x1 - x0) * t
                let y = w.y + w.amp * (small ? 1.2 : 1) * sin(2 * .pi * w.cycles * t + w.phase)
                if i == 0 { path.move(to: p(x, y)) } else { path.addLine(to: p(x, y)) }
            }
            // Dark outline under each wave so it reads on both cream and black
            ctx.addPath(path)
            ctx.setStrokeColor(charcoal)
            ctx.setLineWidth(s * (small ? 0.075 : 0.042))
            ctx.strokePath()
            ctx.addPath(path)
            ctx.setStrokeColor(w.color)
            ctx.setLineWidth(s * (small ? 0.05 : 0.026))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    /// PNG data at a pixel size.
    static func png(size: Int) -> Data? {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(size))
        ctx.scaleBy(x: 1, y: -1)
        draw(ctx, size: CGFloat(size))
        guard let img = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
    }

    /// `PenguinsTuningAssistant --render-icon <folder.iconset>` writes the iconset used by the build script.
    static func renderIconset(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for base in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let px = base * scale
                let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
                try png(size: px)?.write(to: folder.appendingPathComponent(name))
            }
        }
    }
}

struct AppIconView: View {
    var size: CGFloat
    /// The bundled app icon artwork (Resources/AppIcon.iconset → AppIcon.icns).
    static let bundled: NSImage? = Bundle.main.image(forResource: "AppIcon")
    var body: some View {
        if let img = Self.bundled {
            Image(nsImage: img).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            Canvas { ctx, sz in
                ctx.withCGContext { cg in IconArt.draw(cg, size: min(sz.width, sz.height)) }
            }
            .frame(width: size, height: size)
        }
    }
}
