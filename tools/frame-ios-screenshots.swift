#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct Config {
    var inputPath = ""
    var backdropPath = ""
    var outputPNG = ""
    var outputJPG = ""
    var eyebrow = ""
    var headline = ""
    var subtitle = ""
    var accentHex = "477DDB" // Notifdex Prussian
    var width = 1206
    var height = 2622
    var flattenOnly = false
}

func parseArgs() -> Config {
    var cfg = Config()
    let args = CommandLine.arguments
    var i = 1
    while i < args.count {
        let key = args[i]
        let next = (i + 1 < args.count) ? args[i + 1] : ""
        switch key {
        case "--input": cfg.inputPath = next; i += 2
        case "--backdrop": cfg.backdropPath = next; i += 2
        case "--output-png": cfg.outputPNG = next; i += 2
        case "--output-jpg": cfg.outputJPG = next; i += 2
        case "--eyebrow": cfg.eyebrow = next; i += 2
        case "--headline": cfg.headline = next; i += 2
        case "--subtitle": cfg.subtitle = next; i += 2
        case "--accent": cfg.accentHex = next; i += 2
        case "--width": cfg.width = Int(next) ?? 1206; i += 2
        case "--height": cfg.height = Int(next) ?? 2622; i += 2
        case "--flatten-only": cfg.flattenOnly = true; i += 1
        default: i += 1
        }
    }
    return cfg
}

func colorFromHex(_ hex: String, alpha: CGFloat = 1.0) -> NSColor {
    let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    var value: UInt64 = 0
    Scanner(string: cleaned).scanHexInt64(&value)
    let r = CGFloat((value >> 16) & 0xFF) / 255.0
    let g = CGFloat((value >> 8) & 0xFF) / 255.0
    let b = CGFloat(value & 0xFF) / 255.0
    return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
}

let cfg = parseArgs()
guard !cfg.inputPath.isEmpty, (!cfg.outputPNG.isEmpty || !cfg.outputJPG.isEmpty) else {
    fputs("Usage: frame-ios-screenshots.swift --input <raw.png> [--output-png <out.png>] [--output-jpg <out.jpg>] --eyebrow <text> --headline <text> --subtitle <text> [--accent <RRGGBB>]\n", stderr)
    exit(2)
}

guard let inputImage = NSImage(contentsOfFile: cfg.inputPath),
      let rawCG = inputImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Failed to load input image: \(cfg.inputPath)\n", stderr)
    exit(1)
}

let W = cfg.flattenOnly ? rawCG.width : cfg.width
let H = cfg.flattenOnly ? rawCG.height : cfg.height
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

// Use noneSkipLast so the rendered CGImage is strictly opaque RGB (App Store Connect rejects alpha).
guard let ctx = CGContext(
    data: nil,
    width: W,
    height: H,
    bitsPerComponent: 8,
    bytesPerRow: W * 4,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
) else {
    fputs("Failed to create CGContext\n", stderr)
    exit(1)
}

ctx.interpolationQuality = .high
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

if cfg.flattenOnly {
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    ctx.draw(rawCG, in: CGRect(x: 0, y: 0, width: W, height: H))
    guard let finalImage = ctx.makeImage() else {
        fputs("Failed to finalize flattened image\n", stderr)
        exit(1)
    }
    func saveFlat(_ image: CGImage, to path: String, type: CFString, quality: CGFloat? = nil) {
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else {
            fputs("Failed to create image destination: \(path)\n", stderr)
            exit(1)
        }
        var props: [CFString: Any] = [:]
        if let quality {
            props[kCGImageDestinationLossyCompressionQuality] = quality
        }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            fputs("Failed to write image: \(path)\n", stderr)
            exit(1)
        }
    }
    if !cfg.outputPNG.isEmpty {
        saveFlat(finalImage, to: cfg.outputPNG, type: UTType.png.identifier as CFString)
    }
    if !cfg.outputJPG.isEmpty {
        saveFlat(finalImage, to: cfg.outputJPG, type: UTType.jpeg.identifier as CFString, quality: 0.95)
    }
    exit(0)
}

let accent = colorFromHex(cfg.accentHex)

