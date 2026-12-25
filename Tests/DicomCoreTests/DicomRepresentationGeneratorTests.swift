//
//  DicomRepresentationGeneratorTests.swift
//  DicomCoreTests
//
//  Checks typed generation failures and preservation of the original under working-memory limits.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import XCTest
@testable import DicomCore

private actor RepresentationExecutionGate {
    var calls = 0
    var cancelled = false
    var opened = false
    func execute(_ plan: DicomTranscodeExecutionPlan, _ bytes: Data, _ env: [String: String]) async throws -> Data {
        calls += 1
        do {
            while !opened { try await Task.sleep(nanoseconds: 1_000_000) }
            return try await DicomTranscoder().execute(plan, source: bytes, environment: env).data!
        } catch { cancelled = true; throw error }
    }
    func open() { opened = true }
}

final class DicomRepresentationGeneratorTests: XCTestCase {
    func test_losslessEquivalent_bigEndian16Bit_refusesUnavailableGeneration() async throws {
        var dataSet = RepresentationFixture.dataSet()
        dataSet.set(.init(tag: DicomTag.rows.rawValue, vr: .US, value: .unsignedIntegers([2])))
        dataSet.set(.init(tag: DicomTag.columns.rawValue, vr: .US, value: .unsignedIntegers([2])))
        dataSet.set(.init(tag: DicomTag.bitsAllocated.rawValue, vr: .US, value: .unsignedIntegers([16])))
        dataSet.set(.init(tag: DicomTag.bitsStored.rawValue, vr: .US, value: .unsignedIntegers([16])))
        dataSet.set(.init(tag: DicomTag.highBit.rawValue, vr: .US, value: .unsignedIntegers([15])))
        dataSet.set(.init(tag: DicomTag.pixelData.rawValue, vr: .OW,
            value: .bytes(Data([0x02, 0x01, 0x34, 0x12, 0xCD, 0xAB, 0xFE, 0x00]))))
        let bytes = try DicomDataSetWriter.part10Data(from: dataSet,
            options: .init(transferSyntax: .explicitVRLittleEndian))
        let store = DicomInMemoryRepresentationStore()
        let original = try await store.store(bytes: bytes,
            representation: RepresentationFixture.descriptor(bytes), derivativeLimit: 1)
        let set = try DicomRepresentationSet([original])
        XCTAssertEqual(try DCMDecoder(data: bytes).getPixels16(), [0x0102, 0x1234, 0xABCD, 0x00FE])
        let transcoder = DicomTranscoder()
        let preflight = try transcoder.preflight(bytes, to: .explicitVRBigEndian, intent: .reversible,
            environment: [:], verifyDecodedPixels: false)
        XCTAssertFalse(preflight.canExecute)
        XCTAssertTrue(preflight.unavailableReason?.contains("byte-order conversion is not implemented") == true)
        XCTAssertThrowsError(try transcoder.plan(bytes, to: .explicitVRBigEndian, intent: .reversible,
            environment: [:])) { error in
            guard case .routeUnsupported = error as? DicomTranscoder.TranscodeError else {
                return XCTFail("Expected unavailable route, got \(error)")
            }
        }
        let candidate = RepresentationFixture.candidate(original, syntax: .explicitVRBigEndian,
            availability: .generatable)
        XCTAssertThrowsError(try DicomRepresentationSelector.select(set: .init([original, candidate]),
            peer: .init(acceptedTransferSyntaxes: [.explicitVRBigEndian]), policy: .losslessEquivalents,
            cost: .init(generationAllowed: true, estimate: { _ in .init(codecAvailable: preflight.canExecute) }))) { error in
            guard case .noEligibleRepresentation(let rejected) = error as? DicomRepresentationRefusal else {
                return XCTFail("Expected no eligible representation, got \(error)")
            }
            XCTAssertTrue(rejected.contains { $0.reasonCodes.contains(.codecUnavailable) })
        }
        let generator = DicomRepresentationGenerator(store: store, creatorIdentifier: "test",
            configurationHash: "config", toolkitVersion: "test", environment: [:])
        await generator.setExecutor { _, _, _ in
            XCTFail("Unavailable generation must not execute")
            throw DicomRepresentationRefusal.generationFailed
        }
        do {
            _ = try await generator.generate(set: set, to: .explicitVRBigEndian,
                policy: .losslessEquivalents)
            XCTFail("Expected unavailable Big Endian generation")
        } catch { XCTAssertEqual(error as? DicomRepresentationRefusal, .codecUnavailable) }
        let final = await store.representations(for: original.sourceSOPInstanceUID)
        XCTAssertEqual(final?.representations.count, 1)
    }

