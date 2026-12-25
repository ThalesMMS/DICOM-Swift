//
//  DicomSourceFrameBenchmarkTests.swift
//  DicomCoreTests
//
//  Measures legacy and bounded source-frame reads on the selected synthetic fixture.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import CryptoKit
import DicomTestUtilities
import Foundation
import XCTest
@testable import DicomCore

final class DicomSourceFrameBenchmarkTests: XCTestCase {
    func test_legacyFrameReads_measureSelectedSyntheticInput() throws {
        let input = try inputURL()
        let decoder = try DCMDecoder(contentsOf: input)
        let descriptor = try XCTUnwrap(decoder.pixelDataDescriptor)
        var hashes: [String] = []
        var bytes = 0
        for index in 0..<descriptor.numberOfFrames {
            try autoreleasepool {
                let frame = try XCTUnwrap(decoder.getFrame(index))
                bytes += frame.data.count
                hashes.append(hash(frame.data))
            }
        }
        try report(hashes: hashes, bytes: bytes, rows: descriptor.rows, columns: descriptor.columns, metrics: nil)
    }

    func test_boundedFrameReads_measureSelectedSyntheticInput() async throws {
        let source = try await DicomByteSource.openFile(inputURL(), limits: .init(maximumTotalReadBytes: Int.max))
        do {
            let session = try await DicomSourceFrameSession.open(source: source)
            var hashes: [String] = []
            var bytes = 0
            for try await frame in try session.frames() {
                XCTAssertEqual(frame.index, hashes.count)
                hashes.append(hash(frame.data))
                bytes += frame.data.count
                let metrics = await session.metrics
                XCTAssertEqual(metrics.retainedCompletedBytes, 0)
                XCTAssertEqual(metrics.inFlightReservedBytes, 0)
            }
            let layout = try XCTUnwrap(session.index.nativeLayout)
            try await report(hashes: hashes, bytes: bytes, rows: layout.rows, columns: layout.columns, metrics: session.metrics)
            await session.close()
        } catch {
            await source.close()
            throw error
        }
    }

    /// Issue #4420: time and copied bytes per frame, and the peak memory above the one at the start, of a 100-frame JPEG
    /// cine with 20 MiB of private data in values of 512 KiB, decoded with the header the session shares and with the
    /// complete header written again for each frame, as before. Set DICOM_CINE_HEADER_BENCHMARK=1 to run it.
    func test_jpegCineWithPrivateData_measuresTheSharedHeader() async throws {
        guard ProcessInfo.processInfo.environment["DICOM_CINE_HEADER_BENCHMARK"] == "1" else {
            throw XCTSkip("The cine header benchmark was not selected")
        }
        func number(_ tag: DicomTag, _ value: UInt) -> DicomDataElement { DicomDataElement(tag: tag.rawValue, vr: .US, value: .unsignedIntegers([value])) }
        func text(_ tag: Int, _ vr: DicomVR, _ value: String) -> DicomDataElement { DicomDataElement(tag: tag, vr: vr, value: .strings([value])) }
        let frames = 100, rows = 480, columns = 640
        let frame = Data((0..<(rows * columns)).map { UInt8(truncatingIfNeeded: $0 / columns + $0 % columns / 3) })
        var elements: [DicomDataElement] = [
            text(DicomTag.sopClassUID.rawValue, .UI, "1.2.840.10008.5.1.4.1.1.3.1"), text(DicomTag.sopInstanceUID.rawValue, .UI, "2.25.4420101"),
            text(DicomTag.studyInstanceUID.rawValue, .UI, "2.25.4420102"), text(DicomTag.seriesInstanceUID.rawValue, .UI, "2.25.4420103"),
            text(DicomTag.numberOfFrames.rawValue, .IS, "\(frames)"), text(DicomTag.photometricInterpretation.rawValue, .CS, "MONOCHROME2"),
            number(.samplesPerPixel, 1), number(.rows, UInt(rows)), number(.columns, UInt(columns)), number(.bitsAllocated, 8),
            number(.bitsStored, 8), number(.highBit, 7), number(.pixelRepresentation, 0), text(0x0029_0010, .LO, "ISIX TEST"),
            DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OB, value: .bytes(Data((0..<frames).map { _ in frame }.joined())))
        ]
        for element in 1...40 {
            elements.append(DicomDataElement(tag: 0x0029_1000 + element, vr: .OB, value: .bytes(Data(repeating: UInt8(element), count: 512 * 1024))))
        }
        let native = try DicomDataSetWriter.part10Data(from: DicomDataSet(elements: elements))
        let cine = try await DicomTranscoder().transcode(native, to: .jpegBaseline, intent: .irreversible(quality: 0.9))
        let source = DicomByteSource(data: cine, limits: .init(maximumTotalReadBytes: Int.max))
        let session = try await DicomSourceFrameSession.open(source: source)
        let index = session.index, clock = ContinuousClock()
        let copiedBefore = await source.metrics.compatibilityCopiedBytes
        let sharedMeter = FootprintMeter()
        let shared = try await clock.measure { for frame in 0..<frames { _ = try await session.dataBackedFrame(at: frame) } }
        let sharedPeak = sharedMeter.stop()
        let copied = await source.metrics.compatibilityCopiedBytes - copiedBefore
        var completeBytes = 0
        let completeMeter = FootprintMeter()
        let complete = try await clock.measure {
            for frame in 0..<frames {
                let raw = try await index.frameData(at: frame, from: source)
                let part10 = try index.part10Data(frame: frame, rawFrame: raw)
                completeBytes += part10.count
                _ = try await index.decode(frame: frame, part10: part10)
            }
        }
        let completePeak = completeMeter.stop()
        await session.close()
        print("cine header benchmark: shared header \(shared / frames) and \(copied / frames) bytes a frame, "
            + "\(sharedPeak) bytes at the peak; complete header \(complete / frames) and "
            + "\(completeBytes / frames) bytes a frame, \(completePeak) bytes at the peak")
        XCTAssertLessThan(copied, completeBytes)
    }

    private func inputURL() throws -> URL {
        guard let input = ProcessInfo.processInfo.environment["DICOM_FRAME_BENCHMARK_INPUT"] else {
            throw XCTSkip("Explicit synthetic benchmark input was not selected")
        }
        return URL(fileURLWithPath: input)
    }

    private func hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private func report(hashes: [String], bytes: Int, rows: Int, columns: Int,
                        metrics: DicomSourceFrameSession.Metrics?) throws {
        let output = try XCTUnwrap(ProcessInfo.processInfo.environment["DICOM_FRAME_BENCHMARK_OUTPUT"])
        var report: [String: Any] = ["frameHashes": hashes, "frameCount": hashes.count, "payloadBytes": bytes,
                                    "rows": rows, "columns": columns]
        if let metrics {
            report["sourceBytesRead"] = metrics.source.receivedBytes
            report["materializedBytes"] = metrics.materializedBytes
            report["retainedCompletedBytes"] = metrics.retainedCompletedBytes
            report["storageCopiedBytes"] = metrics.source.storageCopiedBytes
        }
        try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]).write(to: URL(fileURLWithPath: output), options: .atomic)
    }
}
