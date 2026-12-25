//
//  DCMDecoder+LossyCodestream.swift
//  DicomCore
//
//  Tells whether the compressed Pixel Data of an object lost precision, by its codestreams.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomCodecs
import DicomJPEGXL
import Foundation

extension DCMDecoder {
    /// The general JPEG 2000, HTJ2K and JPEG XL syntaxes also hold reversible codestreams, so for them each frame is
    /// inspected; one that cannot be inspected counts as lossy. Reads headers only.
    var hasLossyCodestream: Bool {
        guard let syntax = DicomTransferSyntax(uid: transferSyntaxUID), syntax.isLossy else { return false }
        guard syntax.registryEntry.allowsReversibleEncoding else { return true }
        if DicomJ2KPart2Profile.isPart2(syntax.rawValue) {
            // Each fragment is a component collection, which holds several frames.
            guard let fragments = encapsulatedPixelDataDescriptor?.fragments, !fragments.isEmpty else { return true }
            let data = dicomDataSnapshot()
            return fragments.contains { !Self.isReversibleJ2K(data.subdata(in: $0.valueRange)) }
        }
        guard let reader = try? makeEncapsulatedPixelFrameReader() else { return true }
        return (0..<reader.frameCount).contains { index in
            guard let frame = try? reader.frameData(at: index) else { return true }
            return syntax == .jpegXL ? JXLDecoder().requiresGeneralDecode(frame) : !Self.isReversibleJ2K(frame)
        }
    }

    private static func isReversibleJ2K(_ codestream: Data) -> Bool {
        guard let inspection = try? DicomJ2KCodestreamInspector.inspect(codestream), inspection.isLosslessCoding else {
            return false
        }
        guard let annexJ = inspection.annexJ else { return true }
        return annexJ.reversibleCollections == annexJ.arrayBasedCollections + annexJ.waveletBasedCollections
    }
}
