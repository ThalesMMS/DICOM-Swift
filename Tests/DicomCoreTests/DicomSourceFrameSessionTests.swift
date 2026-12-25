//
//  DicomSourceFrameSessionTests.swift
//  DicomCoreTests
//
//  Checks shared decode reuse, independent consumer cancellation, and reservation lifetime.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import DicomCodecs
import Foundation
import XCTest
@testable import DicomCore

@MainActor
final class DicomSourceFrameSessionTests: XCTestCase {
    func test_sharedDecodedFrame_isDecodedOnceAndPreservesOtherConsumerOnCancellation() async throws {
        let (session, gate) = try await gatedSession(inFlightBytes: 65536)
        let first = Task { try await session.dataBackedFrame(at: 2) }
        await gate.waitUntilEntered()
        let second = Task { try await session.dataBackedFrame(at: 2) }
        try await waitForConsumers(2, session: session)
        first.cancel()
        do { _ = try await first.value; XCTFail("Cancelled consumer succeeded") }
        catch { XCTAssertTrue(error is CancellationError) }
        await gate.release()
        let decoded = try await second.value
        XCTAssertEqual(decoded.index, 2)
        XCTAssertEqual(decoded.metadata.frameCount, 3)
        XCTAssertEqual(Array(decoded.pixels.data), (30..<45).map { UInt8(($0 * 37 + 11) % 256) })
        let calls = await gate.calls
        XCTAssertEqual(calls, 1)
        let metrics = await session.metrics
        XCTAssertEqual(metrics.sharedRequests, 1)
        XCTAssertEqual(metrics.materializedBytes, 15)
        XCTAssertEqual(metrics.inFlightReservedBytes, 0)
        XCTAssertGreaterThan(metrics.source.compatibilityCopiedBytes, 15)
        await session.close()
    }

    func test_decodedBudget_rejectsBeforePixelRead() async throws {
        let (session, gate) = try await gatedSession()
        do { _ = try await session.dataBackedFrame(at: 0); XCTFail("Decode budget ignored") }
        catch { XCTAssertEqual(error as? DicomSourceFrameIndex.Failure, .frameLimit) }
        let calls = await gate.calls
        XCTAssertEqual(calls, 0)
        await session.close()
    }

    func test_sharedFrame_oneConsumerCancellationDoesNotCancelAnother() async throws {
        let (session, gate) = try await gatedSession()
        let first = Task { try await session.frameData(at: 1) }
        await gate.waitUntilEntered()
        let second = Task { try await session.frameData(at: 1) }
        try await waitForConsumers(2, session: session)
        first.cancel()
        do { _ = try await first.value; XCTFail("Cancelled consumer succeeded") }
        catch { XCTAssertTrue(error is CancellationError) }
        let pending = await session.metrics
        XCTAssertEqual(pending.waitingConsumers, 1)
        XCTAssertEqual(pending.inFlightFrames, 1)
        XCTAssertEqual(pending.sharedRequests, 1)
        await gate.release()
        let data = try await second.value
        XCTAssertEqual(Array(data), (15..<30).map { UInt8(($0 * 37 + 11) % 256) })
        let calls = await gate.calls
        XCTAssertEqual(calls, 1)
        let finished = await session.metrics
        XCTAssertEqual(finished.materializedBytes, 15)
        XCTAssertEqual(finished.inFlightReservedBytes, 0)
        XCTAssertEqual(finished.retainedCompletedBytes, 0)
        await session.close()
    }

