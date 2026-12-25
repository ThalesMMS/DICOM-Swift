//
//  DicomPrintManagementTests.swift
//  DicomCoreTests
//
//  Checks print queue status, failure reasons, supported SOP classes, and unsupported-service
//  refusal.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import Foundation
import XCTest
@testable import DicomCore

final class DicomPrintManagementTests: XCTestCase {
    func testRenderedBitmapBuildsGrayscaleImageBoxDataSet() throws {
        let bitmap = try DicomRenderedBitmap(
            width: 2,
            height: 1,
            rgbData: Data([0, 0, 0, 255, 255, 255])
        )

        let job = try DicomPrintJob(
            renderedBitmap: bitmap,
            template: .singleImage(label: "PRINT-1"),
            id: "job-1"
        )

        XCTAssertEqual(job.filmSession.label, "PRINT-1")
        XCTAssertEqual(job.imageBoxes.count, 1)
        let imageBoxDataSet = job.imageBoxes[0].dataSet
        XCTAssertEqual(imageBoxDataSet.int(for: DicomPrintTag.imagePosition), 1)
        let imageDataSet = imageBoxDataSet
            .sequenceItems(for: DicomPrintTag.basicGrayscaleImageSequence)
            .first?.dataSet
        XCTAssertEqual(imageDataSet?.int(for: .rows), 1)
        XCTAssertEqual(imageDataSet?.int(for: .columns), 2)
        XCTAssertEqual(imageDataSet?.string(for: .photometricInterpretation), "MONOCHROME2")
        XCTAssertEqual(imageDataSet?.element(for: .pixelData)?.bytesValue, Data([0, 255]))
    }

    func testRenderedBitmapBuildsPlanarRGBColorImageBoxDataSet() throws {
        let bitmap = try DicomRenderedBitmap(
            width: 2,
            height: 1,
            rgbData: Data([10, 20, 30, 200, 150, 100])
        )
        let imageBox = try DicomImageBox(position: 1, bitmap: bitmap)

        let dataSet = imageBox.dataSet(for: .color)
        let imageDataSet = try XCTUnwrap(
            dataSet.sequenceItems(for: DicomPrintTag.basicColorImageSequence).first?.dataSet
        )

        XCTAssertTrue(dataSet.sequenceItems(for: DicomPrintTag.basicGrayscaleImageSequence).isEmpty)
        XCTAssertEqual(imageDataSet.int(for: .samplesPerPixel), 3)
        XCTAssertEqual(imageDataSet.string(for: .photometricInterpretation), "RGB")
        XCTAssertEqual(imageDataSet.int(for: .planarConfiguration), 1)
        XCTAssertEqual(imageDataSet.int(for: .rows), 1)
        XCTAssertEqual(imageDataSet.int(for: .columns), 2)
        XCTAssertEqual(imageDataSet.int(for: .bitsAllocated), 8)
        XCTAssertEqual(imageDataSet.int(for: .bitsStored), 8)
        XCTAssertEqual(imageDataSet.int(for: .highBit), 7)
        XCTAssertEqual(imageDataSet.int(for: .pixelRepresentation), 0)
        XCTAssertEqual(imageDataSet.element(for: .pixelData)?.bytesValue, Data([10, 200, 20, 150, 30, 100]))
    }

    func testPrintQueueTracksStatusAndFailureReason() throws {
        let bitmap = try DicomRenderedBitmap(width: 1,
                                             height: 1,
                                             rgbData: Data([128, 128, 128]))
        let job = try DicomPrintJob(renderedBitmap: bitmap,
                                    template: .singleImage(label: "QUEUE"),
                                    id: "queue-job")
        let queue = DicomPrintJobQueue()

        let queued = queue.enqueue(job)
        XCTAssertEqual(queued.status, .queued)
        XCTAssertEqual(queue.entries, [queued])

        queue.markSending(id: job.id)
        XCTAssertEqual(queue.entries.first?.status, .sending)

        queue.markFailed(id: job.id, failureDescription: "Printer rejected film box")
        XCTAssertEqual(queue.entries.first?.status, .failed)
        XCTAssertEqual(queue.entries.first?.failureDescription, "Printer rejected film box")

        queue.markCompleted(id: job.id)
        XCTAssertEqual(queue.entries.first?.status, .completed)
        XCTAssertNil(queue.entries.first?.failureDescription)
    }