    private func generator(_ store: any DicomRepresentationStoring,
                           limits: DicomRepresentationGenerationLimits = .standard) -> DicomRepresentationGenerator {
        .init(store: store, creatorIdentifier: "test", configurationHash: "config", toolkitVersion: "test", limits: limits)
    }

    func test_losslessEquivalent_sameUIDNoDerivationAndInheritedHistory() async throws {
        for history in [false, true] {
            let (store, set, _) = try await RepresentationFixture.archive(history: history)
            let output = try await generator(store).generate(set: set, to: .rleLossless)
            XCTAssertEqual(output.descriptor.kind, .losslessEquivalent)
            XCTAssertEqual(output.descriptor.representationSOPInstanceUID, set.original.sourceSOPInstanceUID)
            XCTAssertEqual(output.descriptor.quality, set.original.quality)
            let dataSet = try DCMDecoder(data: output.bytes).dataSet
            XCTAssertEqual(dataSet.strings(for: .imageType), ["ORIGINAL", "PRIMARY"])
            XCTAssertNil(dataSet.element(for: .sourceImageSequence))
            XCTAssertNil(dataSet.element(for: 0x04000561))
            XCTAssertEqual(output.descriptor.contentSHA256, DicomArchiveRepresentation.hash(output.bytes))
        }
    }

    /// Signed 12-bit samples of 8 x 8 pixels with zeros above them, -1 as 0x0FFF. `overlay` puts a plane in bit 12, which
    /// a lossless JPEG codestream of 12 bits is coded without.
    private func twelveBitImage(_ syntax: DicomTransferSyntax, overlay: Bool = false, overlayRows: UInt = 8,
                                jpegPrecision: Int = 16) throws -> Data {
        var dataSet = RepresentationFixture.dataSet()
        let words = Data((0..<64).flatMap { pixel -> [UInt8] in
            let word = (pixel * 61 - 1900) & 0x0FFF | (overlay && pixel.isMultiple(of: 3) ? 1 << 12 : 0)
            return [UInt8(word & 0xFF), UInt8(word >> 8)]
        })
        func number(_ tag: Int, _ value: UInt) -> DicomDataElement { .init(tag: tag, vr: .US, value: .unsignedIntegers([value])) }
        for (tag, value) in [(DicomTag.bitsAllocated, UInt(16)), (.bitsStored, 12), (.highBit, 11), (.pixelRepresentation, 1)] {
            dataSet.set(number(tag.rawValue, value))
        }
        if overlay {
            for (element, value) in [(0x0010, overlayRows), (0x0011, 8), (0x0100, 16), (0x0102, 12)] { dataSet.set(number(0x6000 << 16 | element, value)) }
            dataSet.set(.init(tag: 0x6000_0040, vr: .CS, value: .strings(["G"])))
            dataSet.set(.init(tag: 0x6000_0050, vr: .SS, value: .signedIntegers([1, 1])))
        }
        dataSet.set(.init(tag: DicomTag.pixelData.rawValue, vr: .OW, value: .bytes(words)))
        if syntax == .rleLossless {
            let frame = try DicomRLECodec.encodeFrame(words, width: 8, height: 8, samplesPerPixel: 1, bytesPerSample: 2)
            DicomTranscoder.replaceEncapsulatedPixelData(in: &dataSet, with: try DicomTranscoder.encapsulate(fragments: [frame]))
        } else if syntax == .jpegLosslessFirstOrder {
            let mask = UInt16(truncatingIfNeeded: (1 << jpegPrecision) - 1)
            let samples = (0..<64).map { (pixel: Int) -> UInt16 in
                let word = UInt16(words[pixel * 2]) | UInt16(words[pixel * 2 + 1]) << 8
                return word & mask
            }
            let frame = try JPEGLosslessEncoder.encode(samples: samples, width: 8, height: 8, precision: jpegPrecision, componentCount: 1)
            DicomTranscoder.replaceEncapsulatedPixelData(in: &dataSet, with: try DicomTranscoder.encapsulate(fragments: [frame]))
        }
        return try DicomDataSetWriter.part10Data(from: dataSet, options: .init(transferSyntax: syntax))
    }

