//
//  DicomJXLSwiftBackend.swift
//  DicomCore
//
//  JPEG XL frame backend on the vendored DicomJPEGXL codec (issue #2332). The Modular lossless
//  subset (.110 and the reversible route of .112) is coded by the own reference-exact Modular core:
//  Bits Stored 1...16 in 8- or 16-bit containers, signed samples through a reversible level shift
//  driven by Pixel Representation (never inferred from the codestream), MONOCHROME1/2 and
//  interleaved RGB, and the DICOM ICC Profile carried inside the codestream as a passthrough (no
//  colorimetric application). The irreversible .112 VarDCT route and the .111 JPEG recompression
//  bridge keep the vendored JXLSwift paths. The frame contract itself (descriptor rules, padding
//  byte, routing, sample conversion) is DicomJPEGXLCodec's; this adapter adds the capability
//  check, cancellation, the ICC Profile, VarDCT encoding and the JPEG decode of a rebuilt JPEG.
//
//  Thales Matheus Mendonça Santos — July 2026
//

import DicomJPEGXL
import DicomJPEGXLCodec
import Foundation

extension DicomCodecBackendIdentifier {
    static let jxlSwift: Self = "jxlswift"
}

struct DicomJXLSwiftBackend: DicomFrameCodecBackend {
    static let version = "1.4.0-vendored"
    static let maximumVarDCTDimension = 8_192
    /// Decoded samples per frame (1 GiB of 16-bit containers), the limit of the shared frame contract.
    static let maximumDecodedSamples = DicomJPEGXLFrameCodec.maximumDecodedSamples
    static let rasterTransferSyntaxes: Set<String> = [
        DicomTransferSyntax.jpegXLLossless.rawValue,
        DicomTransferSyntax.jpegXL.rawValue
    ]
    static let allTransferSyntaxes = rasterTransferSyntaxes.union([
        DicomTransferSyntax.jpegXLJPEGRecompression.rawValue
    ])

    let capabilities = DicomFrameCodecCapabilities(
        identifier: .jxlSwift,
        families: [.jpegXL],
        transferSyntaxUIDs: allTransferSyntaxes,
        encodeTransferSyntaxUIDs: rasterTransferSyntaxes,
        operations: [.decode, .encode],
        supportedGrayscaleBitDepths: 1...16,
        // RGB above 8 bits is decoded to 16-bit RGB (issue #3398); `validateEncoding`
        // keeps every colour encode at 8 bits.
        supportedColorBitDepths: 8...16,
        maximumComponents: 3,
        supportsSignedSamples: true,
        executionClass: .cpu,
        source: .packageLinked,
        version: version
    )

    // MARK: - Decode

    /// Decodes one JPEG XL frame with the own codec through the shared frame contract of `DicomJPEGXLFrameCodec`;
    /// a JPEG recompression frame (.111, or .112 with reconstruction data) decodes through the rebuilt JPEG.
    /// Refuses unsupported shapes and frames above the 512 MiB limit.
    func decode(_ request: DicomFrameDecodeRequest) async throws -> DicomCodecDecodedFrame {
        try Task.checkCancellation()
        if let reason = capabilities.unsupportedReason(for: request) {
            throw DicomJXLSwiftBackendError.unsupportedShape(
                transferSyntaxUID: request.descriptor.transferSyntaxUID,
                reason: reason
            )
        }
        let descriptor = request.descriptor
        let decoded = try Self.frameContract(descriptor.transferSyntaxUID) {
            try DicomJPEGXLFrameCodec.decode(request.frameData, descriptor: Self.frameDescriptor(descriptor))
        }
        try Task.checkCancellation()
        switch decoded {
        case .pixels(let pixels):
            return DicomCodecDecodedFrame(
                buffer: .owned(pixels),
                width: descriptor.columns,
                height: descriptor.rows,
                bitsPerSample: descriptor.bitsStored,
                componentCount: descriptor.samplesPerPixel
            )
        case .jpeg(let jpeg):
            return try decodeReconstructedJPEG(jpeg, descriptor: descriptor)
        }
    }

