//
//  DicomDicomizedImage+ImageIO.swift
//  DicomCore
//
//  Reads the images of a file ImageIO decodes into dicomized images (issue #3413).
//
//  Ported from DcmSwift's DICOMDicomizedImage+ImageIO (MIT License, Copyright (c) 2019-2026 OPALE).
//

import CoreGraphics
import Foundation
import ImageIO

extension DicomDicomizedImage {
    /// The images of a file ImageIO reads (PNG, TIFF, JPEG, HEIC, BMP, GIF…).
    ///
    /// A JPEG file DICOM holds as it is (``DicomJPEGFrameHeader``) is kept so; anything else is decoded. Grayscale
    /// stays grayscale, 8 or 16 bits; color is converted to sRGB, 8 or 16 bits; a transparent image is laid over
    /// white. A photograph is always reduced to 8 bits, and its JPEG file is kept only when a VL image may hold
    /// it: a color JPEG without chrominance subsampling is YBR_FULL, which C.8.12.1.1.1 does not list, so it is
    /// decoded to RGB and marked as lossy compressed before (issue #3438).
    ///
    /// - Parameters:
    ///   - data: The image file.
    ///   - kind: The IOD of the instances.
    ///   - origin: Where the file comes from, such as its name.
    ///   - pagesAsFrames: Whether consecutive pages of the same size and kind make the frames of one Secondary
    ///     Capture instance rather than one instance each.
    /// - Returns: The images, in page order.
    public static func images(from data: Data, kind: Kind, origin: String = "", pagesAsFrames: Bool = true) throws -> [DicomDicomizedImage] {
        if let header = try? DicomJPEGFrameHeader(data),
           kind == .secondaryCapture || (header.precision == 8 && header.photometricInterpretation != "YBR_FULL") {
            return [DicomDicomizedImage(kind: kind, pixels: .jpeg(data), origin: origin)]
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else {
            throw Failure.unsupportedSamples("not an image ImageIO reads")
        }
        // Lossy formats leave their mark on the samples (PS3.3 C.7.6.1.1.5).
        let type = CGImageSourceGetType(source) as String? ?? ""
        let lossy = ["public.jpeg": "ISO_10918_1", "public.heic": "ISO_23008_2", "public.heif": "ISO_23008_2",
                     "public.jpeg-2000": "ISO_15444_1"][type]
        var groups: [Samples] = []
        for index in 0..<CGImageSourceGetCount(source) {
            guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else {
                throw Failure.unsupportedSamples("page \(index + 1) cannot be decoded")
            }
            let page = try samples(of: image, eightBits: kind == .photograph)
            // No multi-frame Secondary Capture holds 16-bit color, so such pages stay apart.
            if pagesAsFrames, kind == .secondaryCapture, let last = groups.last, last.rows == page.rows,
               last.columns == page.columns, last.samplesPerPixel == page.samplesPerPixel,
               last.bitsAllocated == page.bitsAllocated, !(page.samplesPerPixel == 3 && page.bitsAllocated == 16) {
                groups[groups.count - 1].frames += page.frames
            } else {
                groups.append(page)
            }
        }
        return groups.map { DicomDicomizedImage(kind: kind, pixels: .samples($0), origin: origin, lossyMethod: lossy) }
    }

    /// The samples of a decoded image.
    ///
    /// - Parameter eightBits: Whether 16-bit images are reduced to 8 bits.
    public static func samples(of image: CGImage, eightBits: Bool = false) throws -> Samples {
        let gray = image.colorSpace?.model == .monochrome
        let bits = image.bitsPerComponent > 8 && !eightBits ? 16 : 8
        let rows = image.height, columns = image.width
        // Grayscale is drawn in its own color space, so its samples stay as stored. Color goes to sRGB with an
        // unused fourth sample.
        guard let space = gray ? (image.colorSpace ?? CGColorSpaceCreateDeviceGray()) : CGColorSpace(name: CGColorSpace.sRGB) else {
            throw Failure.unsupportedSamples("no color space")
        }
        let channels = gray ? 1 : 4
        let bytesPerRow = columns * channels * bits / 8
        var info = gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        if bits == 16 { info |= CGBitmapInfo.byteOrder16Little.rawValue }
        var buffer = Data(count: rows * bytesPerRow)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: columns, height: rows, bitsPerComponent: bits,
                                          bytesPerRow: bytesPerRow, space: space, bitmapInfo: info) else { return false }
            let frame = CGRect(x: 0, y: 0, width: columns, height: rows)
            if image.alphaInfo != .none, image.alphaInfo != .noneSkipLast, image.alphaInfo != .noneSkipFirst {
                context.setFillColor(gray ? CGColor(gray: 1, alpha: 1) : CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                context.fill(frame)
            }
            context.interpolationQuality = .none
            context.draw(image, in: frame)
            return true
        }
        guard drawn else { throw Failure.unsupportedSamples("\(bits)-bit \(gray ? "grayscale" : "color") cannot be drawn") }
        if gray {
            return Samples(rows: rows, columns: columns, samplesPerPixel: 1, bitsAllocated: bits, frames: [buffer])
        }
        // R, G, B of each pixel, without the unused fourth sample.
        let sample = bits / 8
        var rgb = Data(capacity: rows * columns * 3 * sample)
        buffer.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for pixel in 0..<(rows * columns) {
                let start = pixel * 4 * sample
                rgb.append(contentsOf: bytes[start..<start + 3 * sample])
            }
        }
        return Samples(rows: rows, columns: columns, samplesPerPixel: 3, bitsAllocated: bits, frames: [rgb])
    }
}
