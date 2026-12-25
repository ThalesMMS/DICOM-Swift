//
//  DicomTranscoder+PixelData.swift
//  DicomCore
//
//  Adds Pixel Data preparation and encoding to the DICOM transcoder.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation

extension DicomTranscoder {
    func writeCarryingDataset(decoder: DCMDecoder, destination: DicomTransferSyntax) throws -> Data {
        var dataSet = try Self.dataSet(of: decoder, for: destination)
        if dataSet.contains(.pixelData) { dataSet.set(try DicomPart10PixelDataPreserver.pixelDataElement(from: decoder)) }
        // Native Pixel Data is carried as the file stored it: between Big and
        // Little Endian its samples change byte order, or every value is read
        // with its bytes swapped (3 becomes 768).
        let source = DicomTransferSyntax(uid: decoder.info(for: .transferSyntaxUID)) ?? .explicitVRLittleEndian
        let swapsByteOrder = (source == .explicitVRBigEndian) != (destination == .explicitVRBigEndian)
        if !decoder.compressedImage, swapsByteOrder,
           let width = decoder.pixelDataDescriptor.map({ $0.bitsAllocated / 8 }), width > 1,
           let element = dataSet[DicomTag.pixelData], case .bytes(let bytes) = element.value {
            dataSet.set(DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: element.vr,
                                         value: .bytes(DicomDataSet.swappingByteOrder(of: bytes, width: width))))
        }
        return try write(dataSet, decoder: decoder, transferSyntax: destination)
    }

    func decompressToNative(decoder: DCMDecoder, source: DicomTransferSyntax,
                            destination: DicomTransferSyntax = .explicitVRLittleEndian) throws -> Data {
        let (pixelBytes, samplesPerPixel) = try nativePixelBytes(decoder: decoder, source: source)

        return try writeNativePixelData(pixelBytes, samplesPerPixel: samplesPerPixel, decoder: decoder, destination: destination)
    }

    func decompressToNative(
        decoder: DCMDecoder,
        source: DicomTransferSyntax,
        destination: DicomTransferSyntax = .explicitVRLittleEndian,
        environment: [String: String]
    ) async throws -> Data {
        let frameReader = DicomDecodedFrameReader(decoder: decoder)
        var pixelBytes = Data()
        var samplesPerPixel = 1
        for index in 0..<max(1, frameReader.frameCount) {
            let frame: DicomDecodedFrame
            do {
                frame = try await frameReader.frameExecution(at: index, environment: environment).frame
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw TranscodeError.decodeFailed(
                    sourceUID: source.rawValue,
                    reason: (error as? LocalizedError)?.errorDescription ?? "\(error)"
                )
            }
            if frame.pixels.isColor { samplesPerPixel = 3 }
            pixelBytes.append(try storedBytes(from: frame, decoder: decoder))
        }
        if !pixelBytes.count.isMultiple(of: 2) {
            pixelBytes.append(0x00)
        }

        return try writeNativePixelData(pixelBytes, samplesPerPixel: samplesPerPixel, decoder: decoder, destination: destination)
    }

    private func writeNativePixelData(
        _ pixelBytes: Data,
        samplesPerPixel: Int,
        decoder: DCMDecoder,
        destination: DicomTransferSyntax = .explicitVRLittleEndian
    ) throws -> Data {
        var dataSet = try Self.dataSet(of: decoder, for: destination)
        dataSet.remove(.extendedOffsetTable)
        dataSet.remove(.extendedOffsetTableLengths)
        dataSet.set(DicomDataElement(
            tag: DicomTag.pixelData.rawValue,
            vr: decoder.bitDepth > 8 ? .OW : .OB,
            value: .bytes(pixelBytes)
        ))
        if samplesPerPixel == 3 {
            try Self.applyStoredColourMetadata(to: &dataSet, decoder: decoder)
        }
        Self.applyStoredSampleAlignment(to: &dataSet, decoder: decoder)
        return try write(dataSet, decoder: decoder, transferSyntax: destination)
    }

    /// High Bit (0028,0102) of frames written from `DicomDecodedFrame.storedSampleData()`, which moves the stored bits
    /// of a sample down to bit 0: a reader shifts them again by a High Bit above Bits Stored - 1 (issue #4492). The
    /// samples of 8-bit colour are not moved, nor are the native bytes that a route copies.
    static func applyStoredSampleAlignment(to dataSet: inout DicomDataSet, decoder: DCMDecoder) {
        let bitsAllocated = dataSet.int(for: .bitsAllocated) ?? decoder.bitDepth
        guard let bitsStored = dataSet.int(for: .bitsStored), bitsStored > 0, let highBit = dataSet.int(for: .highBit),
              highBit > bitsStored - 1, highBit < bitsAllocated, decoder.samplesPerPixel == 1 || bitsAllocated > 8 else { return }
        dataSet.set(DicomDataElement(tag: DicomTag.highBit.rawValue, vr: .US, value: .unsignedIntegers([UInt(bitsStored - 1)])))
    }

    /// The Photometric Interpretation of the three-sample bytes `storedFrameBytes` returns, which every route writes
    /// over them (issue #3846): RGB, or YBR_FULL when the source decoder delivers the components as coded. Samples no
    /// typed value describes are refused.
    static func storedColourPhotometric(decoder: DCMDecoder, destination: DicomTransferSyntax? = nil) throws -> String {
        guard decoder.compressedImage else { return keepsNativeYBR(decoder: decoder, destination: destination) ? "YBR_FULL" : "RGB" }
        guard !convertsFragmentColour(decoder: decoder, destination: destination) else { return "RGB" }
        let photometric: String?
        do {
            photometric = try decoder.decodedColourPhotometricInterpretation()
        } catch let error as TranscodeError {
            throw error
        } catch {
            throw TranscodeError.decodeFailed(
                sourceUID: decoder.info(for: .transferSyntaxUID),
                reason: (error as? LocalizedError)?.errorDescription ?? "\(error)"
            )
        }
        guard let photometric, ["RGB", "YBR_FULL"].contains(photometric) else {
            throw TranscodeError.unsupportedPixelShape(
                reason: "The decoded samples of \(decoder.photometricInterpretation) frames have no native Photometric Interpretation.")
        }
        return photometric
    }

    /// Whether the frames of a native YBR_FULL or YBR_FULL_422 source are written as the Y, Cb and Cr that its frame
    /// reader gives, one triplet per pixel (issue #3851). Other native colour goes through the display conversion, and so
    /// does this one for a JPEG or JPEG XL encoder, which takes RGB samples only.
    static func keepsNativeYBR(decoder: DCMDecoder, destination: DicomTransferSyntax?) -> Bool {
        guard !decoder.compressedImage, decoder.samplesPerPixel == 3,
              DCMDecoder.decodedColour(declared: decoder.photometricInterpretation, encapsulatedSyntax: nil) == "YBR_FULL" else {
            return false
        }
        guard let destination, let family = DicomCodecFamily.family(for: destination) else { return true }
        return family != .jpeg && family != .jpegXL
    }

    /// Refuses a native source whose colour no reader interprets, such as YBR_PARTIAL_422: a lossless copy of it could
    /// not be compared with it.
    static func requireDefinedNativeColour(decoder: DCMDecoder) throws {
        guard !decoder.compressedImage else { return }
        do {
            try DicomDecodedFrameReader(decoder: decoder).refuseUndefinedNativeColour()
        } catch {
            throw TranscodeError.unsupportedPixelShape(reason: (error as? LocalizedError)?.errorDescription ?? "\(error)")
        }
    }

    /// Whether the YBR_FULL_422 frames of a deflated or uncompressed fragment go through the display conversion, as
    /// those of a native object do, for a JPEG or JPEG XL encoder, which takes RGB samples only (issue #4536).
    static func convertsFragmentColour(decoder: DCMDecoder, destination: DicomTransferSyntax?) -> Bool {
        guard let destination, let family = DicomCodecFamily.family(for: destination), [.jpeg, .jpegXL].contains(family),
              decoder.samplesPerPixel == 3,
              DicomNativeFrameFragmentCodec.handles(DicomTransferSyntax(uid: decoder.info(for: .transferSyntaxUID))) else {
            return false
        }
        return DicomPhotometricInterpretation(decoder.photometricInterpretation) == .ybrFull422
    }

    /// Declares interleaved three-sample frames with the Photometric Interpretation of their samples.
    static func applyStoredColourMetadata(to dataSet: inout DicomDataSet, decoder: DCMDecoder,
                                          destination: DicomTransferSyntax? = nil) throws {
        dataSet.set(DicomDataElement(tag: DicomTag.photometricInterpretation.rawValue, vr: .CS,
                                     value: .strings([try storedColourPhotometric(decoder: decoder, destination: destination)])))
        dataSet.set(DicomDataElement(tag: DicomTag.planarConfiguration.rawValue, vr: .US, value: .unsignedIntegers([0])))
    }

    /// Refuses a source whose decoded samples are not RGB, for an encoder that takes nothing else. A lossy encoder may
    /// get them converted; the conversion does not give the samples back, so a lossless one may not (issue #3851).
    static func requireRGBSamples(decoder: DCMDecoder, destination: DicomTransferSyntax, intent: DicomEncodingIntent) throws {
        guard decoder.samplesPerPixel == 3 else { return }
        if !intent.isLossy { try requireDefinedNativeColour(decoder: decoder) }
        let photometric = try storedColourPhotometric(decoder: decoder, destination: intent.isLossy ? destination : nil)
        guard photometric == "RGB" else {
            throw TranscodeError.unsupportedPixelShape(
                reason: "\(destination.registryEntry.name) encodes RGB samples; the frames of this source decode to \(photometric).")
        }
    }

    func storedFrameBytes(
        frameReader: DicomDecodedFrameReader,
        decoder: DCMDecoder,
        frameIndex: Int
    ) throws -> Data {
        let frame: DicomDecodedFrame
        do {
            frame = try frameReader.frame(at: frameIndex)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw TranscodeError.decodeFailed(
                sourceUID: decoder.info(for: .transferSyntaxUID),
                reason: (error as? LocalizedError)?.errorDescription ?? "\(error)"
            )
        }
        return try storedBytes(from: frame, decoder: decoder)
    }

    func storedFrameBytes(
        frameReader: DicomDecodedFrameReader,
        decoder: DCMDecoder,
        frameIndex: Int,
        source: DicomTransferSyntax,
        destination: DicomTransferSyntax? = nil,
        environment: [String: String]
    ) async throws -> Data {
        if !decoder.compressedImage, decoder.samplesPerPixel == 3, !Self.keepsNativeYBR(decoder: decoder, destination: destination) {
            do {
                return try decoder.displayRGBPixelBuffer(frame: frameIndex).rgbData
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw TranscodeError.decodeFailed(
                    sourceUID: source.rawValue,
                    reason: (error as? LocalizedError)?.errorDescription ?? "\(error)"
                )
            }
        }
        let frame: DicomDecodedFrame
        do {
            frame = try await frameReader.frameExecution(at: frameIndex, environment: environment).frame
            if Self.convertsFragmentColour(decoder: decoder, destination: destination) {
                return try decoder.displayRGB8(decodedFrame: frame)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw TranscodeError.decodeFailed(
                sourceUID: source.rawValue,
                reason: (error as? LocalizedError)?.errorDescription ?? "\(error)"
            )
        }
        return try storedBytes(from: frame, decoder: decoder)
    }

    func write(
        _ dataSet: DicomDataSet,
        decoder: DCMDecoder,
        transferSyntax: DicomTransferSyntax,
        sopInstanceUID outputSOPInstanceUID: String? = nil
    ) throws -> Data {
        let sopClassUID = decoder.info(for: .sopClassUID)
        let sourceSOPInstanceUID = decoder.info(for: .sopInstanceUID)
        return try DicomDataSetWriter.part10Data(
            from: dataSet,
            options: DicomPart10WriterOptions(
                transferSyntax: transferSyntax,
                mediaStorageSOPClassUID: sopClassUID.isEmpty ? nil : sopClassUID,
                mediaStorageSOPInstanceUID: outputSOPInstanceUID
                    ?? (sourceSOPInstanceUID.isEmpty ? nil : sourceSOPInstanceUID)
            )
        )
    }

    /// Width of the Lossy Image Compression Ratio value the streaming executor reserves and patches.
    static let ratioPlaceholderWidth = 16

    static func applyLossyMetadata(
        to dataSet: inout DicomDataSet,
        destination: DicomTransferSyntax,
        uncompressedByteCount: Int,
        encodedByteCount: Int
    ) {
        applyLossyMetadata(to: &dataSet, destination: destination, uncompressedByteCount: uncompressedByteCount,
                           encodedByteCount: encodedByteCount, sourceSOPClassUID: nil, sourceSOPInstanceUID: nil)
    }

    /// Loss history plus derivation provenance: the existing history is kept and extended, the source instance
    /// is named in Source Image Sequence and the operation in Derivation Code Sequence (CID 7203, 113040).
    static func applyLossyMetadata(
        to dataSet: inout DicomDataSet,
        destination: DicomTransferSyntax,
        uncompressedByteCount: Int,
        encodedByteCount: Int,
        sourceSOPClassUID: String?,
        sourceSOPInstanceUID: String?
    ) {
        if let sourceSOPClassUID, let sourceSOPInstanceUID, !sourceSOPClassUID.isEmpty, !sourceSOPInstanceUID.isEmpty {
            var items = dataSet.element(for: .sourceImageSequence)?.sequenceItems ?? []
            items.append(DicomSequenceItem(dataSet: DicomDataSet(elements: [
                DicomDataElement(tag: DicomTag.referencedSOPClassUID.rawValue, vr: .UI, value: .strings([sourceSOPClassUID])),
                DicomDataElement(tag: DicomTag.referencedSOPInstanceUID.rawValue, vr: .UI, value: .strings([sourceSOPInstanceUID])),
                DicomDataElement(tag: 0x0040_A170, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: DicomDataSet(elements: [
                    DicomDataElement(tag: 0x0008_0100, vr: .SH, value: .strings(["121320"])),
                    DicomDataElement(tag: 0x0008_0102, vr: .SH, value: .strings(["DCM"])),
                    DicomDataElement(tag: 0x0008_0104, vr: .LO, value: .strings(["Uncompressed predecessor"]))
                ]))]))
            ])))
            dataSet.set(DicomDataElement(tag: DicomTag.sourceImageSequence.rawValue, vr: .SQ, value: .sequence(items)))
            var derivations = dataSet.element(for: 0x0008_9215)?.sequenceItems ?? []
            derivations.append(DicomSequenceItem(dataSet: DicomDataSet(elements: [
                DicomDataElement(tag: 0x0008_0100, vr: .SH, value: .strings(["113040"])),
                DicomDataElement(tag: 0x0008_0102, vr: .SH, value: .strings(["DCM"])),
                DicomDataElement(tag: 0x0008_0104, vr: .LO, value: .strings(["Lossy Compression"]))
            ])))
            dataSet.set(DicomDataElement(tag: 0x0008_9215, vr: .SQ, value: .sequence(derivations)))
        }
        dataSet.set(DicomDataElement(
            tag: DicomTag.lossyImageCompression.rawValue,
            vr: .CS,
            value: .strings(["01"])
        ))
        var methods = dataSet.strings(for: .lossyImageCompressionMethod)
        switch destination {
        case .jpegLSNearLossless:
            methods.append("ISO_14495_1")
        case .jpegXL:
            methods.append("ISO_18181_1")
        case .htj2k:
            methods.append("ISO_15444_15")
        case .jpegBaseline, .jpegExtended, .jpegLossless, .jpegLosslessFirstOrder,
             .jpegSpectralSelection, .jpegFullProgression,
             .jpegExtendedArithmetic, .jpegSpectralSelectionArithmetic, .jpegFullProgressionArithmetic:
            methods.append("ISO_10918_1")
        default:
            methods.append("ISO_15444_1")
        }
        dataSet.set(DicomDataElement(
            tag: DicomTag.lossyImageCompressionMethod.rawValue,
            vr: .CS,
            value: .strings(methods)
        ))
        let ratio = encodedByteCount > 0
            ? Double(uncompressedByteCount) / Double(encodedByteCount)
            : 0
        var ratios = dataSet.strings(for: .lossyImageCompressionRatio)
        // A zero encoded count means the streaming executor patches the value later: reserve its width.
        ratios.append(encodedByteCount > 0 ? String(format: "%.6g", ratio) : String(repeating: " ", count: ratioPlaceholderWidth))
        dataSet.set(DicomDataElement(
            tag: DicomTag.lossyImageCompressionRatio.rawValue,
            vr: .DS,
            value: .strings(ratios)
        ))

        var imageType = dataSet.strings(for: .imageType)
        if imageType.isEmpty {
            imageType = ["DERIVED", "PRIMARY"]
        } else {
            imageType[0] = "DERIVED"
        }
        dataSet.set(DicomDataElement(
            tag: DicomTag.imageType.rawValue,
            vr: .CS,
            value: .strings(imageType)
        ))
        let codecName: String
        switch destination {
        case .jpegLSNearLossless:
            codecName = "JPEG-LS"
        case .jpegXL:
            codecName = "JPEG XL"
        case .htj2k:
            codecName = "HTJ2K"
        case .jpegBaseline, .jpegExtended, .jpegLossless, .jpegLosslessFirstOrder,
             .jpegSpectralSelection, .jpegFullProgression,
             .jpegExtendedArithmetic, .jpegSpectralSelectionArithmetic, .jpegFullProgressionArithmetic:
            codecName = "JPEG"
        default:
            codecName = "JPEG 2000"
        }
        let operationDescription = "Irreversible \(codecName) transcoding"
        let existingDescription = dataSet.string(for: .derivationDescription)
        let description = existingDescription.map { "\($0); \(operationDescription)" }
            ?? operationDescription
        dataSet.set(DicomDataElement(
            tag: DicomTag.derivationDescription.rawValue,
            vr: .ST,
            value: .strings([description])
        ))
    }

    static func encapsulate(
        fragments: [Data],
        forceExtendedOffsets: Bool = false,
        emptyBasicOffsetTable: Bool = false
    ) throws -> (
        pixelData: Data,
        extendedOffsetTable: Data?,
        extendedOffsetTableLengths: Data?
    ) {
        do {
            return try DicomEncapsulatedPixelDataWriter.encapsulate(
                fragments: fragments,
                forceExtendedOffsets: forceExtendedOffsets,
                emptyBasicOffsetTable: emptyBasicOffsetTable
            )
        } catch is DicomEncapsulatedPixelDataWriter.OffsetsExceedTableRange {
            throw TranscodeError.unsupportedPixelShape(
                reason: "Encapsulated frame offsets exceed the DICOM 64-bit table range."
            )
        }
    }

    static func replaceEncapsulatedPixelData(
        in dataSet: inout DicomDataSet,
        with encapsulation: (
            pixelData: Data,
            extendedOffsetTable: Data?,
            extendedOffsetTableLengths: Data?
        )
    ) {
        dataSet.remove(.extendedOffsetTable)
        dataSet.remove(.extendedOffsetTableLengths)
        if let offsets = encapsulation.extendedOffsetTable,
           let lengths = encapsulation.extendedOffsetTableLengths {
            dataSet.set(DicomDataElement(
                tag: DicomTag.extendedOffsetTable.rawValue,
                vr: .OV,
                value: .bytes(offsets)
            ))
            dataSet.set(DicomDataElement(
                tag: DicomTag.extendedOffsetTableLengths.rawValue,
                vr: .OV,
                value: .bytes(lengths)
            ))
        }
        dataSet.set(DicomDataElement(
            tag: DicomTag.pixelData.rawValue,
            vr: .OB,
            value: .bytes(encapsulation.pixelData)
        ))
    }

    private func nativePixelBytes(decoder: DCMDecoder, source: DicomTransferSyntax) throws -> (Data, Int) {
        let frameReader = DicomDecodedFrameReader(decoder: decoder)
        var pixelBytes = Data()
        var samplesPerPixel = 1
        for index in 0..<max(1, frameReader.frameCount) {
            let frame: DicomDecodedFrame
            do {
                frame = try frameReader.frame(at: index)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw TranscodeError.decodeFailed(
                    sourceUID: source.rawValue,
                    reason: (error as? LocalizedError)?.errorDescription ?? "\(error)"
                )
            }
            if frame.pixels.isColor { samplesPerPixel = 3 }
            pixelBytes.append(try storedBytes(from: frame, decoder: decoder))
        }
        if pixelBytes.count % 2 != 0 {
            pixelBytes.append(0x00)
        }
        return (pixelBytes, samplesPerPixel)
    }

    /// Little-endian stored-value bytes of a decoded frame (see `DicomDecodedFrame.storedSampleData()`);
    /// the output dataset keeps Pixel Representation and takes the Photometric Interpretation of the samples, so
    /// stored values and the tags stay consistent.
    private func storedBytes(from frame: DicomDecodedFrame, decoder: DCMDecoder) throws -> Data {
        frame.storedSampleData()
    }
}