    /// Facts about a JPEG XL frame that validators and reports use.
    struct ModularInspection: Equatable, Sendable {
        let width: Int
        let height: Int
        let bitsPerSample: Int
        let colourChannels: Int
        let extraChannels: Int
        let isModular: Bool
        let hasEmbeddedICCProfile: Bool
        let embeddedICCProfileByteCount: Int
    }

    /// Inspects a JPEG XL frame (headers only for VarDCT; full decode of
    /// the header layer for Modular) without producing pixels.
    static func inspectFrame(_ data: Data) throws -> ModularInspection {
        let decoder = JXLDecoder()
        let (input, inspection) = try DicomJPEGXLFrameCodec.decodingInput(data) { candidate in
            try decoder.inspect(candidate)
        }
        guard let metadata = inspection.metadata else {
            throw DicomJXLSwiftBackendError.metadataMismatch(
                transferSyntaxUID: "", reason: "the JPEG XL image metadata could not be parsed"
            )
        }
        let structure = decoder.inspectFrameStructure(input)
        var colour = metadata.colorEncoding.colorSpace == .grayscale ? 1 : 3
        var iccBytes = 0
        if metadata.colorEncoding.useICC, structure.encoding == .modular,
           let frame = try? decoder.decodeModularFrame(input) {
            colour = frame.colourChannels
            iccBytes = frame.iccProfile?.count ?? 0
        }
        return ModularInspection(
            width: Int(inspection.xsize),
            height: Int(inspection.ysize),
            bitsPerSample: Int(metadata.bitDepth.bitsPerSample),
            colourChannels: colour,
            extraChannels: metadata.extraChannels.count,
            isModular: structure.encoding == .modular,
            hasEmbeddedICCProfile: metadata.colorEncoding.useICC,
            embeddedICCProfileByteCount: iccBytes
        )
    }

    // MARK: - Encode

    func encode(_ request: DicomFrameEncodeRequest) async throws -> Data {
        try Task.checkCancellation()
        if let reason = capabilities.unsupportedReason(for: request.descriptor, operation: .encode) {
            throw DicomJXLSwiftBackendError.unsupportedShape(
                transferSyntaxUID: request.targetTransferSyntaxUID,
                reason: reason
            )
        }
        let route = try Self.validateEncoding(
            descriptor: request.descriptor,
            targetTransferSyntaxUID: request.targetTransferSyntaxUID,
            intent: request.intent
        )
        switch route {
        case .modularLossless(let effort):
            if let icc = request.iccProfile {
                try Self.validateICCProfile(icc, samplesPerPixel: request.descriptor.samplesPerPixel,
                                            transferSyntaxUID: request.targetTransferSyntaxUID)
            }
            try Self.checkFrameShape(request)
            let codestream = try Self.frameContract(request.targetTransferSyntaxUID) {
                try DicomJPEGXLFrameCodec.encodeModular(
                    request.frame.buffer.data,
                    descriptor: Self.frameDescriptor(request.descriptor),
                    iccProfile: request.iccProfile,
                    effort: effort
                )
            }
            try Task.checkCancellation()
            return codestream
        case .varDCT(let options):
            guard request.iccProfile == nil else {
                throw DicomJXLSwiftBackendError.unsupportedShape(
                    transferSyntaxUID: request.targetTransferSyntaxUID,
                    reason: "the irreversible route does not carry an ICC profile"
                )
            }
            let sourceImage = try Self.image(from: request)
            let image = sourceImage.pixelType == .int16 ? sourceImage.levelShiftedToUnsigned16() : sourceImage
            let encoded = try VarDCTBitstreamWriter.encode(frame: image, distance: options.distance,
                gaborish: options.gaborish, adaptiveQF: options.adaptiveQF, bitsPerSample: request.descriptor.bitsStored,
                effort: options.effort.rawValue)
            try Task.checkCancellation()
            return encoded
        }
    }

    enum EncodeRoute: Equatable {
        case modularLossless(effort: Int)
        case varDCT(EncodingOptions)

