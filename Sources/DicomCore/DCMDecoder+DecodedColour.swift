//
//  DCMDecoder+DecodedColour.swift
//  DicomCore
//
//  The Photometric Interpretation of decoded colour samples, which is not always the one the object
//  declares: some decoders convert YCbCr to RGB and the others deliver the components as coded.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomCodecs
import Foundation

extension DCMDecoder {
    /// The Photometric Interpretation that describes the three samples per pixel `DicomDecodedFrameReader` delivers for
    /// this object, always interleaved (Planar Configuration 0); nil for single-sample images (issue #3846).
    ///
    /// * RGB: the DCT and JPEG XL decoders apply the inverse colour transform, and YBR_RCT and YBR_ICT name a transform
    ///   the JPEG 2000 decoder undoes.
    /// * YBR_FULL: RLE, lossless JPEG, native frames and the native frames of a deflated or uncompressed fragment keep
    ///   Y, Cb and Cr as coded, with the chroma of YBR_FULL_422 repeated for each pixel. So does JPEG 2000 whose codestream applies
    ///   no component transform.
    /// * Any other declared value, such as the partial-range ones, is returned as it is: no decoder converts it.
    public func decodedColourPhotometricInterpretation() throws -> String? {
        guard samplesPerPixel == 3 else { return nil }
        let syntax = compressedImage ? DicomTransferSyntax(uid: info(for: .transferSyntaxUID)) : nil
        if let photometric = Self.decodedColour(declared: photometricInterpretation, encapsulatedSyntax: syntax) {
            return photometric
        }
        return try codestreamsApplyColourTransform() ? "RGB" : "YBR_FULL"
    }

    /// The rules above for a declared value, with the syntax of encapsulated Pixel Data or nil for native; nil when the
    /// JPEG 2000 codestream decides between RGB and YBR_FULL.
    static func decodedColour(declared: String, encapsulatedSyntax: DicomTransferSyntax?) -> String? {
        let declared = declared.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let isFullRangeYBR = ["YBR_FULL", "YBR_FULL_422"].contains(declared)
        guard let syntax = encapsulatedSyntax else {
            return isFullRangeYBR ? "YBR_FULL" : declared.isEmpty ? "RGB" : declared
        }
        switch DicomCodecFamily.family(for: syntax) {
        case .jpegXL:
            return "RGB"
        case .jpeg where DicomJPEGSwiftBackend.dctTransferSyntaxes.contains(syntax.rawValue):
            return "RGB"
        case .jpeg2000, .htj2k:
            if isFullRangeYBR { return nil }
        default:
            break
        }
        if isFullRangeYBR { return "YBR_FULL" }
        return ["", "YBR_RCT", "YBR_ICT"].contains(declared) ? "RGB" : declared
    }

    /// Whether the JPEG 2000 codestreams of the object apply the component transform, which every decoder undoes. All
    /// of its frames have to agree, because one Photometric Interpretation describes them.
    private func codestreamsApplyColourTransform() throws -> Bool {
        let reader = try makeEncapsulatedPixelFrameReader()
        var applied: Bool?
        for index in 0..<reader.frameCount {
            let codestream = try DicomJ2KCodestreamInspector.unwrap(reader.frameData(at: index)).codestream
            let inspection = try DicomJ2KCodestreamInspector.inspect(codestream)
            guard applied == nil || applied == inspection.usesMultipleComponentTransform else {
                throw DicomTranscoder.TranscodeError.unsupportedPixelShape(
                    reason: "Some JPEG 2000 frames apply a colour transform and others do not, "
                        + "so no single Photometric Interpretation describes the decoded samples.")
            }
            applied = inspection.usesMultipleComponentTransform
        }
        return applied ?? false
    }
}

extension DicomDecodedFrame {
    /// The frame with RGB samples: 8-bit Y, Cb and Cr samples go through the conversion of
    /// `DCMDecoder.displayRGB8(decodedFrame:)`, and a frame of any other samples is returned as it is (issue #4536).
    /// `encodedFrame` gives the codestream of the frame. It is called only for a JPEG 2000 frame declared YBR_FULL or
    /// YBR_FULL_422, whose codestream says whether its decoder delivered RGB.
    public func convertingYBRToRGB(encodedFrame: @Sendable () async throws -> Data) async throws -> DicomDecodedFrame {
        guard case .rgb8(var samples) = pixels else { return self }
        let syntax = DicomTransferSyntax(uid: metadata.transferSyntaxUID)
        var photometric = DCMDecoder.decodedColour(
            declared: metadata.photometricInterpretation, encapsulatedSyntax: syntax?.isEncapsulated == true ? syntax : nil)
        if photometric == nil {
            let codestream = try DicomJ2KCodestreamInspector.unwrap(await encodedFrame()).codestream
            photometric = try DicomJ2KCodestreamInspector.inspect(codestream).usesMultipleComponentTransform ? "RGB" : "YBR_FULL"
        }
        guard photometric == "YBR_FULL" else { return self }
        for offset in stride(from: 0, to: samples.count - 2, by: 3) {
            (samples[offset], samples[offset + 1], samples[offset + 2]) = DCMDecoder.ybrToRgb(
                y: samples[offset], cb: samples[offset + 1], cr: samples[offset + 2])
        }
        return DicomDecodedFrame(index: index, pixels: .rgb8(interleaved: samples), metadata: metadata, memoryOwner: memoryOwner)
    }
}
