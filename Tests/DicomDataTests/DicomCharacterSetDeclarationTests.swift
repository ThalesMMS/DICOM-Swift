import XCTest
@testable import DicomData

/// Issue #3385: a data set built in memory with non-ASCII text needs (0008,0005) before the writer accepts it.
final class DicomCharacterSetDeclarationTests: XCTestCase {
    private func dataSet(patientName: String) -> DicomDataSet {
        DicomDataSet(elements: [
            DicomDataElement(tag: 0x0008_0052, vr: .CS, value: .strings(["STUDY"])),
            DicomDataElement(tag: 0x0010_0010, vr: .PN, value: .strings([patientName]))
        ])
    }

    func test_writer_nonASCIITextWithoutCharacterSet_throws() {
        XCTAssertThrowsError(try DicomDataSetWriter.dataSetData(
            from: dataSet(patientName: "João*"), transferSyntax: .implicitVRLittleEndian
        ))
    }

    func test_declaring_asciiText_leavesDataSetUnchanged() {
        let ascii = dataSet(patientName: "SILVA*")
        XCTAssertEqual(ascii.declaringCharacterSetForText(), ascii)
    }

    func test_declaring_latin1Text_declaresISOIR100AndEncodes() throws {
        let declared = dataSet(patientName: "João*").declaringCharacterSetForText()
        XCTAssertEqual(declared.string(for: 0x0008_0005), "ISO_IR 100")
        let encoded = try DicomDataSetWriter.dataSetData(from: declared, transferSyntax: .implicitVRLittleEndian)
        XCTAssertNotNil(encoded.range(of: Data([0x4A, 0x6F, 0xE3, 0x6F, 0x2A])))
    }

    func test_declaring_textOutsideLatin1_declaresISOIR192AndEncodes() throws {
        let declared = dataSet(patientName: "山田*").declaringCharacterSetForText()
        XCTAssertEqual(declared.string(for: 0x0008_0005), "ISO_IR 192")
        let encoded = try DicomDataSetWriter.dataSetData(from: declared, transferSyntax: .implicitVRLittleEndian)
        XCTAssertNotNil(encoded.range(of: Data("山田*".utf8)))
    }

    func test_part10OfANewObject_declaresOnlyWhatItsTextNeeds() throws {
        for (name, characterSet) in [("SILVA", nil), ("João", "ISO_IR 100"), ("Ω", "ISO_IR 192")] as [(String, String?)] {
            let data = try DicomDataSetWriter.part10Data(fromNewObject: dataSet(patientName: name))
            let declaration = Data([0x08, 0x00, 0x05, 0x00]) + Data("CS".utf8)
            XCTAssertEqual(data.range(of: declaration) != nil, characterSet != nil, name)
            if let characterSet { XCTAssertNotNil(data.range(of: Data(characterSet.utf8)), name) }
        }
    }

    /// IsiX issue #4189. Also inside a sequence, as the Verifying Observer of a report.
    func test_part10OfANewObject_placesIdeographsOfTheFirstGroupInTheSecond() throws {
        for (name, expected) in [
            ("张^三", "=张^三"), ("홍^길동", "=홍^길동"), ("=山田^太郎", "=山田^太郎"), ("山田^太郎==やまだ^たろう", "=山田^太郎=やまだ^たろう"),
            ("Yamada^Tarou=山田^太郎", "Yamada^Tarou=山田^太郎"), ("ﾔﾏﾀﾞ^ﾀﾛｳ", "=ﾔﾏﾀﾞ^ﾀﾛｳ"), ("João", "João")
        ] {
            let object = dataSet(patientName: name).setting(DicomDataElement(
                tag: 0x0040_A073, vr: .SQ, value: .sequence([DicomSequenceItem(dataSet: dataSet(patientName: name))])
            ))
            let placed = object.placingIdeographicNames()
            XCTAssertEqual(placed.string(for: 0x0010_0010), expected)
            XCTAssertEqual(placed.sequenceItems(for: 0x0040_A073).first?.dataSet.string(for: 0x0010_0010), expected)
            XCTAssertNoThrow(try DicomDataSetWriter.part10Data(
                fromNewObject: object, options: DicomPart10WriterOptions(validationPurpose: .instance)
            ))
        }
        // A name that was not placed is still refused.
        let unplaced = dataSet(patientName: "张^三").declaringCharacterSetForText()
        XCTAssertThrowsError(try DicomDataSetWriter.dataSetData(from: unplaced, purpose: .instance))
    }

    func test_declaring_existingDeclaration_isKept() {
        let utf8 = dataSet(patientName: "João*")
            .setting(DicomDataElement(tag: 0x0008_0005, vr: .CS, value: .strings(["ISO_IR 192"])))
        XCTAssertEqual(utf8.declaringCharacterSetForText(), utf8)
    }

    func test_declaring_textInsideSequence_declaresAtTopLevel() {
        let item = DicomSequenceItem(dataSet: dataSet(patientName: "José"))
        let outer = DicomDataSet(elements: [
            DicomDataElement(tag: 0x0040_0275, vr: .SQ, value: .sequence([item]))
        ])
        XCTAssertEqual(outer.declaringCharacterSetForText().string(for: 0x0008_0005), "ISO_IR 100")
    }
}
