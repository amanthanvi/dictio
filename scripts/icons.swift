// Draws the app icons: a headword "d" under a marker stroke.
// swift scripts/icons.swift
import AppKit
import CoreText

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
CTFontManagerRegisterFontsForURL(root.appendingPathComponent("ios/Resources/AtkinsonHyperlegibleNext-ExtraBold.ttf") as CFURL, .process, nil)

let marker = CGColor(srgbRed: 1, green: 0.84, blue: 0.04, alpha: 1)
let black = CGColor(gray: 0.04, alpha: 1), white = CGColor(gray: 1, alpha: 1)

/// `scale` shrinks the letter, for Android's masked icons. A nil ground is transparent.
func icon(_ path: String, size: Int, ground: CGColor?, ink: CGColor, stroke: CGColor?, scale: CGFloat = 1) {
    let s = CGFloat(size)
    let alpha: CGImageAlphaInfo = ground == nil ? .premultipliedLast : .noneSkipLast
    let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: alpha.rawValue)!
    if let ground { c.setFillColor(ground); c.fill(CGRect(x: 0, y: 0, width: s, height: s)) }

    let font = CTFontCreateWithName("AtkinsonHyperlegibleNext-ExtraBold" as CFString, s * 0.86 * scale, nil)
    var letter: UniChar = 100, glyph = CGGlyph()
    CTFontGetGlyphsForCharacters(font, &letter, &glyph, 1)
    let box = CTFontCreatePathForGlyph(font, glyph, nil)!.boundingBox
    var move = CGAffineTransform(translationX: (s - box.width) / 2 - box.minX, y: (s - box.height) / 2 - box.minY)
    let d = CTFontCreatePathForGlyph(font, glyph, &move)!

    let xHeight = CTFontGetXHeight(font), base = move.ty
    let band = CGRect(x: 0, y: base - xHeight * 0.1, width: s, height: xHeight * 1.2)
    if let stroke { c.setFillColor(stroke); c.fill(band) }
    c.setFillColor(ink); c.addPath(d); c.fillPath()
    if stroke != nil {
        // Ink under the marker is black on any ground, as in the app.
        c.clip(to: band)
        c.setFillColor(stroke == marker ? black : ink); c.addPath(d); c.fillPath()
    }

    let out = root.appendingPathComponent(path)
    try! FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: out)
}

let ios = "ios/Resources/Assets.xcassets/AppIcon.appiconset/"
icon(ios + "light.png", size: 1024, ground: white, ink: black, stroke: marker)
icon(ios + "dark.png", size: 1024, ground: black, ink: white, stroke: marker)
icon(ios + "tinted.png", size: 1024, ground: CGColor(gray: 0, alpha: 1), ink: white, stroke: CGColor(gray: 0.35, alpha: 1))

// Share sheet actions use only the shape, so the ground is transparent.
icon("ios/DictioAction/Assets.xcassets/ActionIcon.appiconset/icon.png", size: 1024, ground: nil, ink: black, stroke: nil)

let android = "android/app/src/main/res/"
icon(android + "drawable-nodpi/icon_foreground.png", size: 432, ground: nil, ink: black, stroke: marker, scale: 0.62)
icon(android + "drawable-nodpi/icon_mono.png", size: 432, ground: nil, ink: white, stroke: nil, scale: 0.62)
icon("design/play-icon.png", size: 512, ground: white, ink: black, stroke: marker)