// 1. Background: use custom backdrop image if provided, otherwise fall back to studio gradient
if !cfg.backdropPath.isEmpty {
    guard let backdropImage = NSImage(contentsOfFile: cfg.backdropPath),
          let backdropCG = backdropImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        fputs("Failed to load backdrop image: \(cfg.backdropPath)\n", stderr)
        exit(1)
    }
    ctx.draw(backdropCG, in: CGRect(x: 0, y: 0, width: W, height: H))

    // Very light top readability wash so headline typography remains crisp on any backdrop
    ctx.saveGState()
    if let scrim = CGGradient(
        colorsSpace: colorSpace,
        colors: [
            NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.0).cgColor,
            NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.25).cgColor
        ] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawLinearGradient(
            scrim,
            start: CGPoint(x: CGFloat(W) * 0.5, y: CGFloat(H) * 0.72),
            end: CGPoint(x: CGFloat(W) * 0.5, y: CGFloat(H)),
            options: []
        )
    }
    ctx.restoreGState()
} else {
    let topBg = NSColor(srgbRed: 0.975, green: 0.980, blue: 0.990, alpha: 1.0)
    let bottomBg = accent.blended(withFraction: 0.88, of: .white) ?? NSColor(srgbRed: 0.92, green: 0.95, blue: 0.98, alpha: 1.0)

    // Background gradient (CGContext origin is bottom-left)
    if let gradient = CGGradient(
        colorsSpace: colorSpace,
        colors: [bottomBg.cgColor, topBg.cgColor] as CFArray,
        locations: [0.0, 1.0]
    ) {
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: CGFloat(W) * 0.5, y: 0),
            end: CGPoint(x: CGFloat(W) * 0.5, y: CGFloat(H)),
            options: []
        )
    }

    // Subtle ambient radial glow behind the device
    ctx.saveGState()
    if let glow = CGGradient(
        colorsSpace: colorSpace,
        colors: [accent.withAlphaComponent(0.14).cgColor, accent.withAlphaComponent(0.0).cgColor] as CFArray,
        locations: [0.0, 1.0]
    ) {
        let center = CGPoint(x: CGFloat(W) * 0.5, y: CGFloat(H) * 0.42)
        ctx.drawRadialGradient(glow, startCenter: center, startRadius: 40, endCenter: center, endRadius: CGFloat(W) * 0.72, options: [])
    }
    ctx.restoreGState()
}

// 2. Draw text in flipped NSGraphicsContext (top-left origin)
let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = nsCtx

func drawCenteredText(
    _ text: String,
    font: NSFont,
    color: NSColor,
    topY: CGFloat,
    maxWidth: CGFloat,
    lineSpacing: CGFloat = 6,
    kern: CGFloat = 0
) -> CGFloat {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    style.lineSpacing = lineSpacing
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: color,
        .paragraphStyle: style,
        .kern: kern
    ]
    let attrStr = NSAttributedString(string: text, attributes: attrs)
    let bounds = attrStr.boundingRect(
        with: NSSize(width: maxWidth, height: 600),
        options: [.usesLineFragmentOrigin, .usesFontLeading]
    )
    let textH = ceil(bounds.height)
    // Convert topY (from top) into CoreGraphics bottom-left rect
    let cgY = CGFloat(H) - topY - textH
    let rect = NSRect(x: (CGFloat(W) - maxWidth) / 2.0, y: cgY, width: maxWidth, height: textH)
    attrStr.draw(in: rect)
    return textH
}

let isIPad = W >= 1800
var cursorY: CGFloat = isIPad ? 96 : 112

// Eyebrow pill
if !cfg.eyebrow.isEmpty {
    let eyebrowFont = NSFont.systemFont(ofSize: isIPad ? 34 : 30, weight: .bold)
    let eyebrowText = cfg.eyebrow.uppercased()
    let attrs: [NSAttributedString.Key: Any] = [
        .font: eyebrowFont,
        .foregroundColor: accent,
        .kern: 2.2
    ]
    let size = (eyebrowText as NSString).size(withAttributes: attrs)
    let pillW = ceil(size.width) + (isIPad ? 60 : 52)
    let pillH: CGFloat = isIPad ? 64 : 58
    let pillX = (CGFloat(W) - pillW) / 2.0
    let pillCGY = CGFloat(H) - cursorY - pillH
    let pillPath = CGPath(
        roundedRect: CGRect(x: pillX, y: pillCGY, width: pillW, height: pillH),
        cornerWidth: pillH / 2,
        cornerHeight: pillH / 2,
        transform: nil
    )
    ctx.saveGState()
    ctx.addPath(pillPath)
    ctx.setFillColor(accent.withAlphaComponent(0.12).cgColor)
    ctx.fillPath()
    ctx.addPath(pillPath)
    ctx.setStrokeColor(accent.withAlphaComponent(0.22).cgColor)
    ctx.setLineWidth(2)
    ctx.strokePath()
    ctx.restoreGState()

    let textY = pillCGY + (pillH - size.height) / 2.0 - 1
    (eyebrowText as NSString).draw(
        at: NSPoint(x: pillX + (pillW - size.width) / 2.0, y: textY),
        withAttributes: attrs
    )
    cursorY += pillH + (isIPad ? 28 : 34)
}

