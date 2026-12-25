//
//  ConvertCommandTests.swift
//  dicomtoolTests
//
//  Checks Part 10, JSON, and XML conversion, bulk-data omission reporting, and lossy-output
//  refusal.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import ArgumentParser
import DicomCore
import Foundation
import XCTest
@testable import dicomtool

final class ConvertCommandTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("convert-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func dataSet() throws -> DicomDataSet {
        DicomSecondaryCaptureBuilder.dataSet(
            pixelData: try .rgb8(columns: 2, rows: 2, data: Data(repeating: 7, count: 12)),
            options: .init(sopInstanceUID: "2.25.23229971", studyInstanceUID: "2.25.23229972", seriesInstanceUID: "2.25.23229973",
                           seriesNumber: 1, instanceNumber: 1),
            requiredType2Attributes: .init())
            .setting(.init(tag: 0x00100010, vr: .PN, value: .strings(["Convert^Case=変換^症例"])))
    }

    /// The Part 10 reader also surfaces the file meta group; the comparison covers the data set proper.
    private func withoutFileMeta(_ dataSet: DicomDataSet) -> DicomDataSet {
        DicomDataSet(elements: dataSet.elements.filter { $0.group != 0x0002 })
    }

    func test_convert_roundTripsPart10ThroughJSONAndXML() throws {
        let original = try dataSet()
        let part10 = directory.appendingPathComponent("in.dcm")
        try DicomDataSetWriter.part10Data(from: original).write(to: part10)
        let json = directory.appendingPathComponent("out.json"), xml = directory.appendingPathComponent("out.xml")
        let back = directory.appendingPathComponent("back.dcm"), viaXML = directory.appendingPathComponent("via-xml.dcm")
        var toJSON = try ConvertCommand.parse([part10.path, "--to", "json", "--output", json.path])
        try toJSON.run()
        var toXML = try ConvertCommand.parse([json.path, "--to", "xml", "--output", xml.path])
        try toXML.run()
        var toDICOM = try ConvertCommand.parse([xml.path, "--to", "dicom", "--output", back.path])
        try toDICOM.run()
        var jsonToDICOM = try ConvertCommand.parse([json.path, "--to", "dicom", "--output", viaXML.path])
        try jsonToDICOM.run()
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: json)) as? [String: Any])
        XCTAssertEqual((object["00100010"] as? [String: Any])?["Value"] as? [[String: String]], [["Alphabetic": "Convert^Case", "Ideographic": "変換^症例"]])
        XCTAssertNotNil((object["7FE00010"] as? [String: Any])?["InlineBinary"])
        XCTAssertTrue(String(decoding: try Data(contentsOf: xml), as: UTF8.self).contains("<NativeDicomModel xmlns=\"http://dicom.nema.org/PS3.19/models/NativeDICOM\" xml:space=\"preserve\">"))
        for output in [back, viaXML] {
            let decoder = try DCMDecoder(contentsOf: output)
            let reparsed = try DicomPart10PixelDataPreserver.dataSet(from: decoder)
            XCTAssertEqual(reparsed.string(for: .patientName), "Convert^Case=変換^症例")
            XCTAssertEqual(reparsed.element(for: .pixelData)?.value, .bytes(Data(repeating: 7, count: 12)))
            XCTAssertEqual(try DicomJSONCodec.encode(withoutFileMeta(reparsed)), try DicomJSONCodec.encode(original))
        }
    }

    /// Issue #3436: a Part 10 object without Pixel Data converts whatever its SOP Class, here a Color Palette.
    func test_convert_part10ObjectWithoutPixelData_writesItsDataSet() throws {
        let palette = directory.appendingPathComponent("palette.dcm"), json = directory.appendingPathComponent("palette.json")
        try DicomDataSetWriter.part10Data(from: DicomDataSet(elements: [
            DicomDataElement(tag: DicomTag.sopClassUID.rawValue, vr: .UI, value: .strings(["1.2.840.10008.5.1.4.39.1"])),
            DicomDataElement(tag: DicomTag.sopInstanceUID.rawValue, vr: .UI, value: .strings(["2.25.34361"])),
            DicomDataElement(tag: 0x00700080, vr: .CS, value: .strings(["HOT_IRON"]))
        ])).write(to: palette)
        XCTAssertThrowsError(try DCMDecoder(contentsOf: palette))
        var toJSON = try ConvertCommand.parse([palette.path, "--to", "json", "--output", json.path])
        try toJSON.run()
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: json)) as? [String: Any])
        XCTAssertEqual((object["00700080"] as? [String: Any])?["Value"] as? [String], ["HOT_IRON"])
        XCTAssertEqual((object["00080016"] as? [String: Any])?["Value"] as? [String], ["1.2.840.10008.5.1.4.39.1"])
    }

    /// Issue #3438: a file that ends inside a sequence item is refused with exit 65 instead of being converted
    /// with the sequence empty; the decoder names the sequence it could not read whole.
    func test_convert_part10WithTruncatedSequence_isRefusedWithExit65() throws {
        let item = DicomDataSet(elements: [
            DicomDataElement(tag: DicomTag.referencedSOPInstanceUID.rawValue, vr: .UI, value: .strings(["2.25.34381"]))
        ])
        let whole = try DicomDataSetWriter.part10Data(from: DicomDataSet(elements: [
            DicomDataElement(tag: DicomTag.sopClassUID.rawValue, vr: .UI, value: .strings(["1.2.840.10008.5.1.4.39.1"])),
            DicomDataElement(tag: DicomTag.sopInstanceUID.rawValue, vr: .UI, value: .strings(["2.25.34382"])),
            DicomDataElement(tag: 0x00081140, vr: .SQ, value: .sequence([.init(dataSet: item), .init(dataSet: item)]))
        ]))
        XCTAssertEqual(try DCMDecoder(data: whole, requiresImage: false).unreadableSequences, [])
        let truncated = whole.dropLast(6)
        let decoder = try DCMDecoder(data: truncated, requiresImage: false)
        XCTAssertEqual(decoder.unreadableSequences.map(\.tag), [0x00081140])
        XCTAssertEqual(decoder.dataSet[0x00081140]?.value, .sequence([]))

        let input = directory.appendingPathComponent("truncated.dcm"), output = directory.appendingPathComponent("truncated.json")
        try truncated.write(to: input)
        var toJSON = try ConvertCommand.parse([input.path, "--to", "json", "--output", output.path])
        XCTAssertThrowsError(try toJSON.run()) { XCTAssertEqual($0 as? ExitCode, ExitCode(65)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    /// Issue #3362: a Big Endian source keeps its sample values in the Little Endian Part 10 output, converted
    /// directly or through JSON and XML, whose documents declare the source syntax.
    func test_convert_bigEndianSource_writesLittleEndianPart10WithTheSameSamples() throws {
        func unsigned(_ tag: DicomTag, _ value: UInt) -> DicomDataElement {
            DicomDataElement(tag: tag.rawValue, vr: .US, value: .unsignedIntegers([value]))
        }
        func text(_ tag: DicomTag, _ vr: DicomVR, _ value: String) -> DicomDataElement {
            DicomDataElement(tag: tag.rawValue, vr: vr, value: .strings([value]))
        }
        let samples: [UInt16] = [1, 256, 4_095, 513]
        let native = try DicomDataSetWriter.part10Data(from: DicomDataSet(elements: [
            text(.sopClassUID, .UI, "1.2.840.10008.5.1.4.1.1.7"), text(.sopInstanceUID, .UI, "2.25.33623"),
            text(.modality, .CS, "OT"), unsigned(.samplesPerPixel, 1), text(.photometricInterpretation, .CS, "MONOCHROME2"),
            unsigned(.rows, 2), unsigned(.columns, 2), unsigned(.bitsAllocated, 16), unsigned(.bitsStored, 12),
            unsigned(.highBit, 11), unsigned(.pixelRepresentation, 0),
            DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OW,
                             value: .bytes(Data(samples.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })))
        ]))
        let bigEndian = directory.appendingPathComponent("big.dcm")
        try DicomTranscoder().transcode(native, to: .explicitVRBigEndian).write(to: bigEndian)
        XCTAssertEqual(try DCMDecoder(contentsOf: bigEndian).getPixels16(), samples)

        let json = directory.appendingPathComponent("big.json"), xml = directory.appendingPathComponent("big.xml")
        var toJSON = try ConvertCommand.parse([bigEndian.path, "--to", "json", "--output", json.path])
        try toJSON.run()
        var toXML = try ConvertCommand.parse([bigEndian.path, "--to", "xml", "--output", xml.path])
        try toXML.run()
        for input in [bigEndian, json, xml] {
            let output = directory.appendingPathComponent("little-\(input.lastPathComponent).dcm")
            var toDICOM = try ConvertCommand.parse([input.path, "--to", "dicom", "--output", output.path])
            try toDICOM.run()
            let decoder = try DCMDecoder(contentsOf: output)
            XCTAssertEqual(decoder.info(for: .transferSyntaxUID), DicomTransferSyntax.explicitVRLittleEndian.rawValue, input.lastPathComponent)
            XCTAssertEqual(decoder.getPixels16(), samples, "from \(input.lastPathComponent)")
        }
    }

    /// Issue #3421: DICOM JSON with text outside the default repertoire and no Specific Character Set becomes
    /// Part 10 that declares ISO_IR 192; the XML output gains no declaration.
    func test_convert_jsonWithUndeclaredNonASCIIText_writesPart10DeclaringISOIR192() throws {
        let json = directory.appendingPathComponent("undeclared.json")
        try Data(#"{"00080016":{"vr":"UI","Value":["1.2.840.10008.5.1.4.1.1.7"]},"00080018":{"vr":"UI","Value":["2.25.34211"]},"00100010":{"vr":"PN","Value":[{"Alphabetic":"João^José"}]}}"#.utf8)
            .write(to: json)
        let part10 = directory.appendingPathComponent("undeclared.dcm"), xml = directory.appendingPathComponent("undeclared.xml")
        var toDICOM = try ConvertCommand.parse([json.path, "--to", "dicom", "--output", part10.path])
        try toDICOM.run()
        let stored = try DicomStoreRequest(part10FileAt: part10)
        let reparsed = try DicomDataSetParser.dataSet(from: stored.dataSetData, transferSyntax: stored.transferSyntax)
        XCTAssertEqual(reparsed.string(for: .specificCharacterSet), "ISO_IR 192")
        XCTAssertEqual(reparsed.string(for: .patientName), "João^José")
        var toXML = try ConvertCommand.parse([json.path, "--to", "xml", "--output", xml.path])
        try toXML.run()
        let document = String(decoding: try Data(contentsOf: xml), as: UTF8.self)
        XCTAssertFalse(document.contains("00080005"))
        XCTAssertTrue(document.contains("João"))
    }

    func test_convert_reportsBulkDataOmissionAndRefusesLossyOutputs() throws {
        let json = directory.appendingPathComponent("bulk.json")
        try Data(#"{"00080016":{"vr":"UI","Value":["1.2.840.10008.5.1.4.1.1.7"]},"7FE00010":{"vr":"OB","BulkDataURI":"https://a.example/px"}}"#.utf8).write(to: json)
        var toXML = try ConvertCommand.parse([json.path, "--to", "xml", "--output", directory.appendingPathComponent("bulk.xml").path])
        XCTAssertNoThrow(try toXML.run())
        var toDICOM = try ConvertCommand.parse([json.path, "--to", "dicom", "--output", directory.appendingPathComponent("bulk.dcm").path])
        XCTAssertThrowsError(try toDICOM.run()) { XCTAssertEqual($0 as? ExitCode, ExitCode(65)) }
        let bad = directory.appendingPathComponent("bad.json")
        try Data(#"{"00280010":{"vr":"US","Value":[70000]}}"#.utf8).write(to: bad)
        var badCommand = try ConvertCommand.parse([bad.path, "--to", "xml"])
        XCTAssertThrowsError(try badCommand.run()) { XCTAssertEqual($0 as? ExitCode, ExitCode(65)) }
        let unknown = directory.appendingPathComponent("unknown.bin")
        try Data([1, 2, 3]).write(to: unknown)
        var unknownCommand = try ConvertCommand.parse([unknown.path, "--to", "json"])
        XCTAssertThrowsError(try unknownCommand.run())
        var tooLarge = try ConvertCommand.parse([json.path, "--to", "xml", "--maximum-bytes", "8"])
        XCTAssertThrowsError(try tooLarge.run())
        XCTAssertTrue(DicomTool.configuration.subcommands.contains { $0 == ConvertCommand.self })
    }
}
