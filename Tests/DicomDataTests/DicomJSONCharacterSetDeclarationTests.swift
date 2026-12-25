import XCTest
@testable import DicomData

/// Issue #3411: DICOM JSON is Unicode and often carries text outside the default repertoire without
/// (0008,0005). Decoding stays strict by default; `declaresUnicodeCharacterSet` declares ISO_IR 192.
final class DicomJSONCharacterSetDeclarationTests: XCTestCase {
    private func json(patientName: String, characterSet: String? = nil, inSequence: Bool = false) -> Data {
        var object: [String: Any] = [:]
        let name: [String: Any] = ["vr": "PN", "Value": [["Alphabetic": patientName]]]
        if inSequence {
            object["00400275"] = ["vr": "SQ", "Value": [["00100010": name]]]
        } else {
            object["00100010"] = name
        }
        if let characterSet { object["00080005"] = ["vr": "CS", "Value": [characterSet]] }
        return try! JSONSerialization.data(withJSONObject: [object])
    }

    private var declaring: DicomJSONCodec.DecodingOptions {
        var options = DicomJSONCodec.DecodingOptions()
        options.declaresUnicodeCharacterSet = true
        return options
    }

    func test_decode_nonASCIITextWithoutCharacterSet_staysUndeclaredAndUnwritableByDefault() throws {
        let decoded = try XCTUnwrap(DicomJSONCodec.decode(json(patientName: "João^José")).first)
        XCTAssertNil(decoded.dataSet.element(for: .specificCharacterSet))
        XCTAssertEqual(decoded.dataSet.string(for: .patientName), "João^José")
        XCTAssertThrowsError(try DicomDataSetWriter.dataSetData(from: decoded.dataSet))
    }

    func test_decode_nonASCIITextWithOption_declaresISOIR192AndWritesUTF8() throws {
        for name in ["João^José", "山田^太郎"] {
            let decoded = try XCTUnwrap(DicomJSONCodec.decode(json(patientName: name), options: declaring).first)
            XCTAssertEqual(decoded.dataSet.string(for: .specificCharacterSet), "ISO_IR 192", name)
            XCTAssertEqual(decoded.diagnostics, [.init(code: .unicodeCharacterSetDeclared, path: [.tag(0x00080005)])], name)
            let written = try DicomDataSetWriter.dataSetData(from: decoded.dataSet)
            XCTAssertNotNil(written.range(of: Data(name.utf8)), name)
        }
    }

    func test_decode_nonASCIITextInsideSequenceWithOption_declaresAtTopLevel() throws {
        let decoded = try XCTUnwrap(DicomJSONCodec.decode(json(patientName: "José", inSequence: true), options: declaring).first)
        XCTAssertEqual(decoded.dataSet.string(for: .specificCharacterSet), "ISO_IR 192")
        XCTAssertNoThrow(try DicomDataSetWriter.dataSetData(from: decoded.dataSet))
    }

    func test_decode_asciiTextWithOption_addsNoDeclaration() throws {
        let decoded = try XCTUnwrap(DicomJSONCodec.decode(json(patientName: "SILVA^JOAO"), options: declaring).first)
        XCTAssertNil(decoded.dataSet.element(for: .specificCharacterSet))
        XCTAssertEqual(decoded.diagnostics, [])
    }

    func test_decode_declaredCharacterSetWithOption_isKept() throws {
        let data = json(patientName: "João", characterSet: "ISO_IR 100")
        let decoded = try XCTUnwrap(DicomJSONCodec.decode(data, options: declaring).first)
        XCTAssertEqual(decoded.dataSet.string(for: .specificCharacterSet), "ISO_IR 100")
        XCTAssertEqual(decoded.diagnostics, [])
    }

    /// The option belongs to DICOM JSON: a Native DICOM Model document is decoded as it declares itself.
    func test_nativeXMLDecode_withOption_addsNoDeclaration() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?><NativeDicomModel xmlns="http://dicom.nema.org/PS3.19/models/NativeDICOM">\
        <DicomAttribute tag="00100020" vr="LO" keyword="PatientID"><Value number="1">João</Value></DicomAttribute>\
        </NativeDicomModel>
        """
        let decoded = try DicomNativeXMLCodec.decode(Data(xml.utf8), options: declaring)
        XCTAssertEqual(decoded.dataSet.string(for: .patientID), "João")
        XCTAssertNil(decoded.dataSet.element(for: .specificCharacterSet))
        XCTAssertEqual(decoded.diagnostics, [])
    }

    func test_streamDecoder_nonASCIITextWithOption_declaresISOIR192() throws {
        var decoder = DicomJSONStreamDecoder(options: declaring)
        let decoded = try decoder.feed(json(patientName: "João"))
        try decoder.finish()
        XCTAssertEqual(decoded.first?.dataSet.string(for: .specificCharacterSet), "ISO_IR 192")
    }
}
