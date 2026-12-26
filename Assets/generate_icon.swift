import AppKit
import CoreGraphics
import Foundation

func drawIcon(size: CGFloat) -> CGImage {
    let width = Int(size)
    let height = Int(size)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ) else {
        fatalError("Failed to create CGContext")
    }

    // Normalize coordinate space to 1024x1024 (origin at bottom-left, CoreGraphics default)
    let s = size / 1024.0
    ctx.scaleBy(x: s, y: s)
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    func cgColor(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
        CGColor(colorSpace: colorSpace, components: [r / 255.0, g / 255.0, b / 255.0, a])!
    }

    // 1. Apple macOS HIG Squircle Body (824x824 centered with soft elevation shadow)
    let iconRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let cornerRadius: CGFloat = 186
    let squirclePath = CGPath(roundedRect: iconRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 34, color: cgColor(8, 12, 32, 0.42))
    ctx.addPath(squirclePath)
    ctx.setFillColor(cgColor(24, 38, 102, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip inside squircle for backdrop gradients & lighting
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    // Rich deep indigo-to-sapphire diagonal linear gradient
    let bgColors = [
        cgColor(16, 23, 64),     // Deep midnight indigo (bottom-left)
        cgColor(30, 62, 168),    // Cobalt sapphire (mid)
        cgColor(74, 118, 255)    // Bright sky-indigo (top-right)
    ] as CFArray
    let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.52, 1.0])!
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: 120, y: 100),
        end: CGPoint(x: 900, y: 924),
        options: []
    )

    // Subtle luminous violet-cyan ambient glow behind cards
    let glowColors = [
        cgColor(124, 152, 255, 0.42),
        cgColor(94, 72, 235, 0.16),
        cgColor(20, 30, 80, 0.0)
    ] as CFArray
    let glowGrad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 0.45, 1.0])!
    ctx.drawRadialGradient(
        glowGrad,
        startCenter: CGPoint(x: 520, y: 580),
        startRadius: 20,
        endCenter: CGPoint(x: 520, y: 540),
        endRadius: 430,
        options: []
    )

    // Soft top specular glass sheen
    let sheenColors = [
        cgColor(255, 255, 255, 0.22),
        cgColor(255, 255, 255, 0.0)
    ] as CFArray
    let sheenGrad = CGGradient(colorsSpace: colorSpace, colors: sheenColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(
        sheenGrad,
        start: CGPoint(x: 512, y: 924),
        end: CGPoint(x: 512, y: 660),
        options: []
    )

    // 2. Back Frosted-Glass Photo Card (tilted -10 degrees, conveying multi-photo organization)
    ctx.saveGState()
    ctx.translateBy(x: 472, y: 505)
    ctx.rotate(by: 10.0 * .pi / 180.0)
    let backCardRect = CGRect(x: -235, y: -225, width: 470, height: 460)
    let backCardPath = CGPath(roundedRect: backCardRect, cornerWidth: 42, cornerHeight: 42, transform: nil)

    ctx.setShadow(offset: CGSize(width: -6, height: -14), blur: 28, color: cgColor(8, 12, 40, 0.32))
    ctx.addPath(backCardPath)
    ctx.setFillColor(cgColor(235, 244, 255, 0.24))
    ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)

    ctx.addPath(backCardPath)
    ctx.setStrokeColor(cgColor(255, 255, 255, 0.44))
    ctx.setLineWidth(4.5)
    ctx.strokePath()
    ctx.restoreGState()

    // 3. Front Hero Photo Card (tilted slightly -3.5 deg, crisp satin white gallery frame)
    ctx.saveGState()
    ctx.translateBy(x: 526, y: 492)
    ctx.rotate(by: -3.5 * .pi / 180.0)

    let cardW: CGFloat = 492
    let cardH: CGFloat = 492
    let cardRect = CGRect(x: -cardW / 2, y: -cardH / 2, width: cardW, height: cardH)
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 44, cornerHeight: 44, transform: nil)

    // Grounded card shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -22), blur: 42, color: cgColor(6, 10, 36, 0.48))
    ctx.addPath(cardPath)
    ctx.setFillColor(cgColor(252, 253, 255, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Subtle satin gradient on white card frame
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()
    let frameColors = [
        cgColor(236, 240, 248),
        cgColor(255, 255, 255)
    ] as CFArray
    let frameGrad = CGGradient(colorsSpace: colorSpace, colors: frameColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(
        frameGrad,
        start: CGPoint(x: 0, y: -cardH / 2),
        end: CGPoint(x: 0, y: cardH / 2),
        options: []
    )
    ctx.restoreGState()

    // Inner photo aperture window (warm sunset landscape inside crisp frame)
    let padSide: CGFloat = 34
    let padTop: CGFloat = 34
    let padBottom: CGFloat = 86  // Tactile gallery/Polaroid bottom chin with smart tag bars
    let photoRect = CGRect(
        x: -cardW / 2 + padSide,
        y: -cardH / 2 + padBottom,
        width: cardW - padSide * 2,
        height: cardH - padTop - padBottom
    )
    let photoPath = CGPath(roundedRect: photoRect, cornerWidth: 24, cornerHeight: 24, transform: nil)

    ctx.saveGState()
    ctx.addPath(photoPath)
    ctx.clip()

    // Sunset sky gradient (warm coral -> peach -> golden amber)
    let skyColors = [
        cgColor(255, 214, 118),   // Warm golden horizon
        cgColor(255, 146, 98),    // Vibrant sunset coral
        cgColor(130, 86, 214)     // Twilight violet zenith
    ] as CFArray
    let skyGrad = CGGradient(colorsSpace: colorSpace, colors: skyColors, locations: [0.0, 0.48, 1.0])!
    ctx.drawLinearGradient(
        skyGrad,
        start: CGPoint(x: photoRect.midX, y: photoRect.minY + 60),
        end: CGPoint(x: photoRect.midX, y: photoRect.maxY),
        options: []
    )

    // Luminous setting sun with soft halo
    let sunCenter = CGPoint(x: photoRect.minX + photoRect.width * 0.68, y: photoRect.minY + photoRect.height * 0.64)
    let sunHalo = CGGradient(
        colorsSpace: colorSpace,
        colors: [cgColor(255, 246, 200, 0.75), cgColor(255, 210, 130, 0.0)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(sunHalo, startCenter: sunCenter, startRadius: 10, endCenter: sunCenter, endRadius: 110, options: [])
    ctx.setFillColor(cgColor(255, 250, 224, 0.98))
    ctx.fillEllipse(in: CGRect(x: sunCenter.x - 42, y: sunCenter.y - 42, width: 84, height: 84))

    // Far mountain ridge (soft plum-indigo)
    let farMtn = CGMutablePath()
    farMtn.move(to: CGPoint(x: photoRect.minX - 10, y: photoRect.minY))
    farMtn.addLine(to: CGPoint(x: photoRect.minX - 10, y: photoRect.minY + 125))
    farMtn.addQuadCurve(
        to: CGPoint(x: photoRect.minX + 195, y: photoRect.minY + 175),
        control: CGPoint(x: photoRect.minX + 115, y: photoRect.minY + 235)
    )
    farMtn.addQuadCurve(
        to: CGPoint(x: photoRect.maxX + 10, y: photoRect.minY + 115),
        control: CGPoint(x: photoRect.minX + 310, y: photoRect.minY + 105)
    )
    farMtn.addLine(to: CGPoint(x: photoRect.maxX + 10, y: photoRect.minY))
    farMtn.closeSubpath()

    ctx.saveGState()
    ctx.addPath(farMtn)
    ctx.clip()
    let farGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [cgColor(62, 56, 132), cgColor(110, 82, 168)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        farGrad,
        start: CGPoint(x: photoRect.midX, y: photoRect.minY),
        end: CGPoint(x: photoRect.midX, y: photoRect.minY + 230),
        options: []
    )
    ctx.restoreGState()

    // Near hero mountain ridge (deep ocean teal -> midnight slate)
    let nearMtn = CGMutablePath()
    nearMtn.move(to: CGPoint(x: photoRect.minX - 10, y: photoRect.minY))
    nearMtn.addLine(to: CGPoint(x: photoRect.minX - 10, y: photoRect.minY + 85))
    nearMtn.addQuadCurve(
        to: CGPoint(x: photoRect.minX + 245, y: photoRect.minY + 150),
        control: CGPoint(x: photoRect.minX + 155, y: photoRect.minY + 205)
    )
    nearMtn.addQuadCurve(
        to: CGPoint(x: photoRect.maxX + 10, y: photoRect.minY + 168),
        control: CGPoint(x: photoRect.minX + 345, y: photoRect.minY + 95)
    )
    nearMtn.addLine(to: CGPoint(x: photoRect.maxX + 10, y: photoRect.minY))
    nearMtn.closeSubpath()

    ctx.saveGState()
    ctx.addPath(nearMtn)
    ctx.clip()
    let nearGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [cgColor(16, 36, 78), cgColor(34, 96, 136)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        nearGrad,
        start: CGPoint(x: photoRect.midX, y: photoRect.minY),
        end: CGPoint(x: photoRect.midX, y: photoRect.minY + 200),
        options: []
    )
    ctx.restoreGState()

    // Subtle inner rim stroke around photo window
    ctx.addPath(photoPath)
    ctx.setStrokeColor(cgColor(0, 0, 0, 0.08))
    ctx.setLineWidth(3)
    ctx.strokePath()
    ctx.restoreGState()

    // Tactile minimal colored AI-tag pills on the bottom white chin of the photo card
    let pillY: CGFloat = -cardH / 2 + 30
    let pillH: CGFloat = 24
    let pills: [(x: CGFloat, w: CGFloat, c: CGColor)] = [
        (-cardW / 2 + 38, 128, cgColor(56, 118, 255, 0.92)),
        (-cardW / 2 + 180, 92, cgColor(255, 146, 78, 0.92)),
        (-cardW / 2 + 286, 68, cgColor(52, 199, 149, 0.92))
    ]
    for p in pills {
        let pRect = CGRect(x: p.x, y: pillY, width: p.w, height: pillH)
        let pPath = CGPath(roundedRect: pRect, cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil)
        ctx.addPath(pPath)
        ctx.setFillColor(p.c)
        ctx.fillPath()
    }

    ctx.restoreGState()

    // 4. Floating Golden-Amber AI Sparkle Badge perched cleanly at top-right of the photo stack
    let badgeCenter = CGPoint(x: 758, y: 742)
    let badgeRadius: CGFloat = 104
    let badgeRect = CGRect(
        x: badgeCenter.x - badgeRadius,
        y: badgeCenter.y - badgeRadius,
        width: badgeRadius * 2,
        height: badgeRadius * 2
    )

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 26, color: cgColor(12, 16, 48, 0.45))
    ctx.setFillColor(cgColor(255, 174, 52, 1.0))
    ctx.fillEllipse(in: badgeRect)
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addEllipse(in: badgeRect)
    ctx.clip()
    let badgeGrad = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            cgColor(255, 126, 56),   // Deep warm coral-orange (bottom)
            cgColor(255, 186, 66),   // Amber gold (mid)
            cgColor(255, 228, 124)   // Bright champagne highlight (top)
        ] as CFArray,
        locations: [0.0, 0.55, 1.0]
    )!
    ctx.drawLinearGradient(
        badgeGrad,
        start: CGPoint(x: badgeCenter.x, y: badgeRect.minY),
        end: CGPoint(x: badgeCenter.x, y: badgeRect.maxY),
        options: []
    )
    ctx.restoreGState()

    // Crisp luminous white rim on badge
    ctx.addEllipse(in: badgeRect.insetBy(dx: 2.5, dy: 2.5))
    ctx.setStrokeColor(cgColor(255, 255, 255, 0.62))
    ctx.setLineWidth(5)
    ctx.strokePath()

    // Draw crisp 4-point AI sparkle star inside badge
    func drawSparkle(center: CGPoint, outerR: CGFloat, innerR: CGFloat) {
        let star = CGMutablePath()
        star.move(to: CGPoint(x: center.x, y: center.y + outerR))
        star.addQuadCurve(
            to: CGPoint(x: center.x + outerR, y: center.y),
            control: CGPoint(x: center.x + innerR, y: center.y + innerR)
        )
        star.addQuadCurve(
            to: CGPoint(x: center.x, y: center.y - outerR),
            control: CGPoint(x: center.x + innerR, y: center.y - innerR)
        )
        star.addQuadCurve(
            to: CGPoint(x: center.x - outerR, y: center.y),
            control: CGPoint(x: center.x - innerR, y: center.y - innerR)
        )
        star.addQuadCurve(
            to: CGPoint(x: center.x, y: center.y + outerR),
            control: CGPoint(x: center.x - innerR, y: center.y + innerR)
        )
        star.closeSubpath()
        ctx.addPath(star)
        ctx.setFillColor(cgColor(255, 255, 255, 0.98))
        ctx.fillPath()
    }

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 12, color: cgColor(180, 70, 0, 0.35))
    drawSparkle(center: CGPoint(x: badgeCenter.x - 8, y: badgeCenter.y - 4), outerR: 58, innerR: 13)
    drawSparkle(center: CGPoint(x: badgeCenter.x + 42, y: badgeCenter.y + 40), outerR: 22, innerR: 5)
    ctx.restoreGState()

    // 5. Subtle outer squircle glass rim highlight
    ctx.addPath(squirclePath)
    ctx.setStrokeColor(cgColor(255, 255, 255, 0.24))
    ctx.setLineWidth(4)
    ctx.strokePath()

    ctx.restoreGState() // End squircle clip

    return ctx.makeImage()!
}

func savePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        throw NSError(domain: "IconGen", code: 1)
    }
    CGImageDestinationAddImage(dest, image, nil)
    if !CGImageDestinationFinalize(dest) {
        throw NSError(domain: "IconGen", code: 2)
    }
}

let scriptURL = URL(fileURLWithPath: #filePath)
let projectRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let appIconSet = projectRoot.appendingPathComponent("PhotoManager/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
try FileManager.default.createDirectory(at: appIconSet, withIntermediateDirectories: true)

let specs: [(String, CGFloat)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, px) in specs {
    let img = drawIcon(size: px)
    try savePNG(img, to: appIconSet.appendingPathComponent(name))
}

let previewURL = projectRoot.appendingPathComponent("Assets/AppIcon_preview.png")
try savePNG(drawIcon(size: 1024), to: previewURL)
print("Generated iconset and preview at \(previewURL.path)")