    /// Issue #4310: the reader holds the values of an attribute apart, and only the first one was used.
    func test_printerConfiguration_readsEveryValueOfTheMultiValuedAttributes() throws {
        let gray = DicomNetworkUID.basicGrayscalePrintManagementMetaSOPClass
        let color = DicomNetworkUID.basicColorPrintManagementMetaSOPClass
        let annotation = DicomNetworkUID.basicAnnotationBoxSOPClass
        func configuration(classes: [String], spacing: [String]) -> DicomDataSet {
            let format = DicomDataSet(elements: [
                printSCPString(DicomPrintTag.imageDisplayFormat, "STANDARD\\1,1", vr: .ST),
                printSCPString(DicomPrintTag.filmOrientation, "PORTRAIT"),
                printSCPString(DicomPrintTag.filmSizeID, "8INX10IN"),
                printSCPString(DicomPrintTag.requestedImageSizeFlag, "YES"),
                DicomDataElement(tag: DicomPrintTag.printerPixelSpacing, vr: .DS, value: .strings(spacing)),
                DicomDataElement(tag: DicomTag.rows.rawValue, vr: .US, value: .unsignedIntegers([2000])),
                DicomDataElement(tag: DicomTag.columns.rawValue, vr: .US, value: .unsignedIntegers([1000]))
            ])
            return DicomDataSet(elements: [printSCPSequence(DicomPrintTag.printerConfigurationSequence, [
                DicomDataSet(elements: [
                    DicomDataElement(tag: DicomPrintTag.sopClassesSupported, vr: .UI, value: .strings(classes)),
                    printSCPSequence(DicomPrintTag.supportedImageDisplayFormatsSequence, [format])
                ])
            ])])
        }
        let written = try DicomDataSetWriter.dataSetData(
            from: configuration(classes: [gray, color, annotation], spacing: ["0.1", "0.2"]),
            transferSyntax: .implicitVRLittleEndian
        )
        let read = try DicomDataSetParser.dataSet(from: written, transferSyntax: .implicitVRLittleEndian)
        let inMemory = configuration(classes: [[gray, color, annotation].joined(separator: "\\")], spacing: ["0.1\\0.2"])

        for (name, dataSet) in [("read", read), ("in memory", inMemory)] {
            let printer = DicomPrinterConfiguration(dataSet: dataSet)
            XCTAssertEqual(printer.supportedSOPClassUIDs, [gray, color, annotation], name)
            for meta in [gray, color] {
                XCTAssertNotNil(printer.configuration(for: meta), name)
                XCTAssertEqual(printer.requestedImageSizeAllowed(filmBox: DicomFilmBox(), metaSOPClassUID: meta), true, name)
                XCTAssertEqual(printer.printerPixelSpacing(filmBox: DicomFilmBox(), metaSOPClassUID: meta), [0.1, 0.2], name)
                XCTAssertEqual(printer.imageBoxSize(filmBox: DicomFilmBox(), metaSOPClassUID: meta), [200, 200], name)
                let spacing = try XCTUnwrap(printConfiguredPixelSpacing(DicomFilmBox(), meta: meta, configuration: printer))
                XCTAssertEqual([spacing.row, spacing.column], [0.1, 0.2], name)
            }
            XCTAssertNil(printer.configuration(for: DicomNetworkUID.printJobSOPClass), name)
        }
    }

    func testPrintScopeListsSupportedSOPClassesAndRejectsUnsupportedServices() throws {
        XCTAssertEqual(DicomPrintManagementSupport.supportedSOPClassUIDs, Set([
            DicomNetworkUID.basicGrayscalePrintManagementMetaSOPClass,
            DicomNetworkUID.basicColorPrintManagementMetaSOPClass,
            DicomNetworkUID.basicFilmSessionSOPClass,
            DicomNetworkUID.basicFilmBoxSOPClass,
            DicomNetworkUID.basicGrayscaleImageBoxSOPClass,
            DicomNetworkUID.basicColorImageBoxSOPClass,
            // Supported since issue #1908.
            DicomNetworkUID.basicAnnotationBoxSOPClass,
            // Optional monitoring since issue #1988.
            DicomNetworkUID.printerSOPClass,
            DicomNetworkUID.presentationLUTSOPClass,
            DicomNetworkUID.printJobSOPClass,
            DicomNetworkUID.printerConfigurationRetrievalSOPClass
        ]))
        XCTAssertTrue(DicomPrintManagementSupport.unsupportedServices.contains(.storageCommitment))

        XCTAssertThrowsError(
            try DicomPrintManagementSupport.rejectUnsupported(.storageCommitment)
        ) { error in
            XCTAssertEqual(
                error as? DicomPrintManagementError,
                .unsupportedService(DicomPrintManagementUnsupportedService.storageCommitment.rawValue)
            )
        }
    }
}
