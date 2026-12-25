//
//  DicomDicomizedImageTests.swift
//  DicomCoreTests
//
//  Images from outside DICOM become Secondary Capture and VL Photographic instances (issue #3413). Every image is
//  synthetic and made at run time.
//

import CoreGraphics
import DicomJPEG
import ImageIO
import XCTest
@testable import DicomCore

final class DicomDicomizedImageTests: XCTestCase {
    // MARK: - Synthetic images

    private func rgbImage(columns: Int = 16, rows: Int = 8) throws -> CGImage {
        var bytes = [UInt8]()
        for row in 0..<rows { for column in 0..<columns { bytes += [UInt8(column * 15), UInt8(row * 30), 128, 255] } }
        let context = try XCTUnwrap(CGContext(data: &bytes, width: columns, height: rows, bitsPerComponent: 8, bytesPerRow: columns * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        return try XCTUnwrap(context.makeImage())
    }

    private func gray16Image(columns: Int, rows: Int, values: [UInt16]) throws -> CGImage {
        let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        return try XCTUnwrap(CGImage(width: columns, height: rows, bitsPerComponent: 16, bitsPerPixel: 16, bytesPerRow: columns * 2,
                                     space: CGColorSpaceCreateDeviceGray(),
                                     bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                                     provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private func file(_ type: String, _ images: [CGImage]) throws -> Data {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type as CFString, images.count, nil))
        images.forEach { CGImageDestinationAddImage(destination, $0, nil) }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// A JPEG frame header alone: enough for the header reader, not a decodable image.
    private func jpegHeader(marker: UInt8, precision: UInt8, components: [UInt8], adobeTransform: UInt8? = nil) -> Data {
        var bytes: [UInt8] = [0xFF, 0xD8]
        if let adobeTransform {
            bytes += [0xFF, 0xEE, 0x00, 0x0E] + Array("Adobe".utf8) + [0, 100, 0, 0, 0, 0, adobeTransform]
        }
        bytes += [0xFF, marker, 0x00, UInt8(8 + 3 * components.count), precision, 0x00, 0x04, 0x00, 0x06, UInt8(components.count)]
        for (index, factors) in components.enumerated() { bytes += [UInt8(index + 1), factors, 0] }
        bytes += [0xFF, 0xDA, 0x00, 0x02, 0xFF, 0xD9]
        return Data(bytes)
    }

    // MARK: - JPEG kept as it is

    func test_jpegFile_becomesEncapsulatedPixelDataWithoutRecompression() throws {
        let jpeg = try file("public.jpeg", [rgbImage()])
        let images = try DicomDicomizedImage.images(from: jpeg, kind: .secondaryCapture, origin: "scan.jpg")
        XCTAssertEqual(images, [DicomDicomizedImage(kind: .secondaryCapture, pixels: .jpeg(jpeg), origin: "scan.jpg")])

        let part10 = try images[0].part10Data()
        // The file's own bytes are the one fragment, after an empty Basic Offset Table.
        let padded = jpeg.count.isMultiple(of: 2) ? jpeg : jpeg + Data([0])
        var length = UInt32(padded.count).littleEndian
        let fragment = Data([0xFE, 0xFF, 0x00, 0xE0, 0, 0, 0, 0, 0xFE, 0xFF, 0x00, 0xE0]) + Data(bytes: &length, count: 4) + padded
            + Data([0xFE, 0xFF, 0xDD, 0xE0, 0, 0, 0, 0])
        XCTAssertNotNil(part10.range(of: fragment))

        let decoder = try DCMDecoder(data: part10)
        XCTAssertEqual(decoder.transferSyntaxUID, "1.2.840.10008.1.2.4.50")
        XCTAssertEqual(decoder.info(for: .sopClassUID), DicomDicomizedImage.secondaryCaptureSOPClassUID)
        XCTAssertEqual(decoder.width, 16)
        XCTAssertEqual(decoder.height, 8)
        XCTAssertEqual(decoder.info(for: .lossyImageCompression), "01")
        XCTAssertEqual(decoder.info(for: .lossyImageCompressionMethod), "ISO_10918_1")
        XCTAssertEqual(decoder.info(for: .derivationDescription), "scan.jpg")
        XCTAssertTrue(["YBR_FULL_422", "YBR_FULL"].contains(decoder.info(for: .photometricInterpretation)))
        XCTAssertEqual(decoder.getPixels24()?.count, 16 * 8 * 3)
    }

    func test_jpegHeader_mapsTheProcessAndColorToTheDICOMAttributes() throws {
        let extended = try DicomJPEGFrameHeader(jpegHeader(marker: 0xC1, precision: 12, components: [0x11]))
        XCTAssertEqual(extended.transferSyntax, .jpegExtended)
        XCTAssertEqual(extended.photometricInterpretation, "MONOCHROME2")
        XCTAssertEqual([extended.rows, extended.columns, extended.precision], [4, 6, 12])
        let dataSet = try DicomDicomizedImage(kind: .secondaryCapture, pixels: .jpeg(jpegHeader(marker: 0xC1, precision: 12, components: [0x11]))).dataSet()
        XCTAssertEqual(dataSet.ints(for: .bitsAllocated), [16])
        XCTAssertEqual(dataSet.ints(for: .bitsStored), [12])
        XCTAssertEqual(dataSet.ints(for: .highBit), [11])

        XCTAssertEqual(try DicomJPEGFrameHeader(jpegHeader(marker: 0xC0, precision: 8, components: [0x22, 0x11, 0x11])).photometricInterpretation, "YBR_FULL_422")
        XCTAssertEqual(try DicomJPEGFrameHeader(jpegHeader(marker: 0xC0, precision: 8, components: [0x11, 0x11, 0x11])).photometricInterpretation, "YBR_FULL")
        XCTAssertEqual(try DicomJPEGFrameHeader(jpegHeader(marker: 0xC0, precision: 8, components: [0x11, 0x11, 0x11], adobeTransform: 0)).photometricInterpretation, "RGB")
    }

    /// A decodable 12-bit Extended stream (not only its header) is kept as it is and read back at its precision.
    func test_twelveBitExtendedJPEG_isKeptAndDecodesToItsSamples() throws {
        let jpeg = JPEGExtendedFixtureFactory.makeDCOnlyStream(precision: 12, width: 16, height: 8, blockValues: [1000, 3000])
        let images = try DicomDicomizedImage.images(from: jpeg, kind: .secondaryCapture)
        XCTAssertEqual(images.map(\.pixels), [.jpeg(jpeg)])

        let decoder = try DCMDecoder(data: try images[0].part10Data())
        XCTAssertEqual(decoder.transferSyntaxUID, DicomTransferSyntax.jpegExtended.rawValue)
        XCTAssertEqual([decoder.width, decoder.height, decoder.bitDepth], [16, 8, 16])
        XCTAssertEqual(decoder.info(for: .bitsStored), "12")
        XCTAssertEqual(decoder.getPixels16(), try JPEGExtendedDecoder.decode(jpeg).pixels)
        XCTAssertEqual(decoder.getPixels16()?.max(), 3000, "samples above 8 bits survive")

        // A photograph holds 8-bit samples: the 12-bit stream is not kept there.
        XCTAssertNotEqual(try? DicomDicomizedImage.images(from: jpeg, kind: .photograph).map(\.pixels), [.jpeg(jpeg)])
    }

    func test_jpegOfAProcessWithoutPassThrough_isRefusedTyped() {
        XCTAssertThrowsError(try DicomJPEGFrameHeader(jpegHeader(marker: 0xC2, precision: 8, components: [0x11]))) {
            XCTAssertEqual($0 as? DicomDicomizedImage.Failure, .unsupportedJPEG("progressive process"))
        }
        XCTAssertThrowsError(try DicomJPEGFrameHeader(jpegHeader(marker: 0xC0, precision: 12, components: [0x11]))) {
            XCTAssertEqual($0 as? DicomDicomizedImage.Failure, .unsupportedJPEG("12-bit samples"))
        }
        XCTAssertThrowsError(try DicomDicomizedImage(kind: .secondaryCapture, pixels: .jpeg(Data([1, 2, 3, 4, 5]))).dataSet()) {
            XCTAssertEqual($0 as? DicomDicomizedImage.Failure, .unsupportedJPEG("no Start Of Image marker"))
        }
    }

    // MARK: - Secondary Capture from external images

    func test_multiPageSixteenBitTIFF_becomesAMultiframeGrayscaleWordSecondaryCapture() throws {
        let first: [UInt16] = [0, 1000, 20000, 65535, 4096, 257], second: [UInt16] = [65535, 300, 2, 513, 40000, 7]
        let tiff = try file("public.tiff", [gray16Image(columns: 3, rows: 2, values: first), gray16Image(columns: 3, rows: 2, values: second)])
        let images = try DicomDicomizedImage.images(from: tiff, kind: .secondaryCapture, origin: "pages.tiff")
        XCTAssertEqual(images.count, 1)
        let frames = [first, second].map { values in values.withUnsafeBufferPointer { Data(buffer: $0) } }
        XCTAssertEqual(images[0].pixels, .samples(.init(rows: 2, columns: 3, samplesPerPixel: 1, bitsAllocated: 16, frames: frames)))

        let dataSet = try images[0].dataSet()
        XCTAssertEqual(dataSet.string(for: .sopClassUID), "1.2.840.10008.5.1.4.1.1.7.3")
        XCTAssertEqual(dataSet.ints(for: .numberOfFrames), [2])
        XCTAssertEqual(dataSet.element(for: .pixelData)?.vr, .OW)
        XCTAssertEqual(dataSet.element(for: .pixelData)?.value, .bytes(frames[0] + frames[1]))
        let report = DicomSCMultiframeModules.validate(dataSet, variant: .grayscaleWord, encoding: .init(codec: .native, compression: .none))
        XCTAssertEqual(report[.attributes], .passed, "\(report.diagnostics)")

        let decoder = try DCMDecoder(data: try images[0].part10Data())
        XCTAssertEqual(decoder.transferSyntaxUID, DicomTransferSyntax.explicitVRLittleEndian.rawValue)
        XCTAssertEqual(decoder.intValue(for: .numberOfFrames), 2)
        // Without pagesAsFrames each page is its own single-frame instance.
        XCTAssertEqual(try DicomDicomizedImage.images(from: tiff, kind: .secondaryCapture, pagesAsFrames: false).count, 2)
    }

    func test_multiframeByteAndTrueColorSamples_passTheSCMultiframeModules() throws {
        let gray = DicomDicomizedImage(kind: .secondaryCapture, pixels: .samples(.init(
            rows: 2, columns: 2, samplesPerPixel: 1, bitsAllocated: 8, frames: [Data([0, 1, 2, 3]), Data([4, 5, 6, 7]), Data([8, 9, 10, 11])])))
        let grayDataSet = try gray.dataSet()
        XCTAssertEqual(grayDataSet.string(for: .sopClassUID), "1.2.840.10008.5.1.4.1.1.7.2")
        var report = DicomSCMultiframeModules.validate(grayDataSet, variant: .grayscaleByte, encoding: .init(codec: .native, compression: .none))
        XCTAssertEqual(report[.attributes], .passed, "\(report.diagnostics)")

        let color = DicomDicomizedImage(kind: .secondaryCapture, pixels: .samples(.init(
            rows: 1, columns: 2, samplesPerPixel: 3, bitsAllocated: 8, frames: [Data([1, 2, 3, 4, 5, 6]), Data([7, 8, 9, 10, 11, 12])])))
        let colorDataSet = try color.dataSet()
        XCTAssertEqual(colorDataSet.string(for: .sopClassUID), "1.2.840.10008.5.1.4.1.1.7.4")
        XCTAssertEqual(colorDataSet.string(for: .photometricInterpretation), "RGB")
        report = DicomSCMultiframeModules.validate(colorDataSet, variant: .trueColor, encoding: .init(codec: .native, compression: .none))
        XCTAssertEqual(report[.attributes], .passed, "\(report.diagnostics)")
    }

    func test_sixteenBitSingleFrame_roundTripsItsSamplesThroughAPart10File() throws {
        let values: [UInt16] = [0, 1, 256, 4095, 32768, 65535]
        let png = try file("public.png", [gray16Image(columns: 3, rows: 2, values: values)])
        let image = try XCTUnwrap(DicomDicomizedImage.images(from: png, kind: .secondaryCapture).first)
        let decoder = try DCMDecoder(data: try image.part10Data(
            type2Attributes: .init(patientName: "SYNTHETIC^IMAGE", patientID: "SYN-3413", manufacturer: "DICOM-Swift"),
            studyInstanceUID: "2.25.341301", seriesInstanceUID: "2.25.341302", sopInstanceUID: "2.25.341303"))
        XCTAssertEqual(decoder.info(for: .sopClassUID), DicomDicomizedImage.secondaryCaptureSOPClassUID)
        XCTAssertEqual(decoder.info(for: .sopInstanceUID), "2.25.341303")
        XCTAssertEqual(decoder.info(for: .studyInstanceUID), "2.25.341301")
        XCTAssertEqual(decoder.info(for: .patientID), "SYN-3413")
        XCTAssertEqual(decoder.intValue(for: .bitsAllocated), 16)
        XCTAssertNil(decoder.intValue(for: .numberOfFrames))
        XCTAssertEqual(decoder.getPixels16(), values)
    }

    func test_sixteenBitColorInSeveralFrames_isRefused() {
        let frame = Data(count: 6)
        let image = DicomDicomizedImage(kind: .secondaryCapture, pixels: .samples(.init(
            rows: 1, columns: 1, samplesPerPixel: 3, bitsAllocated: 16, frames: [frame, frame])))
        XCTAssertThrowsError(try image.dataSet()) {
            XCTAssertEqual($0 as? DicomDicomizedImage.Failure, .unsupportedSamples("16-bit color in several frames"))
        }
    }

    /// Issue #4640: an image converted in the evening has the local date and time, with their offset. The offset is left
    /// out when it would also apply to a Study Date and Time taken from elsewhere.
    func test_conversionDateAndTime_areLocalWithTheirOffset() throws {
        let original = NSTimeZone.default
        defer { NSTimeZone.default = original }
        let image = DicomDicomizedImage(kind: .secondaryCapture, pixels: .samples(.init(
            rows: 1, columns: 2, samplesPerPixel: 1, bitsAllocated: 8, frames: [Data([1, 2])])))
        // 2026-03-05 01:00:15 UTC.
        let evening = Date(timeIntervalSince1970: 1_772_672_415)
        for (seconds, day, time, offset) in [(-3 * 3_600, "20260304", "220015", "-0300"), (0, "20260305", "010015", "+0000"),
                                             (5 * 3_600 + 1_800, "20260305", "063015", "+0530")] {
            NSTimeZone.default = try XCTUnwrap(TimeZone(secondsFromGMT: seconds))
            let dataSet = try image.dataSet(date: evening)
            for tag: DicomTag in [.instanceCreationDate, .contentDate, .dateOfSecondaryCapture] {
                XCTAssertEqual(dataSet.string(for: tag), day)
            }
            for tag: DicomTag in [.instanceCreationTime, .contentTime, .timeOfSecondaryCapture] {
                XCTAssertEqual(dataSet.string(for: tag), time)
            }
            XCTAssertEqual(dataSet.string(for: 0x00080201), offset)

            let inherited = try image.dataSet(type2Attributes: .init(studyDate: "20260304", studyTime: "101500"), date: evening)
            XCTAssertEqual(inherited.string(for: .contentDate), day)
            XCTAssertNil(inherited.element(for: 0x00080201))
        }
    }

    // MARK: - IOD validation

    func test_singleFrameSecondaryCaptures_passTheInstanceValidator() throws {
        let color = try file("public.png", [rgbImage()])
        let gray16 = try file("public.png", [gray16Image(columns: 2, rows: 2, values: [0, 1000, 40000, 65535])])
        let jpeg = try file("public.jpeg", [rgbImage()])
        for (name, source) in [("8-bit colour", color), ("16-bit grayscale", gray16), ("JPEG kept as it is", jpeg)] {
            let image = try XCTUnwrap(DicomDicomizedImage.images(from: source, kind: .secondaryCapture, origin: "scan").first)
            let part10 = try image.part10Data(type2Attributes: .init(patientName: "Synthetic^Scan", patientID: "SYN-3430"))
            XCTAssertEqual(try DCMDecoder(data: part10).info(for: .sopClassUID), DicomDicomizedImage.secondaryCaptureSOPClassUID, name)
            let report = try DicomInstanceValidator.validate(part10)
            XCTAssertEqual(report.diagnostics.filter { $0.severity == .error }, [], name)
        }
    }

    // MARK: - VL Photographic Image

    func test_externalImage_becomesAVLPhotographicImage() throws {
        let png = try file("public.png", [rgbImage(columns: 4, rows: 2)])
        let image = try XCTUnwrap(DicomDicomizedImage.images(from: png, kind: .photograph, origin: "photo.png").first)
        let dataSet = try image.dataSet()
        XCTAssertEqual(dataSet.string(for: .sopClassUID), "1.2.840.10008.5.1.4.1.1.77.1.4")
        XCTAssertEqual(dataSet.string(for: .modality), "XC")
        XCTAssertEqual(dataSet.element(for: DicomTag.imageType.rawValue)?.value, .strings(["ORIGINAL", "PRIMARY"]))
        XCTAssertEqual(dataSet.element(for: 0x00400555)?.value, .sequence([]))
        XCTAssertEqual(dataSet.string(for: .lossyImageCompression), "00")
        XCTAssertEqual(dataSet.element(for: 0x00204000)?.value, .strings(["photo.png"]))
        XCTAssertNil(dataSet.element(for: DicomTag.conversionType.rawValue))
        var expected = Data()
        for row in 0..<2 { for column in 0..<4 { expected.append(contentsOf: [UInt8(column * 15), UInt8(row * 30), 128]) } }
        XCTAssertEqual(dataSet.element(for: .pixelData)?.value, .bytes(expected))

        let decoder = try DCMDecoder(data: try image.part10Data())
        XCTAssertEqual(decoder.info(for: .sopClassUID), DicomDicomizedImage.photographSOPClassUID)
        XCTAssertEqual(decoder.getPixels24()?.count, 4 * 2 * 3)
    }

    func test_photograph_keepsAJPEGAsItIsAndReducesSixteenBitsToEight() throws {
        let jpeg = try file("public.jpeg", [rgbImage()])
        let kept = try XCTUnwrap(DicomDicomizedImage.images(from: jpeg, kind: .photograph).first)
        XCTAssertEqual(kept.pixels, .jpeg(jpeg))
        XCTAssertEqual(try kept.dataSet().string(for: .sopClassUID), DicomDicomizedImage.photographSOPClassUID)
        XCTAssertEqual(try kept.transferSyntax(), .jpegBaseline)

        let png = try file("public.png", [gray16Image(columns: 2, rows: 1, values: [0, 65535])])
        let reduced = try XCTUnwrap(DicomDicomizedImage.images(from: png, kind: .photograph).first)
        XCTAssertEqual(reduced.pixels, .samples(.init(rows: 1, columns: 2, samplesPerPixel: 1, bitsAllocated: 8, frames: [Data([0, 255])])))
    }

    /// Issue #3438: a color JPEG without chrominance subsampling is YBR_FULL, which C.8.12.1.1.1 does not list for a
    /// VL image: a photograph decodes it to RGB, a Secondary Capture keeps it.
    func test_photograph_decodesAColorJPEGWithoutChrominanceSubsampling() throws {
        let (columns, rows) = (16, 8)
        var pixels = [UInt8](repeating: 0, count: columns * rows * 3)
        for index in pixels.indices { pixels[index] = UInt8(truncatingIfNeeded: index * 7) }
        let source = try JLIImage(width: columns, height: rows, pixelFormat: .uint8, colorModel: .rgb, data: pixels)
        let jpeg = Data(try JLIEncoder().encode(source, configuration: JLIEncoderConfiguration(
            quality: 90, chromaSubsampling: .yuv444, colorSpace: .yCbCr, progressive: false, restartInterval: 0,
            optimiseHuffman: false, adaptiveQuantization: false, perceptualQuantTables: false)))
        XCTAssertEqual(try DicomJPEGFrameHeader(jpeg).photometricInterpretation, "YBR_FULL")

        let capture = try XCTUnwrap(DicomDicomizedImage.images(from: jpeg, kind: .secondaryCapture).first)
        XCTAssertEqual(capture.pixels, .jpeg(jpeg))
        XCTAssertEqual(try capture.dataSet().string(for: .photometricInterpretation), "YBR_FULL")

        let photograph = try XCTUnwrap(DicomDicomizedImage.images(from: jpeg, kind: .photograph, origin: "photo.jpg").first)
        guard case .samples(let samples) = photograph.pixels else { return XCTFail("the JPEG was kept as it is") }
        XCTAssertEqual([samples.rows, samples.columns, samples.samplesPerPixel, samples.bitsAllocated], [rows, columns, 3, 8])
        let dataSet = try photograph.dataSet()
        XCTAssertEqual(dataSet.string(for: .photometricInterpretation), "RGB")
        XCTAssertEqual(dataSet.string(for: .lossyImageCompression), "01")
        XCTAssertEqual(try photograph.transferSyntax(), .explicitVRLittleEndian)
        let part10 = try photograph.part10Data(type2Attributes: .init(patientName: "Synthetic^Photo", patientID: "SYN-3438"))
        XCTAssertEqual(try DicomInstanceValidator.validate(part10).diagnostics.filter { $0.severity == .error }, [])

        let kept = DicomDicomizedImage(kind: .photograph, pixels: .jpeg(jpeg))
        XCTAssertThrowsError(try kept.dataSet()) { error in
            guard case .notAPhotograph = error as? DicomDicomizedImage.Failure else { return XCTFail("\(error)") }
        }
    }

    func test_photographs_passTheVLImageModulesOfTheInstanceValidator() throws {
        let color = try file("public.png", [rgbImage()])
        let gray = try file("public.png", [gray16Image(columns: 2, rows: 2, values: [0, 1000, 40000, 65535])])
        let jpeg = try file("public.jpeg", [rgbImage()])
        for (name, source) in [("colour", color), ("grayscale", gray), ("JPEG kept as it is", jpeg)] {
            let image = try XCTUnwrap(DicomDicomizedImage.images(from: source, kind: .photograph, origin: "photo").first)
            let part10 = try image.part10Data(type2Attributes: .init(patientName: "Synthetic^Photo", patientID: "SYN-3435"))
            let report = try DicomInstanceValidator.validate(part10)
            XCTAssertEqual(report.diagnostics.filter { $0.severity == .error }, [], name)
        }
    }

    func test_photographWithoutItsVLImageAttributes_isReportedByTheInstanceValidator() throws {
        let png = try file("public.png", [rgbImage()])
        let image = try XCTUnwrap(DicomDicomizedImage.images(from: png, kind: .photograph).first)
        var dataSet = try image.dataSet(type2Attributes: .init(patientName: "Synthetic^Photo", patientID: "SYN-3435"))
        dataSet.remove(0x00400555)
        dataSet.remove(0x00282110)
        dataSet.set(DicomDataElement(tag: 0x00280004, vr: .CS, value: .strings(["YBR_FULL"])))
        let part10 = try DicomDataSetWriter.part10Data(from: dataSet, options: DicomPart10WriterOptions(
            transferSyntax: .explicitVRLittleEndian, mediaStorageSOPClassUID: dataSet.string(for: .sopClassUID),
            mediaStorageSOPInstanceUID: dataSet.string(for: .sopInstanceUID)))

        let errors = try DicomInstanceValidator.validate(part10).diagnostics.filter { $0.severity == .error }

        XCTAssertTrue(errors.contains { $0.code == .requiredAttributeMissing && $0.path == [.tag(0x00400555)] })
        XCTAssertTrue(errors.contains { $0.code == .requiredAttributeMissing && $0.path == [.tag(0x00282110)] })
        XCTAssertTrue(errors.contains { $0.code == .attributeValueNotAllowed && $0.path == [.tag(0x00280004)] })
    }

    func test_photograph_refusesSeveralFramesAndSixteenBitSamples() {
        let frames = DicomDicomizedImage(kind: .photograph, pixels: .samples(.init(
            rows: 1, columns: 1, samplesPerPixel: 1, bitsAllocated: 8, frames: [Data([1]), Data([2])])))
        XCTAssertThrowsError(try frames.dataSet()) { XCTAssertEqual($0 as? DicomDicomizedImage.Failure, .notAPhotograph("2 frames")) }
        let word = DicomDicomizedImage(kind: .photograph, pixels: .samples(.init(
            rows: 1, columns: 1, samplesPerPixel: 1, bitsAllocated: 16, frames: [Data([1, 0])])))
        XCTAssertThrowsError(try word.dataSet()) { XCTAssertEqual($0 as? DicomDicomizedImage.Failure, .notAPhotograph("16-bit samples")) }
    }
}
