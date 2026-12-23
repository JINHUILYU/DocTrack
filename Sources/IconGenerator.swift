import AppKit

/// 使用 CoreGraphics 生成 macOS 标准圆角矩形应用图标集 (App.iconset)
let iconsetDir = URL(fileURLWithPath: "build/App.iconset")
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

let specs: [(name: String, pixels: Int)] = [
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

func drawIcon(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    let s = CGFloat(pixels)

    // 1. 圆角底板渐变（深邃靛蓝背景）
    let inset = s * 0.08
    let bgRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: s * 0.20, yRadius: s * 0.20)
    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.11, green: 0.16, blue: 0.32, alpha: 1.0),
        NSColor(calibratedRed: 0.18, green: 0.27, blue: 0.54, alpha: 1.0)
    ])!
    gradient.draw(in: bgPath, angle: -55)

    // 2. 右后方 Excel 绿色表格卡片
    let cardW = s * 0.38
    let cardH = s * 0.46
    let excelRect = CGRect(x: s * 0.45, y: s * 0.29, width: cardW, height: cardH)
    let excelPath = NSBezierPath(roundedRect: excelRect, xRadius: s * 0.045, yRadius: s * 0.045)
    NSColor(calibratedRed: 0.10, green: 0.62, blue: 0.36, alpha: 0.95).setFill()
    excelPath.fill()

    // Excel 卡片内网格横线
    NSColor.white.withAlphaComponent(0.65).setStroke()
    for row in 0..<3 {
        let ly = excelRect.minY + cardH * (0.30 + CGFloat(row) * 0.20)
        let line = NSBezierPath()
        line.lineWidth = max(1, s * 0.018)
        line.move(to: CGPoint(x: excelRect.minX + cardW * 0.18, y: ly))
        line.line(to: CGPoint(x: excelRect.maxX - cardW * 0.16, y: ly))
        line.stroke()
    }

    // 3. 左前方 Word 蓝色文档卡片
    let wordRect = CGRect(x: s * 0.18, y: s * 0.23, width: cardW, height: cardH)
    let wordPath = NSBezierPath(roundedRect: wordRect, xRadius: s * 0.045, yRadius: s * 0.045)
    NSColor(calibratedRed: 0.18, green: 0.48, blue: 0.94, alpha: 1.0).setFill()
    wordPath.fill()

    // Word 卡片内红绿差异高亮条纹
    let stripeColors: [NSColor] = [
        NSColor.white.withAlphaComponent(0.85),
        NSColor(calibratedRed: 0.99, green: 0.56, blue: 0.56, alpha: 1.0),
        NSColor(calibratedRed: 0.52, green: 0.96, blue: 0.68, alpha: 1.0)
    ]
    for (i, col) in stripeColors.enumerated() {
        let ly = wordRect.maxY - cardH * (0.26 + CGFloat(i) * 0.22)
        let rect = CGRect(
            x: wordRect.minX + cardW * 0.16,
            y: ly,
            width: cardW * (i == 1 ? 0.48 : 0.68),
            height: max(1.5, s * 0.032)
        )
        col.setFill()
        NSBezierPath(roundedRect: rect, xRadius: s * 0.015, yRadius: s * 0.015).fill()
    }

    // 4. 底部发光 Git 版本分支轨迹线与双节点 (v1 -> v2)
    cg.setStrokeColor(NSColor.white.cgColor)
    cg.setLineWidth(max(1.5, s * 0.032))
    let p1 = CGPoint(x: s * 0.30, y: s * 0.18)
    let p2 = CGPoint(x: s * 0.70, y: s * 0.18)
    cg.move(to: p1)
    cg.addLine(to: p2)
    cg.strokePath()

    let r = max(2.0, s * 0.042)
    NSColor.white.setFill()
    NSBezierPath(ovalIn: CGRect(x: p1.x - r, y: p1.y - r, width: r * 2, height: r * 2)).fill()
    NSColor(calibratedRed: 0.42, green: 0.95, blue: 0.66, alpha: 1.0).setFill()
    NSBezierPath(ovalIn: CGRect(x: p2.x - r, y: p2.y - r, width: r * 2, height: r * 2)).fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for spec in specs {
    let pngData = drawIcon(pixels: spec.pixels)
    try pngData.write(to: iconsetDir.appendingPathComponent(spec.name))
}
