//
//  DicomSeriesLoader+Helpers.swift
//  DicomCore
//
//  Adds helpers support to DicomSeriesLoader.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import Foundation
import simd

// MARK: - Helpers

extension DicomSeriesLoader {
    /// Extract the preferred paired Window Center / Window Width values from DICOM metadata.
    ///
    /// WC/WW may be multi-valued DS fields (for example, `40\80` and `400\2000`).
    /// DCMDecoder preserves its legacy selected values in `windowCenter` / `windowWidth`;
    /// otherwise prefer the second paired component when present, then fall back to the
    /// first valid paired component without combining alternatives from different indexes.
    func windowCenterWidth(from decoder: any DicomDecoderProtocol) -> (center: Double, width: Double)? {
        if decoder.windowCenter.isFinite, decoder.windowWidth.isFinite, decoder.windowWidth > 0 {
            return (decoder.windowCenter, decoder.windowWidth)
        }

        let centers = decimalValues(from: decoder.info(for: .windowCenter))
        let widths = decimalValues(from: decoder.info(for: .windowWidth))
        let pairCount = min(centers.count, widths.count)

        guard pairCount > 0 else { return nil }

        let preferredIndex = pairCount > 1 ? 1 : 0
        if let center = centers[preferredIndex],
           let width = widths[preferredIndex],
           center.isFinite,
           width.isFinite,
           width > 0 {
            return (center, width)
        }

        for index in 0..<pairCount {
            if let center = centers[index],
               let width = widths[index],
               center.isFinite,
               width.isFinite,
               width > 0 {
                return (center, width)
            }
        }
        return nil
    }

    /// Whether Pixel Spacing (0028,0030) holds the positive values the decoder takes, so the in-plane spacing comes
    /// from the object rather than the decoder's 1 mm default (issues #3037, #3325).
    func hasDeclaredPixelSpacing(_ decoder: any DicomDecoderProtocol) -> Bool {
        SpatialCalibrationTagHandler.pixelSpacing(from: decoder.info(for: .pixelSpacing)) != nil
    }

    /// The attribute the decoder's slice interval came from: Spacing Between Slices wins over Slice Thickness, as
    /// the decoder reads them; with neither, the interval is the 1 mm default (issue #3037).
    func headerSliceSpacingSource(
        _ decoder: any DicomDecoderProtocol
    ) -> DicomSeriesVolumeGeometryProvenance.SliceSpacingSource {
        if SpatialCalibrationTagHandler.sliceInterval(from: decoder.info(for: .sliceSpacing)) != nil {
            return .spacingBetweenSlices
        }
        return SpatialCalibrationTagHandler.sliceInterval(from: decoder.info(for: .sliceThickness)) != nil
            ? .sliceThickness : .defaultValue
    }

    /// A classic slice's own VOI: the window the loader selects and the valid VOI LUT Sequence items; nil when it
    /// has neither (issue #3037).
    func imageVOI(from decoder: any DicomDecoderProtocol, window: (center: Double, width: Double)?) -> DicomFrameVOI? {
        let windows = window.flatMap { DicomFrameVOIWindow(center: $0.center, width: $0.width) }.map { [$0] } ?? []
        let voiLUTs = (decoder as? DCMDecoder)?.validatedVOILookupTables().accepted ?? []
        guard !windows.isEmpty || !voiLUTs.isEmpty else { return nil }
        return DicomFrameVOI(windows: windows, voiLUTs: voiLUTs, lutFunction: nonEmptyText(decoder.info(for: .voiLUTFunction)))
    }

