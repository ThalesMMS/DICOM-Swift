//
//  DCMDecoder+HeaderParsing.swift
//  DicomCore
//
//  Adds header parsing support to DCMDecoder.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import Foundation
import simd

extension DCMDecoder {
    /// Red, Green and Blue Palette Color Lookup Table Data, whole and segmented.
    private static let paletteDataTags: Set<Int> = [0x00281201, 0x00281202, 0x00281203, 0x00281221, 0x00281222, 0x00281223]

    /// The elements of one US value whose handler reads those 2 bytes and gives a number.
    private static let singleWordTags: Set<Int> = [
        DicomTag.samplesPerPixel.rawValue, DicomTag.planarConfiguration.rawValue, DicomTag.rows.rawValue,
        DicomTag.columns.rawValue, DicomTag.bitsAllocated.rawValue, DicomTag.pixelRepresentation.rawValue
    ]

    /// Whether an element keeps its source VR and bytes even though a handler supplies a formatted string: contextual
    /// values, and what a rewrite of `dataSet` could not write from that string. Those are binary values (issue
    /// #3012), the Palette Color tables, which are binary whatever VR the file gives them or omits and whose handler
    /// only supplies their size (issue #4364), and a DS, which the writer may refuse to write but as its bytes (issue
    /// #4417). Pixel Data is never captured.
    private func keepsSourceBytes(of tag: Int, vr: DicomVR) -> Bool {
        if DicomContextualVRResolver.needsContext(tag) || DicomPixelValueContext.discriminatorTags.contains(tag) { return true }
        if Self.paletteDataTags.contains(tag) { return true }
        if vr == .DS || vr == .implicitRaw, dict.vrCode(forTag: tag) == "DS" { return true }
        return tag >> 16 != 0x7FE0 && [DicomVR.OB, .OW, .OL, .OF, .OD, .OV].contains(vr)
    }

    /// Reads the next DICOM tag from the data stream and records whether endianness changed.
    ///
    /// Advances `location` via the internal `tagParser`. If the parser's detected endianness differs
    /// from the decoder's current setting, the binary reader is recreated immediately for value reads, while
    /// the parser is rebuilt only after the current tag's VR and length have been consumed.
    /// - Returns: The tag encoded as `(group << 16) | element` and whether byte order changed while parsing it.
    private func getNextTag() -> (tag: Int, endiannessChanged: Bool, wasInSequence: Bool) {
        guard let parser = tagParser else { return (0, false, false) }

        let previousEndianness = littleEndian
        let wasInSequence = parser.isInSequence
        let tag = parser.getNextTag(
            location: &location,
            data: dicomData,
            littleEndian: &littleEndian,
            bigEndianTransferSyntax: bigEndianTransferSyntax,
            explicitVR: isExplicitVRTransferSyntax
        )

        let endiannessChanged = littleEndian != previousEndianness
        if endiannessChanged {
            reader = DCMBinaryReader(data: dicomData, littleEndian: littleEndian)
        }
        if let code = parser.unknownExplicitVRCode {
            logger.warning(String(format: "(%04X,%04X) has the unknown VR '%@'; read as UN with its declared length",
                                  (tag >> 16) & 0xFFFF, tag & 0xFFFF, code))
        }

        return (tag, endiannessChanged, wasInSequence)
    }

    /// Adds an integer metadata entry for the specified DICOM tag into the decoder's metadata dictionary.
    /// If the internal `tagParser` is unavailable, this is a no-op.
    /// - Parameters:
    ///   - tag: The DICOM tag (encoded as `group << 16 | element`).
    ///   - intValue: The integer value to associate with the tag.
    private func addInfo(tag: Int, intValue: Int) {
        guard let parser = tagParser else { return }
        parser.addInfo(tag: tag, intValue: intValue, location: &location, infoDict: &dicomInfoDict)
    }

    /// Buffers metadata additions from tag handlers and applies them after each handler completes.
    ///
    /// This avoids exclusivity conflicts with `inout` parameters (`location`, `dicomInfoDict`) that
    /// would occur if handlers tried to call `addInfo` directly while holding a reference to these.
    private final class InfoAdder {
        private var stringMetadata: [(tag: Int, value: String?)] = []
        private var intMetadata: [(tag: Int, value: Int)] = []

