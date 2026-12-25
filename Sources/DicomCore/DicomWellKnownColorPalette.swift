//
//  DicomWellKnownColorPalette.swift
//  DicomCore
//
//  The well-known color palettes of PS3.6 annex B, by their SOP Instance UID (issue #3403): an
//  object that names one in Palette Color Lookup Table UID (0028,1199) without carrying the tables
//  is shown through it.
//
//  Ported from DcmSwift (Sources/DcmSwift/Imaging/DICOMColorPalette.swift), MIT License,
//  Copyright (c) 2019-2026 OPALE, https://www.opale.fr
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// The well-known color palettes of PS3.6 annex B (issue #3403).
public enum DicomWellKnownColorPalette: String, CaseIterable, Sendable {
    case hotIron = "1.2.840.10008.1.5.1"
    case pet = "1.2.840.10008.1.5.2"
    case hotMetalBlue = "1.2.840.10008.1.5.3"
    case pet20Step = "1.2.840.10008.1.5.4"
    case spring = "1.2.840.10008.1.5.5"
    case summer = "1.2.840.10008.1.5.6"
    case fall = "1.2.840.10008.1.5.7"
    case winter = "1.2.840.10008.1.5.8"

    /// Its SOP Instance UID (PS3.6 table B.1-1).
    public var uid: String { rawValue }

    /// Its Content Label (0070,0080), as PS3.6 gives it.
    public var contentLabel: String {
        switch self {
        case .hotIron: "HOT_IRON"
        case .pet: "PET"
        case .hotMetalBlue: "HOT_METAL_BLUE"
        case .pet20Step: "PET_20_STEP"
        case .spring: "SPRING"
        case .summer: "SUMMER"
        case .fall: "FALL"
        case .winter: "WINTER"
        }
    }

    /// Its name in PS3.6.
    public var name: String {
        switch self {
        case .hotIron: "Hot Iron"
        case .pet: "PET"
        case .hotMetalBlue: "Hot Metal Blue"
        case .pet20Step: "PET 20 Step"
        case .spring: "Spring"
        case .summer: "Summer"
        case .fall: "Fall"
        case .winter: "Winter"
        }
    }

    /// The well-known palette of a SOP Instance UID, padding ignored; nil for another UID.
    public init?(uid: String) {
        self.init(rawValue: uid.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0"))))
    }

    /// Its Red, Green and Blue tables: 256 entries of 8 bits, the first mapped to 0.
    public var lookupTable: DicomPaletteColorLookupTable {
        let channels: [[UInt8]]
        switch self {
        case .hotIron: channels = Self.hotIronTable
        case .pet: channels = Self.petTable
        case .hotMetalBlue: channels = Self.hotMetalBlueTable
        case .pet20Step: channels = Self.pet20StepTable
        case .spring: channels = Self.expand(Self.springSegments)
        case .summer: channels = Self.expand(Self.summerSegments)
        case .fall: channels = Self.expand(Self.fallSegments)
        case .winter: channels = Self.expand(Self.winterSegments)
        }
        let descriptor = DicomLUTDescriptor(storedEntryCount: 256, firstMappedValue: 0, bitsPerEntry: 8)!
        return DicomPaletteColorLookupTable(
            redDescriptor: descriptor, greenDescriptor: descriptor, blueDescriptor: descriptor,
            red: channels[0], green: channels[1], blue: channels[2]
        )
    }

    /// The segmented tables of PS3.6 expand to 256 entries; the tests check it.
    private static func expand(_ segments: [[UInt16]]) -> [[UInt8]] {
        segments.map { words in
            ((try? DicomSegmentedPaletteExpander.expand(words: words, entryCount: 256)) ?? [UInt16](repeating: 0, count: 256))
                .map { UInt8(clamping: $0) }
        }
    }
}

extension DCMDecoder {
    /// The well-known palette the object names in Palette Color Lookup Table UID (0028,1199), for an object that
    /// carries no tables of its own (issue #3403).
    static func wellKnownPaletteColorLookupTable(in dataSet: DicomDataSet) -> DicomPaletteColorLookupTable? {
        dataSet.string(for: 0x0028_1199).flatMap(DicomWellKnownColorPalette.init(uid:))?.lookupTable
    }
}