    private func archive(_ bytes: Data) async throws -> (DicomInMemoryRepresentationStore, DicomRepresentationSet) {
        let store = DicomInMemoryRepresentationStore()
        let original = try await store.store(bytes: bytes, representation: RepresentationFixture.descriptor(bytes), derivativeLimit: 1)
        return (store, try DicomRepresentationSet([original]))
    }

    /// Issue #4491: the bits above Bits Stored are not pixel content, and the converted file does not repeat them.
    func test_losslessEquivalent_ofTwelveBitWords_isComparedByItsSamples() async throws {
        for (source, destination) in [(DicomTransferSyntax.rleLossless, DicomTransferSyntax.explicitVRLittleEndian),
                                      (.explicitVRLittleEndian, .jpeg2000Lossless)] {
            let bytes = try twelveBitImage(source)
            let (store, set) = try await archive(bytes)
            let output = try await generator(store).generate(set: set, to: destination)
            let isLossless = try await DicomCodecWorkflowEngine().decodesToTheSameSamples(bytes, output.bytes, environment: [:])
            XCTAssertTrue(isLossless, "\(destination)")
            XCTAssertEqual(try DCMDecoder(data: output.bytes).info(for: .transferSyntaxUID), destination.rawValue)
        }
    }

    func test_losslessEquivalent_keepsAnOverlayInTheWords() async throws {
        let mask = Data((0..<64).map { UInt8($0.isMultiple(of: 3) ? 1 : 0) })
        for (source, destination) in [(DicomTransferSyntax.rleLossless, DicomTransferSyntax.explicitVRLittleEndian),
                                      (.jpegLosslessFirstOrder, .explicitVRLittleEndian),
                                      (.jpegLosslessFirstOrder, .jpeg2000Lossless),
                                      (.explicitVRLittleEndian, .jpeg2000Lossless)] {
            let (store, set) = try await archive(try twelveBitImage(source, overlay: true))
            let output = try await generator(store).generate(set: set, to: destination)
            XCTAssertEqual(try DCMDecoder(data: output.bytes).overlayPlanes(forFrame: 0).map(\.mask), [mask], "\(destination)")
        }
    }

    /// A codestream coded with the 12 stored bits has no overlay to lose, whatever its header still says.
    func test_losslessEquivalent_ofLosslessJPEGWithoutTheOverlayBit_isGenerated() async throws {
        let bytes = try twelveBitImage(.jpegLosslessFirstOrder, overlay: true, overlayRows: 9, jpegPrecision: 12)
        let (store, set) = try await archive(bytes)
        let output = try await generator(store).generate(set: set, to: .explicitVRLittleEndian)
        let isLossless = try await DicomCodecWorkflowEngine().decodesToTheSameSamples(bytes, output.bytes, environment: [:])
        XCTAssertTrue(isLossless)
        let dataSet = try DCMDecoder(data: output.bytes).dataSet
        XCTAssertFalse(dataSet.contains(0x6000_3000))
        XCTAssertEqual(dataSet.int(for: 0x6000_0102), 12)
    }

    func test_losslessEquivalent_withAnOverlayItCannotRead_isRefusedForThatReason() async throws {
        for (source, destination) in [(DicomTransferSyntax.rleLossless, DicomTransferSyntax.explicitVRLittleEndian),
                                      (.jpegLosslessFirstOrder, .explicitVRLittleEndian),
                                      (.explicitVRLittleEndian, .rleLossless)] {
            let (store, set) = try await archive(try twelveBitImage(source, overlay: true, overlayRows: 9))
            do {
                _ = try await generator(store).generate(set: set, to: destination)
                XCTFail("\(source) to \(destination) lost the overlay")
            } catch { XCTAssertEqual(error as? DicomRepresentationRefusal, .unreadableOverlay, "\(source) to \(destination)") }
        }
    }