        /// Buffers a string-valued metadata entry for a DICOM tag to be flushed later.
        /// - Parameters:
        ///   - tag: The DICOM tag encoded as an `Int` (group << 16 | element).
        ///   - stringValue: The string value to buffer, or `nil` if no value is present.
        func addInfo(tag: Int, stringValue: String?) {
            stringMetadata.append((tag, stringValue))
        }

        /// Buffers an integer metadata entry for later flushing to the decoder.
        /// - Parameters:
        ///   - tag: The DICOM tag (combined group and element) associated with the value.
        ///   - intValue: The integer metadata value to store.
        func addInfoInt(tag: Int, intValue: Int) {
            intMetadata.append((tag, intValue))
        }

        /// Commits buffered metadata entries into the decoder's metadata dictionary using the provided parser.
        /// 
        /// Applies all queued string and integer metadata to `decoder.dicomInfoDict`, updating `decoder.location` as each entry is added, then clears the internal buffers.
        /// - Parameters:
        ///   - decoder: The `DCMDecoder` whose `dicomInfoDict` and `location` will be updated.
        ///   - parser: The `DCMTagParser` responsible for formatting and inserting each metadata entry.
        func flush(to decoder: DCMDecoder, parser: DCMTagParser) {
            // Apply all buffered metadata to the decoder's info dict
            for (tag, value) in stringMetadata {
                parser.addInfo(tag: tag, stringValue: value, location: &decoder.location, infoDict: &decoder.dicomInfoDict)
            }
            for (tag, value) in intMetadata {
                parser.addInfo(tag: tag, intValue: value, location: &decoder.location, infoDict: &decoder.dicomInfoDict)
            }
            // Clear buffers
            stringMetadata.removeAll()
            intMetadata.removeAll()
        }
    }

