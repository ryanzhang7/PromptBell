#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output.iconset-dir>\n", stderr)
    exit(1)
}

let outputDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

func renderIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // macOS 标准安全留白圆角底板（深靛青高级暗色表面）
    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = rect.width * 0.225
    let roundedPath = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    ctx.saveGState()
    ctx.addPath(roundedPath)
    ctx.clip()

    // 柔和深海军蓝到墨石板背景（原生 App 图标允许轻微垂直光影提升立体感）
    let bgColors = [
        CGColor(srgbRed: 0.09, green: 0.13, blue: 0.22, alpha: 1.0),
        CGColor(srgbRed: 0.14, green: 0.20, blue: 0.33, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: s / 2, y: inset), end: CGPoint(x: s / 2, y: s - inset), options: [])
    }

    // 细腻内描边高光
    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.12))
    ctx.setLineWidth(max(1.0, s * 0.012))
    ctx.addPath(roundedPath)
    ctx.strokePath()
    ctx.restoreGState()

    // 居中绘制暖琥珀色铃铛主体（PromptBell 核心意象）
    let cx = s * 0.50
    let bellColorTop = CGColor(srgbRed: 1.00, green: 0.78, blue: 0.34, alpha: 1.0)
    let bellColorBottom = CGColor(srgbRed: 0.94, green: 0.56, blue: 0.18, alpha: 1.0)

    // 铃铛顶部圆环
    ctx.saveGState()
    ctx.setStrokeColor(bellColorTop)
    ctx.setLineWidth(s * 0.042)
    ctx.addEllipse(in: CGRect(x: cx - s * 0.055, y: s * 0.725, width: s * 0.11, height: s * 0.11))
    ctx.strokePath()
    ctx.restoreGState()

    // 铃铛轮廓路径
    let bellPath = CGMutablePath()
    bellPath.move(to: CGPoint(x: cx - s * 0.25, y: s * 0.31))
    bellPath.addCurve(
        to: CGPoint(x: cx - s * 0.185, y: s * 0.56),
        control1: CGPoint(x: cx - s * 0.20, y: s * 0.37),
        control2: CGPoint(x: cx - s * 0.19, y: s * 0.45)
    )
    bellPath.addCurve(
        to: CGPoint(x: cx, y: s * 0.745),
        control1: CGPoint(x: cx - s * 0.18, y: s * 0.68),
        control2: CGPoint(x: cx - s * 0.095, y: s * 0.745)
    )
    bellPath.addCurve(
        to: CGPoint(x: cx + s * 0.185, y: s * 0.56),
        control1: CGPoint(x: cx + s * 0.095, y: s * 0.745),
        control2: CGPoint(x: cx + s * 0.18, y: s * 0.68)
    )
    bellPath.addCurve(
        to: CGPoint(x: cx + s * 0.25, y: s * 0.31),
        control1: CGPoint(x: cx + s * 0.19, y: s * 0.45),
        control2: CGPoint(x: cx + s * 0.20, y: s * 0.37)
    )
    bellPath.addLine(to: CGPoint(x: cx + s * 0.25, y: s * 0.285))
    bellPath.addQuadCurve(to: CGPoint(x: cx + s * 0.22, y: s * 0.26), control: CGPoint(x: cx + s * 0.25, y: s * 0.26))
    bellPath.addLine(to: CGPoint(x: cx - s * 0.22, y: s * 0.26))
    bellPath.addQuadCurve(to: CGPoint(x: cx - s * 0.25, y: s * 0.285), control: CGPoint(x: cx - s * 0.25, y: s * 0.26))
    bellPath.closeSubpath()

    ctx.saveGState()
    ctx.addPath(bellPath)
    ctx.clip()
    if let bellGrad = CGGradient(colorsSpace: colorSpace, colors: [bellColorBottom, bellColorTop] as CFArray, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(bellGrad, start: CGPoint(x: cx, y: s * 0.26), end: CGPoint(x: cx, y: s * 0.75), options: [])
    }
    ctx.restoreGState()

    // 铃舌
    ctx.setFillColor(bellColorBottom)
    ctx.fillEllipse(in: CGRect(x: cx - s * 0.068, y: s * 0.175, width: s * 0.136, height: s * 0.115))

    // 右下角翡翠绿时钟徽章（寓意“准点触发 / 5 小时倒计时”）
    let badgeCenter = CGPoint(x: s * 0.69, y: s * 0.31)
    let badgeRadius = s * 0.145
    ctx.setFillColor(CGColor(srgbRed: 0.09, green: 0.13, blue: 0.22, alpha: 1.0))
    ctx.fillEllipse(in: CGRect(
        x: badgeCenter.x - badgeRadius - s * 0.025,
        y: badgeCenter.y - badgeRadius - s * 0.025,
        width: (badgeRadius + s * 0.025) * 2,
        height: (badgeRadius + s * 0.025) * 2
    ))

    ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.72, blue: 0.54, alpha: 1.0))
    ctx.fillEllipse(in: CGRect(
        x: badgeCenter.x - badgeRadius,
        y: badgeCenter.y - badgeRadius,
        width: badgeRadius * 2,
        height: badgeRadius * 2
    ))

    // 时钟指针（指向 12 点与 2 点半）
    ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ctx.setLineWidth(max(1.5, s * 0.032))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.beginPath()
    ctx.move(to: CGPoint(x: badgeCenter.x, y: badgeCenter.y + badgeRadius * 0.55))
    ctx.addLine(to: badgeCenter)
    ctx.addLine(to: CGPoint(x: badgeCenter.x + badgeRadius * 0.48, y: badgeCenter.y - badgeRadius * 0.18))
    ctx.strokePath()

    guard let cgImage = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: cgImage)
    return rep.representation(using: .png, properties: [:])
}

let specs: [(String, Int)] = [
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
    guard let data = renderIcon(size: px) else {
        fputs("Failed to render \(name)\n", stderr)
        exit(1)
    }
    try data.write(to: outputDir.appendingPathComponent(name))
}
print("Generated iconset at \(outputDir.path)")