    func test_losslessEquivalent_withAnotherSample_isRefused() async throws {
        let (store, set) = try await archive(try twelveBitImage(.rleLossless))
        let generator = generator(store)
        await generator.setExecutor { plan, bytes, environment in
            var output = try await DicomTranscoder().execute(plan, source: bytes, environment: environment).data!
            output[output.endIndex - 2] ^= 1
            return output
        }
        do {
            _ = try await generator.generate(set: set, to: .explicitVRLittleEndian)
            XCTFail("a file with another sample was accepted")
        } catch { XCTAssertEqual(error as? DicomRepresentationRefusal, .invalidOutput) }
    }

    func test_objectWithoutPixelData_convertsBetweenNativeSyntaxes() async throws {
        let sopClass = "1.2.840.10008.5.1.4.1.1.66"
        let rawData = DicomDataSet(elements: [
            .init(tag: DicomTag.sopClassUID.rawValue, vr: .UI, value: .strings([sopClass])),
            .init(tag: DicomTag.sopInstanceUID.rawValue, vr: .UI, value: .strings([RepresentationFixture.uid])),
            .init(tag: DicomTag.modality.rawValue, vr: .CS, value: .strings(["MR"])),
            .init(tag: DicomTag.patientName.rawValue, vr: .PN, value: .strings(["SYNTHETIC^RAW"]))
        ])
        for source in [DicomTransferSyntax.explicitVRLittleEndian, .deflatedExplicitVRLittleEndian] {
            let bytes = try DicomDataSetWriter.part10Data(from: rawData, options: .init(transferSyntax: source))
            let store = DicomInMemoryRepresentationStore()
            let original = try await store.store(bytes: bytes,
                representation: RepresentationFixture.descriptor(bytes), derivativeLimit: 1)
            let output = try await generator(store).generate(set: .init([original]), to: .implicitVRLittleEndian)
            XCTAssertEqual(output.descriptor.kind, .losslessEquivalent)
            let request = try DicomStoreRequest(part10Data: output.bytes)
            XCTAssertEqual(request.transferSyntax, .implicitVRLittleEndian)
            XCTAssertEqual(request.sopClassUID, sopClass)
            XCTAssertEqual(request.sopInstanceUID, RepresentationFixture.uid)
            let converted = try DCMDecoder(data: output.bytes, requiresImage: false).dataSet
            XCTAssertEqual(converted.string(for: .patientName), "SYNTHETIC^RAW")
        }
    }

    func test_lossyDerived_newIdentityAndAppendedHistory() async throws {
        let (store, set, _) = try await RepresentationFixture.archive(history: true)
        let output = try await generator(store).generate(set: set, to: .jpegBaseline,
            parameters: .init(intent: .irreversible(quality: 0.8)),
            policy: .lossyDerivedAllowed(authorization: "test-approval"))
        let dataSet = try DCMDecoder(data: output.bytes).dataSet
        XCTAssertNotEqual(output.descriptor.representationSOPInstanceUID, set.original.sourceSOPInstanceUID)
        XCTAssertEqual(dataSet.string(for: 0x00282110), "01")
        XCTAssertEqual(dataSet.strings(for: 0x00282114).count, 2)
        XCTAssertEqual(dataSet.strings(for: 0x00282112).count, 2)
        XCTAssertTrue(dataSet.string(for: .imageType)?.hasPrefix("DERIVED") == true)
        XCTAssertNotNil(dataSet.element(for: 0x00082111))
        XCTAssertEqual(dataSet.element(for: .sourceImageSequence)?.sequenceItems.last?.dataSet.string(for: .referencedSOPInstanceUID),
                       set.original.sourceSOPInstanceUID)
    }

    /// Issue #3230: a full persistent budget is not a refusal; the verified output is delivered once and
    /// nothing is published.
    func test_fullPersistentBudget_deliversTemporaryOutputWithoutPublishing() async throws {
        let (store, set, _) = try await RepresentationFixture.archive()
        let limits = DicomRepresentationGenerationLimits(persistentBudget: 0,
            maximumWorkingSetBytes: DicomRepresentationGenerationLimits.standard.maximumWorkingSetBytes,
            maximumConcurrentGenerations: 1)
        let output = try await generator(store, limits: limits).generate(set: set, to: .rleLossless)
        XCTAssertFalse(output.persisted)
        XCTAssertEqual(output.descriptor.availability, .generatable)
        XCTAssertEqual(output.descriptor.kind, .losslessEquivalent)
        XCTAssertEqual(output.descriptor.contentSHA256, DicomArchiveRepresentation.hash(output.bytes))
        XCTAssertEqual(try DicomStoreRequest(part10Data: output.bytes).sopInstanceUID, set.original.sourceSOPInstanceUID)
        let final = await store.representations(for: RepresentationFixture.uid)
        XCTAssertEqual(final?.representations.count, 1)
    }