    /// Parses the DICOM file header from the current data buffer, populates decoder state, and locates the pixel data offset.
    /// 
    /// This method reads DICOM tags starting at the standard file header location, invokes registered tag handlers, buffers
    /// deferred tag metadata, copies parsed values (dimensions, transfer syntax, pixel calibration, palettes, offsets, etc.)
    /// into the decoder's properties, validates image dimensions and pixel buffer size, and establishes the pixel-data offset
    /// only from an explicit Pixel Data tag.
    /// - Note: The method updates many decoder properties (e.g., `width`, `height`, `bitDepth`, `transferSyntaxUID`,
    ///   `compressedImage`, `pixelWidth`, `pixelHeight`, `reds`, `greens`, `blues`, `offset`, `nImages`) as part of parsing.
    /// - Returns: `true` if header parsing completed, decoder state was populated, and a valid pixel-data offset was determined; `false` otherwise (for example when the DICOM magic marker is missing, required parser/reader is unavailable, image dimension or buffer-size validation fails, or the pixel data location cannot be determined).
    func readFileInfoUnsafe() throws -> Bool {
        guard let initialReader = reader else { return false }
        var reader = initialReader
        // Reset some state to sane defaults
        tagMetadataCache.removeAll()
        readsWholeDataSet = false
        activeCharacterSet = assumedCharacterSet ?? .defaultCharacterSet
        isExplicitVRTransferSyntax = true
        bitDepth = 16
        compressedImage = false
        imageOrientation = nil
        imagePosition = nil
        reds = nil
        greens = nil
        blues = nil
        redPaletteDescriptor = nil
        greenPaletteDescriptor = nil
        bluePaletteDescriptor = nil
        // Move to offset 128 where "DICM" marker resides
        location = 128
        // Read the four magic bytes
        let fileMark = reader.readString(length: 4, location: &location)
        guard fileMark == "DICM" else {
            dicomFound = false
            return false
        }
        dicomFound = true
        samplesPerPixel = 1
        // Create decoder context for tag handlers
        let context = DecoderContext()
        context.specificCharacterSet = activeCharacterSet
        // Create info adder helper for tag handlers
        guard tagParser != nil else { return false }
        let infoAdder = InfoAdder()
        var decodingTags = true
        var fileMetaEndOffset: Int?
        var tagCount = 0
        var losesElements = false
        let maxTags = 10000  // Safety limit to prevent infinite loops
        func rebuildParserIfNeeded(afterEndiannessChange endiannessChanged: Bool) {
            guard endiannessChanged, let currentReader = self.reader else { return }
            tagParser = DCMTagParser(data: dicomData, dict: dict, binaryReader: currentReader)
        }
        func isSequenceTag(_ tag: Int, parser: DCMTagParser) -> Bool {
            if parser.currentVR == .SQ {
                return true
            }
            return dict.vrCode(forTag: tag) == "SQ"
        }

        while decodingTags && location < dicomData.count {
            tagCount += 1
            if tagCount > maxTags {
                logger.warning("Exceeded max tags at location \(location)")
                // Don't set offset here - we're not at pixel data
                // Let the end of function handle finding pixel data
                losesElements = true
                break
            }

            if location == fileMetaEndOffset, bigEndianTransferSyntax, littleEndian {
                littleEndian = false
                let dataSetReader = DCMBinaryReader(data: dicomData, littleEndian: false)
                self.reader = dataSetReader
                tagParser = DCMTagParser(data: dicomData, dict: dict, binaryReader: dataSetReader)
            }
            let parsedTag = getNextTag()
            let tag = parsedTag.tag
            guard let activeReader = self.reader else { return false }
            reader = activeReader
            if tagParser?.elementLengthExceedsData == true { losesElements = true }

            // Check for end of data or invalid tag. A zero-length element that ends the file has its header
            // complete and is kept (issue #3436).
            let isEmptyLastElement = tag >= 0 && location == dicomData.count && tagParser?.currentElementLength == 0
                && tagParser?.currentElementLengthIsUndefined == false && tagParser?.elementLengthExceedsData == false
                && tag >> 16 != 0xFFFE
            if tag < 0 || (location >= dicomData.count && !isEmptyLastElement) {
                if offset == 0 {
                    offset = location
                }
                losesElements = true
                break
            }
            if let parser = tagParser,
               parsedTag.wasInSequence,
               parser.isInSequence == true,
               !isSequenceTag(tag, parser: parser) {
                // Content of a sequence the walk entered flat is read past, not kept: a top-level lookup must not
                // return a value from inside a sequence (issue #3362). `headerInfo` advances over the value and
                // follows the delimiters.
                _ = parser.headerInfo(for: tag, value: nil, location: &location)
                rebuildParserIfNeeded(afterEndiannessChange: parsedTag.endiannessChanged)
                continue
            }

            // Use handler registry for tag processing
            guard let parser = tagParser else { continue }
            if tag == 0x00020000, parser.currentVR == .UL, parser.currentElementLength == 4 {
                guard location <= dicomData.count, 4 <= dicomData.count - location else { return false }
                let length = Int(dicomData.dicomInteger(at: location, as: UInt32.self, littleEndian: true))
                if length <= dicomData.count - location - 4 {
                    fileMetaEndOffset = location + 4 + length
                }
            }

            if let handler = handlerRegistry.getHandler(for: tag) {
                if tag == DicomTag.pixelData.rawValue,
                   info(for: .sopClassUID).trimmingCharacters(in: .whitespacesAndNewlines
                    .union(CharacterSet(charactersIn: "\0"))) == DicomRTDoseVolume.storageSOPClassUID,
                   !parser.currentElementLengthIsUndefined {
                    // The tolerant tag parser clamps value lengths to the remaining file.
                    // Check the encoded VL before accepting a native dose grid.
                    let declaredLength = dicomData.dicomInteger(at: location - 4, as: UInt32.self,
                                                               littleEndian: littleEndian)
                    guard Int(declaredLength) <= dicomData.count - location else { return false }
                }
                let valueOffset = location, valueLength = parser.currentElementLength
                // A US value of another length than 2, such as an empty one, is not what its handler's number says.
                if keepsSourceBytes(of: tag, vr: parser.currentVR) || valueLength != 2 && Self.singleWordTags.contains(tag) {
                    tagMetadataCache[tag] = .init(tag: tag, offset: valueOffset, vr: parser.currentVR, elementLength: valueLength)
                }
                // Tag has a registered handler - delegate processing
                let shouldContinue = handler.handle(
                    tag: tag,
                    reader: reader,
                    location: &location,
                    parser: parser,
                    context: context,
                    addInfo: infoAdder.addInfo(tag:stringValue:),
                    addInfoInt: infoAdder.addInfoInt(tag:intValue:)
                )

                // Flush buffered metadata after handler completes
                // This avoids exclusivity conflicts with inout location parameter
                infoAdder.flush(to: self, parser: parser)

                if tag == DicomTag.transferSyntaxUID.rawValue {
                    transferSyntaxUID = context.transferSyntaxUID
                    compressedImage = context.compressedImage
                    bigEndianTransferSyntax = context.bigEndianTransferSyntax
                    isExplicitVRTransferSyntax = DicomTransferSyntax(
                        uid: context.transferSyntaxUID
                    )?.isExplicitVR ?? true
                } else if tag == DicomTag.specificCharacterSet.rawValue {
                    if let assumedCharacterSet { context.specificCharacterSet = assumedCharacterSet }
                    activeCharacterSet = context.specificCharacterSet
                    cachedInfo.removeAll()
                }

                // Check if handler signaled to stop decoding (e.g., PixelDataTagHandler)
                if !shouldContinue || context.shouldStopDecoding {
                    decodingTags = false
                } else {
                    // The next element starts where this value ends, whatever its handler read of it (issue #4386).
                    location = valueOffset + valueLength
                }
                rebuildParserIfNeeded(afterEndiannessChange: parsedTag.endiannessChanged)
            } else {
                // Lazy parsing optimization: Store tag metadata for deferred parsing
                // instead of eagerly parsing all tags to strings. The tag value will
                // be parsed on first access via info(for:) using parseTagOnDemand().
                // PS3.5 6.2.2: a value of undefined length whose VR the file does not give (Implicit VR, tag outside
                // the dictionary) or gives as UN is a sequence, and under an explicit UN its items are encoded in
                // Implicit VR Little Endian, whatever the transfer syntax (issue #3436).
                let knownSequence = isSequenceTag(tag, parser: parser)
                let inferredSequence = !knownSequence && parser.currentElementLengthIsUndefined
                    && (parser.currentVR == .UN || parser.currentVR == .implicitRaw)
                // The same holds for an element without a VR field in a stream read as explicit, as in a file whose
                // File Meta names no transfer syntax.
                let implicitValue = isExplicitVRTransferSyntax && tag >> 16 != 2
                    && (parser.currentVR == .UN || parser.currentVR == .implicitRaw)
                let metadataVR: DicomVR = knownSequence || inferredSequence ? .SQ : parser.currentVR
                let metadataLength: Int
                if metadataVR == .SQ, parser.currentElementLengthIsUndefined {
                    do {
                        let valueLengthLimit: DicomSequenceValueParser.ValueLengthLimit?
                        if tag == DicomTag.voiLUTSequence.rawValue {
                            valueLengthLimit = Self.voiLUTValueLengthLimit
                        } else {
                            valueLengthLimit = nil
                        }
                        let bounds = try DicomSequenceValueParser.undefinedLengthSequenceBounds(
                            in: dicomData,
                            valueOffset: location,
                            end: dicomData.count,
                            littleEndian: implicitValue || littleEndian,
                            explicitVR: !implicitValue && isExplicitVRTransferSyntax,
                            valueLengthLimit: valueLengthLimit
                        )
                        metadataLength = bounds.valueLength
                        let metadata = TagMetadata(
                            tag: tag,
                            offset: location,
                            vr: metadataVR,
                            elementLength: metadataLength,
                            valueIsImplicitVRLittleEndian: implicitValue
                        )
                        if !parsedTag.wasInSequence { tagMetadataCache[tag] = metadata }
                        location = bounds.endOffset
                        parser.finishSequenceValue()
                        rebuildParserIfNeeded(afterEndiannessChange: parsedTag.endiannessChanged)
                        continue
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        try Task.checkCancellation()
                        if inferredSequence {
                            // Not a sequence after all: kept without a value and walked flat, as before.
                            losesElements = true
                            if !parsedTag.wasInSequence {
                                tagMetadataCache[tag] = TagMetadata(tag: tag, offset: location, vr: parser.currentVR,
                                                                    elementLength: 0)
                            }
                            rebuildParserIfNeeded(afterEndiannessChange: parsedTag.endiannessChanged)
                            continue
                        }
                        logger.warning(
                            "Failed to scan undefined-length sequence \(String(format: "%08X", tag)): \(error)"
                        )
                        losesElements = true
                        break
                    }
                } else {
                    metadataLength = parser.currentElementLength
                }
                let metadata = TagMetadata(
                    tag: tag,
                    offset: location,
                    vr: metadataVR,
                    elementLength: metadataLength,
                    valueIsImplicitVRLittleEndian: metadataVR == .SQ && implicitValue
                )
                // A sequence nested in one the walk entered flat is skipped whole, and is not a top-level element
                // (issue #3362).
                if !parsedTag.wasInSequence { tagMetadataCache[tag] = metadata }
                // Advance location to skip the element value
                location += metadataLength
                rebuildParserIfNeeded(afterEndiannessChange: parsedTag.endiannessChanged)
            }
        }

        readsWholeDataSet = !losesElements && location <= dicomData.count

        // Copy context values back to decoder properties
        width = context.width
        height = context.height
        bitDepth = context.bitDepth
        transferSyntaxUID = context.transferSyntaxUID
        compressedImage = context.compressedImage
        bigEndianTransferSyntax = context.bigEndianTransferSyntax
        isExplicitVRTransferSyntax = DicomTransferSyntax(
            uid: context.transferSyntaxUID
        )?.isExplicitVR ?? true
        activeCharacterSet = context.specificCharacterSet
        samplesPerPixel = context.samplesPerPixel
        photometricInterpretation = context.photometricInterpretation
        pixelRepresentation = context.pixelRepresentation
        windowCenter = context.windowCenter
        windowWidth = context.windowWidth
        pixelWidth = context.pixelWidth
        pixelHeight = context.pixelHeight
        pixelDepth = context.pixelDepth
        imageOrientation = context.imageOrientation
        imagePosition = context.imagePosition
        rescaleIntercept = context.rescaleIntercept
        rescaleSlope = context.rescaleSlope
        if rescaleSlope == 0 {
            // Issue #3053: a Rescale Slope of 0 maps every sample to the intercept, a blank image. GDCM reads it as 1,
            // and so does this decoder; the stored value stays readable through `info(for: .rescaleSlope)`.
            rescaleSlope = 1
            logger.warning("Corrected data: Rescale Slope (0028,1053) is 0; treated as 1, as GDCM does")
        }
        reds = context.reds
        greens = context.greens
        blues = context.blues
        redPaletteDescriptor = context.redPaletteDescriptor
        greenPaletteDescriptor = context.greenPaletteDescriptor
        bluePaletteDescriptor = context.bluePaletteDescriptor
        offset = context.offset
        pixelDataVR = context.pixelDataVR
        nImages = context.nImages
        // Note: modality and planarConfiguration are stored in context but not
        // copied to decoder properties - they were temporary values in the original
        // implementation, only used for passing to addInfo() metadata callbacks

        pixelDataCorrections = []
        loadFailureReason = nil
        if let declared = intValue(for: DicomTag.highBit.rawValue),
           let stored = intValue(for: DicomTag.bitsStored.rawValue),
           DicomHighBit.isCorrected(declared: declared, bitsStored: stored) {
            // Issue #3342: the stored value stays readable through `info(for: .highBit)`.
            pixelDataCorrections.append(.highBit(declared: declared, used: stored - 1))
            logger.warning("Corrected data: High Bit (0028,0102) is 0 with Bits Stored \(stored); read as \(stored - 1), as GDCM does")
        }
        guard normalizeNativeTwelveBitAllocationUnsafe() else { return false }

        // Validate image dimensions and expected pixel buffer size
        if width <= 0 || height <= 0 {
            logger.warning("Invalid image dimensions: width=\(width), height=\(height)")
            return false
        }
        if width > Self.maxImageDimension || height > Self.maxImageDimension {
            logger.warning("Image dimensions exceed maximum allowed: \(width)x\(height) (max \(Self.maxImageDimension))")
            return false
        }
        let width64 = Int64(width)
        let height64 = Int64(height)
        let bytesPerPixel = Int64(max(1, bitDepth / 8)) * Int64(max(1, samplesPerPixel))
        let (pixelCount64, pixelOverflow) = width64.multipliedReportingOverflow(by: height64)
        if pixelOverflow {
            logger.warning("Pixel count overflow for dimensions: \(width)x\(height)")
            return false
        }
        let (totalBytes64, byteOverflow) = pixelCount64.multipliedReportingOverflow(by: bytesPerPixel)
        if byteOverflow || totalBytes64 <= 0 {
            logger.warning("Pixel buffer size overflow for dimensions: \(width)x\(height), bytesPerPixel=\(bytesPerPixel)")
            return false
        }
        if totalBytes64 > Self.maxPixelBufferSize {
            logger.warning("Pixel buffer size \(totalBytes64) bytes exceeds maximum allowed \(Self.maxPixelBufferSize) bytes")
            return false
        }

        // Ensure we have a valid pixel data offset.
        if offset == 0 {
            if !requiresImage { return true }
            let sopClassUID = info(for: .sopClassUID)
                .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
            let modality = info(for: .modality)
                .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
            let isDVHOnlyDose: Bool
            if sopClassUID == DicomRTDoseVolume.storageSOPClassUID,
               dicomInfoDict[DicomTag.rows.rawValue] == nil,
               dicomInfoDict[DicomTag.columns.rawValue] == nil,
               tagMetadataCache[DicomTag.rows.rawValue] == nil,
               tagMetadataCache[DicomTag.columns.rawValue] == nil {
                isDVHOnlyDose = dataElement(for: 0x30040050)?.sequenceItems.isEmpty == false
                // The nonthrowing sequence accessor can return an empty value on cancellation (#2517).
                try Task.checkCancellation()
            } else {
                isDVHOnlyDose = false
            }
            if sopClassUID == DicomRTStructureSet.storageSOPClassUID ||
                sopClassUID == DicomRTPlan.storageSOPClassUID ||
                isDVHOnlyDose ||
                sopClassUID == DicomSpatialRegistrationDocument.storageSOPClassUID ||
                sopClassUID == DicomDeformableSpatialRegistrationDocument.storageSOPClassUID ||
                sopClassUID == DicomSurfaceSegmentation.storageSOPClassUID ||
                DicomSRDocument.structuredReportSOPClassUIDs.contains(sopClassUID) ||
                DicomGrayscalePresentationState.supportedStorageSOPClassUIDs.contains(sopClassUID) ||
                DicomEncapsulatedDocument.supportedStorageSOPClassUIDs.contains(sopClassUID) ||
                DicomWaveform.supportedStorageSOPClassUIDs.contains(sopClassUID) ||
                modality == "RTSTRUCT" ||
                modality == "RTPLAN" ||
                modality == "SR" ||
                modality == "KO" ||
                modality == "PR" ||
                modality == "DOC" ||
                tagMetadataCache[DicomTag.waveformSequence.rawValue] != nil {
                return true
            }
            if tagMetadataCache[DicomTag.floatPixelData.rawValue] != nil ||
                tagMetadataCache[DicomTag.doubleFloatPixelData.rawValue] != nil {
                return true
            }
            if let syntax = DicomTransferSyntax(uid: transferSyntaxUID),
               syntax.usesPixelDataProviderURL,
               tagMetadataCache[DicomTag.pixelDataProviderURL.rawValue] != nil ||
               dicomInfoDict[DicomTag.pixelDataProviderURL.rawValue] != nil {
                return true
            }
            if compressedImage {
                logger.warning("Could not determine pixel data location: Pixel Data tag missing for compressed transfer syntax \(transferSyntaxUID)")
            } else if nImages > 1 {
                logger.warning("Could not determine pixel data location: Pixel Data tag missing for multi-frame image with \(nImages) frames")
            } else {
                logger.warning("Could not determine pixel data location: Pixel Data tag missing; refusing to infer pixel offset from file size")
            }
            return false
        }

        return true
    }