        static func == (lhs: EncodeRoute, rhs: EncodeRoute) -> Bool {
            switch (lhs, rhs) {
            case (.modularLossless(let a), .modularLossless(let b)): return a == b
            case (.varDCT(let a), .varDCT(let b)):
                return a.distance == b.distance && a.gaborish == b.gaborish && a.adaptiveQF == b.adaptiveQF
                    && a.effort == b.effort
            default: return false
            }
        }
    }

    /// The Modular encoder's effort scale (libjxl 1...9).
    static let modularEffortRange = 1...9

    /// `DicomEncodingIntent.jpegXL(options:)` → route, with the PS3.5
    /// shape rules of `validateDescriptor` already applied.
    private static func route(
        for options: DicomJPEGXLEncodingOptions,
        descriptor: DicomCompressedFrameDescriptor,
        targetTransferSyntaxUID: String
    ) throws -> EncodeRoute {
        guard options.distance.isFinite, options.distance >= 0,
              options.distance <= DicomJPEGXLEncodingOptions.maximumDistance else {
            throw DicomJXLSwiftBackendError.invalidEncodingIntent(
                transferSyntaxUID: targetTransferSyntaxUID,
                reason: "the JPEG XL distance must be finite and within 0...\(DicomJPEGXLEncodingOptions.maximumDistance); got \(options.distance)"
            )
        }
        guard modularEffortRange.contains(options.effort) else {
            throw DicomJXLSwiftBackendError.invalidEncodingIntent(
                transferSyntaxUID: targetTransferSyntaxUID,
                reason: "the JPEG XL effort must be within 1...9; got \(options.effort)"
            )
        }
        if options.distance == 0 {
            return .modularLossless(effort: options.effort)
        }
        guard targetTransferSyntaxUID == DicomTransferSyntax.jpegXL.rawValue else {
            throw DicomJXLSwiftBackendError.invalidEncodingIntent(
                transferSyntaxUID: targetTransferSyntaxUID,
                reason: "a non-zero distance is irreversible; JPEG XL Lossless (.110) requires distance 0"
            )
        }
        try validateVarDCTShape(descriptor, targetTransferSyntaxUID: targetTransferSyntaxUID)
        return .varDCT(EncodingOptions(
            mode: .distance(Float(options.distance)),
            effort: EncodingEffort(rawValue: options.effort) ?? .squirrel,
            containerWrap: false,
            gaborish: options.gaborish,
            adaptiveQF: options.adaptiveQuantization
        ))
    }

    /// Dimension and memory limits of the VarDCT route.
    private static func validateVarDCTShape(
        _ descriptor: DicomCompressedFrameDescriptor, targetTransferSyntaxUID: String
    ) throws {
        guard descriptor.rows <= maximumVarDCTDimension, descriptor.columns <= maximumVarDCTDimension else {
            throw DicomJXLSwiftBackendError.unsupportedShape(
                transferSyntaxUID: targetTransferSyntaxUID,
                reason: "irreversible VarDCT encoding is limited to \(maximumVarDCTDimension) pixels per dimension"
            )
        }
        let samples = descriptor.rows.multipliedReportingOverflow(by: descriptor.columns)
        let total = samples.partialValue.multipliedReportingOverflow(by: descriptor.samplesPerPixel)
        guard !samples.overflow, !total.overflow, total.partialValue <= maximumDecodedSamples else {
            throw DicomJXLSwiftBackendError.unsupportedShape(
                transferSyntaxUID: targetTransferSyntaxUID,
                reason: "irreversible VarDCT encoding is limited to \(maximumDecodedSamples) samples per frame"
            )
        }
        guard descriptor.bitsStored == descriptor.bitsAllocated || (descriptor.bitsStored == 12 && descriptor.bitsAllocated == 16),
              descriptor.bitsAllocated == 8 || descriptor.bitsAllocated == 16,
              descriptor.pixelRepresentation == 0 || descriptor.bitsAllocated == 16,
              descriptor.samplesPerPixel == 1 || descriptor.bitsAllocated == 8 else {
            throw DicomJXLSwiftBackendError.unsupportedShape(
                transferSyntaxUID: targetTransferSyntaxUID,
                reason: "the irreversible VarDCT route accepts 8/12/16-bit grayscale and RGB8 only"
            )
        }
    }