    func test_storeBudgetFilledMeanwhile_deliversTemporaryOutput() async throws {
        let (base, set, _) = try await RepresentationFixture.archive()
        let output = try await generator(BudgetFilledRepresentationStore(base: base)).generate(set: set, to: .rleLossless)
        XCTAssertFalse(output.persisted)
        let final = await base.representations(for: RepresentationFixture.uid)
        XCTAssertEqual(final?.representations.count, 1)
    }

    func test_workingSetBeyondLimit_isATypedResourceRefusalThatLeavesTheOriginal() async throws {
        let (store, set, _) = try await RepresentationFixture.archive()
        let generator = generator(store, limits: .init(persistentBudget: 2, maximumWorkingSetBytes: 1,
                                                      maximumConcurrentGenerations: 1))
        await generator.setExecutor { _, _, _ in
            XCTFail("A generation beyond the working-set limit must not execute")
            throw DicomRepresentationRefusal.generationFailed
        }
        do { _ = try await generator.generate(set: set, to: .rleLossless); XCTFail("Resource limit") }
        catch { XCTAssertEqual(error as? DicomRepresentationRefusal, .workspaceExhausted) }
        let final = await store.representations(for: RepresentationFixture.uid)
        XCTAssertEqual(final?.representations.count, 1)
        let originalBytes = try await store.bytes(for: set.original)
        XCTAssertFalse(originalBytes.isEmpty)
    }

    func test_executionFailure_isTyped() async throws {
        let (store, set, _) = try await RepresentationFixture.archive()
        let generator = generator(store)
        await generator.setExecutor { _, _, _ in throw CocoaError(.fileReadCorruptFile) }
        do { _ = try await generator.generate(set: set, to: .rleLossless); XCTFail("Failure") }
        catch { XCTAssertEqual(error as? DicomRepresentationRefusal, .generationFailed) }
    }

    func test_concurrentGenerations_waitForAFreeSlot() async throws {
        let (store, set, _) = try await RepresentationFixture.archive()
        let generator = generator(store, limits: .init(persistentBudget: 2,
            maximumWorkingSetBytes: DicomRepresentationGenerationLimits.standard.maximumWorkingSetBytes,
            maximumConcurrentGenerations: 1))
        let gate = RepresentationExecutionGate()
        await generator.setExecutor { try await gate.execute($0, $1, $2) }
        let first = Task { try await generator.generate(set: set, to: .rleLossless) }
        let second = Task { try await generator.generate(set: set, to: .implicitVRLittleEndian) }
        while await gate.calls == 0 { await Task.yield() }
        try await Task.sleep(nanoseconds: 30_000_000)
        let calls = await gate.calls
        XCTAssertEqual(calls, 1, "the second generation waits while the only slot is held")
        let slots = await generator.generationSlotsInUse
        XCTAssertEqual(slots, 1)
        await gate.open()
        let firstOutput = try await first.value
        let secondOutput = try await second.value
        XCTAssertTrue(firstOutput.persisted)
        XCTAssertTrue(secondOutput.persisted)
        let finalCalls = await gate.calls
        XCTAssertEqual(finalCalls, 2)
        let released = await generator.generationSlotsInUse
        XCTAssertEqual(released, 0)
    }