    /// Issue #3342: Bits Allocated 12 is no word size of native Pixel Data. Two layouts exist under it, told
    /// apart by the value's length, and both are read as 16-bit words from here on, as GDCM reads them since
    /// v3.2.3: 16-bit words already (the attribute is wrong), and packed 12-bit samples, which are unpacked into a
    /// copy of the data. Any other length is refused with its own reason.
    /// - Returns: false when the file is refused.
    private func normalizeNativeTwelveBitAllocationUnsafe() -> Bool {
        guard bitDepth == 12, !compressedImage, offset >= 4, offset <= dicomData.count else { return true }
        let frames = max(1, nImages)
        let (pixels, pixelOverflow) = width.multipliedReportingOverflow(by: height)
        let (perFrame, sampleOverflow) = pixels.multipliedReportingOverflow(by: max(1, samplesPerPixel))
        let (samples, frameOverflow) = perFrame.multipliedReportingOverflow(by: frames)
        guard width > 0, height > 0, !pixelOverflow, !sampleOverflow, !frameOverflow, samples <= Int.max / 12 else {
            return true // Left to the dimension checks that follow.
        }
        let declared = Int(dicomData.dicomInteger(at: offset - 4, as: UInt32.self, littleEndian: littleEndian))
        let available = min(declared, dicomData.count - offset)
        let wordBytes = samples * 2
        let packedBytes = (samples * 12 + 7) / 8
        if available >= wordBytes {
            bitDepth = 16
            pixelDataCorrections.append(.bitsAllocatedTwelveHoldsWords)
            logger.warning("Corrected data: Bits Allocated (0028,0100) is 12 over 16-bit words; read as 16, as GDCM does")
            return true
        }
        if littleEndian, available == packedBytes || available == packedBytes + packedBytes % 2 {
            // The value takes the length of its words, and the elements after it stay in the data (issue #4338).
            guard let wordLength = UInt32(exactly: wordBytes) else { return true }
            var unpacked = Data(capacity: dicomData.count - available + wordBytes)
            unpacked.append(dicomData.prefix(offset - 4))
            withUnsafeBytes(of: wordLength.littleEndian) { unpacked.append(contentsOf: $0) }
            dicomData.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
                for sample in 0..<samples {
                    // Two samples share three bytes: the first takes the low nibble of the middle byte.
                    let byte = offset + sample / 2 * 3
                    let middle = UInt16(source[byte + 1])
                    let value = sample.isMultiple(of: 2)
                        ? UInt16(source[byte]) | (middle & 0x0F) << 8
                        : middle >> 4 | UInt16(source[byte + 2]) << 4
                    unpacked.append(UInt8(value & 0xFF))
                    unpacked.append(UInt8(value >> 8))
                }
            }
            unpacked.append(dicomData.dropFirst(offset + available))
            dicomData = unpacked
            let unpackedReader = DCMBinaryReader(data: dicomData, littleEndian: littleEndian)
            reader = unpackedReader
            tagParser = DCMTagParser(data: dicomData, dict: dict, binaryReader: unpackedReader)
            bitDepth = 16
            pixelDataCorrections.append(.bitsAllocatedTwelvePacked)
            logger.warning("Corrected data: packed 12-bit Pixel Data under Bits Allocated 12 unpacked into 16-bit words, as GDCM does")
            return true
        }
        loadFailureReason = "Native Pixel Data under Bits Allocated 12 has \(available) bytes: neither packed 12-bit "
            + "samples (\(packedBytes) bytes) nor 16-bit words (\(wordBytes) bytes)"
        logger.warning(loadFailureReason ?? "")
        return false
    }
}