    /// A request the reader waits for joins the decode a prefetch began, or is that prefetch raised by its own caller:
    /// the decode goes on at the reader's priority.
    func test_visibleRequest_raisesTheDecodeAPrefetchBegan() async throws {
        guard #available(macOS 26.0, iOS 26.0, visionOS 26.0, *) else {
            throw XCTSkip("Tasks do not report a priority escalation here.")
        }
        for joins in [true, false] {
            let (session, gate) = try await gatedSession(inFlightBytes: 65536)
            let prefetch = Task.detached(priority: .utility) { try await session.dataBackedFrame(at: 1) }
            await gate.waitUntilEntered()
            if joins {
                let visible = Task.detached(priority: .userInitiated) { try await session.dataBackedFrame(at: 1) }
                try await waitForConsumers(2, session: session)
                await gate.release()
                _ = try await visible.value
            } else {
                prefetch.escalatePriority(to: .userInitiated)
                try await Task.sleep(for: .milliseconds(100))
                await gate.release()
            }
            _ = try await prefetch.value
            let priority = await gate.priorityAfterRelease
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(priority).rawValue, TaskPriority.userInitiated.rawValue,
                                        "joins: \(joins)")
            await session.close()
        }
    }

    func test_cancelledLastConsumer_keepsReservationUntilTransportReturns() async throws {
        let (session, gate) = try await gatedSession()
        let first = Task { try await session.frameData(at: 0) }
        await gate.waitUntilEntered()
        first.cancel()
        do { _ = try await first.value; XCTFail("Cancelled consumer succeeded") }
        catch { XCTAssertTrue(error is CancellationError) }
        let pending = await session.metrics
        XCTAssertEqual(pending.inFlightReservedBytes, 30)
        XCTAssertEqual(pending.waitingConsumers, 0)
        let next = Task { try await session.frameData(at: 2) }
        try await waitForConsumers(1, session: session)
        let waiting = await session.metrics
        XCTAssertEqual(waiting.inFlightReservedBytes, 30, "The waiting request reserves nothing")
        XCTAssertEqual(waiting.inFlightFrames, 1)
        let calls = await gate.calls
        XCTAssertEqual(calls, 1, "The waiting request reads nothing")
        await gate.release()
        let data = try await next.value
        XCTAssertEqual(Array(data), pixels(30..<45))
        let released = await session.metrics
        XCTAssertEqual(released.inFlightReservedBytes, 0)
        XCTAssertEqual(released.waitingConsumers, 0)
        XCTAssertEqual(released.materializedBytes, 15)
        await session.close()
    }

    /// Issue #4248: the reader turns to an image whose prefetch was just cancelled and is still decoding.
    func test_frameRequestedAgainWhileItsCancelledDecodeRuns_isDelivered() async throws {
        let (session, gate) = try await gatedSession(inFlightBytes: 65536)
        let prefetch = Task { try await session.dataBackedFrame(at: 1) }
        await gate.waitUntilEntered()
        prefetch.cancel()
        _ = await prefetch.result
        let again = Task { try await session.dataBackedFrame(at: 1) }
        try await waitForConsumers(1, session: session)
        await gate.release()
        let decoded = try await again.value
        XCTAssertEqual(Array(decoded.pixels.data), pixels(15..<30))
        await session.close()
    }

    func test_everySlotHeldByCancelledDecodes_nextFrameWaitsForOne() async throws {
        let (session, gate) = try await gatedSession(inFlightBytes: 65536, inFlightFrames: 2)
        let prefetches = [0, 1].map { index in Task { try await session.frameData(at: index) } }
        try await waitForConsumers(2, session: session)
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await gate.calls != 2, ContinuousClock.now < deadline { await Task.yield() }
        for prefetch in prefetches {
            prefetch.cancel()
            _ = await prefetch.result
        }
        let next = Task { try await session.frameData(at: 2) }
        try await waitForConsumers(1, session: session)
        let waiting = await session.metrics
        XCTAssertEqual(waiting.inFlightFrames, 2)
        await gate.release()
        let data = try await next.value
        XCTAssertEqual(Array(data), pixels(30..<45))
        await session.close()
    }

    func test_waitForACancelledDecode_endsWithTheRequestOrTheSession() async throws {
        let (session, gate) = try await gatedSession()
        let first = Task { try await session.frameData(at: 0) }
        await gate.waitUntilEntered()
        first.cancel()
        _ = await first.result
        let cancelled = Task { try await session.frameData(at: 2) }
        try await waitForConsumers(1, session: session)
        cancelled.cancel()
        do { _ = try await cancelled.value; XCTFail("Cancelled request succeeded") }
        catch { XCTAssertTrue(error is CancellationError) }
        let closed = Task { try await session.frameData(at: 2) }
        try await waitForConsumers(1, session: session)
        await session.close()
        do { _ = try await closed.value; XCTFail("Closed session published data") }
        catch { XCTAssertEqual(error as? DicomByteSource.Failure, .closed) }
        await gate.release()
    }

    func test_limitsFilledByActiveRequests_refuseAtOnce() async throws {
        let (session, gate) = try await gatedSession()
        let active = Task { try await session.frameData(at: 0) }
        await gate.waitUntilEntered()
        do { _ = try await session.frameData(at: 2); XCTFail("Outstanding allocation overbooked") }
        catch { XCTAssertEqual(error as? DicomByteSource.Failure, .concurrentReadLimit) }
        await gate.release()
        let data = try await active.value
        XCTAssertEqual(Array(data), pixels(0..<15))
        await session.close()
    }

    func test_closeResumesAllWaitersWithoutWaitingForIgnoringTransport() async throws {
        let (session, gate) = try await gatedSession()
        let first = Task { try await session.frameData(at: 0) }
        await gate.waitUntilEntered()
        let second = Task { try await session.frameData(at: 0) }
        try await waitForConsumers(2, session: session)
        await session.close()
        for task in [first, second] {
            do { _ = try await task.value; XCTFail("Closed session published data") }
            catch { XCTAssertEqual(error as? DicomByteSource.Failure, .closed) }
        }
        await gate.release()
    }

    func test_pullSequence_readsOneFramePerNextAndRetainsNoCompletedFrames() async throws {
        let source = DicomByteSource(data: try fixture())
        let session = try await DicomSourceFrameSession.open(source: source)
        let before = await session.metrics
        var iterator = try session.frames().makeAsyncIterator()
        let created = await session.metrics
        XCTAssertEqual(created.source.receivedBytes, before.source.receivedBytes)
        for index in 0..<3 {
            let frame = try await iterator.next()
            XCTAssertEqual(frame?.index, index)
            XCTAssertEqual(frame?.data.count, 15)
            let metrics = await session.metrics
            XCTAssertEqual(metrics.source.receivedBytes - before.source.receivedBytes, 15 * (index + 1))
            XCTAssertEqual(metrics.inFlightReservedBytes, 0)
            XCTAssertEqual(metrics.retainedCompletedBytes, 0)
        }
        let end = try await iterator.next()
        XCTAssertNil(end)
        await session.close()
    }

    func test_pullSequence_readFailureTerminatesIterator() async throws {
        let session = try await DicomSourceFrameSession.open(source: DicomByteSource(data: fixture()))
        var iterator = try session.frames().makeAsyncIterator()
        await session.close()
        do { _ = try await iterator.next(); XCTFail("Closed session published a frame") }
        catch { XCTAssertEqual(error as? DicomByteSource.Failure, .closed) }
        for _ in 0..<2 {
            let end = try await iterator.next()
            XCTAssertNil(end)
        }
    }

    func test_pullSequence_cancelledReadTerminatesIterator() async throws {
        let (session, gate) = try await gatedSession()
        let consumer = Task {
            var iterator = try session.frames().makeAsyncIterator()
            do { _ = try await iterator.next(); XCTFail("Cancelled iterator published a frame") }
            catch { XCTAssertTrue(error is CancellationError) }
            let end = try await iterator.next()
            XCTAssertNil(end)
        }
        await gate.waitUntilEntered()
        consumer.cancel()
        let result = await consumer.result
        await gate.release()
        await session.close()
        try result.get()
    }

    /// Issue #4418: 40 MiB of private data, before or after Pixel Data, native or encapsulated, neither stop the frames
    /// from opening nor count for each one of them.
    func test_privateDataBeyondTheMetadataLimit_opensWithoutReadingIt() async throws {
        let raw = Data(repeating: 0x5A, count: 40 * 1024 * 1024)
        for group in [0x0029, 0x7FE1] {
            let bulk = group << 16 | 0x1001
            let native = try Self.multiframe(extra: [
                .init(tag: group << 16 | 0x0010, vr: .LO, value: .strings(["ISIX TEST"])),
                .init(tag: bulk, vr: .OB, value: .bytes(raw))
            ])
            for file in [native, try DicomTranscoder().transcode(native, to: .rleLossless)] {
                let source = DicomByteSource(data: file)
                let session = try await DicomSourceFrameSession.open(source: source)
                XCTAssertEqual(session.index.metadata.omittedElements.map(\.tag), [bulk])
                XCTAssertLessThan(session.index.frameMetadataBytes, 4096)
                for frame in 0..<2 {
                    let decoded = try await session.dataBackedFrame(at: frame)
                    XCTAssertEqual([decoded.metadata.width, decoded.metadata.height], [2, 2])
                }
                let part10 = try await session.part10Data(at: 1)
                XCTAssertLessThan(part10.count, 4096)
                let received = await source.metrics.receivedBytes
                XCTAssertLessThan(received, 64 * 1024)
                await session.close()
            }
        }
    }

    /// Issue #4418: functional groups past 32 MiB are read whole, and a frame reserves memory for its own only.
    func test_functionalGroupsBeyondThirtyTwoMebibytes_open() async throws {
        let groupBytes = 17 * 1024 * 1024
        let items = [UInt8(1), 2].map { fill in
            DicomSequenceItem(dataSet: DicomDataSet(elements: [
                DicomDataElement(tag: 0x0029_0010, vr: .LO, value: .strings(["ISIX TEST"])),
                DicomDataElement(tag: 0x0029_1001, vr: .OB, value: .bytes(Data(repeating: fill, count: groupBytes)))
            ]))
        }
        let file = try Self.multiframe(extra: [
            .init(tag: DicomTag.perFrameFunctionalGroupsSequence.rawValue, vr: .SQ, value: .sequence(items))
        ])
        let session = try await DicomSourceFrameSession.open(source: DicomByteSource(data: file))
        XCTAssertTrue(session.index.metadata.omittedElements.isEmpty)
        XCTAssertGreaterThan(session.index.metadata.metadataCopiedBytes, 2 * groupBytes)
        XCTAssertLessThan(session.index.frameMetadataBytes, groupBytes + 4096)
        let decoded = try await session.dataBackedFrame(at: 1)
        XCTAssertEqual(decoded.metadata.width, 2)
        await session.close()
    }

    /// Issue #4420: the elements the frames have in common are encoded once for the object, without its private data and
    /// without what follows Pixel Data, and each frame has the pixels and the metadata of the header with everything.
    func test_compressedFrames_shareOneCodecHeaderWithoutPrivateData() async throws {
        for (label, file) in try await Self.cineFiles() {
            let source = DicomByteSource(data: file)
            let session = try await DicomSourceFrameSession.open(source: source)
            let index = session.index
            XCTAssertTrue(index.metadata.omittedElements.isEmpty, "\(label): the private values are below the size left in the source")
            XCTAssertGreaterThan(index.frameMetadataBytes, 1024 * 1024, label)
            let input = try index.makeCodecInput()
            for frame in 0..<3 {
                let decoded = try await session.dataBackedFrame(at: frame)
                let array = try await session.frame(at: frame)
                let raw = try await index.frameData(at: frame, from: source)
                let complete = try index.part10Data(frame: frame, rawFrame: raw)
                let expected = try await index.decode(frame: frame, part10: complete)
                XCTAssertEqual(decoded.pixels.data, expected.pixels.data, "\(label), frame \(frame)")
                XCTAssertEqual(decoded.metadata, expected.metadata, "\(label), frame \(frame)")
                let expectedArray = try await index.decodeArray(frame: frame, part10: complete)
                XCTAssertEqual(array.pixels, expectedArray.pixels, "\(label), frame \(frame)")
                XCTAssertEqual(array.metadata, expectedArray.metadata, "\(label), frame \(frame)")

                let codecPart10 = try index.codecPart10Data(frame: frame, rawFrame: raw, input: input)
                XCTAssertLessThan(codecPart10.count, raw.count + 8192, label)
                let given = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: codecPart10))
                XCTAssertFalse(Self.holdsPrivateData(given), label)
                XCTAssertNil(given.elements.first { $0.tag > DicomTag.pixelData.rawValue }, label)
            }
            let made = await session.codecInputCount
            XCTAssertEqual(made, 1, label)
            // The reservation still counts the private data in the functional groups of one frame.
            if index.nativeLayout == nil { XCTAssertLessThan(index.codecMetadataBytes(input), 1024 * 1024, label) }

            // The artifact for import and export keeps everything.
            let artifact = try DCMDecoder(data: await session.part10Data(at: 1))
            XCTAssertNotNil(artifact.dataSet[0x0029_1001], label)
            await session.close()
        }
    }

    private static func holdsPrivateData(_ dataSet: DicomDataSet) -> Bool {
        dataSet.elements.contains { $0.isPrivate || $0.sequenceItems.contains { holdsPrivateData($0.dataSet) } }
    }

    /// Three 16x8 frames with 2 MiB of private data in values of 512 KiB, data after Pixel Data and functional groups
    /// that give each frame its own rescale and private data: grayscale, colour and palette, compressed and native.
    private static func cineFiles() async throws -> [(label: String, file: Data)] {
        func number(_ tag: Int, _ value: UInt) -> DicomDataElement { DicomDataElement(tag: tag, vr: .US, value: .unsignedIntegers([value])) }
        func string(_ tag: Int, _ vr: DicomVR, _ values: String...) -> DicomDataElement { DicomDataElement(tag: tag, vr: vr, value: .strings(values)) }
        func items(_ tag: Int, _ items: [[DicomDataElement]]) -> DicomDataElement {
            DicomDataElement(tag: tag, vr: .SQ, value: .sequence(items.map { DicomSequenceItem(dataSet: DicomDataSet(elements: $0)) }))
        }
        let creator = string(0x0029_0010, .LO, "ISIX TEST")
        let bulk = (1...4).map { DicomDataElement(tag: 0x0029_1000 + $0, vr: .OB, value: .bytes(Data(repeating: UInt8($0), count: 512 * 1024))) }
        let measures = items(0x0028_9110, [[string(0x0028_0030, .DS, "0.5", "0.25"), creator, bulk[0]]])
        let frameGroups: [[DicomDataElement]] = (1...3).map { frame in
            let transformation = items(0x0028_9145, [[string(0x0028_1052, .DS, "\(frame)"), string(0x0028_1053, .DS, "\(frame * 2)"),
                                                      string(0x0028_1054, .LO, "HU")]])
            return [transformation, creator, bulk[1]]
        }
        func file(photometric: String, samples: Int, bits: UInt = 16) throws -> Data {
            let count = 16 * 8 * 3 * samples
            var pixels = Data()
            for index in 0..<count {
                pixels.append(UInt8(truncatingIfNeeded: index * 7 + index / 16))
                if bits == 16 { pixels.append(UInt8(index % 4)) }
            }
            var elements: [DicomDataElement] = [
                string(DicomTag.sopClassUID.rawValue, .UI, "1.2.840.10008.5.1.4.1.1.7.4"), string(DicomTag.sopInstanceUID.rawValue, .UI, "2.25.4420001"),
                string(DicomTag.studyInstanceUID.rawValue, .UI, "2.25.4420002"), string(DicomTag.seriesInstanceUID.rawValue, .UI, "2.25.4420003"),
                string(0x0008_0005, .CS, "ISO_IR 100"), string(DicomTag.patientName.rawValue, .PN, "Média^Ação"),
                string(0x0018_1164, .DS, "0.3", "0.3"), string(0x0028_0A02, .CS, "GEOMETRY"),
                string(DicomTag.numberOfFrames.rawValue, .IS, "3"), string(DicomTag.photometricInterpretation.rawValue, .CS, photometric),
                number(DicomTag.samplesPerPixel.rawValue, UInt(samples)), number(DicomTag.rows.rawValue, 8), number(DicomTag.columns.rawValue, 16),
                number(DicomTag.bitsAllocated.rawValue, bits), number(DicomTag.bitsStored.rawValue, bits),
                number(DicomTag.highBit.rawValue, bits - 1), number(DicomTag.pixelRepresentation.rawValue, 0),
                creator, items(0x5200_9229, [[measures]]), items(0x5200_9230, frameGroups),
                DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: bits == 16 ? .OW : .OB, value: .bytes(pixels)),
                string(0x7FE1_0010, .LO, "ISIX TEST"), DicomDataElement(tag: 0x7FE1_1001, vr: .OB, value: .bytes(Data(repeating: 9, count: 1000))),
                DicomDataElement(tag: 0xFFFC_FFFC, vr: .OB, value: .bytes(Data(count: 64)))
            ]
            elements += bulk
            if samples == 3 { elements.append(number(DicomTag.planarConfiguration.rawValue, 0)) }
            if photometric == "PALETTE COLOR" {
                for (offset, tag) in [0x0028_1101, 0x0028_1102, 0x0028_1103].enumerated() {
                    elements.append(DicomDataElement(tag: tag, vr: .US, value: .unsignedIntegers([256, 0, 16])))
                    let table = Data((0..<256).flatMap { [UInt8(0), UInt8(($0 + offset * 40) % 256)] })
                    elements.append(DicomDataElement(tag: tag + 0x100, vr: .OW, value: .bytes(table)))
                }
            }
            return try DicomDataSetWriter.part10Data(from: DicomDataSet(elements: elements))
        }
        let gray = try file(photometric: "MONOCHROME2", samples: 1), colour = try file(photometric: "RGB", samples: 3, bits: 8)
        let palette = try file(photometric: "PALETTE COLOR", samples: 1, bits: 8)
        let transcoder = DicomTranscoder()
        // Palette indexes, one plane a frame, which the transcoder does not compress.
        var paletteRLE = try DicomPart10PixelDataPreserver.dataSet(from: DCMDecoder(data: palette))
        let indexes = try XCTUnwrap(paletteRLE[.pixelData]?.bytesValue)
        let fragments = try (0..<3).map {
            try DicomRLECodec.encodeFrame(Data(indexes.dropFirst($0 * 128).prefix(128)), width: 16, height: 8, samplesPerPixel: 1, bytesPerSample: 1)
        }
        DicomTranscoder.replaceEncapsulatedPixelData(in: &paletteRLE, with: try DicomTranscoder.encapsulate(fragments: fragments))
        return [
            ("RLE", try transcoder.transcode(gray, to: .rleLossless)),
            ("RLE RGB", try transcoder.transcode(colour, to: .rleLossless)),
            ("RLE palette", try DicomDataSetWriter.part10Data(from: paletteRLE, options: .init(transferSyntax: .rleLossless))),
            ("JPEG 2000", try await transcoder.transcode(gray, to: .jpeg2000Lossless, intent: .reversible)),
            ("JPEG 2000 RGB", try await transcoder.transcode(colour, to: .jpeg2000Lossless, intent: .reversible)),
            ("JPEG RGB", try await transcoder.transcode(colour, to: .jpegBaseline, intent: .irreversible(quality: 0.9))),
            ("native RGB", colour), ("native palette", palette)
        ]
    }

    /// Two 2 x 2 frames of 16-bit samples, with `extra` elements.
    private static func multiframe(extra: [DicomDataElement]) throws -> Data {
        func number(_ tag: DicomTag, _ value: UInt) -> DicomDataElement {
            DicomDataElement(tag: tag.rawValue, vr: .US, value: .unsignedIntegers([value]))
        }
        func string(_ tag: DicomTag, _ vr: DicomVR, _ value: String) -> DicomDataElement {
            DicomDataElement(tag: tag.rawValue, vr: vr, value: .strings([value]))
        }
        let base = [
            string(.sopClassUID, .UI, "1.2.840.10008.5.1.4.1.1.7.3"), string(.sopInstanceUID, .UI, "2.25.4418003"),
            string(.studyInstanceUID, .UI, "2.25.4418004"), string(.seriesInstanceUID, .UI, "2.25.4418005"),
            string(.numberOfFrames, .IS, "2"), string(.photometricInterpretation, .CS, "MONOCHROME2"),
            number(.samplesPerPixel, 1), number(.rows, 2), number(.columns, 2), number(.bitsAllocated, 16),
            number(.bitsStored, 16), number(.highBit, 15), number(.pixelRepresentation, 0),
            DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OW, value: .bytes(Data(0..<16)))
        ]
        return try DicomDataSetWriter.part10Data(from: DicomDataSet(elements: base + extra))
    }

    /// The fixture's pixel bytes, 15 to a frame.
    private func pixels(_ range: Range<Int>) -> [UInt8] {
        range.map { UInt8(($0 * 37 + 11) % 256) }
    }

    private func waitForConsumers(_ count: Int, session: DicomSourceFrameSession) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await session.metrics.waitingConsumers != count, ContinuousClock.now < deadline { await Task.yield() }
        let actual = await session.metrics.waitingConsumers
        XCTAssertEqual(actual, count)
        if actual != count { throw DicomByteSource.Failure.concurrentReadLimit }
    }

    private func fixture() throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/IndependentDifferential/gray8.dcm"))
    }

    private func gatedSession(inFlightBytes: Int = 30, inFlightFrames: Int = 4) async throws -> (DicomSourceFrameSession, Gate) {
        let bytes = try fixture()
        let probe = DicomByteSource(data: bytes)
        let metadata = try await DicomSourceMetadata.readPart10(from: probe)
        let pixels = try XCTUnwrap(metadata.pixelDataRange)
        let gate = Gate()
        let transport = DicomByteRangeTransport { request in
            if request.range.overlaps(pixels) { await gate.enter() }
            return .init(status: 206, contentRange: "bytes \(request.range.lowerBound)-\(request.range.upperBound - 1)/\(bytes.count)",
                         entityTag: "\"fixture\"", body: bytes.subdata(in: request.range))
        }
        let source = try DicomByteSource(remote: transport, count: bytes.count, entityTag: "\"fixture\"")
        let session = try await DicomSourceFrameSession.open(source: source,
            limits: .init(maximumFrameBytes: 15, maximumInFlightBytes: inFlightBytes,
                          maximumInFlightFrames: inFlightFrames))
        return (session, gate)
    }

    private actor Gate {
        private var entered: CheckedContinuation<Void, Never>?
        private var responses: [CheckedContinuation<Void, Never>] = []
        private var released = false
        private(set) var calls = 0
        /// Of the task that waited at the gate, once let through.
        private(set) var priorityAfterRelease: TaskPriority?

        func enter() async {
            calls += 1
            entered?.resume()
            entered = nil
            if !released { await withCheckedContinuation { responses.append($0) } }
            priorityAfterRelease = Task.currentPriority
        }

        func waitUntilEntered() async {
            if calls == 0 { await withCheckedContinuation { entered = $0 } }
        }

        func release() {
            released = true
            for response in responses { response.resume() }
            responses.removeAll()
        }
    }
}