    private func nonEmptyText(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func decimalValues(from value: String) -> [Double?] {
        value.split(separator: "\\", omittingEmptySubsequences: false).map { component in
            Double(component.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// Validate and normalize `ImageOrientationPatient` (IOP).
    ///
    /// DICOM supplies two direction cosines: the row and column directions in patient space.
    /// For robust geometry, we require:
    /// - each vector has non-zero length and is approximately unit length
    /// - the two vectors are approximately orthogonal
    ///
    /// We normalize the vectors to unit length to reduce downstream drift.
    ///
    /// - Throws: `DicomSeriesLoaderError.invalidImageOrientation` when the vectors are degenerate or not sufficiently orthogonal.
    func validatedOrientation(
        from orientation: (row: SIMD3<Double>, column: SIMD3<Double>),
        lengthTolerance: Double = 1e-2,
        orthogonalityTolerance: Double = 1e-3
    ) throws -> (row: SIMD3<Double>, column: SIMD3<Double>) {
        let rowLen = simd_length(orientation.row)
        let colLen = simd_length(orientation.column)
        guard rowLen.isFinite, colLen.isFinite, rowLen > 0, colLen > 0 else {
            throw DicomSeriesLoaderError.invalidImageOrientation
        }

        // Require near-unit direction cosines; allow small drift.
        guard abs(rowLen - 1.0) <= lengthTolerance, abs(colLen - 1.0) <= lengthTolerance else {
            throw DicomSeriesLoaderError.invalidImageOrientation
        }

        let row = orientation.row / rowLen
        let col = orientation.column / colLen

        let dot = simd_dot(row, col)
        guard dot.isFinite, abs(dot) <= orthogonalityTolerance else {
            throw DicomSeriesLoaderError.invalidImageOrientation
        }

        return (row: row, column: col)
    }

    /// Finds DICOM candidate files by recursively enumerating a directory and returning regular files (or symbolic links
    /// to regular files, as a series staged across volumes is) with a `.dcm` extension or no extension.
    /// - Parameters:
    ///   - directory: The directory URL to search.
    /// - Returns: An array of file URLs for regular files within `directory` whose path extension is `"dcm"` (case-insensitive) or is empty. Returns an empty array if the directory cannot be enumerated.
    /// - Throws: An error from `URL.resourceValues(forKeys:)` if reading resource values for an entry fails.
    func listDicomFiles(in directory: URL) throws -> [URL] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .nameKey]
        guard let enumerator = fm.enumerator(at: directory,
                                             includingPropertiesForKeys: keys,
                                             options: [.skipsHiddenFiles]) else {
            return []
        }

        var urls: [URL] = []
        for case let fileURL as URL in enumerator {
            let resourceValues = try fileURL.resourceValues(forKeys: Set(keys))
            if resourceValues.isDirectory == true { continue }
            let isRegularFile = resourceValues.isSymbolicLink == true
                ? (try? fileURL.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
                : resourceValues.isRegularFile == true
            if isRegularFile {
                if fileURL.pathExtension.lowercased() == "dcm" || fileURL.pathExtension.isEmpty {
                    urls.append(fileURL)
                }
            }
        }
        return urls
    }

    /// Decode a DICOM image slice at the given URL and return its pixel values as an array of Int16 integers.
    /// - Parameters:
    ///   - url: File URL of the DICOM slice to decode.
    ///   - expectedWidth: Expected image width in pixels; decoder must match this value.
    ///   - expectedHeight: Expected image height in pixels; decoder must match this value.
    ///   - pixelFormat: Validated DICOM pixel format context for this slice.
    /// - Returns: An array of `Int16` pixel values for the decoded slice, normalized according to the pixel format.
    /// - Throws: `DicomSeriesLoaderError.failedToDecode(url)` if the decoder's format does not match the expected dimensions/format or pixel data cannot be obtained; also rethrows errors from the `decoderFactory` when creating a decoder.
    func decodeSlice(at url: URL,
                     expectedWidth: Int,
                     expectedHeight: Int,
                     pixelFormat: DicomSeriesLoaderPixelFormat,
                     cachedDecoder: (URL) -> DicomDecoderProtocol? = { _ in nil },
                     cacheDecoder: (DicomDecoderProtocol, URL) -> Void = { _, _ in }) throws -> [Int16] {
        // Try to use cached decoder first, fallback to creating new one
        let decoder: DicomDecoderProtocol
        let createdNewDecoder: Bool
        if let cached = cachedDecoder(url) {
            decoder = cached
            createdNewDecoder = false
        } else {
            // Load DICOM file using factory
            decoder = try decoderFactory(url.path)
            createdNewDecoder = true
        }

        guard decoder.width == expectedWidth,
              decoder.height == expectedHeight,
              decoder.bitDepth == pixelFormat.bitsAllocated,
              decoder.samplesPerPixel == pixelFormat.samplesPerPixel else {
            throw DicomSeriesLoaderError.failedToDecode(url)
        }

        if createdNewDecoder {
            cacheDecoder(decoder, url)
        }

        var buffer = [Int16](repeating: 0, count: expectedWidth * expectedHeight)
        var didReport32BitClamp = false
        let count = try decodePixels(
            from: decoder,
            into: &buffer,
            pixelFormat: pixelFormat,
            url: url,
            report32BitClamp: {
                self.report32BitClampIfNeeded(
                    reported: &didReport32BitClamp,
                    pixelFormat: pixelFormat,
                    url: url
                )
            }
        )
        return Array(buffer.prefix(count))
    }

    /// Decode a DICOM slice from `url` into the provided `buffer`, converting pixel samples to `Int16` and validating expected image dimensions and format.
    /// - Parameters:
    ///   - url: File URL of the DICOM slice to decode.
    ///   - buffer: Destination buffer to receive decoded pixels. Must have a count greater than or equal to the number of pixels in the slice.
    ///   - expectedWidth: Expected image width; decoding fails if the decoder reports a different width.
    ///   - expectedHeight: Expected image height; decoding fails if the decoder reports a different height.
    ///   - pixelFormat: Validated DICOM pixel format context for this slice.
    /// - Returns: The number of pixels written into `buffer`.
    /// - Throws: `DicomSeriesLoaderError.failedToDecode(url)` if the decoder or pixel data cannot be obtained, the decoder's format does not match the expectations, or `buffer` is too small.
    func decodeSliceIntoBuffer(
        at url: URL,
        buffer: inout [Int16],
        expectedWidth: Int,
        expectedHeight: Int,
        pixelFormat: DicomSeriesLoaderPixelFormat,
        cachedDecoder: (URL) -> DicomDecoderProtocol? = { _ in nil },
        cacheDecoder: (DicomDecoderProtocol, URL) -> Void = { _, _ in },
        report32BitClamp: () -> Void = {}
    ) throws -> Int {
        // Try to use cached decoder first, fallback to creating new one
        let decoder: DicomDecoderProtocol
        let createdNewDecoder: Bool
        if let cached = cachedDecoder(url) {
            decoder = cached
            createdNewDecoder = false
        } else {
            // Load DICOM file using factory
            decoder = try decoderFactory(url.path)
            createdNewDecoder = true
        }

        guard decoder.width == expectedWidth,
              decoder.height == expectedHeight,
              decoder.bitDepth == pixelFormat.bitsAllocated,
              decoder.samplesPerPixel == pixelFormat.samplesPerPixel else {
            throw DicomSeriesLoaderError.failedToDecode(url)
        }

        if createdNewDecoder {
            cacheDecoder(decoder, url)
        }

        return try decodePixels(
            from: decoder,
            into: &buffer,
            pixelFormat: pixelFormat,
            url: url,
            report32BitClamp: report32BitClamp
        )
    }

    private func decodePixels(
        from decoder: any DicomDecoderProtocol,
        into buffer: inout [Int16],
        pixelFormat: DicomSeriesLoaderPixelFormat,
        url: URL,
        report32BitClamp: () -> Void
    ) throws -> Int {
        let expectedPixelCount = decoder.width * decoder.height
        guard buffer.count >= expectedPixelCount else {
            throw DicomSeriesLoaderError.failedToDecode(url)
        }

        // Compressed slices decode through the production frame reader
        // (#1233): one decode per slice straight into the volume buffer,
        // without populating the decoder's whole-image pixel cache, so
        // memory stays bounded to the compressed bytes plus one frame.
        if pixelFormat.isCompressed {
            guard let concreteDecoder = decoder as? DCMDecoder else {
                throw DicomSeriesLoaderError.unsupportedTransferSyntaxForVolume(pixelFormat)
            }
            return try decodeCompressedSlice(
                from: concreteDecoder,
                into: &buffer,
                pixelFormat: pixelFormat,
                url: url,
                expectedPixelCount: expectedPixelCount
            )
        }

        // `getPixels8/16` invert MONOCHROME1 over the full sample range for display; the volume keeps the values
        // written, and the inversion stays a display step after the modality rescale and VOI (issue #3032).
        let isMonochrome1 = pixelFormat.photometricInterpretation == "MONOCHROME1"
        switch pixelFormat.bitsAllocated {
        case 8:
            guard let pixels = decoder.getPixels8(), pixels.count == expectedPixelCount else {
                throw DicomSeriesLoaderError.failedToDecode(url)
            }
            for index in 0..<expectedPixelCount {
                let pixel = isMonochrome1 ? UInt8.max - pixels[index] : pixels[index]
                buffer[index] = Int16(clamping: normalizedStoredValue(
                    Int(pixel),
                    pixelFormat: pixelFormat
                ))
            }
        case 16:
            if pixelFormat.pixelRepresentation == 1,
               let concreteDecoder = decoder as? DCMDecoder,
               concreteDecoder.copyNativeSigned16Pixels(into: &buffer, expectedPixelCount: expectedPixelCount) {
                maskNarrow16BitSamples(in: &buffer, count: expectedPixelCount, pixelFormat: pixelFormat)
                return expectedPixelCount
            }

            guard let pixels = decoder.getPixels16(), pixels.count == expectedPixelCount else {
                throw DicomSeriesLoaderError.failedToDecode(url)
            }
            if pixelFormat.pixelRepresentation == 1 {
                for index in 0..<expectedPixelCount {
                    let pixel = isMonochrome1 ? UInt16.max - pixels[index] : pixels[index]
                    let signed = Int32(pixel) + Int32(Int16.min)
                    buffer[index] = Int16(truncatingIfNeeded: signed)
                }
            } else {
                for index in 0..<expectedPixelCount {
                    buffer[index] = Int16(bitPattern: isMonochrome1 ? UInt16.max - pixels[index] : pixels[index])
                }
            }
            maskNarrow16BitSamples(in: &buffer, count: expectedPixelCount, pixelFormat: pixelFormat)
        case 32:
            for index in 0..<expectedPixelCount {
                guard let stored = decoder.storedPixelValue(at: index, frame: 0, sample: 0) else {
                    throw DicomSeriesLoaderError.failedToDecode(url)
                }
                if stored < Int(Int16.min) || stored > Int(Int16.max) {
                    report32BitClamp()
                }
                buffer[index] = Int16(clamping: stored)
            }
        default:
            throw DicomSeriesLoaderError.unsupportedPixelFormat(pixelFormat)
        }

        return expectedPixelCount
    }

    /// Decodes one compressed slice via `DicomDecodedFrameReader` and
    /// writes stored-value Int16 voxels using the same normalization-undo
    /// as the uncompressed paths (the decoded buffers are byte-identical
    /// to `getPixels8/16` by the #1227 parity contract).
    private func decodeCompressedSlice(
        from decoder: DCMDecoder,
        into buffer: inout [Int16],
        pixelFormat: DicomSeriesLoaderPixelFormat,
        url: URL,
        expectedPixelCount: Int
    ) throws -> Int {
        let frame: DicomDecodedFrame
        do {
            frame = try DicomDecodedFrameReader(decoder: decoder).volumeFrame(at: 0)
        } catch let error as DicomDecodedFrameReader.ReadError {
            switch error {
            case .unsupportedTransferSyntax, .unusableEncapsulation:
                throw DicomSeriesLoaderError.unsupportedTransferSyntaxForVolume(pixelFormat)
            default:
                throw DicomSeriesLoaderError.failedToDecode(url)
            }
        } catch {
            throw DicomSeriesLoaderError.failedToDecode(url)
        }

        if frame.metadata.photometricInterpretation == "MONOCHROME1" {
            guard buffer.count >= expectedPixelCount else { throw DicomSeriesLoaderError.failedToDecode(url) }
            let stored = try buffer.withUnsafeMutableBufferPointer { destination in
                try storeGrayFrame(frame, format: pixelFormat, count: expectedPixelCount, into: destination, at: 0, url: url)
            }
            guard stored else { throw DicomSeriesLoaderError.unsupportedPixelFormat(pixelFormat) }
            return expectedPixelCount
        }

        switch frame.pixels {
        case .gray8(let pixels):
            guard pixels.count == expectedPixelCount else {
                throw DicomSeriesLoaderError.failedToDecode(url)
            }
            if pixelFormat.pixelRepresentation == 1 {
                // The decoded bytes of signed samples are offset by +128 and may come from a codestream less precise
                // than Bits Stored: the frame knows both.
                guard let stored = frame.storedGrayValues() else { throw DicomSeriesLoaderError.failedToDecode(url) }
                for index in 0..<expectedPixelCount {
                    buffer[index] = Int16(clamping: stored[index])
                }
            } else {
                for index in 0..<expectedPixelCount {
                    buffer[index] = Int16(clamping: normalizedStoredValue(
                        Int(pixels[index]),
                        pixelFormat: pixelFormat
                    ))
                }
            }
        case .gray16(let pixels):
            guard pixels.count == expectedPixelCount else {
                throw DicomSeriesLoaderError.failedToDecode(url)
            }
            // Through pointers (#3079): an array subscript checks uniqueness on every sample.
            let signed = pixelFormat.pixelRepresentation == 1
            buffer.withUnsafeMutableBufferPointer { destination in
                pixels.withUnsafeBufferPointer { source in
                    if signed {
                        for index in 0..<expectedPixelCount {
                            destination[index] = Int16(truncatingIfNeeded: Int32(source[index]) + Int32(Int16.min))
                        }
                    } else {
                        for index in 0..<expectedPixelCount {
                            destination[index] = Int16(bitPattern: source[index])
                        }
                    }
                }
            }
            // A codestream more precise than Bits Stored keeps its precision (issue #2854): the frame knows its bits,
            // as the 2D reads them, and the declared ones would cut the samples.
            maskNarrow16BitSamples(in: &buffer, count: expectedPixelCount, pixelFormat: pixelFormat,
                                   bitsStored: frame.metadata.bitsStored, highBit: frame.metadata.highBit)
        case .rgb8, .rgb16:
            throw DicomSeriesLoaderError.unsupportedPixelFormat(pixelFormat)
        }

        return expectedPixelCount
    }

    func report32BitClampIfNeeded(
        reported: inout Bool,
        pixelFormat: DicomSeriesLoaderPixelFormat,
        url: URL
    ) {
        guard !reported else { return }
        reported = true

        let representation = pixelFormat.pixelRepresentation == 1 ? "signed" : "unsigned"
        logger.warning(
            "32-bit \(representation) DICOM pixel values outside Int16 range were quantized while loading "
            + "\(url.lastPathComponent). DicomSeriesLoader outputs Int16 voxels, so saturated values are lossy."
        )
    }

    /// The 16-bit paths hold each sample's whole word; with fewer bits stored (issue #2781) the bits above
    /// them may carry anything, and a signed sample's sign is its top stored bit. `bitsStored` and `highBit` are
    /// those of a decoded frame, when they are not the declared ones.
    private func maskNarrow16BitSamples(
        in buffer: inout [Int16],
        count: Int,
        pixelFormat: DicomSeriesLoaderPixelFormat,
        bitsStored: Int? = nil,
        highBit: Int? = nil
    ) {
        // `normalizedStoredValue` with its shift, mask and sign hoisted out of the loop (#3079).
        let bitsStored = bitsStored ?? pixelFormat.bitsStored
        guard bitsStored > 0, bitsStored < 16 else { return }
        let shift = max(0, (highBit ?? pixelFormat.highBit) - bitsStored + 1)
        let mask = (1 << bitsStored) - 1
        let signBit = pixelFormat.pixelRepresentation == 1 ? 1 << (bitsStored - 1) : 0
        let range = 1 << bitsStored
        buffer.withUnsafeMutableBufferPointer { samples in
            for index in 0..<count {
                let storedBits = (Int(UInt16(bitPattern: samples[index])) >> shift) & mask
                samples[index] = Int16(truncatingIfNeeded: storedBits & signBit != 0 ? storedBits - range : storedBits)
            }
        }
    }

    private func normalizedStoredValue(
        _ rawValue: Int,
        pixelFormat: DicomSeriesLoaderPixelFormat
    ) -> Int {
        guard pixelFormat.bitsStored > 0,
              pixelFormat.bitsStored < Int.bitWidth else {
            return rawValue
        }
        let shift = max(0, pixelFormat.highBit - pixelFormat.bitsStored + 1)
        let mask = (1 << pixelFormat.bitsStored) - 1
        let storedBits = (rawValue >> shift) & mask
        guard pixelFormat.pixelRepresentation == 1 else {
            return storedBits
        }
        let signBit = 1 << (pixelFormat.bitsStored - 1)
        return (storedBits & signBit) != 0
            ? storedBits - (1 << pixelFormat.bitsStored)
            : storedBits
    }

    /// One decimal of rounding in one coordinate: half a unit at the slice and half at the grid's anchors.
    static let roundedPositionDriftMillimeters = 0.1001

    /// The slice spacing of a stack of single-frame or Enhanced images, from the distances between adjacent slices
    /// along the normal.
    ///
    /// Positions are written with few decimals, so the gaps of a regular stack alternate (0.33/0.34 mm for 1/3 mm, or
    /// 0.6/0.7 mm for 0.625 mm) and none of them is its spacing: the median of 1,000 slices of 1/3 mm made the volume
    /// 3.3 mm short. Every slice then stays within one decimal of rounding of an even grid at the **mean** spacing,
    /// which is the spacing of the stack; on an oblique normal the rounding of the three coordinates adds up. A missing
    /// slice or a second stack drifts by a quarter of the spacing or more (#3380): distances within `allowedDeviation`
    /// of their **median** give the median, more robust than the mean in the presence of outliers, and any other throws
    /// ``DicomSeriesLoaderError/variableSliceSpacing(median:maxDeviation:)`` rather than silently returning a
    /// misleading single spacing.
    ///
    /// - Parameters:
    ///   - deltas: The distances between adjacent slices; not empty.
    ///   - projections: The ascending slice positions along the normal, when every slice has its own; otherwise `nil`.
    ///   - normal: The vector the positions were projected onto.
    ///   - allowedDeviation: The deviation from the median accepted for a given median.
    static func sliceSpacing(deltas: [Double], projections: [Double]?, normal: SIMD3<Double>,
                             allowedDeviation: (Double) -> Double) throws -> Double {
        if let mean = projections.flatMap({ evenGridSpacing($0, normal: normal) }) { return mean }
        let sorted = deltas.sorted()
        let upper = sorted.count / 2
        let median = sorted.count % 2 == 1 ? sorted[upper] : 0.5 * (sorted[upper - 1] + sorted[upper])
        let maxDeviation = sorted.map { abs($0 - median) }.max() ?? 0
        guard maxDeviation <= allowedDeviation(median) else {
            throw DicomSeriesLoaderError.variableSliceSpacing(median: median, maxDeviation: maxDeviation)
        }
        return median
    }

    /// The mean spacing of ascending slice positions that all stay within the rounding of the written positions of an
    /// even grid, and whose gaps are no wider than that rounding makes them; `nil` otherwise.
    private static func evenGridSpacing(_ projections: [Double], normal: SIMD3<Double>) -> Double? {
        guard projections.count > 1, let first = projections.first, let last = projections.last else { return nil }
        let gapCount = Double(projections.count - 1)
        let mean = (last - first) / gapCount
        let rounding = roundedPositionDriftMillimeters * simd_reduce_add(simd_abs(normal))
        let drift = projections.enumerated().map { abs($0.element - (first + Double($0.offset) * mean)) }.max() ?? 0
        let widest = zip(projections.dropFirst(), projections).map(-).max() ?? mean
        return drift <= min(rounding, mean / 4) && widest <= mean + rounding * (1 + 1 / gapCount) ? mean : nil
    }

    /// Computes slice spacing along the series normal using IPP projection deltas, by
    /// ``sliceSpacing(deltas:projections:normal:allowedDeviation:)``.
    ///
    /// - Parameters:
    ///   - slices: An ordered array of `SliceMeta` representing the series (order defines adjacency).
    ///   - normal: The unit or non-unit vector to project positions onto; spacing is measured along this direction.
    /// - Returns: The spacing along `normal` as a `Double`, or `nil` if fewer than two valid distances are available.
    func computeZSpacing(from slices: [SliceMeta],
                         normal: SIMD3<Double>) throws -> Double? {
        guard slices.count > 1 else { return nil }
        var deltas: [Double] = []
        deltas.reserveCapacity(slices.count - 1)

        for idx in 1..<slices.count {
            if let p0 = slices[idx - 1].position, let p1 = slices[idx].position {
                let d0 = simd_dot(p0, normal)
                let d1 = simd_dot(p1, normal)
                let delta = abs(d1 - d0)
                if delta > 0 {
                    deltas.append(delta)
                }
            }
        }

        guard !deltas.isEmpty else { return nil }
        // Without a gap of its own between every pair of slices there is no grid to compare with.
        let projections = deltas.count == slices.count - 1
            ? slices.compactMap { $0.position.map { simd_dot($0, normal) } }.sorted()
            : nil
        // Consider spacing "variable" if any delta deviates from the median beyond clinical acquisition noise.
        // This primarily catches missing-slice discontinuities or mixed spacing series.
        return try Self.sliceSpacing(deltas: deltas, projections: projections, normal: normal) {
            max(0.05, 0.02 * $0) // 0.05mm absolute or 2% relative
        }
    }

    /// Checks whether two 3D vectors are equal within a per-component tolerance.
    /// - Parameters:
    ///   - lhs: The left-hand side vector.
    ///   - rhs: The right-hand side vector.
    ///   - tolerance: Maximum allowed absolute difference for each component.
    /// - Returns: `true` if the absolute difference of `x`, `y`, and `z` components are each less than `tolerance`, `false` otherwise.
    func isApproximatelyEqual(_ lhs: SIMD3<Double>, _ rhs: SIMD3<Double>, tolerance: Double = 1e-4) -> Bool {
        abs(lhs.x - rhs.x) < tolerance &&
        abs(lhs.y - rhs.y) < tolerance &&
        abs(lhs.z - rhs.z) < tolerance
    }

    /// Whether two unit direction cosines point the same way, judged by the angle between them: `1 - cos` at
    /// most 2e-6, about 0.11 degrees. That is the most two cosines rounded to three decimals independently can
    /// differ (0.001 in each component), as GE MR writes them per slice; ITK accepts 1e-6 for the same reason.
    /// A component-wise 1e-4 refused such series (issue #3324).
    func hasSameDirection(_ lhs: SIMD3<Double>, _ rhs: SIMD3<Double>, tolerance: Double = 2e-6) -> Bool {
        1 - simd_dot(lhs, rhs) <= tolerance
    }
}

extension DCMDecoder {
    /// Whether the object declares Rows and Columns and carries pixel values (Pixel Data, Float or Double Float
    /// Pixel Data, or a Pixel Data Provider URL): what a slice of a volume needs.
    var declaresImagePixels: Bool {
        guard intValue(for: DicomTag.rows.rawValue) != nil, intValue(for: DicomTag.columns.rawValue) != nil else {
            return false
        }
        return offset > 0
            || synchronized { tagMetadataCache[DicomTag.floatPixelData.rawValue] != nil
                || tagMetadataCache[DicomTag.doubleFloatPixelData.rawValue] != nil }
            || !info(for: DicomTag.pixelDataProviderURL.rawValue).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
