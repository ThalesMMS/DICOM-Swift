//
//  DicomTranscodeEngineTests.swift
//  DicomCoreTests
//
//  Executable transcode plans, bounded streaming execution, RLE encoding, rewrap and provenance
//  (#2325).
//
//  Thales Matheus Mendonça Santos — September 2026
//

import DicomCodecs
import DicomCore
import DicomTestSupport
import Foundation
import XCTest

/// Executable transcode plans, bounded streaming execution, RLE encoding, rewrap and provenance (#2325).
final class DicomTranscodeEngineTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("transcode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func str(_ tag: DicomTag, _ vr: DicomVR, _ values: [String]) -> DicomDataElement { DicomDataElement(tag: tag.rawValue, vr: vr, value: .strings(values)) }
    private func num(_ tag: DicomTag, _ value: UInt) -> DicomDataElement { DicomDataElement(tag: tag.rawValue, vr: .US, value: .unsignedIntegers([value])) }

    /// 6×4 frames; 16-bit signed MONOCHROME2 by default, RGB 8-bit or MONOCHROME1 8-bit on request.
    private func source(frames: Int, rgb: Bool = false, monochrome1: Bool = false, syntax: DicomTransferSyntax = .explicitVRLittleEndian) throws -> Data {
        let rows = 4, columns = 6
        var pixels = Data()
        for frame in 0..<frames {
            for pixel in 0..<(rows * columns) {
                if rgb {
                    let red = UInt8((pixel * 3 + frame) & 0xFF)
                    let green = UInt8((pixel * 5) & 0xFF)
                    let blue: UInt8 = pixel < 12 ? 7 : 200
                    pixels.append(contentsOf: [red, green, blue])
                } else if monochrome1 {
                    pixels.append(UInt8((pixel * 11 + frame * 3) & 0xFF))
                } else {
                    let raw: Int = pixel * 97 - 1000 + frame * 13
                    let pattern = UInt16(bitPattern: Int16(truncatingIfNeeded: raw))
                    pixels.append(UInt8(pattern & 0xFF))
                    pixels.append(UInt8(pattern >> 8))
                }
            }
        }
        let dataSet = DicomDataSet(elements: [
            str(.sopClassUID, .UI, ["1.2.840.10008.5.1.4.1.1.7"]), str(.sopInstanceUID, .UI, ["2.25.23409001"]),
            str(.studyInstanceUID, .UI, ["2.25.23409002"]), str(.seriesInstanceUID, .UI, ["2.25.23409003"]),
            str(.patientName, .PN, ["Transcode^Case"]), str(.patientID, .LO, ["T-1"]), str(.modality, .CS, ["OT"]),
            str(.imageType, .CS, ["ORIGINAL", "PRIMARY"]), str(.instanceNumber, .IS, ["1"]), str(.numberOfFrames, .IS, [String(frames)]),
            num(.rows, UInt(rows)), num(.columns, UInt(columns)), num(.samplesPerPixel, rgb ? 3 : 1),
            str(.photometricInterpretation, .CS, [rgb ? "RGB" : (monochrome1 ? "MONOCHROME1" : "MONOCHROME2")]),
            num(.bitsAllocated, rgb || monochrome1 ? 8 : 16), num(.bitsStored, rgb || monochrome1 ? 8 : 16), num(.highBit, rgb || monochrome1 ? 7 : 15),
            num(.pixelRepresentation, rgb || monochrome1 ? 0 : 1)
        ] + (rgb ? [num(.planarConfiguration, 0)] : []) + [
            DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: rgb || monochrome1 ? .OB : .OW, value: .bytes(pixels))
        ])
        return try DicomDataSetWriter.part10Data(from: dataSet, options: .init(transferSyntax: syntax))
    }

    private func decodedFrames(_ data: Data) throws -> [Data] {
        let decoder = try DCMDecoder(data: data)
        let reader = DicomDecodedFrameReader(decoder: decoder)
        return try (0..<max(1, reader.frameCount)).map { index -> Data in
            switch try reader.frame(at: index).pixels {
            case .gray16(let values), .rgb16(let values): return values.withUnsafeBufferPointer { Data(buffer: $0) }
            case .gray8(let values): return Data(values)
            case .rgb8(let values): return Data(values)
            }
        }
    }

    private func pixelRegion(_ data: Data) throws -> Data? {
        let decoder = try DCMDecoder(data: data)
        return DicomPart10PixelDataPreserver.rawEncapsulatedPixelDataRegion(from: decoder)
    }

    // MARK: - RLE

    func test_rle_encoderRoundTripsThroughTheDecoderWithinAnnexGRules() throws {
        var storedBytes: [UInt8] = []
        for index in 0..<(6 * 4 * 2) { storedBytes.append(UInt8((index / 7) & 0xFF)) }
        let stored = Data(storedBytes)
        let frame = try DicomRLECodec.encodeFrame(stored, width: 6, height: 4, samplesPerPixel: 1, bytesPerSample: 2)
        let inspection = try DicomRLECodec.inspect(frame, width: 6, height: 4)
        XCTAssertEqual(inspection.segmentCount, 2)
        XCTAssertFalse(inspection.runsCrossRowBoundaries)
        XCTAssertFalse(inspection.oddSegmentLength)
        let segments = try DicomRLECodec.decodeSegments(frame, width: 6, height: 4)
        let bytes = [UInt8](stored)
        var msb: [UInt8] = [], lsb: [UInt8] = []
        for index in 0..<(bytes.count / 2) { lsb.append(bytes[index * 2]); msb.append(bytes[index * 2 + 1]) }
        XCTAssertEqual(segments[0], msb, "MSB plane first")
        XCTAssertEqual(segments[1], lsb)
        XCTAssertThrowsError(try DicomRLECodec.encodeFrame(stored, width: 6, height: 4, samplesPerPixel: 3, bytesPerSample: 2))
        XCTAssertThrowsError(try DicomRLECodec.encodeFrame(Data([1, 2, 3]), width: 6, height: 4, samplesPerPixel: 1, bytesPerSample: 2))
        // Literal and replicate runs longer than 128 are split, all rows independent.
        var longBytes: [UInt8] = []
        for index in 0..<(300 * 2) { longBytes.append(index < 300 ? 7 : UInt8(index & 0x7F)) }
        let long = Data(longBytes)
        let packed = try DicomRLECodec.encodeFrame(long, width: 300, height: 2, samplesPerPixel: 1, bytesPerSample: 1)
        XCTAssertEqual(try DicomRLECodec.decodeSegments(packed, width: 300, height: 2)[0], [UInt8](long))
    }

    func test_rle_transcodeRoutesPreserveStoredValuesForGrayAndColor() async throws {
        for (label, data) in [("gray16", try source(frames: 3)), ("rgb", try source(frames: 2, rgb: true)), ("mono1", try source(frames: 2, monochrome1: true))] {
            let compressed = try DicomTranscoder().transcode(data, to: .rleLossless)
            let decoder = try DCMDecoder(data: compressed)
            XCTAssertEqual(decoder.info(for: .transferSyntaxUID), DicomTransferSyntax.rleLossless.rawValue, label)
            XCTAssertEqual(try decodedFrames(compressed), try decodedFrames(data), label)
            XCTAssertEqual(decoder.info(for: .sopInstanceUID), "2.25.23409001", "\(label): reversible keeps identity")
            let asyncCompressed = try await DicomTranscoder().transcode(data, to: .rleLossless, intent: .reversible)
            XCTAssertEqual(try decodedFrames(asyncCompressed), try decodedFrames(data), label)
            let back = try DicomTranscoder().transcode(compressed, to: .explicitVRLittleEndian)
            XCTAssertEqual(try decodedFrames(back), try decodedFrames(data), label)
            let toJLS = try await DicomTranscoder().transcode(compressed, to: .jpegLSLossless, intent: .reversible)
            XCTAssertEqual(try decodedFrames(toJLS), try decodedFrames(data), "\(label): RLE → JPEG-LS through decode and encode")
        }
        XCTAssertThrowsError(try DicomTranscoder().plan(try source(frames: 1), to: .rleLossless, intent: .irreversible(quality: 0.5)))
    }

    // MARK: - Plans

    func test_plan_describesEveryRouteKindAndCost() throws {
        let native = try source(frames: 3)
        let transcoder = DicomTranscoder()
        let rewrite = try transcoder.plan(native, to: .implicitVRLittleEndian)
        XCTAssertEqual(rewrite.kind, .rewriteDataset)
        XCTAssertEqual(rewrite.steps, [.carryDataset])
        XCTAssertFalse(rewrite.isStreamable)
        let deflate = try transcoder.plan(native, to: .deflatedExplicitVRLittleEndian)
        XCTAssertEqual(deflate.steps, [.carryDataset, .deflateDataset])
        let same = try transcoder.plan(native, to: .explicitVRLittleEndian)
        XCTAssertEqual(same.kind, .passThrough)
        let rle = try transcoder.plan(native, to: .rleLossless)
        XCTAssertEqual(rle.kind, .encode)
        XCTAssertEqual(rle.steps, [.carryDataset, .encodeFrames(frames: 3, codec: "rle"), .encapsulate(offsetTables: .basic)])
        XCTAssertTrue(rle.isStreamable)
        XCTAssertEqual(rle.cost.frameCount, 3)
        XCTAssertEqual(rle.cost.decodedFrameBytes, 48)
        XCTAssertEqual(rle.cost.sourceFrameByteCounts, [48, 48, 48])
        XCTAssertEqual(rle.cost.workingSetBytes, 48 * 3)
        XCTAssertEqual(rle.frameFormat?.bitsAllocated, 16)
        XCTAssertEqual(rle.frameFormat?.isEncapsulated, false)
        XCTAssertFalse(rle.assignsNewSOPInstanceUID)
        let compressed = try transcoder.transcode(native, to: .rleLossless)
        let decode = try transcoder.plan(compressed, to: .explicitVRLittleEndian)
        XCTAssertEqual(decode.kind, .decode)
        XCTAssertEqual(decode.steps, [.carryDataset, .decodeFrames(frames: 3, codec: "rle"), .writeNativePixels(frames: 3)])
        XCTAssertEqual(decode.cost.sourceFrameByteCounts.count, 3)
        XCTAssertTrue(decode.cost.sourceFrameByteCounts.allSatisfy { $0 > 64 && $0 < 200 })
        let across = try transcoder.plan(compressed, to: .jpegLSLossless)
        XCTAssertEqual(across.kind, .transcode)
        XCTAssertEqual(across.steps.count, 4)
        let passthrough = try transcoder.plan(compressed, to: .rleLossless)
        XCTAssertEqual(passthrough.kind, .passThrough)
        XCTAssertEqual(passthrough.steps, [.carryDataset, .copyEncapsulatedRegion(frames: 3)])
        let lossy = try transcoder.plan(native, to: .jpegLSNearLossless, intent: .jpegLSNearLossless(near: 2))
        XCTAssertEqual(lossy.kind, .encode)
        XCTAssertTrue(lossy.assignsNewSOPInstanceUID)
        XCTAssertEqual(lossy.steps.suffix(2), [.assignNewSOPInstanceUID, .recordLossHistory(method: "ISO_14495_1")])
        XCTAssertThrowsError(try transcoder.plan(native, to: .jpegLSNearLossless, intent: .reversible), "NEAR without explicit intent")
        XCTAssertThrowsError(try transcoder.plan(native, to: .explicitVRLittleEndian, intent: .irreversible(quality: 0.5)), "loss intent for native output")
        let noPixels = try DicomDataSetWriter.part10Data(from: DicomDataSet(elements: [str(.sopClassUID, .UI, ["1.2.840.10008.5.1.4.1.1.88.11"]), str(.sopInstanceUID, .UI, ["2.25.1"])]))
        XCTAssertEqual(try transcoder.plan(noPixels, to: .implicitVRLittleEndian).cost.frameCount, 0)
    }

    // MARK: - Counts and sizes the source cannot back

    func test_declaredFramesBeyondThePixelData_areRefusedByEveryRoute() async throws {
        let transcoder = DicomTranscoder()
        let native = try source(frames: 2)
        let rle = try transcoder.transcode(native, to: .rleLossless)
        for (data, syntax) in [(native, DicomTransferSyntax.explicitVRLittleEndian), (rle, .rleLossless)] {
            var dataSet = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: data))
            for declared in ["3000000000", "999999999999"] {
                dataSet.set(str(.numberOfFrames, .IS, [declared]))
                let forged = try DicomDataSetWriter.part10Data(from: dataSet, options: .init(transferSyntax: syntax))
                for destination in [DicomTransferSyntax.explicitVRLittleEndian, .implicitVRLittleEndian, .jpeg2000Lossless, .rleLossless] {
                    let label = "\(syntax) to \(destination), \(declared) frames"
                    let plan = try transcoder.plan(forged, to: destination)
                    XCTAssertEqual(plan.cost.frameCount, 2, label)
                    XCTAssertEqual(plan.cost.sourceFrameByteCounts.count, 2, label)
                    do {
                        _ = try await DicomCodecWorkflowEngine().transcode(forged, to: destination)
                        XCTFail("\(label) was written")
                    } catch {
                        XCTAssertTrue(error is DicomCodecWorkflowError, "\(label): \(error)")
                    }
                }
                XCTAssertThrowsError(try transcoder.transcode(forged, to: .deflatedImageFrameCompression), "\(syntax), \(declared) frames")
            }
        }
    }

    /// Three 16-bit frames of synthetic Rows and Columns: 26754 a side is 4,294,659,096 bytes and 26755 passes the 32 bits
    /// of a native value length (issue #4339).
    func test_decodedFramesLongerThanAPixelDataValue_areRefusedByThePlan() async throws {
        let transcoder = DicomTranscoder()
        for syntax in [DicomTransferSyntax.rleLossless, .deflatedImageFrameCompression] {
            var dataSet = try DicomPart10PixelDataPreserver.dataSet(
                from: DCMDecoder(data: transcoder.transcode(try source(frames: 3), to: syntax)))
            func forged(side: UInt) throws -> Data {
                dataSet.set(num(.rows, side))
                dataSet.set(num(.columns, side))
                return try DicomDataSetWriter.part10Data(from: dataSet, options: .init(transferSyntax: syntax))
            }
            let fitting = try transcoder.plan(try forged(side: 26_754), to: .explicitVRLittleEndian)
            XCTAssertEqual(fitting.kind, .decode, syntax.rawValue)
            XCTAssertEqual(fitting.cost.decodedFrameBytes * fitting.cost.frameCount, 4_294_659_096, syntax.rawValue)

            let tooLong = try forged(side: 26_755)
            for destination in [DicomTransferSyntax.explicitVRLittleEndian, .implicitVRLittleEndian, .deflatedExplicitVRLittleEndian] {
                let label = "\(syntax.rawValue) to \(destination.rawValue)"
                func assertRefused(_ operation: () throws -> Void) {
                    XCTAssertThrowsError(try operation(), label) { error in
                        guard case DicomTranscoder.TranscodeError.unsupportedPixelShape = error else { return XCTFail("\(label): \(error)") }
                    }
                }
                assertRefused { _ = try transcoder.plan(tooLong, to: destination) }
                // The synchronous in-memory route.
                if destination == .explicitVRLittleEndian { assertRefused { _ = try transcoder.transcode(tooLong, to: destination) } }
                XCTAssertFalse(try transcoder.preflight(tooLong, to: destination, verifyDecodedPixels: false).canExecute, label)
                do {
                    _ = try await DicomCodecWorkflowEngine().transcode(tooLong, to: destination)
                    XCTFail("\(label) was written")
                } catch {
                    guard case DicomCodecWorkflowError.unsupported = error else { return XCTFail("\(label): \(error)") }
                }
            }
        }
    }

    // MARK: - Streaming execution

    func test_execute_rejectsMismatchedSourceBeforePublishing() async throws {
        let transcoder = DicomTranscoder()
        let input = try source(frames: 1)
        let plan = try transcoder.plan(input, to: .rleLossless)
        var geometry = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: input))
        geometry.set(num(.rows, 3))
        geometry.set(num(.columns, 8))
        let mismatches = [
            ("frame count", try source(frames: 2)),
            ("geometry", try DicomDataSetWriter.part10Data(from: geometry)),
            ("transfer syntax", try source(frames: 1, syntax: .implicitVRLittleEndian))
        ]
        let destination = directory.appendingPathComponent("preserved.dcm")
        let original = Data("existing artifact".utf8)
        for (label, data) in mismatches {
            try original.write(to: destination)
            do {
                _ = try await transcoder.execute(plan, source: data, destinationURL: destination)
                XCTFail("Executed a plan with a different \(label)")
            } catch {
                XCTAssertEqual(error as? DicomTranscoder.ExecutionError, .sourcePlanMismatch, label)
            }
            XCTAssertEqual(try Data(contentsOf: destination), original, label)
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: directory.path)
                .contains { $0.hasPrefix(".") }, label)
        }
    }

    func test_execute_retainsRawOddCodestreamsAndPadsOnlyFragments() async throws {
        let transcoder = DicomTranscoder()
        let input = try source(frames: 2)
        let plan = try transcoder.plan(input, to: .jpegLSLossless)
        let result = try await transcoder.execute(plan, source: input, retainEncodedFrames: true)
        let encoded = try XCTUnwrap(result.encodedFrames)
        let output = try XCTUnwrap(result.data)
        let decoder = try DCMDecoder(data: output)
        let descriptor = try XCTUnwrap(decoder.encapsulatedPixelDataDescriptor)
        let reader = try DicomEncapsulatedPixelFrameReader(descriptor: descriptor, fileData: output)
        XCTAssertEqual(encoded.codestreams.count, 2)
        XCTAssertEqual(result.frames.map(\.outputBytes), encoded.codestreams.map(\.count))
        for (index, codestream) in encoded.codestreams.enumerated() {
            XCTAssertFalse(codestream.count.isMultiple(of: 2), "Fixture exercises an odd encoded byte count")
            XCTAssertEqual(Array(codestream.suffix(2)), [0xFF, 0xD9], "Retained JPEG-LS ends at EOI")
            var fragment = codestream
            fragment.append(0)
            XCTAssertEqual(try reader.frame(at: index).data, fragment, "Only the DICOM fragment is padded")
        }
        XCTAssertEqual(encoded.encodedByteCount, result.frames.reduce(0) { $0 + $1.outputBytes })
    }

    func test_execute_streamsFrameByFrameAndMatchesTheInMemoryEngine() async throws {
        let transcoder = DicomTranscoder()
        let gray = try source(frames: 3), rgb = try source(frames: 2, rgb: true)
        for (label, data, destination) in [("rle", gray, DicomTransferSyntax.rleLossless), ("rle-rgb", rgb, .rleLossless), ("jls", gray, .jpegLSLossless), ("j2k", gray, .jpeg2000Lossless)] {
            let plan = try transcoder.plan(data, to: destination)
            XCTAssertTrue(plan.isStreamable, label)
            let output = directory.appendingPathComponent("\(label).dcm")
            let box = ProgressBox()
            let result = try await transcoder.execute(plan, source: data, destinationURL: output, retainEncodedFrames: true) { update in
                box.append(update)
            }
            let updates = box.updates
            XCTAssertEqual(result.outputURL, output, label)
            XCTAssertNil(result.data)
            XCTAssertEqual(result.frames.count, plan.cost.frameCount, label)
            XCTAssertEqual(updates.map(\.framesCompleted), Array(1...plan.cost.frameCount), label)
            XCTAssertTrue(updates.map(\.bytesWritten).elementsEqual(updates.map(\.bytesWritten).sorted()), label)
            XCTAssertLessThanOrEqual(result.observed.peakWorkingSetBytes, plan.cost.workingSetBytes + plan.cost.decodedFrameBytes, label)
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: directory.path).contains { $0.hasPrefix(".") }, label)
            let streamed = try Data(contentsOf: output)
            let inMemory = try await transcoder.execute(plan, source: data)
            XCTAssertEqual(streamed, inMemory.data, "\(label): streaming and memory produce the same bytes")
            XCTAssertEqual(try decodedFrames(streamed), try decodedFrames(data), label)
            XCTAssertEqual(try DCMDecoder(data: streamed).info(for: .transferSyntaxUID), destination.rawValue, label)
            XCTAssertEqual(result.encodedFrames?.codestreams.count, plan.cost.frameCount, label)
            XCTAssertEqual(result.sopInstanceUID, "2.25.23409001", label)
            let legacy = try await transcoder.transcode(data, to: destination, intent: .reversible)
            let legacySet = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: legacy))
            let streamedSet = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: streamed))
            let diff = DicomDataSetDiff.compare(legacySet, streamedSet, options: .init(ignoresFileMeta: false))
            XCTAssertTrue(diff.isEmpty, "\(label): same dataset as the legacy path: \(diff.changes)")
        }
        // Decode streaming: RLE → native, native pixel length written up front.
        let compressed = try transcoder.transcode(gray, to: .rleLossless)
        let decodePlan = try transcoder.plan(compressed, to: .explicitVRLittleEndian)
        let decoded = try await transcoder.execute(decodePlan, source: compressed, destinationURL: directory.appendingPathComponent("native.dcm"))
        let decodedBytes = try Data(contentsOf: decoded.outputURL!)
        XCTAssertEqual(try decodedFrames(decodedBytes), try decodedFrames(gray))
        let legacyDecoded = try transcoder.transcode(compressed, to: .explicitVRLittleEndian)
        XCTAssertEqual(decodedBytes, legacyDecoded)
        // Passthrough streaming copies the encapsulated region byte for byte.
        let passPlan = try transcoder.plan(compressed, to: .rleLossless)
        let passed = try await transcoder.execute(passPlan, source: compressed)
        XCTAssertEqual(try pixelRegion(passed.data!), try pixelRegion(compressed))
        XCTAssertEqual(passed.data, compressed)
        // Compressed → deflate decodes and deflates the dataset.
        let rleToDeflate = try await transcoder.transcode(compressed, to: .deflatedExplicitVRLittleEndian, intent: .reversible)
        XCTAssertEqual(try DCMDecoder(data: rleToDeflate).info(for: .transferSyntaxUID), DicomTransferSyntax.deflatedExplicitVRLittleEndian.rawValue)
        XCTAssertEqual(try decodedFrames(rleToDeflate), try decodedFrames(gray))
        XCTAssertEqual(try transcoder.plan(compressed, to: .deflatedExplicitVRLittleEndian).steps.last, .deflateDataset)
        // Non-streamable routes still publish atomically through the fallback.
        let deflatePlan = try transcoder.plan(gray, to: .deflatedExplicitVRLittleEndian)
        let deflated = try await transcoder.execute(deflatePlan, source: gray, destinationURL: directory.appendingPathComponent("deflate.dcm"))
        let deflatedBytes = try Data(contentsOf: deflated.outputURL!)
        XCTAssertEqual(try DCMDecoder(data: deflatedBytes).info(for: .transferSyntaxUID), DicomTransferSyntax.deflatedExplicitVRLittleEndian.rawValue)
        XCTAssertEqual(try decodedFrames(deflatedBytes), try decodedFrames(gray))
    }

    /// Issue #4338: private elements after Pixel Data go through every route, streamed or in memory.
    func test_everyRoute_keepsTheElementsAfterPixelData() async throws {
        let transcoder = DicomTranscoder()
        let movieGroup = [
            DicomDataElement(tag: 0x7FE1_0010, vr: .LO, value: .strings(["GEMS_Ultrasound_MovieGroup_001"])),
            DicomDataElement(tag: 0x7FE1_1057, vr: .LT, value: .strings(["Fluxo a\u{E9}reo"])),
            DicomDataElement(tag: 0x7FE1_1060, vr: .OB, value: .bytes(Data((0..<200).map { UInt8($0) })))
        ]
        var dataSet = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: try source(frames: 2)))
        dataSet.set(str(.specificCharacterSet, .CS, ["ISO_IR 100"]))
        for element in movieGroup { dataSet.set(element) }
        let native = try DicomDataSetWriter.part10Data(from: dataSet)
        func trailing(_ file: Data) throws -> [DicomDataElement] {
            try DicomDataSetParser.dataSet(from: file, startingAt: DicomPart10FileMetaParser.parse(file).dataSetOffset)
                .elements.filter { $0.tag > DicomTag.pixelData.rawValue }
        }
        XCTAssertEqual(try trailing(native), movieGroup)

        var compressed: [DicomTransferSyntax: Data] = [:]
        for destination in [DicomTransferSyntax.rleLossless, .jpegLSLossless, .jpeg2000Lossless, .deflatedImageFrameCompression] {
            let streamed = try await transcoder.execute(try transcoder.plan(native, to: destination), source: native)
            let output = try XCTUnwrap(streamed.data)
            XCTAssertEqual(try trailing(output), movieGroup, "\(destination)")
            let inMemory = try await transcoder.transcode(native, to: destination, intent: .reversible)
            XCTAssertEqual(try trailing(inMemory), movieGroup, "\(destination) in memory")
            compressed[destination] = output
        }
        for (syntax, file) in compressed {
            let plan = try transcoder.plan(file, to: .explicitVRLittleEndian)
            let decoded = try await transcoder.execute(plan, source: file)
            let output = try XCTUnwrap(decoded.data)
            XCTAssertEqual(try trailing(output), movieGroup, "\(syntax) to native")
            XCTAssertEqual(try decodedFrames(output), try decodedFrames(native), "\(syntax) to native")
            XCTAssertEqual(try trailing(try transcoder.transcode(file, to: .explicitVRLittleEndian)), movieGroup, "\(syntax) in memory")
            let same = try await transcoder.execute(try transcoder.plan(file, to: syntax), source: file)
            XCTAssertEqual(try trailing(try XCTUnwrap(same.data)), movieGroup, "\(syntax) passed through")
        }
        let lossless = try XCTUnwrap(compressed[.jpeg2000Lossless])
        let rewrap = try transcoder.plan(lossless, to: .jpeg2000)
        XCTAssertEqual(rewrap.kind, .rewrap)
        let rewrapped = try await transcoder.execute(rewrap, source: lossless)
        XCTAssertEqual(try trailing(try XCTUnwrap(rewrapped.data)), movieGroup)
        // The last element ends after the file does: nothing is written without it.
        let cut = Data(native.dropLast(10))
        do {
            _ = try await transcoder.execute(try transcoder.plan(cut, to: .rleLossless), source: cut)
            XCTFail("a file was written without its last element")
        } catch {
            XCTAssertEqual(error as? DicomPart10RewriteError, .elementAfterPixelDataUnreadable)
        }
        // More frames declared than the Pixel Data has: the third would be made of the elements' bytes.
        dataSet.set(str(.numberOfFrames, .IS, ["3"]))
        let overrun = try DicomDataSetWriter.part10Data(from: dataSet)
        do {
            _ = try await transcoder.execute(try transcoder.plan(overrun, to: .rleLossless), source: overrun)
            XCTFail("the elements after Pixel Data were compressed as a frame")
        } catch {
            XCTAssertEqual(error as? DicomPart10RewriteError, .elementAfterPixelDataUnreadable)
        }
    }

    /// Issue #4422: the sizes of the groups in the source's encoding are not those of the converted file.
    func test_everyRoute_leavesOutTheGroupLengthsOfTheSource() async throws {
        let transcoder = DicomTranscoder()
        func length(_ group: Int) -> DicomDataElement { DicomDataElement(tag: group << 16, vr: .UL, value: .unsignedIntegers([42])) }
        var dataSet = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: try source(frames: 2)))
        for group in [0x0008, 0x0010, 0x0028] { dataSet.set(length(group)) }
        dataSet.set(DicomDataElement(tag: 0x0008_1140, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: DicomDataSet(elements: [
            length(0x0008), str(.referencedSOPInstanceUID, .UI, ["2.25.44220001"])
        ]))])))
        let implicit = try DicomDataSetWriter.part10Data(from: dataSet, options: .init(transferSyntax: .implicitVRLittleEndian))
        XCTAssertNotNil(try DCMDecoder(data: implicit).dataSet[0x0028_0000])

        func check(_ file: Data, _ label: String) throws {
            let written = try DCMDecoder(data: file).dataSet
            XCTAssertEqual(written.elements.filter { $0.element == 0 && $0.group != 0x0002 }.map(\.tag), [], label)
            let item = try XCTUnwrap(written.sequenceItems(for: 0x0008_1140).first, label)
            XCTAssertEqual(item.dataSet.elements.map(\.tag), [DicomTag.referencedSOPInstanceUID.rawValue], label)
            XCTAssertEqual(try decodedFrames(file), try decodedFrames(implicit), label)
        }
        for destination in [DicomTransferSyntax.explicitVRLittleEndian, .rleLossless, .jpegLSLossless, .deflatedImageFrameCompression] {
            let streamed = try await transcoder.execute(try transcoder.plan(implicit, to: destination), source: implicit)
            let output = try XCTUnwrap(streamed.data)
            try check(output, "\(destination)")
            try check(try await transcoder.transcode(implicit, to: destination, intent: .reversible), "\(destination) in memory")
        }
        // From a compressed file, which has them in Explicit VR.
        let compressed = try transcoder.transcode(implicit, to: .rleLossless)
        var encapsulated = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: compressed))
        encapsulated.set(length(0x0028))
        let rle = try DicomDataSetWriter.part10Data(from: encapsulated, options: .init(transferSyntax: .rleLossless))
        for destination in [DicomTransferSyntax.explicitVRLittleEndian, .rleLossless] {
            let streamed = try await transcoder.execute(try transcoder.plan(rle, to: destination), source: rle)
            try check(try XCTUnwrap(streamed.data), "RLE to \(destination)")
        }
    }

    /// Issue #4492: samples whose top bit is not the last of the stored ones are written at bit 0, and High Bit says so.
    func test_samplesAboveBitZero_areWrittenAtBitZeroUnderTheirHighBit() async throws {
        let transcoder = DicomTranscoder()
        func highBit(_ file: Data) throws -> Int? { try DCMDecoder(data: file).dataSet.int(for: .highBit) }
        func samples(_ file: Data) throws -> [Data] {
            let reader = DicomDecodedFrameReader(decoder: try DCMDecoder(data: file))
            return try (0..<reader.frameCount).map { try reader.frame(at: $0).storedSampleData() }
        }
        for pixelRepresentation in [UInt(0), 1] {
            var words = Data()
            for value in 0..<24 {
                let word = UInt16(truncatingIfNeeded: (value * 83 - (pixelRepresentation == 1 ? 1900 : 0)) << 4)
                words.append(contentsOf: [UInt8(word & 0xFF), UInt8(word >> 8)])
            }
            var dataSet = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: source(frames: 1)))
            for (tag, value) in [(DicomTag.bitsStored, UInt(12)), (.highBit, 15), (.pixelRepresentation, pixelRepresentation)] {
                dataSet.set(num(tag, value))
            }
            dataSet.set(DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OW, value: .bytes(words)))
            let native = try DicomDataSetWriter.part10Data(from: dataSet)
            let fragment = try DicomRLECodec.encodeFrame(words, width: 6, height: 4, samplesPerPixel: 1, bytesPerSample: 2)
            dataSet.set(DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OB, value: .bytes(DicomInstanceSplitter.encapsulate(fragment))))
            let rle = try DicomDataSetWriter.part10Data(from: dataSet, options: .init(transferSyntax: .rleLossless))
            let expected = try samples(native)
            XCTAssertEqual(expected.first?.prefix(4), pixelRepresentation == 0 ? Data([0, 0, 83, 0]) : Data([0x94, 0xF8, 0xE7, 0xF8]))
            XCTAssertEqual(try samples(rle), expected)

            for (input, destination) in [(native, DicomTransferSyntax.rleLossless), (rle, .explicitVRLittleEndian),
                                         (rle, .implicitVRLittleEndian), (rle, .deflatedImageFrameCompression)] {
                let label = "to \(destination), Pixel Representation \(pixelRepresentation)"
                let streamed = try await transcoder.execute(try transcoder.plan(input, to: destination), source: input).data
                let inMemory = try await transcoder.transcode(input, to: destination, intent: .reversible)
                for output in [try XCTUnwrap(streamed), inMemory] {
                    XCTAssertEqual(try highBit(output), 11, label)
                    XCTAssertEqual(try samples(output), expected, label)
                }
                XCTAssertEqual(try DCMDecoder(data: XCTUnwrap(streamed)).dataSetWithoutPixelData,
                               try DCMDecoder(data: inMemory).dataSetWithoutPixelData, label)
            }
            // These copy the words as they are.
            for destination in [DicomTransferSyntax.implicitVRLittleEndian, .deflatedImageFrameCompression] {
                let copied = try transcoder.transcode(native, to: destination)
                XCTAssertEqual(try highBit(copied), 15, "\(destination)")
                XCTAssertEqual(try samples(copied), expected, "\(destination)")
            }
        }
    }

    /// Issue #4367: the compressed image of a Sequence Item is decoded for another codec. One that cannot be decoded
    /// takes the icon with it, which is reported, and stops the conversion in any other sequence.
    func test_conversion_decodesTheCompressedImageOfASequenceItem() async throws {
        let transcoder = DicomTranscoder()
        let native = try source(frames: 1, monochrome1: true)
        let nativePixels = try XCTUnwrap(DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: native))[.pixelData]?.bytesValue)
        let image = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: transcoder.transcode(native, to: .rleLossless)))
        let fragments = try XCTUnwrap(image[.pixelData]?.bytesValue)
        func file(_ tag: Int, fragments: Data) throws -> Data {
            var item = DicomDataSet(elements: image.elements.filter { $0.group == 0x0028 && $0.tag != DicomTag.numberOfFrames.rawValue })
            item.set(DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OB, value: .bytes(fragments), hasUndefinedLengthFragments: true))
            var dataSet = image
            if tag == 0x0009_1001 { dataSet.set(DicomDataElement(tag: 0x0009_0010, vr: .LO, value: .strings(["ISIS TEST"]))) }
            dataSet.set(DicomDataElement(tag: tag, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: item)])))
            return try DicomDataSetWriter.part10Data(from: dataSet, options: .init(transferSyntax: .rleLossless))
        }
        func nestedPixels(_ data: Data, _ tag: Int) throws -> DicomDataElement? {
            try DCMDecoder(data: data).dataSet[tag]?.sequenceItems.first?.dataSet[.pixelData]
        }
        let broken = DicomInstanceSplitter.encapsulate(Data([1, 2, 3, 4]))

        for tag in [0x0088_0200, 0x0009_1001] {
            let input = try file(tag, fragments: fragments)
            for destination in [DicomTransferSyntax.explicitVRLittleEndian, .jpegLSLossless, .jpeg2000Lossless] {
                let streamed = try await transcoder.execute(try transcoder.plan(input, to: destination), source: input)
                let inMemory = try await transcoder.transcode(input, to: destination, intent: .reversible)
                for output in [try XCTUnwrap(streamed.data), inMemory] {
                    let pixels = try XCTUnwrap(try nestedPixels(output, tag), "\(destination)")
                    XCTAssertEqual(pixels.value, .bytes(nativePixels), "\(destination)")
                    XCTAssertFalse(pixels.hasUndefinedLengthFragments, "\(destination)")
                }
            }
            let same = try await transcoder.execute(try transcoder.plan(input, to: .rleLossless), source: input)
            XCTAssertEqual(try nestedPixels(try XCTUnwrap(same.data), tag)?.value, .bytes(fragments))
        }

        let removed = try await DicomCodecWorkflowEngine().transcode(try file(0x0088_0200, fragments: broken), to: .explicitVRLittleEndian)
        XCTAssertFalse(try DCMDecoder(data: removed.data).dataSet.contains(0x0088_0200))
        XCTAssertTrue(removed.report.diagnostics.contains { $0.code == "codec.transcode.iconImageRemoved" })
        let kept = try await DicomCodecWorkflowEngine().transcode(try file(0x0088_0200, fragments: fragments), to: .explicitVRLittleEndian)
        XCTAssertFalse(kept.report.diagnostics.contains { $0.code == "codec.transcode.iconImageRemoved" })

        let refused = try file(0x0009_1001, fragments: broken)
        do {
            _ = try await transcoder.transcode(refused, to: .explicitVRLittleEndian, intent: .reversible)
            XCTFail("a private image was lost")
        } catch {
            guard case .unsupportedPixelShape(let reason)? = error as? DicomTranscoder.TranscodeError else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertTrue(reason.contains("(0009,1001)"), reason)
        }
    }

    /// Issue #4492: the decoded image of an item has its samples at bit 0, and the item's High Bit says so.
    func test_conversion_describesTheSamplesOfASequenceItemThatItMovesToBitZero() async throws {
        let transcoder = DicomTranscoder()
        let values = (0..<24).map { UInt16($0 * 83) }
        func bytes(_ words: [UInt16]) -> Data { Data(words.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }) }
        var image = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: source(frames: 1)))
        for (tag, value) in [(DicomTag.bitsStored, UInt(12)), (.highBit, 15), (.pixelRepresentation, 0)] { image.set(num(tag, value)) }
        let fragment = try DicomRLECodec.encodeFrame(bytes(values.map { $0 << 4 }), width: 6, height: 4, samplesPerPixel: 1, bytesPerSample: 2)
        image.set(DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OB, value: .bytes(DicomInstanceSplitter.encapsulate(fragment)),
                                   hasUndefinedLengthFragments: true))
        var dataSet = image
        let item = DicomDataSet(elements: image.elements.filter {
            ($0.group == 0x0028 || $0.group == 0x7FE0) && $0.tag != DicomTag.numberOfFrames.rawValue
        })
        dataSet.set(DicomDataElement(tag: 0x0088_0200, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: item)])))
        let input = try DicomDataSetWriter.part10Data(from: dataSet, options: .init(transferSyntax: .rleLossless))
        let streamed = try await transcoder.execute(try transcoder.plan(input, to: .explicitVRLittleEndian), source: input).data
        for output in [try XCTUnwrap(streamed), try transcoder.transcode(input, to: .explicitVRLittleEndian)] {
            let converted = try XCTUnwrap(DCMDecoder(data: output).dataSet[0x0088_0200]?.sequenceItems.first?.dataSet)
            XCTAssertEqual(converted[.pixelData]?.bytesValue, bytes(values))
            XCTAssertEqual(converted.int(for: .highBit), 11)
            XCTAssertEqual(converted.int(for: .bitsStored), 12)
            XCTAssertEqual(converted.int(for: .bitsAllocated), 16)
        }
    }

    /// Issue #4341: the bytes of a damaged sequence are in the encoding of their file, so another syntax is refused.
    func test_conversion_ofAFileWithADamagedSequence_isRefusedAndTheSameSyntaxKeepsItsBytes() async throws {
        let transcoder = DicomTranscoder()
        let input = try DicomPart10RewriterTests.damagingFirstItem(
            of: DicomDataSetWriter.part10Data(from: DicomPart10RewriterTests.nativeDataSetWithReference()))
        for destination in [DicomTransferSyntax.implicitVRLittleEndian, .deflatedExplicitVRLittleEndian, .rleLossless] {
            do {
                _ = try await transcoder.transcode(input, to: destination, intent: .reversible)
                XCTFail("\(destination)")
            } catch {
                XCTAssertEqual(error as? DicomPart10RewriteError, .unreadableSequence(tag: 0x0008_1140), "\(destination)")
            }
        }
        let same = try await transcoder.transcode(input, to: .explicitVRLittleEndian, intent: .reversible)
        let item = try XCTUnwrap(input.range(of: Data([0xFE, 0xFF, 0x00, 0xE0])))
        // The header of the sequence, that of its item, and a UI value of 14 bytes.
        XCTAssertNotNil(same.range(of: input[(item.lowerBound - 12)..<(item.lowerBound + 30)]))
    }

    /// 12-bit samples of 4 rows and 6 columns, with an overlay in bit 12, another in bit 15 and one with its own data.
    private func embeddedOverlayImage(frames: Int, overlayRows: UInt = 4) throws -> (file: Data, samples: Data, masks: [Int: [Data]]) {
        var words = Data(), samples = Data()
        var masks: [Int: [Data]] = [0x6000: [], 0x6002: []]
        for frame in 0..<frames {
            var low = Data(), high = Data()
            for pixel in 0..<24 {
                let sample = (pixel * 97 + frame * 13) % 4096
                let first = (pixel + frame).isMultiple(of: 3), second = pixel % 5 == frame
                let word = sample | (first ? 1 << 12 : 0) | (second ? 1 << 15 : 0)
                samples.append(contentsOf: [UInt8(sample & 0xFF), UInt8(sample >> 8)])
                words.append(contentsOf: [UInt8(word & 0xFF), UInt8(word >> 8)])
                low.append(first ? 1 : 0)
                high.append(second ? 1 : 0)
            }
            masks[0x6000]?.append(low)
            masks[0x6002]?.append(high)
        }
        var dataSet = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: source(frames: frames)))
        for (tag, value) in [(DicomTag.bitsStored, UInt(12)), (.highBit, 11), (.pixelRepresentation, 0)] { dataSet.set(num(tag, value)) }
        dataSet.set(DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OW, value: .bytes(words)))
        for (group, bitsAllocated, bitPosition) in [(0x6000, UInt(16), UInt(12)), (0x6002, 16, 15), (0x6004, 1, 0)] {
            func us(_ element: Int, _ value: UInt) -> DicomDataElement {
                DicomDataElement(tag: group << 16 | element, vr: .US, value: .unsignedIntegers([value]))
            }
            dataSet.set(us(0x0010, overlayRows))
            dataSet.set(us(0x0011, 6))
            dataSet.set(DicomDataElement(tag: group << 16 | 0x0040, vr: .CS, value: .strings(["G"])))
            dataSet.set(DicomDataElement(tag: group << 16 | 0x0050, vr: .SS, value: .signedIntegers([1, 1])))
            dataSet.set(us(0x0100, bitsAllocated))
            dataSet.set(us(0x0102, bitPosition))
        }
        dataSet.set(DicomDataElement(tag: 0x6004_3000, vr: .OW, value: .bytes(Data([0x0F, 0xF0, 0x55, 0]))))
        return (try DicomDataSetWriter.part10Data(from: dataSet), samples, masks)
    }

    /// Issue #3849: an overlay in spare bits of Pixel Data is shown from the compressed file, and from the file
    /// decompressed from it, on the same frames. The samples and an overlay with its own data do not change.
    func test_compression_keepsTheOverlaysInSpareBitsOfPixelData() async throws {
        let transcoder = DicomTranscoder()
        for frames in [1, 3] {
            let (little, samples, masks) = try embeddedOverlayImage(frames: frames)
            func check(_ file: Data, _ label: String) throws {
                let decoder = try DCMDecoder(data: file)
                for frame in 0..<frames {
                    let planes = decoder.overlayPlanes(forFrame: frame)
                    XCTAssertEqual(planes.map(\.group), [0x6000, 0x6002, 0x6004], label)
                    for group in [0x6000, 0x6002] {
                        XCTAssertEqual(planes.first { $0.group == group }?.mask, masks[group]?[frame], "\(label), frame \(frame)")
                    }
                }
            }
            try check(little, "source")
            let ownOverlay = try DCMDecoder(data: little).dataSet.elements.filter { $0.group == 0x6004 }
            for source in [little, try transcoder.transcode(little, to: .explicitVRBigEndian)] {
                for destination in [DicomTransferSyntax.rleLossless, .jpegLSLossless, .jpeg2000Lossless, .deflatedImageFrameCompression] {
                    let streamed = try await transcoder.execute(try transcoder.plan(source, to: destination), source: source)
                    let inMemory = try await transcoder.transcode(source, to: destination, intent: .reversible)
                    for output in [try XCTUnwrap(streamed.data), inMemory] {
                        try check(output, "\(destination)")
                        let dataSet = try DCMDecoder(data: output).dataSet
                        XCTAssertEqual(dataSet.elements.filter { $0.group == 0x6004 }, ownOverlay, "\(destination)")
                        XCTAssertEqual(dataSet.int(for: 0x6000_0015), frames > 1 ? frames : nil, "\(destination)")

                        let restored = try transcoder.transcode(output, to: .explicitVRLittleEndian)
                        try check(restored, "\(destination) decompressed")
                        if destination != .deflatedImageFrameCompression { // It carries the whole words.
                            let pixels = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: restored))[.pixelData]
                            XCTAssertEqual(pixels?.bytesValue, samples, "\(destination)")
                        }
                    }
                }
            }
        }
    }

    /// Issue #4491: the words of an RLE frame, and of a fragment with native frame bytes, can hold an overlay outside
    /// their samples too. A conversion that writes the samples only gives it as Overlay Data.
    func test_conversionOfCompressedWords_keepsTheOverlaysInTheirSpareBits() async throws {
        let transcoder = DicomTranscoder()
        let (native, samples, masks) = try embeddedOverlayImage(frames: 1)
        var dataSet = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: native))
        let words = try XCTUnwrap(dataSet[.pixelData]?.bytesValue)
        let fragments: [(DicomTransferSyntax, Data)] = [
            (.rleLossless, try DicomRLECodec.encodeFrame(words, width: 6, height: 4, samplesPerPixel: 1, bytesPerSample: 2)),
            (.encapsulatedUncompressedExplicitVRLittleEndian, words)
        ]
        for (syntax, fragment) in fragments {
            dataSet.set(DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OB, value: .bytes(DicomInstanceSplitter.encapsulate(fragment))))
            let source = try DicomDataSetWriter.part10Data(from: dataSet, options: .init(transferSyntax: syntax))
            for destination in [DicomTransferSyntax.explicitVRLittleEndian, .jpegLSLossless] {
                let label = "\(syntax) to \(destination)"
                let streamed = try await transcoder.execute(try transcoder.plan(source, to: destination), source: source).data
                let inMemory = try await transcoder.transcode(source, to: destination, intent: .reversible)
                for output in [try XCTUnwrap(streamed), inMemory] {
                    let decoder = try DCMDecoder(data: output)
                    let planes = decoder.overlayPlanes(forFrame: 0)
                    for group in [0x6000, 0x6002] {
                        XCTAssertEqual(planes.first { $0.group == group }?.mask, masks[group]?[0], label)
                    }
                    let frame = try await DicomDecodedFrameReader(decoder: decoder).frame(at: 0)
                    XCTAssertEqual(frame.storedSampleData(), samples, label)
                }
            }
            // The same syntax keeps its frames, and the overlay in them.
            let same = try transcoder.transcode(source, to: syntax)
            XCTAssertEqual(try pixelRegion(same), try pixelRegion(source), "\(syntax)")
            XCTAssertNil(try DCMDecoder(data: same).dataSet[0x6000_3000], "\(syntax)")
        }
    }

    func test_compression_refusesAnOverlayItCannotReadOutOfPixelData() throws {
        let file = try embeddedOverlayImage(frames: 1, overlayRows: 5).file
        let preflight = try DicomTranscoder().preflight(file, to: .rleLossless)
        XCTAssertFalse(preflight.canExecute)
        XCTAssertTrue(preflight.unavailableReason?.contains("6000") == true, preflight.unavailableReason ?? "")
        XCTAssertThrowsError(try DicomTranscoder().transcode(file, to: .rleLossless))
        // Another native syntax carries the words as they are.
        XCTAssertNoThrow(try DicomTranscoder().transcode(file, to: .implicitVRLittleEndian))
    }

    func test_execute_failuresLeaveNoArtifactAndTruncatedInputIsTyped() async throws {
        let transcoder = DicomTranscoder()
        let gray = try source(frames: 3)
        let plan = try transcoder.plan(gray, to: .rleLossless)
        let missing = directory.appendingPathComponent("missing/out.dcm")
        do { _ = try await transcoder.execute(plan, source: gray, destinationURL: missing); XCTFail("wrote into a missing directory") } catch {
            XCTAssertTrue(error is DicomTranscoder.ExecutionError, "\(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
        let output = directory.appendingPathComponent("cancelled.dcm")
        let task = Task { () -> Bool in
            try? await Task.sleep(nanoseconds: 20_000_000)
            do { _ = try await transcoder.execute(plan, source: gray, destinationURL: output); return false } catch is CancellationError { return true } catch { return false }
        }
        task.cancel()
        let cancelled = await task.value
        XCTAssertTrue(cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: directory.path).contains { $0.hasPrefix(".") })
        let truncated = Data(gray.prefix(gray.count - 40))
        do {
            let truncatedPlan = try transcoder.plan(truncated, to: .rleLossless)
            _ = try await transcoder.execute(truncatedPlan, source: truncated)
            XCTFail("truncated native pixels encoded")
        } catch {
            XCTAssertTrue(error is DicomTranscoder.TranscodeError || error is DICOMError || error is DicomTranscoder.ExecutionError || error is DicomPart10RewriteError, "\(error)")
        }
        let compressed = try transcoder.transcode(gray, to: .rleLossless)
        let cut = Data(compressed.prefix(compressed.count - 30))
        do { _ = try await transcoder.execute(try transcoder.plan(cut, to: .explicitVRLittleEndian), source: cut); XCTFail("truncated frames decoded") } catch {
            XCTAssertTrue(error is DicomTranscoder.TranscodeError || error is DICOMError || error is DicomTranscoder.ExecutionError, "\(error)")
        }
    }

    // MARK: - Containers, rewrap and reuse

    func test_plan_incompatibleJPEGSyntaxesRequireExplicitReencoding() async throws {
        let transcoder = DicomTranscoder()
        let native = try source(frames: 1, monochrome1: true)
        let baseline = try await transcoder.transcode(native, to: .jpegBaseline, intent: .irreversible(quality: 0.9))
        let lossless = try await transcoder.transcode(native, to: .jpegLSLossless, intent: .reversible)
        for (input, destination, intent) in [
            (baseline, DicomTransferSyntax.jpegExtended, DicomEncodingIntent.irreversible(quality: 0.9)),
            (lossless, .jpegLSNearLossless, .jpegLSNearLossless(near: 2))
        ] {
            XCTAssertThrowsError(try transcoder.plan(input, to: destination, intent: .reversible))
            let plan = try transcoder.plan(input, to: destination, intent: intent)
            XCTAssertEqual(plan.kind, .transcode)
            XCTAssertTrue(plan.assignsNewSOPInstanceUID)
            let result = try await transcoder.execute(plan, source: input)
            let output = try XCTUnwrap(result.data)
            XCTAssertNotEqual(try pixelRegion(output), try pixelRegion(input))
            XCTAssertEqual(try DCMDecoder(data: output).info(for: .transferSyntaxUID), destination.rawValue)
            XCTAssertEqual(try decodedFrames(output).count, 1)
        }
    }

    func test_codestreamContainersAreRefusedAndRewrapReusesEncodedFrames() async throws {
        let jp2 = Data([0, 0, 0, 0x0C, 0x6A, 0x50, 0x20, 0x20, 0x0D, 0x0A, 0x87, 0x0A, 0, 0, 0, 0x14])
        XCTAssertEqual(DicomTranscoder.codestreamViolation(jp2, syntax: .jpeg2000Lossless), "JP2/JPH box container")
        XCTAssertNil(DicomTranscoder.codestreamViolation(Data([0xFF, 0x4F, 0xFF, 0x51, 0, 0]), syntax: .htj2kLossless))
        XCTAssertNotNil(DicomTranscoder.codestreamViolation(Data([0, 0, 0, 0x0C, 0x4A, 0x58, 0x4C, 0x20, 0x0D, 0x0A, 0x87, 0x0A]), syntax: .jpegXLLossless))
        XCTAssertNil(DicomTranscoder.codestreamViolation(Data([0xFF, 0xD8, 0xFF, 0xF7]), syntax: .jpegLSLossless))
        XCTAssertTrue(DicomTranscoder.rewrapAllowed(from: .jpeg2000Lossless, to: .jpeg2000))
        XCTAssertFalse(DicomTranscoder.rewrapAllowed(from: .jpeg2000, to: .jpeg2000Lossless))
        XCTAssertTrue(DicomTranscoder.rewrapAllowed(from: .htj2kLossless, to: .htj2k))
        XCTAssertFalse(DicomTranscoder.rewrapAllowed(from: .jpeg2000Lossless, to: .htj2k))
        let transcoder = DicomTranscoder()
        let gray = try source(frames: 2)
        let plan = try transcoder.plan(gray, to: .jpeg2000Lossless)
        let encoded = try await transcoder.execute(plan, source: gray, retainEncodedFrames: true)
        let frames = try XCTUnwrap(encoded.encodedFrames)
        XCTAssertEqual(frames.transferSyntax, .jpeg2000Lossless)
        XCTAssertTrue(frames.codestreams.allSatisfy { $0.prefix(4) == Data([0xFF, 0x4F, 0xFF, 0x51]) })
        // Assemble into the general JPEG 2000 syntax without re-encoding: identical codestreams, new transfer syntax.
        let assembled = try XCTUnwrap(try transcoder.assemble(frames, from: gray, as: .jpeg2000))
        XCTAssertEqual(try DCMDecoder(data: assembled).info(for: .transferSyntaxUID), DicomTransferSyntax.jpeg2000.rawValue)
        let assembledReader = try DicomEncapsulatedPixelFrameReader(descriptor: try XCTUnwrap(DCMDecoder(data: assembled).encapsulatedPixelDataDescriptor), fileData: assembled)
        XCTAssertEqual(try (0..<2).map { try assembledReader.frame(at: $0).data }, frames.codestreams.map { $0.count.isMultiple(of: 2) ? $0 : $0 + Data([0]) })
        XCTAssertEqual(try decodedFrames(assembled), try decodedFrames(gray))
        XCTAssertThrowsError(try transcoder.assemble(frames, from: gray, as: .htj2k))
        XCTAssertThrowsError(try transcoder.assemble(frames, from: try source(frames: 3), as: .jpeg2000))
        // Rewrap plan from the .90 artifact: codestreams copied, not re-encoded.
        let lossless = try XCTUnwrap(encoded.data)
        let rewrap = try transcoder.plan(lossless, to: .jpeg2000)
        XCTAssertEqual(rewrap.kind, .rewrap)
        XCTAssertEqual(rewrap.steps, [.carryDataset, .copyEncapsulatedRegion(frames: 2)])
        let rewrapped = try await transcoder.execute(rewrap, source: lossless)
        XCTAssertEqual(try pixelRegion(rewrapped.data!), try pixelRegion(lossless))
        XCTAssertEqual(try DCMDecoder(data: rewrapped.data!).info(for: .transferSyntaxUID), DicomTransferSyntax.jpeg2000.rawValue)
        XCTAssertNotEqual(try transcoder.plan(assembled, to: .jpeg2000Lossless).kind, .rewrap, "the reverse direction needs inspection, so it decodes and encodes")
        // A malformed JP2 fragment inside Pixel Data is refused before rewrap and passthrough.
        var wrapped = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: lossless))
        wrapped.set(str(.numberOfFrames, .IS, ["1"]))
        wrapped.set(DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OB, value: .bytes(DicomInstanceSplitter.encapsulate(jp2 + Data(repeating: 0, count: 20)))))
        let wrappedFile = try DicomDataSetWriter.part10Data(from: wrapped, options: .init(transferSyntax: .jpeg2000Lossless))
        XCTAssertThrowsError(try transcoder.plan(wrappedFile, to: .jpeg2000)) { XCTAssertTrue($0 is DicomTranscoder.ExecutionError, "\($0)") }
        XCTAssertThrowsError(try transcoder.plan(wrappedFile, to: .jpeg2000Lossless)) { XCTAssertTrue($0 is DicomTranscoder.ExecutionError, "\($0)") }
    }

    // MARK: - Provenance

    func test_lossyRoutesDeriveANewInstanceWithLossHistoryAndSource() async throws {
        let transcoder = DicomTranscoder()
        let gray = try source(frames: 2)
        let plan = try transcoder.plan(gray, to: .jpegLSNearLossless, intent: .jpegLSNearLossless(near: 2))
        let streamedLossy = try await transcoder.execute(plan, source: gray).data!
        let legacyLossy = try await transcoder.transcode(gray, to: .jpegLSNearLossless, intent: .jpegLSNearLossless(near: 2))
        for output in [streamedLossy, legacyLossy] {
            let dataSet = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: output))
            let uid = try XCTUnwrap(dataSet.string(for: .sopInstanceUID))
            XCTAssertNotEqual(uid, "2.25.23409001")
            XCTAssertEqual(try DCMDecoder(data: output).info(for: 0x00020003), uid)
            XCTAssertEqual(dataSet.string(for: .lossyImageCompression), "01")
            XCTAssertEqual(dataSet.strings(for: .lossyImageCompressionMethod), ["ISO_14495_1"])
            let ratio = try XCTUnwrap(dataSet.string(for: .lossyImageCompressionRatio)).trimmingCharacters(in: .whitespaces)
            XCTAssertNotNil(Double(ratio)); XCTAssertGreaterThan(Double(ratio) ?? 0, 0)
            XCTAssertEqual(dataSet.strings(for: .imageType).first, "DERIVED")
            let sourceItem = try XCTUnwrap(dataSet[.sourceImageSequence]?.sequenceItems.first)
            XCTAssertEqual(sourceItem[.referencedSOPInstanceUID]?.stringValue, "2.25.23409001")
            XCTAssertEqual(sourceItem[0x0040A170]?.sequenceItems.first?[0x00080100]?.stringValue, "121320")
            XCTAssertEqual(dataSet[0x00089215]?.sequenceItems.first?[0x00080100]?.stringValue, "113040")
            let before = try decodedFrames(gray), after = try decodedFrames(output)
            for (a, b) in zip(before, after) {
                let x = a.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }, y = b.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
                XCTAssertTrue(zip(x, y).allSatisfy { abs(Int($0) - Int($1)) <= 2 }, "NEAR bound")
            }
        }
        // A second lossy step keeps the history of the first.
        let first = try await transcoder.execute(plan, source: gray).data!
        let second = try await transcoder.transcode(first, to: .jpegLSNearLossless, intent: .jpegLSNearLossless(near: 1))
        let twice = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: second))
        XCTAssertEqual(twice.strings(for: .lossyImageCompressionMethod).count, 2)
        XCTAssertEqual(twice[.sourceImageSequence]?.sequenceItems.count, 2)
        XCTAssertEqual(twice.strings(for: .lossyImageCompressionRatio).count, 2)
    }
}

private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [DicomTranscodeProgress] = []
    var updates: [DicomTranscodeProgress] { lock.lock(); defer { lock.unlock() }; return stored }
    func append(_ update: DicomTranscodeProgress) { lock.lock(); stored.append(update); lock.unlock() }
}