    static func validateEncoding(
        descriptor: DicomCompressedFrameDescriptor,
        targetTransferSyntaxUID: String,
        intent: DicomEncodingIntent
    ) throws -> EncodeRoute {
        guard targetTransferSyntaxUID == descriptor.transferSyntaxUID else {
            throw DicomJXLSwiftBackendError.metadataMismatch(
                transferSyntaxUID: targetTransferSyntaxUID,
                reason: "the request descriptor names transfer syntax \(descriptor.transferSyntaxUID)"
            )
        }
        try frameContract(targetTransferSyntaxUID) {
            try DicomJPEGXLFrameCodec.validateEncodable(frameDescriptor(descriptor))
        }
        switch (targetTransferSyntaxUID, intent) {
        case (DicomTransferSyntax.jpegXLLossless.rawValue, .reversible),
             (DicomTransferSyntax.jpegXL.rawValue, .reversible):
            return .modularLossless(effort: DicomJPEGXLFrameCodec.losslessEffort)
        case (DicomTransferSyntax.jpegXLLossless.rawValue, .jpegXL(let options)),
             (DicomTransferSyntax.jpegXL.rawValue, .jpegXL(let options)):
            return try route(for: options, descriptor: descriptor, targetTransferSyntaxUID: targetTransferSyntaxUID)
        case (DicomTransferSyntax.jpegXL.rawValue, .irreversible(let quality))
            where quality > 0 && quality < 1 && quality.isFinite:
            try validateVarDCTShape(descriptor, targetTransferSyntaxUID: targetTransferSyntaxUID)
            return .varDCT(EncodingOptions(mode: .lossy(quality: Float(quality * 100)), containerWrap: false))
        case (DicomTransferSyntax.jpegXL.rawValue, .irreversible(let quality)):
            throw DicomJXLSwiftBackendError.invalidEncodingIntent(
                transferSyntaxUID: targetTransferSyntaxUID,
                reason: "irreversible quality must be finite and strictly between zero and one; got \(quality)"
            )
        case (DicomTransferSyntax.jpegXLLossless.rawValue, _):
            throw DicomJXLSwiftBackendError.invalidEncodingIntent(
                transferSyntaxUID: targetTransferSyntaxUID,
                reason: "the lossless-only syntax requires reversible intent"
            )
        default:
            throw DicomJXLSwiftBackendError.invalidEncodingIntent(
                transferSyntaxUID: targetTransferSyntaxUID,
                reason: "the raster adapter supports only JPEG XL Lossless and JPEG XL"
            )
        }
    }

    // MARK: - JPEG recompression bridge

    func recompressJPEG(_ jpegData: Data) async throws -> Data {
        try Task.checkCancellation()
        do {
            let encoded = try await JXLEncoder().encodeLosslessJPEG(jpegData)
            try Task.checkCancellation()
            return encoded.data
        } catch {
            throw DicomJXLSwiftBackendError.jpegRecompressionFailed(
                reason: (error as? LocalizedError)?.errorDescription ?? "\(error)"
            )
        }
    }

    func reconstructJPEG(_ jxlData: Data) async throws -> Data {
        try Task.checkCancellation()
        do {
            let decoded = try DicomJPEGXLFrameCodec.reconstructJPEG(jxlData)
            try Task.checkCancellation()
            return decoded
        } catch let failure as DicomJPEGXLFrameCodec.Failure {
            throw DicomJXLSwiftBackendError.jpegRecompressionFailed(reason: failure.backendReason)
        } catch {
            throw DicomJXLSwiftBackendError.jpegRecompressionFailed(
                reason: (error as? LocalizedError)?.errorDescription ?? "\(error)"
            )
        }
    }

