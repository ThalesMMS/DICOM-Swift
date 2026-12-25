//
//  DicomISO2022UnreturnedRepertoireTests.swift
//  DicomDataTests
//
//  Reads ISO 2022 Person Names whose value does not return to the initial repertoire before a delimiter
//  or the end of the value (issue #3389).
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation
import XCTest
@testable import DicomData

final class DicomISO2022UnreturnedRepertoireTests: XCTestCase {
    private static let toASCII: [UInt8] = [0x1B, 0x28, 0x42]
    private static let toRomaji: [UInt8] = [0x1B, 0x28, 0x4A]
    private static let toLatin1: [UInt8] = [0x1B, 0x2D, 0x41]

    /// (declaration, name, escape that returns to the initial repertoire)
    private static let cases: [(terms: [String], name: String, reset: [UInt8])] = [
        (["", "ISO 2022 IR 87"], "Yamada^Tarou=山田^太郎=やまだ^たろう", toASCII),
        (["ISO 2022 IR 13", "ISO 2022 IR 87"], "ﾔﾏﾀﾞ^ﾀﾛｳ=山田^太郎=やまだ^たろう", toRomaji),
        (["ISO 2022 IR 100", "ISO 2022 IR 149"], "Hong^Gildong=洪^吉洞=홍^길동", toLatin1)
    ]

    func test_validEncoding_isTheBaselineOfEveryCase() throws {
        for test in Self.cases {
            let charset = DicomSpecificCharacterSet(definedTerms: test.terms)
            let bytes = try charset.encodeValidated(test.name, vr: .PN)
            XCTAssertTrue(bytes.suffix(test.reset.count).elementsEqual(test.reset), test.name)
            XCTAssertEqual(try charset.decodeValidated(bytes, vr: .PN), test.name)
        }
    }

    func test_valueThatDoesNotReturnAtItsEnd_decodesToTheExpectedText() throws {
        for test in Self.cases {
            let charset = DicomSpecificCharacterSet(definedTerms: test.terms)
            let bytes = try withoutFinalReset(test, charset: charset)
            XCTAssertThrowsError(try charset.decodeValidated(bytes, vr: .PN), test.name)
            XCTAssertEqual(charset.decode(bytes, vr: .PN), test.name)
        }
    }

    func test_g1ThatDoesNotReturnBeforeADelimiter_decodesToTheExpectedText() throws {
        // Latin-1 is the initial G1; the Korean groups never designate it back, so every "^", "=" and the end
        // of the value are reached with KS X 1001 still in G1.
        let test = Self.cases[2]
        let charset = DicomSpecificCharacterSet(definedTerms: test.terms)
        let valid = Array(try charset.encodeValidated(test.name, vr: .PN))
        var bytes: [UInt8] = []
        var index = 0
        while index < valid.count {
            if valid[index...].starts(with: test.reset) { index += test.reset.count } else { bytes.append(valid[index]); index += 1 }
        }
        XCTAssertLessThan(bytes.count, valid.count)
        XCTAssertThrowsError(try charset.decodeValidated(Data(bytes), vr: .PN))
        XCTAssertEqual(charset.decode(Data(bytes), vr: .PN), test.name)
    }

    func test_strictRead_refusesAndRecoveryReadsTheTextWithADiagnostic() throws {
        for test in Self.cases {
            let charset = DicomSpecificCharacterSet(definedTerms: test.terms)
            var name = try withoutFinalReset(test, charset: charset)
            if !name.count.isMultiple(of: 2) { name.append(0x20) }
            var wire = try DicomDataSetWriter.dataSetData(from: .init(elements: [
                .init(tag: 0x0008_0005, vr: .CS, value: .strings(test.terms))
            ]))
            let offset = wire.count + 8
            wire.append(contentsOf: [0x10, 0, 0x10, 0, 0x50, 0x4E, UInt8(name.count), 0] + name)

            XCTAssertThrowsError(try DicomDataSetParser.read(from: wire), test.name)
            let result = try DicomDataSetParser.read(from: wire, mode: .recover)
            XCTAssertEqual(result.dataSet[.patientName]?.vr, .PN)
            XCTAssertEqual(result.dataSet.string(for: 0x0010_0010), test.name)
            XCTAssertEqual(result.diagnostics, [
                .init(tag: 0x0010_0010, offset: offset, reason: .textNotReturnedToInitialRepertoire)
            ])
            // The lenient read gives the same text.
            XCTAssertEqual(try DicomDataSetParser.dataSet(from: wire).string(for: 0x0010_0010), test.name)
        }
    }

    func test_tolerance_doesNotExtendToOtherEncodingErrors() throws {
        let charset = DicomSpecificCharacterSet(definedTerms: ["", "ISO 2022 IR 87"])
        let codec = try DicomISO2022Codec(terms: ["", "ISO 2022 IR 87"])
        let invalid: [[UInt8]] = [
            [0x3D, 0x1B, 0x24, 0x42, 0x3B], // Incomplete two-byte character.
            [0x3D, 0x1B, 0x24, 0x40, 0x3B, 0x33], // Undeclared escape.
            [0x3D, 0x8E, 0x41] // No G1 to read a GR byte from.
        ]
        for bytes in invalid {
            XCTAssertThrowsError(try codec.decode(Data(bytes), vr: .PN, toleratesUnreturnedRepertoire: true),
                                 bytes.description)
            XCTAssertThrowsError(try charset.decodeValidated(Data(bytes), vr: .PN), bytes.description)
        }
    }

    private func withoutFinalReset(_ test: (terms: [String], name: String, reset: [UInt8]),
                                   charset: DicomSpecificCharacterSet) throws -> Data {
        let bytes = try charset.encodeValidated(test.name, vr: .PN)
        return bytes.dropLast(test.reset.count)
    }
}
