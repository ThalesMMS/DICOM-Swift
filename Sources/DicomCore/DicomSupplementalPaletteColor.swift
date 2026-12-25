//
//  DicomSupplementalPaletteColor.swift
//  DicomCore
//
//  The Supplemental Palette Color Lookup Table (PS3.3 C.7.6.19, issue #3427): a MONOCHROME2 image
//  whose Pixel Presentation (0008,9205) is COLOR or MIXED carries a palette for the stored values from
//  the palette's first mapped value up; the values below it stay grayscale.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// The Supplemental Palette Color Lookup Table (PS3.3 C.7.6.19, issue #3427): a MONOCHROME2 image whose Pixel
/// Presentation (0008,9205) is COLOR or MIXED carries a palette for the stored values from the palette's first
/// mapped value up; the values below it stay grayscale.
public enum DicomSupplementalPaletteColor {
    /// Whether `dataSet` declares a supplemental palette: one MONOCHROME2 sample per pixel, Pixel Presentation
    /// COLOR or MIXED, and a Red Palette Color Lookup Table Descriptor (0028,1101).
    public static func isDeclared(in dataSet: DicomDataSet) -> Bool {
        let presentation = dataSet.string(for: 0x0008_9205)?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let photometric = dataSet.string(for: .photometricInterpretation)?
            .trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return photometric == "MONOCHROME2" && (dataSet.int(for: .samplesPerPixel) ?? 1) == 1
            && (presentation == "COLOR" || presentation == "MIXED")
            && dataSet.element(for: 0x0028_1101) != nil
    }

    /// Whether frame `frameIndex` of `dataSet` is shown through the supplemental palette (issue #3433): the object
    /// declares one and the frame's own Pixel Presentation, in its frame type functional group (per frame, else
    /// shared; C.8.13.5.1 for MR, the same macro for the other Enhanced objects), is not MONOCHROME. A frame
    /// without one follows the object.
    public static func isDeclared(in dataSet: DicomDataSet, frameIndex: Int) -> Bool {
        guard isDeclared(in: dataSet) else { return false }
        // Pixel Presentation sits in the modality's own frame type sequence, so every sequence of the group is read.
        func presentation(_ groups: DicomDataSet?) -> String? {
            groups?.elements.lazy.compactMap { $0.sequenceItems.first?.dataSet.string(for: 0x0008_9205) }.first
        }
        let perFrame = dataSet.element(for: 0x5200_9230)?.sequenceItems ?? []
        let frame = presentation(perFrame.indices.contains(frameIndex) ? perFrame[frameIndex].dataSet : nil)
            ?? presentation(dataSet.element(for: 0x5200_9229)?.sequenceItems.first?.dataSet)
        return frame?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() != "MONOCHROME"
    }
}

extension DCMDecoder {
    /// The object's supplemental palette, when it declares one and carries its tables.
    public var supplementalPaletteColorLookupTable: DicomPaletteColorLookupTable? {
        synchronized {
            DicomSupplementalPaletteColor.isDeclared(in: dataSet) ? nativeColorMetadata.paletteColorLookupTable : nil
        }
    }

    /// RGB8 display samples of a decoded MONOCHROME2 frame under the supplemental palette: a stored value from the
    /// first mapped value up takes its palette entry (one past the table takes the last entry); a value below it is
    /// the gray of the frame's own window (the Frame VOI LUT functional group's, else the top-level one) over the
    /// rescaled value, or of the whole stored range when the frame declares no window. `gray` replaces that window.
    func supplementalPaletteDisplayRGB8(
        decodedFrame: DicomDecodedFrame, palette: DicomPaletteColorLookupTable,
        gray: (profile: DicomDisplayTransformProfile, selection: DicomDisplaySelection)? = nil
    ) -> Data {
        let metadata = decodedFrame.metadata
        let frameWindow = (metadata.perFrameVOI?.windows.first ?? metadata.sharedFrameVOI?.windows.first)
            .map { WindowSettings(center: $0.center, width: $0.width) }
        let window = (frameWindow ?? metadata.windowSettings).map {
            DicomDisplayWindow(settings: $0, explanation: nil, source: .dicom(index: 0))
        }
        let selection = gray?.selection
        let profile = gray?.profile ?? DicomDisplayTransformProfile(
            rescaleParameters: metadata.rescaleParameters, modalityLUTs: metadata.modalityLUTs,
            windows: window.map { [$0] } ?? []
        )
        let signed = metadata.pixelRepresentation == 1
        let bitsStored = min(max(metadata.bitsStored, 1), 16)
        let minimum = signed ? -(1 << (bitsStored - 1)) : 0
        let range = Double((1 << bitsStored) - 1)
        let firstMapped = palette.redDescriptor.firstMappedValue
        let lastEntry = min(palette.red.count, palette.green.count, palette.blue.count) - 1

        let stored = decodedFrame.storedSampleData()
        let wide: Bool
        if case .gray16 = decodedFrame.pixels { wide = true } else { wide = false }
        let pixelCount = wide ? stored.count / 2 : stored.count
        var output = Data(count: pixelCount * 3)
        stored.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
            output.withUnsafeMutableBytes { (rgb: UnsafeMutableRawBufferPointer) in
                for pixel in 0..<pixelCount {
                    let value: Int
                    if wide {
                        let word = UInt16(input[pixel * 2]) | UInt16(input[pixel * 2 + 1]) << 8
                        value = signed ? Int(Int16(bitPattern: word)) : Int(word)
                    } else {
                        value = signed ? Int(Int8(bitPattern: input[pixel])) : Int(input[pixel])
                    }
                    let base = pixel * 3
                    if value >= firstMapped, lastEntry >= 0 {
                        let entry = min(value - firstMapped, lastEntry)
                        rgb[base] = palette.red[entry]
                        rgb[base + 1] = palette.green[entry]
                        rgb[base + 2] = palette.blue[entry]
                    } else {
                        let gray = profile.displayValue(forStoredPixelValue: Double(value), selection: selection)
                            ?? UInt8(min(max(Double(value - minimum) / range, 0), 1) * 255)
                        rgb[base] = gray
                        rgb[base + 1] = gray
                        rgb[base + 2] = gray
                    }
                }
            }
        }
        return output
    }
}