    /// Decodes the JPEG a recompressed frame rebuilt through the same own JPEG backend as a `.50`/`.51` object, so
    /// `.111` and its source agree pixel for pixel.
    private func decodeReconstructedJPEG(
        _ jpeg: Data, descriptor: DicomCompressedFrameDescriptor
    ) throws -> DicomCodecDecodedFrame {
        let process = Self.jpegProcess(of: jpeg)
        guard let syntax = Self.jpegTransferSyntax(forProcess: process) else {
            throw DicomJXLSwiftBackendError.jpegRecompressionFailed(
                reason: "the reconstructed JPEG uses process 0x\(String(process, radix: 16)); only SOF0/SOF1/SOF2 decode")
        }
        let jpegDescriptor = DicomCompressedFrameDescriptor(
            transferSyntaxUID: syntax.rawValue, rows: descriptor.rows, columns: descriptor.columns,
            bitsAllocated: 8, bitsStored: 8, highBit: 7, pixelRepresentation: 0,
            samplesPerPixel: descriptor.samplesPerPixel,
            photometricInterpretation: descriptor.photometricInterpretation,
            planarConfiguration: descriptor.planarConfiguration)
        do {
            return try DicomJPEGSwiftBackend.decodeSynchronously(jpeg, descriptor: jpegDescriptor)
        } catch {
            throw DicomJXLSwiftBackendError.jpegRecompressionFailed(
                reason: "the reconstructed JPEG frame could not be decoded: \((error as? LocalizedError)?.errorDescription ?? "\(error)")"
            )
        }
    }

    /// The transfer syntax a reconstructed JPEG frame is decoded under, by its SOFn marker byte: a progressive
    /// frame (SOF2) under Full Progression, not under a sequential syntax (issue #3438). Nil for a process the
    /// reconstruction does not produce.
    static func jpegTransferSyntax(forProcess process: UInt8) -> DicomTransferSyntax? {
        switch process {
        case 0xC0: return .jpegBaseline
        case 0xC1: return .jpegExtended
        case 0xC2: return .jpegFullProgression
        default: return nil
        }
    }

    /// The SOFn marker byte of a JPEG interchange stream (0 when absent).
    static func jpegProcess(of jpeg: Data) -> UInt8 {
        DicomJPEGXLFrameCodec.jpegFrameHeaderIndex(in: jpeg).map { jpeg[$0 + 1] } ?? 0
    }

    // MARK: - Frame contract (shared with DicomJPEGXLCodec)

    /// The PS3.5 Table 8.2.15-1 rules of the shared frame contract.
    static func validateDescriptor(_ descriptor: DicomCompressedFrameDescriptor) throws {
        try frameContract(descriptor.transferSyntaxUID) {
            try DicomJPEGXLFrameCodec.validate(frameDescriptor(descriptor))
        }
    }

    private static func frameDescriptor(
        _ descriptor: DicomCompressedFrameDescriptor
    ) -> DicomJPEGXLFrameCodec.FrameDescriptor {
        DicomJPEGXLFrameCodec.FrameDescriptor(
            transferSyntaxUID: descriptor.transferSyntaxUID, rows: descriptor.rows, columns: descriptor.columns,
            bitsAllocated: descriptor.bitsAllocated, bitsStored: descriptor.bitsStored, highBit: descriptor.highBit,
            pixelRepresentation: descriptor.pixelRepresentation, samplesPerPixel: descriptor.samplesPerPixel,
            photometricInterpretation: descriptor.photometricInterpretation,
            planarConfiguration: descriptor.planarConfiguration)
    }

    /// Runs a step of the shared frame contract and reports its failure under this backend's error cases: a
    /// rebuilt-JPEG failure as `jpegRecompressionFailed`, a codec failure as `unsupportedShape`, and a contract
    /// failure as `metadataMismatch` or `unsupportedShape` by its kind.
    private static func frameContract<Value>(_ transferSyntaxUID: String, _ body: () throws -> Value) throws -> Value {
        do {
            return try body()
        } catch let failure as DicomJPEGXLFrameCodec.Failure {
            switch failure.origin {
            case .jpegReconstruction:
                throw DicomJXLSwiftBackendError.jpegRecompressionFailed(reason: failure.backendReason)
            case .frameContract where failure.kind == .mismatch:
                throw DicomJXLSwiftBackendError.metadataMismatch(transferSyntaxUID: transferSyntaxUID, reason: failure.backendReason)
            case .frameContract, .codestream:
                throw DicomJXLSwiftBackendError.unsupportedShape(transferSyntaxUID: transferSyntaxUID, reason: failure.backendReason)
            }
        }
    }