    func test_cancelledWaitForSlot_leavesTheQueueAndPublishesNothing() async throws {
        let (store, set, _) = try await RepresentationFixture.archive()
        let generator = generator(store, limits: .init(persistentBudget: 2,
            maximumWorkingSetBytes: DicomRepresentationGenerationLimits.standard.maximumWorkingSetBytes,
            maximumConcurrentGenerations: 1))
        let gate = RepresentationExecutionGate()
        await generator.setExecutor { try await gate.execute($0, $1, $2) }
        let first = Task { try await generator.generate(set: set, to: .rleLossless) }
        while await gate.calls == 0 { await Task.yield() }
        let waiting = Task { try await generator.generate(set: set, to: .implicitVRLittleEndian) }
        try await Task.sleep(nanoseconds: 30_000_000)
        waiting.cancel()
        do { _ = try await waiting.value; XCTFail("Cancelled while waiting") }
        catch { XCTAssertEqual(error as? DicomRepresentationRefusal, .cancelled) }
        await gate.open()
        _ = try await first.value
        let calls = await gate.calls
        XCTAssertEqual(calls, 1)
        let final = await store.representations(for: RepresentationFixture.uid)
        XCTAssertEqual(final?.representations.map(\.transferSyntax).sorted { $0.rawValue < $1.rawValue },
                       [set.original.transferSyntax, .rleLossless].sorted { $0.rawValue < $1.rawValue })
    }

    func test_concurrentWaiters_shareExecutionAndOneCancellationDoesNotCancelOthers() async throws {
        let (store, set, _) = try await RepresentationFixture.archive()
        let generator = generator(store)
        let gate = RepresentationExecutionGate()
        await generator.setExecutor { try await gate.execute($0, $1, $2) }
        let tasks = (0..<8).map { _ in Task { try await generator.generate(set: set, to: .rleLossless) } }
        while await gate.calls == 0 { await Task.yield() }
        // Let every waiter register before releasing the executable route.
        try await Task.sleep(nanoseconds: 30_000_000)
        tasks[0].cancel()
        do { _ = try await tasks[0].value; XCTFail("Cancelled waiter") }
        catch { XCTAssertEqual(error as? DicomRepresentationRefusal, .cancelled) }
        await gate.open()
        var hashes: Set<String> = []
        for task in tasks.dropFirst() { hashes.insert(try await task.value.descriptor.contentSHA256) }
        XCTAssertEqual(hashes.count, 1)
        let calls = await gate.calls
        let cancelled = await gate.cancelled
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(cancelled)
        let final = await store.representations(for: RepresentationFixture.uid)
        XCTAssertEqual(final?.representations.count, 2)
    }

    func test_lastWaiterCancellation_cancelsGenerationAndDoesNotPublish() async throws {
        let (store, set, _) = try await RepresentationFixture.archive()
        let generator = generator(store)
        let gate = RepresentationExecutionGate()
        await generator.setExecutor { try await gate.execute($0, $1, $2) }
        let task = Task { try await generator.generate(set: set, to: .rleLossless) }
        while await gate.calls == 0 { await Task.yield() }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled") }
        catch { XCTAssertEqual(error as? DicomRepresentationRefusal, .cancelled) }
        for _ in 0..<100 where await !gate.cancelled { try await Task.sleep(nanoseconds: 1_000_000) }
        let cancelled = await gate.cancelled
        XCTAssertTrue(cancelled)
        let final = await store.representations(for: RepresentationFixture.uid)
        XCTAssertEqual(final?.representations.count, 1)
    }

    func test_invalidationDuringGeneration_refusesPublication() async throws {
        let (store, set, _) = try await RepresentationFixture.archive()
        let generator = generator(store)
        let gate = RepresentationExecutionGate()
        await generator.setExecutor { try await gate.execute($0, $1, $2) }
        let task = Task { try await generator.generate(set: set, to: .rleLossless) }
        while await gate.calls == 0 { await Task.yield() }
        try await store.invalidate(sourceSOPInstanceUID: RepresentationFixture.uid, reason: .stale)
        await gate.open()
        do { _ = try await task.value; XCTFail("Invalidated generation") }
        catch { XCTAssertEqual(error as? DicomRepresentationRefusal, .sourceChanged) }
    }
}

private struct ChangedSourceRepresentationStore: DicomRepresentationStoring {
    let base: DicomInMemoryRepresentationStore
    func representations(for uid: String) async throws -> DicomRepresentationSet? { await base.representations(for: uid) }
    func bytes(for representation: DicomArchiveRepresentation) async throws -> Data {
        var bytes = try await base.bytes(for: representation)
        bytes[0] ^= 1
        return bytes
    }
    func generationRevision(for uid: String) async throws -> UInt64 { await base.generationRevision(for: uid) }
    func store(bytes: Data, representation: DicomArchiveRepresentation, derivativeLimit: Int, expectedRevision: UInt64?) async throws
        -> DicomArchiveRepresentation {
        try await base.store(bytes: bytes, representation: representation, derivativeLimit: derivativeLimit, expectedRevision: expectedRevision)
    }
    func invalidate(sourceSOPInstanceUID: String, reason: DicomArchiveRepresentation.UnavailableReason) async throws {
        try await base.invalidate(sourceSOPInstanceUID: sourceSOPInstanceUID, reason: reason)
    }
}

