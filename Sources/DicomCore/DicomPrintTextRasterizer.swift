//
//  DicomPrintTextRasterizer.swift
//  DicomCore
//
//  Defines text rasterization for annotations in DICOM print previews.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import CoreGraphics
import CoreText
import Foundation

public protocol DicomPrintTextRasterizing: Sendable {
    /// Returns an 8-bit coverage mask. Implementations must throw if the whole
    /// string cannot be represented; an empty or blank result is also rejected.
    func rasterize(_ text: String, width: Int, height: Int) throws -> Data
}

public struct DicomCoreTextPrintRasterizer: DicomPrintTextRasterizing {
    public init() {}

    /// Renders single-line `text` as a `width`×`height` 8-bit grey mask, shrinking it to fit down to 25% scale.
    /// Throws `textRasterizationFailed` for empty, multi-line, oversized or unrenderable text (missing glyphs).
    public func rasterize(_ text: String, width: Int, height: Int) throws -> Data {
        let (count, overflow) = width.multipliedReportingOverflow(by: height)
        guard width > 2, height > 2, !overflow, count <= 64 * 1024 * 1024,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !text.contains("\n"), !text.contains("\r") else {
            throw DicomFilmCompositionError.textRasterizationFailed
        }
        let line = CTLineCreateWithAttributedString(Self.attributed(text, height: height))
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let advance = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        guard advance > 0 else { throw DicomFilmCompositionError.textRasterizationFailed }
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            var glyphs = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            guard !glyphs.contains(0) else { throw DicomFilmCompositionError.textRasterizationFailed }
        }
        let scale = min(1, Double(width - 2) / advance)
        guard scale >= Self.minimumScale else { throw DicomFilmCompositionError.textRasterizationFailed }
        var mask = Data(count: count)
        let rendered = mask.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            context.setShouldAntialias(true)
            context.textMatrix = .identity
            context.translateBy(x: 1, y: (Double(height) - Double(ascent + descent) * scale) / 2 + Double(descent) * scale)
            context.scaleBy(x: scale, y: scale)
            context.textPosition = .zero
            CTLineDraw(line, context)
            return true
        }
        guard rendered, mask.contains(where: { $0 != 0 }) else { throw DicomFilmCompositionError.textRasterizationFailed }
        // A bitmap context draws with its origin at the bottom left but stores its
        // first row at the top of the image, so the buffer is already top-down, as
        // film rows are. Reversing it again printed every caption and annotation
        // upside down (issue #3248, seen on an independent Print SCP's film).
        return mask
    }

    private static let minimumScale = 0.25

    private static func attributed(_ text: String, height: Int) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String):
                CTFontCreateWithName("Helvetica" as CFString, Double(height) * 0.6, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ])
    }

    /// Whether `rasterize` can shrink `text` enough for one row of `width`×`height`.
    public func fitsOneRow(_ text: String, width: Int, height: Int) -> Bool {
        let available = Double(width - 2) / Self.minimumScale
        // No character is wider than 1.5 em, so most captions need no measuring.
        if Double(text.unicodeScalars.count) * Double(height) * 0.6 * 1.5 <= available { return true }
        let line = CTLineCreateWithAttributedString(Self.attributed(text, height: height))
        return CTLineGetTypographicBounds(line, nil, nil, nil) <= available
    }

    /// `text` in rows of `width`×`height` at full size, broken between words and inside a word wider than a row; empty
    /// when a row holds nothing. No character but the spaces at the breaks is left out.
    public func rows(of text: String, width: Int, height: Int) -> [String] {
        guard width > 2, height > 2 else { return [] }
        let string = text as NSString
        let typesetter = CTTypesetterCreateWithAttributedString(Self.attributed(text, height: height))
        var rows: [String] = []
        var start = 0
        while start < string.length {
            // One character at least: `rasterize` shrinks it to the row.
            let count = min(max(CTTypesetterSuggestLineBreak(typesetter, start, Double(width - 2)),
                                string.rangeOfComposedCharacterSequence(at: start).length), string.length - start)
            let row = string.substring(with: NSRange(location: start, length: count)).trimmingCharacters(in: .whitespaces)
            if !row.isEmpty { rows.append(row) }
            start += count
        }
        return rows
    }
}