// Headline
let headlineFont = NSFont.systemFont(ofSize: isIPad ? 94 : 82, weight: .bold)
let headlineColor = NSColor(srgbRed: 0.08, green: 0.10, blue: 0.14, alpha: 1.0)
let headlineH = drawCenteredText(
    cfg.headline,
    font: headlineFont,
    color: headlineColor,
    topY: cursorY,
    maxWidth: CGFloat(W) - (isIPad ? 180 : 120),
    lineSpacing: 6,
    kern: -1.2
)
cursorY += headlineH + (isIPad ? 18 : 22)

// Subtitle
if !cfg.subtitle.isEmpty {
    let subFont = NSFont.systemFont(ofSize: isIPad ? 42 : 38, weight: .medium)
    let subColor = NSColor(srgbRed: 0.30, green: 0.34, blue: 0.41, alpha: 1.0)
    let subH = drawCenteredText(
        cfg.subtitle,
        font: subFont,
        color: subColor,
        topY: cursorY,
        maxWidth: CGFloat(W) - (isIPad ? 220 : 140),
        lineSpacing: 5
    )
    cursorY += subH + (isIPad ? 44 : 46)
}

NSGraphicsContext.restoreGraphicsState()

// 3. Device frame + screenshot
let screenAspect = CGFloat(rawCG.width) / CGFloat(rawCG.height)
let availableHeight = CGFloat(H) - cursorY - (isIPad ? 84 : 64)
let maxScreenW = CGFloat(W) * (isIPad ? 0.78 : (cfg.backdropPath.isEmpty ? 0.80 : 0.77))
let screenH = min(availableHeight - 36, maxScreenW / screenAspect)
let screenW = screenH * screenAspect
let screenX = (CGFloat(W) - screenW) / 2.0
let screenCGY: CGFloat = isIPad ? 104.0 : 92.0 // slight bottom margin so the whole frame and lower backdrop rim sit cleanly inside the card
let screenRect = CGRect(x: screenX, y: screenCGY, width: screenW, height: screenH)

let bezelInset: CGFloat = isIPad ? 28 : 20
let frameRect = screenRect.insetBy(dx: -bezelInset, dy: -bezelInset)
let screenCorner: CGFloat = screenW * (isIPad ? 0.036 : 0.132)
let frameCorner: CGFloat = screenCorner + bezelInset * 0.85

// Drop shadow behind device bezel
ctx.saveGState()
let framePath = CGPath(roundedRect: frameRect, cornerWidth: frameCorner, cornerHeight: frameCorner, transform: nil)
ctx.setShadow(
    offset: CGSize(width: 0, height: -26),
    blur: 64,
    color: NSColor(srgbRed: 0.06, green: 0.10, blue: 0.18, alpha: 0.24).cgColor
)
ctx.addPath(framePath)
ctx.setFillColor(NSColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: 1.0).cgColor)
ctx.fillPath()
ctx.restoreGState()

// Subtle outer metallic rim highlight
ctx.saveGState()
ctx.addPath(framePath)
ctx.setStrokeColor(NSColor(srgbRed: 0.32, green: 0.34, blue: 0.38, alpha: 0.85).cgColor)
ctx.setLineWidth(4)
ctx.strokePath()
ctx.restoreGState()

// Clipped screenshot inside device screen
ctx.saveGState()
let screenPath = CGPath(roundedRect: screenRect, cornerWidth: screenCorner, cornerHeight: screenCorner, transform: nil)
ctx.addPath(screenPath)
ctx.clip()
ctx.draw(rawCG, in: screenRect)
ctx.restoreGState()

// Inner hairline around screen
ctx.saveGState()
ctx.addPath(screenPath)
ctx.setStrokeColor(NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.12).cgColor)
ctx.setLineWidth(2)
ctx.strokePath()
ctx.restoreGState()

guard let finalImage = ctx.makeImage() else {
    fputs("Failed to finalize image\n", stderr)
    exit(1)
}

func saveImage(_ image: CGImage, to path: String, type: CFString, quality: CGFloat? = nil) {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else {
        fputs("Failed to create image destination: \(path)\n", stderr)
        exit(1)
    }
    var props: [CFString: Any] = [:]
    if let quality {
        props[kCGImageDestinationLossyCompressionQuality] = quality
    }
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
        fputs("Failed to write image: \(path)\n", stderr)
        exit(1)
    }
}

if !cfg.outputPNG.isEmpty {
    saveImage(finalImage, to: cfg.outputPNG, type: UTType.png.identifier as CFString)
}
if !cfg.outputJPG.isEmpty {
    saveImage(finalImage, to: cfg.outputJPG, type: UTType.jpeg.identifier as CFString, quality: 0.95)
}
