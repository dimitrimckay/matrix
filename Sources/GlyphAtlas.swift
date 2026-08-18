//
//  GlyphAtlas.swift
//  3D Matrix Code
//
//  The original shipped a baked, low-resolution texture inside its private
//  `useless.creations` container. This renders the same character set from a
//  system font at build-of-atlas time, so the glyphs stay sharp on Retina
//  displays instead of being resampled from a 2008-era bitmap.
//

import Foundation
import CoreGraphics
import CoreText
import AppKit
import Metal

enum GlyphAtlas {

    static let columns = 10
    static let cell    = 128

    /// Half-width katakana ｦ…ﾝ — drawn mirrored, as they appear in the films.
    static let katakana: [String] = (0xFF66...0xFF9D).compactMap {
        Unicode.Scalar($0).map { String(Character($0)) }
    }

    /// Half-width katakana, then the punctuation the Matrix code is built from.
    /// The mirrored entries are exactly the leading katakana, so anything added
    /// here must go *after* them.
    ///
    /// Digits are deliberately absent. To put them back, append:
    ///     + "0123456789".map { String($0) }
    static let glyphs: [String] = katakana
        + ["=", "*", "+", "-", ":", ".", "\"", "<", ">", "|", "_", "¦", "・", "⺀"]

    /// How many leading entries in `glyphs` are drawn mirrored.
    static var mirroredCount: Int { katakana.count }

    static var rows: Int { (glyphs.count + columns - 1) / columns }

    private static func font(size: CGFloat) -> NSFont {
        return NSFont(name: "HiraginoSans-W4", size: size)
            ?? NSFont(name: "HiraginoSans-W3", size: size)
            ?? NSFont(name: "HiraKakuProN-W3", size: size)
            ?? NSFont(name: "Osaka", size: size)
            ?? NSFont.systemFont(ofSize: size, weight: .medium)
    }

    static func makeTexture(device: MTLDevice, commandQueue: MTLCommandQueue) -> MTLTexture? {
        let cols = columns
        let rws  = rows
        let w = cols * cell
        let h = rws  * cell

        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue |
                         CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(data: nil,
                                  width: w, height: h,
                                  bitsPerComponent: 8,
                                  bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: bitmapInfo) else { return nil }

        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setShouldSmoothFonts(false)         // grayscale AA, not subpixel

        let f = font(size: CGFloat(cell) * 0.74)
        // .font's raw value is "NSFont", which is exactly kCTFontAttributeName,
        // so CoreText reads it directly. There's no AppKit equivalent of the
        // "colour from context" flag, so that key is spelled out — it makes
        // CTLineDraw fill with the white set on the context above.
        let attrs: [NSAttributedString.Key: Any] = [
            .font: f,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]

        for (i, ch) in glyphs.enumerated() {
            let col = i % cols
            let rowFromTop = i / cols
            // CoreGraphics draws with the origin at bottom-left, but the
            // texture's first row of memory is the top of the atlas — so flip
            // the row index when placing each cell.
            let rowFromBottom = rws - 1 - rowFromTop
            let cx = CGFloat(col * cell) + CGFloat(cell) / 2
            let cy = CGFloat(rowFromBottom * cell) + CGFloat(cell) / 2

            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: ch, attributes: attrs))
            let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            if bounds.width <= 0 || bounds.height <= 0 { continue }

            ctx.saveGState()
            if i < mirroredCount {
                ctx.translateBy(x: cx, y: cy)
                ctx.scaleBy(x: -1, y: 1)
                ctx.translateBy(x: -cx, y: -cy)
            }
            ctx.textPosition = CGPoint(x: cx - bounds.midX, y: cy - bounds.midY)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }

        guard let data = ctx.data else { return nil }

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: true)
        desc.usage = [.shaderRead, .renderTarget]
        desc.storageMode = .managed
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }

        tex.replace(region: MTLRegionMake2D(0, 0, w, h),
                    mipmapLevel: 0,
                    withBytes: data,
                    bytesPerRow: w * 4)

        if let cb = commandQueue.makeCommandBuffer(),
           let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex)
            blit.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
        }

        return tex
    }
}
