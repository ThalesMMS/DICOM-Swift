//
//  DCMDecoder+StorableFrameCount.swift
//  DicomCore
//
//  Limits a declared Number of Frames to the frames the Pixel Data can hold.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

extension DCMDecoder {
    /// The most frames taken from the header alone.
    private static let maximumFramesWithoutPixelData = 100_000

    /// Number of Frames, or the most frames the Pixel Data can hold when it declares more; at least 1.
    var storableFrameCount: Int {
        synchronized { max(1, storableFrameCountUnsafe(declared: max(1, nImages))) }
    }

    /// `declared`, or the most frames the Pixel Data of this file can hold when that is less; 0 when not even one
    /// fits.
    ///
    /// Number of Frames can say anything: whatever takes memory or time per frame starts from this count, or a small
    /// file that declares billions of frames ends the process (issue #3734). It is an upper limit, not a check that
    /// the frames can be read.
    ///
    /// A file without Pixel Data, such as one that names a Pixel Data Provider URL, gives no measure of its frames: the
    /// declared count stands, up to `maximumFramesWithoutPixelData`.
    func storableFrameCountUnsafe(declared: Int) -> Int {
        guard offset > 0 else { return min(declared, Self.maximumFramesWithoutPixelData) }
        guard compressedImage else {
            guard let frame = makePixelDataDescriptorUnsafe(numberOfFrames: 1) else { return 0 }
            return min(declared, (dicomData.count - frame.pixelDataOffset) * 8 / frame.bitsPerFrame)
        }
        // An offset table with an entry per frame answers without a walk over the fragments of a large object.
        guard offsetTableEntryCountUnsafe() < declared else { return declared }
        guard let fragments = makeEncapsulatedPixelDataDescriptorUnsafe()?.fragments else { return 0 }
        if DicomJ2KPart2Profile.isPart2(transferSyntaxUID)
            || DicomTransferSyntax(uid: transferSyntaxUID)?.isVideoTransferSyntax == true {
            // A fragment holds several frames there, each in more than one byte of it.
            return min(declared, fragments.reduce(0) { $0 + $1.length })
        }
        return min(declared, fragments.count)
    }

    /// Entries of the longer of the Basic and Extended Offset Tables, as far as the file holds them.
    private func offsetTableEntryCountUnsafe() -> Int {
        var entries = 0
        if let table = tagMetadataCache[DicomTag.extendedOffsetTable.rawValue],
           table.offset >= 0, table.elementLength >= 0, table.elementLength <= dicomData.count - table.offset {
            entries = table.elementLength / 8
        }
        if let tag = try? DicomEncapsulatedPixelDataParser.readTag(dicomData, at: offset),
           tag == DicomEncapsulatedPixelDataParser.itemTag,
           let length = try? DicomEncapsulatedPixelDataParser.readUInt32(dicomData, at: offset + 4),
           Int(length) <= dicomData.count - offset - DicomEncapsulatedPixelDataParser.itemHeaderLength {
            entries = max(entries, Int(length) / 4)
        }
        return entries
    }
}
