import XCTest
@testable import DicomData

/// Issue #3387: a data set declared Explicit VR Little Endian and encoded in Implicit VR.
final class DicomImplicitVRInExplicitSyntaxTests: XCTestCase {
    private let source = DicomDataSet(elements: [
        DicomDataElement(tag: 0x0008_0060, vr: .CS, value: .strings(["CT"])),
        DicomDataElement(tag: 0x0010_0010, vr: .PN, value: .strings(["DOE^JANE"])),
        DicomDataElement(tag: 0x0028_0010, vr: .US, value: .unsignedIntegers([512]))
    ])

    func test_strictRead_implicitDataDeclaredExplicit_throws() throws {
        let implicit = try DicomDataSetWriter.dataSetData(from: source, transferSyntax: .implicitVRLittleEndian)
        XCTAssertThrowsError(try DicomDataSetParser.read(from: implicit, transferSyntax: .explicitVRLittleEndian))
    }

    func test_recoveryRead_implicitDataDeclaredExplicit_readsValuesAndNamesTheDivergence() throws {
        let implicit = try DicomDataSetWriter.dataSetData(from: source, transferSyntax: .implicitVRLittleEndian)
        let result = try DicomDataSetParser.read(from: implicit, transferSyntax: .explicitVRLittleEndian, mode: .recover)
        XCTAssertEqual(result.dataSet.string(for: 0x0010_0010), "DOE^JANE")
        XCTAssertEqual(result.dataSet.element(for: 0x0028_0010)?.intValue, 512)
        XCTAssertEqual(result.diagnostics.map(\.reason), [.implicitVRInExplicitTransferSyntax])
        XCTAssertEqual(result.diagnostics.first?.tag, 0x0008_0060)
    }

    func test_recoveryRead_explicitData_reportsNothing() throws {
        let explicit = try DicomDataSetWriter.dataSetData(from: source, transferSyntax: .explicitVRLittleEndian)
        let result = try DicomDataSetParser.read(from: explicit, transferSyntax: .explicitVRLittleEndian, mode: .recover)
        XCTAssertTrue(result.diagnostics.isEmpty)
        XCTAssertNil(DicomDataSetParser.firstElementTagIfImplicitVR(in: explicit, at: 0))
    }
}
