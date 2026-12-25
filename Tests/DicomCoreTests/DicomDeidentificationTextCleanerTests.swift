import XCTest
@testable import DicomCore

/// Issue #3408: Clean Descriptors replaces the identifiers the data set carries inside free text.
final class DicomDeidentificationTextCleanerTests: XCTestCase {
    private func cleaner() -> DicomDeidentificationTextCleaner {
        DicomDeidentificationTextCleaner(dataSet: DicomDataSet(elements: [
            DicomDataElement(tag: 0x0010_0010, vr: .PN, value: .strings(["SILVA^ANA MARIA"])),
            DicomDataElement(tag: 0x0010_0020, vr: .LO, value: .strings(["HC-778899"])),
            DicomDataElement(tag: 0x0010_0030, vr: .DA, value: .strings(["19700215"])),
            DicomDataElement(tag: 0x0008_0050, vr: .SH, value: .strings(["ACC12345"]))
        ]))
    }

    func test_cleaned_nameComponentsInAnyCase_areReplacedAsWholeWords() {
        XCTAssertEqual(cleaner().cleaned("TC de crânio da paciente Ana Maria Silva", vr: .LT),
                       "TC de crânio da paciente REMOVED REMOVED")
        XCTAssertEqual(cleaner().cleaned("ANATOMIA SILVANA", vr: .LO), "ANATOMIA SILVANA", "no match inside a word")
    }

    func test_cleaned_patientIDAccessionAndBirthDateForms_areReplaced() {
        XCTAssertEqual(cleaner().cleaned("Reg HC-778899, pedido ACC12345, nasc. 15/02/1970 (1970-02-15)", vr: .LT),
                       "Reg REMOVED, pedido REMOVED, nasc. REMOVED (REMOVED)")
    }

    func test_cleaned_textWithoutIdentifiers_isUnchanged() {
        XCTAssertEqual(cleaner().cleaned("ABDOME TOTAL COM CONTRASTE", vr: .LO), "ABDOME TOTAL COM CONTRASTE")
    }

    func test_cleaned_replacementLongerThanTheVRAllows_isTruncated() {
        let text = String(repeating: "X", count: 56) + " ANA Z"
        XCTAssertEqual(cleaner().cleaned(text, vr: .LO).count, 64)
    }

    func test_cleaned_shortNameParticles_areNotIdentifiers() {
        let cleaner = DicomDeidentificationTextCleaner(dataSet: DicomDataSet(elements: [
            DicomDataElement(tag: 0x0010_0010, vr: .PN, value: .strings(["DE SOUZA^JO"]))
        ]))
        XCTAssertEqual(cleaner.cleaned("TC DE TORAX DE JO SOUZA", vr: .LO), "TC DE TORAX DE JO REMOVED")
    }
}