    /// An embedded profile decides the codestream's channel count (ISO/IEC
    /// 18181-1 C.3.4: a GRAY profile means one colour channel), so its
    /// colour space must agree with Samples per Pixel.
    static func validateICCProfile(_ icc: Data, samplesPerPixel: Int, transferSyntaxUID: String) throws {
        guard icc.count >= 128 else {
            throw DicomJXLSwiftBackendError.unsupportedShape(
                transferSyntaxUID: transferSyntaxUID,
                reason: "ICC Profile (0028,2000) is shorter than the 128-byte ICC header"
            )
        }
        let space = String(decoding: icc[(icc.startIndex + 16)..<(icc.startIndex + 20)], as: UTF8.self)
        switch (space, samplesPerPixel) {
        case ("GRAY", 1), ("RGB ", 3):
            return
        default:
            throw DicomJXLSwiftBackendError.unsupportedShape(
                transferSyntaxUID: transferSyntaxUID,
                reason: "ICC Profile colour space '\(space)' does not match Samples per Pixel \(samplesPerPixel) (GRAY expects 1, RGB expects 3)"
            )
        }
    }

    // MARK: - Sample packing

    /// The input frame of an encode request must have the descriptor's shape.
    private static func checkFrameShape(_ request: DicomFrameEncodeRequest) throws {
        let descriptor = request.descriptor
        let frame = request.frame
        guard frame.width == descriptor.columns,
              frame.height == descriptor.rows,
              frame.bitsPerSample == descriptor.bitsStored,
              frame.componentCount == descriptor.samplesPerPixel else {
            throw DicomJXLSwiftBackendError.metadataMismatch(
                transferSyntaxUID: request.targetTransferSyntaxUID,
                reason: "the input frame shape does not match the DICOM descriptor"
            )
        }
    }

    /// Unpacks the stored-pixel container into integer planes coded as unsigned `bitsStored`-bit samples (signed
    /// samples are level-shifted by `2^(bitsStored - 1)`, which the decoder reverses from Pixel Representation alone).
    private static func planes(from request: DicomFrameEncodeRequest) throws -> [[Int32]] {
        try checkFrameShape(request)
        return try frameContract(request.targetTransferSyntaxUID) {
            try DicomJPEGXLFrameCodec.planes(from: request.frame.buffer.data, descriptor: frameDescriptor(request.descriptor))
        }
    }

    // MARK: - VarDCT legacy paths

    private static func image(from request: DicomFrameEncodeRequest) throws -> ImageFrame {
        let descriptor = request.descriptor
        let frame = request.frame
        try checkFrameShape(request)
        let expectedBytes = try frameContract(descriptor.transferSyntaxUID) {
            try DicomJPEGXLFrameCodec.checkedByteCount(frameDescriptor(descriptor))
        }
        guard frame.buffer.data.count == expectedBytes else {
            throw DicomJXLSwiftBackendError.metadataMismatch(
                transferSyntaxUID: request.targetTransferSyntaxUID,
                reason: "the input frame contains \(frame.buffer.data.count) bytes, expected \(expectedBytes)"
            )
        }
        if descriptor.bitsStored == 12 {
            let samples = try planes(from: request)[0]
            var image = ImageFrame(width: descriptor.columns, height: descriptor.rows, channels: 1,
                                   pixelType: .uint16, colorSpace: .grayscale)
            for (index, value) in samples.enumerated() {
                image.data[index * 2] = UInt8(truncatingIfNeeded: value)
                image.data[index * 2 + 1] = UInt8(truncatingIfNeeded: value >> 8)
            }
            return image
        }
        let pixelType: PixelType
        if descriptor.bitsAllocated == 8 {
            pixelType = .uint8
        } else if descriptor.pixelRepresentation == 1 {
            pixelType = .int16
        } else {
            pixelType = .uint16
        }
        var image = ImageFrame(
            width: descriptor.columns,
            height: descriptor.rows,
            channels: descriptor.samplesPerPixel,
            pixelType: pixelType,
            colorSpace: descriptor.samplesPerPixel == 1 ? .grayscale : .sRGB
        )
        image.data = Array(frame.buffer.data)
        return image
    }
}