/// A store whose budget another publication filled after the generator looked.
private struct BudgetFilledRepresentationStore: DicomRepresentationStoring {
    let base: DicomInMemoryRepresentationStore
    func representations(for uid: String) async throws -> DicomRepresentationSet? { await base.representations(for: uid) }
    func bytes(for representation: DicomArchiveRepresentation) async throws -> Data { try await base.bytes(for: representation) }
    func generationRevision(for uid: String) async throws -> UInt64 { await base.generationRevision(for: uid) }
    func store(bytes: Data, representation: DicomArchiveRepresentation, derivativeLimit: Int, expectedRevision: UInt64?) async throws
        -> DicomArchiveRepresentation {
        try await base.store(bytes: bytes, representation: representation, derivativeLimit: 0, expectedRevision: expectedRevision)
    }
    func invalidate(sourceSOPInstanceUID: String, reason: DicomArchiveRepresentation.UnavailableReason) async throws {
        try await base.invalidate(sourceSOPInstanceUID: sourceSOPInstanceUID, reason: reason)
    }
}

/// A store whose source changes while a publication is refused for the budget.
private struct SourceChangedAtBudgetRefusalStore: DicomRepresentationStoring {
    let base: DicomInMemoryRepresentationStore
    func representations(for uid: String) async throws -> DicomRepresentationSet? { await base.representations(for: uid) }
    func bytes(for representation: DicomArchiveRepresentation) async throws -> Data { try await base.bytes(for: representation) }
    func generationRevision(for uid: String) async throws -> UInt64 { await base.generationRevision(for: uid) }
    func store(bytes: Data, representation: DicomArchiveRepresentation, derivativeLimit: Int, expectedRevision: UInt64?) async throws
        -> DicomArchiveRepresentation {
        try await base.invalidate(sourceSOPInstanceUID: representation.sourceSOPInstanceUID, reason: .invalidated)
        throw DicomRepresentationRefusal.limitReached
    }
    func invalidate(sourceSOPInstanceUID: String, reason: DicomArchiveRepresentation.UnavailableReason) async throws {
        try await base.invalidate(sourceSOPInstanceUID: sourceSOPInstanceUID, reason: reason)
    }
}

extension DicomRepresentationGeneratorTests {
    /// A budget refusal never delivers output once the source it was verified against changed.
    func test_budgetRefusalAfterSourceChange_refusesInsteadOfDeliveringStaleOutput() async throws {
        let (store, set, _) = try await RepresentationFixture.archive()
        do {
            _ = try await generator(SourceChangedAtBudgetRefusalStore(base: store)).generate(set: set, to: .rleLossless)
            XCTFail("Stale output delivered")
        } catch { XCTAssertEqual(error as? DicomRepresentationRefusal, .sourceChanged) }
    }

    func test_changedSourceBytes_refusesBeforeExecution() async throws {
        let (store, set, _) = try await RepresentationFixture.archive()
        do {
            _ = try await generator(ChangedSourceRepresentationStore(base: store))
                .generate(set: set, to: .rleLossless)
            XCTFail("Changed source")
        } catch { XCTAssertEqual(error as? DicomRepresentationRefusal, .sourceChanged) }
    }

    func test_unavailableCodec_refusesBeforeExecution() async throws {
        let (store, set, _) = try await RepresentationFixture.archive()
        let generator = DicomRepresentationGenerator(store: store, creatorIdentifier: "test", configurationHash: "config",
            toolkitVersion: "test", environment: ["DICOM_JXLSWIFT_MODE": "disabled"])
        do {
            _ = try await generator.generate(set: set, to: .jpegXLLossless)
            XCTFail("Unavailable codec")
        } catch { XCTAssertEqual(error as? DicomRepresentationRefusal, .codecUnavailable) }
    }
}
