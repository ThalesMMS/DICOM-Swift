//
//  DicomSRTableTests.swift
//  DicomCoreTests
//
//  TABLE content items read into a typed table and render (PS3.3 C.18.10, issue #3021).
//
//  Thales Matheus Mendonça Santos — October 2026
//

import Foundation
import XCTest
@testable import DicomCore

/// TABLE content items read into a typed table and render (PS3.3 C.18.10, issue #3021).
final class DicomSRTableTests: XCTestCase {
    func test_tableContentItem_readsDefinitionsCellsAndRenders() throws {
        let report = try XCTUnwrap(try DCMDecoder(data: Self.reportWithTable()).structuredReport)
        let item = try XCTUnwrap(report.root.flattened.first { $0.valueType == "TABLE" })
        let table = try XCTUnwrap(item.table)

        XCTAssertEqual(table.rowCount, 2)
        XCTAssertEqual(table.columnCount, 3)
        XCTAssertEqual(table.rowDefinition(2)?.conceptName?.codeMeaning, "Lesion 2")
        XCTAssertEqual(table.columnDefinition(1)?.conceptName?.codeMeaning, "Long axis")
        XCTAssertEqual(table.columnDefinition(1)?.measurementUnits?.codeValue, "mm")
        // A single-cell item, a multi-valued column item and a coded cell.
        XCTAssertEqual(table.cell(row: 1, column: 1)?.value, .numeric(12.5))
        XCTAssertEqual(table.cell(row: 2, column: 1)?.value, .numeric(8))
        XCTAssertEqual(table.cell(row: 1, column: 2)?.value, .numeric(7))
        XCTAssertEqual(table.cell(row: 2, column: 2)?.value, .numeric(6))
        XCTAssertEqual(table.units(row: 2, column: 2)?.codeValue, "mm")
        XCTAssertEqual(table.cell(row: 1, column: 3)?.value,
                       .code(DicomCodedConcept(codeValue: "T-28000", codingSchemeDesignator: "SRT", codeMeaning: "Lung")))
        XCTAssertEqual(table.cell(row: 2, column: 3)?.value, .text("Liver"))

        let rows = DicomStructuredReportRenderer.tableRows(table)
        XCTAssertEqual(rows, [
            ["", "Long axis", "Short axis", "Site"],
            ["Lesion 1", "12.5 mm", "7 mm", "Lung"],
            ["Lesion 2", "8 mm", "6 mm", "Liver"],
        ])
        XCTAssertTrue(DicomStructuredReportRenderer.text(report).contains("TABLE Lesions: Lesion 1: Long axis 12.5 mm"))
        XCTAssertTrue(DicomStructuredReportRenderer.html(report).contains("<tr><td>Lesion 2</td><td>8 mm</td><td>6 mm</td><td>Liver</td></tr>"))
    }

    /// Issue #4373: the identifier is UL, but the VR the file states decides how it is read.
    func test_cellReferenceThatIsNotAnItemNumber_isDiscardedAndTheOtherCellsStay() throws {
        let cases: [(vr: DicomVR, value: DicomDataValue, expected: [Int])] = [
            (.FD, .floats([.nan]), []), (.FD, .floats([.infinity]), []), (.FL, .floats([-.infinity]), []),
            (.DS, .strings(["1e300"]), []), (.UV, .unsignedIntegers([.max]), []),
            // The path without the invalid number would name another item.
            (.FD, .floats([1, .nan, 2]), []),
            (.SV, .signedIntegers([.max]), [.max]), (.FD, .floats([1, 2]), [1, 2]), (.DS, .strings(["1", "2 "]), [1, 2]),
            (.UL, .unsignedIntegers([1, 2]), [1, 2]),
        ]
        for (vr, value, expected) in cases {
            let report = try XCTUnwrap(try DCMDecoder(data: Self.report(with: Self.table(rows: 1, columns: 2, cells: [
                Self.cell(row: 1, column: 1, [DicomDataElement(tag: 0x0040DB73, vr: vr, value: value)]),
                Self.cell(row: 1, column: 2, Self.number(7)),
            ]))).structuredReport)
            let table = try XCTUnwrap(report.root.flattened.first { $0.valueType == "TABLE" }?.table)

            XCTAssertEqual(table.cell(row: 1, column: 1)?.value, .reference(expected), "\(vr) \(value)")
            XCTAssertEqual(table.cell(row: 1, column: 2)?.value, .numeric(7), "\(vr) \(value)")
        }
    }

    func test_sparseTableAndReferenceCells_areKept() throws {
        let item = DicomDataSet(elements: [
            DicomDataElement(tag: DicomTag.valueType.rawValue, vr: .CS, value: .strings(["TABLE"])),
            Self.table(rows: 2, columns: 2, cells: [
                DicomDataSet(elements: [
                    DicomDataElement(tag: 0x0040A804, vr: .UL, value: .unsignedIntegers([2])),
                    DicomDataElement(tag: 0x0040A805, vr: .UL, value: .unsignedIntegers([2])),
                    DicomDataElement(tag: 0x0040DB73, vr: .UL, value: .unsignedIntegers([1, 2])),
                ]),
            ]),
        ])

        let table = try XCTUnwrap(DicomSRTable(contentItem: item))

        XCTAssertNil(table.cell(row: 1, column: 1))
        XCTAssertEqual(table.cell(row: 2, column: 2)?.value, .reference([1, 2]))
    }

    /// Issue #3992: the rows without a cell are not created, and the reduction is stated.
    func test_tableThatDeclaresBillionsOfRows_rendersTheRowsPresentAndANotice() throws {
        let report = try XCTUnwrap(try DCMDecoder(data: Self.report(with: Self.table(
            rows: 4_000_000_000, columns: 2,
            rowDefinitions: [Self.axis(0x0040A804, 5, Self.code("L5", "99ISIS", "Lesion 5"))],
            cells: [Self.cell(row: 3_999_999_999, column: 2, Self.number(7))]
        ))).structuredReport)
        let table = try XCTUnwrap(report.root.flattened.first { $0.valueType == "TABLE" }?.table)
        let notice = "Table reduced: 2 of 4000000000 rows and 1 of 2 columns"

        XCTAssertEqual(DicomStructuredReportRenderer.tableRows(table), [
            ["", "2"], [notice, ""], ["Lesion 5", ""], ["3999999999", "7"],
        ])
        XCTAssertEqual(DicomStructuredReportRenderer.tableRows(table) { "\($0) x \($1)" }[1], ["2 x 1", ""])
        XCTAssertTrue(DicomStructuredReportRenderer.text(report).contains("TABLE Lesions: " + notice))
        XCTAssertTrue(DicomStructuredReportRenderer.html(report).contains("<tr><td>" + notice + "</td><td></td></tr>"))
        XCTAssertTrue(String(decoding: try DicomStructuredReportRenderer.jsonData(report), as: UTF8.self).contains(notice))
    }

    func test_tableThatDeclaresBillionsOfColumns_rendersTheColumnsPresent() {
        for rows in [2, Int(UInt32.max)] {
            let table = DicomSRTable(
                rowCount: rows, columnCount: Int(UInt32.max),
                columnDefinitions: [.init(number: 9, conceptName: .init(codeValue: "ST", codingSchemeDesignator: "99ISIS")),
                                    .init(number: 0, conceptName: nil)],
                cells: [.init(row: 2, column: 4_000_000_000, value: .text("Liver"))]
            )

            XCTAssertEqual(DicomStructuredReportRenderer.tableRows(table), [
                ["", "ST", "4000000000"],
                ["Table reduced: 1 of \(rows) rows and 2 of 4294967295 columns", "", ""],
                ["2", "", "Liver"],
            ])
        }
    }

    /// The reduced table keeps to the limit too, and a row or column with a cell comes before one with a definition.
    func test_reducedTable_keepsToTheCellLimitAndToTheCells() {
        let limit = DicomStructuredReportRenderer.maximumTableCellCount
        let diagonal = DicomSRTable(rowCount: 5_000, columnCount: 5_000,
                                    cells: (1...5_000).map { .init(row: $0, column: $0, value: .numeric(Double($0))) })
        let diagonalRows = DicomStructuredReportRenderer.tableRows(diagonal)
        XCTAssertLessThanOrEqual((diagonalRows.count - 2) * (diagonalRows[0].count - 1), limit)
        XCTAssertEqual(diagonalRows[2].prefix(3), ["1", "1", ""])
        XCTAssertEqual(diagonalRows[0].count, 317)
        XCTAssertEqual(diagonalRows.last?.last, "316")

        let definitions = (1...5_000).map { DicomSRTable.AxisDefinition(number: $0, conceptName: nil) }
        let defined = DicomSRTable(rowCount: 5_000, columnCount: 5_000, rowDefinitions: definitions,
                                   columnDefinitions: definitions, cells: [.init(row: 4_999, column: 4_998, value: .text("Liver"))])
        let definedRows = DicomStructuredReportRenderer.tableRows(defined)
        XCTAssertLessThanOrEqual((definedRows.count - 2) * (definedRows[0].count - 1), limit)
        XCTAssertEqual(definedRows[0].last, "4998")
        XCTAssertEqual(definedRows.last?.first, "4999")
        XCTAssertEqual(definedRows.last?.last, "Liver")
    }

    /// Each of these tables is within the limit of one table; the report is not to add them up without one.
    func test_manySparseTablesOfOneReport_shareALimitAndTheLaterOnesKeepTheirCells() {
        func tables(_ table: DicomSRTable, count: Int) -> [[[String]]] {
            let items = (0..<count).map { _ in DicomSRContentItem(relationshipType: "CONTAINS", valueType: "TABLE", table: table) }
            return DicomStructuredReportRenderer.node(.init(valueType: "CONTAINER", children: items)).children.compactMap(\.table)
        }
        let large = DicomSRTable(rowCount: 300, columnCount: 300, cells: [.init(row: 7, column: 9, value: .text("Liver"))])
        let whole = DicomStructuredReportRenderer.tableRows(large)
        XCTAssertEqual(whole.count, 301)

        let rendered = tables(large, count: 12)
        XCTAssertLessThanOrEqual(rendered.map { $0.count * $0[0].count }.reduce(0, +),
                                 DicomStructuredReportRenderer.maximumTableTextCountPerDocument)
        XCTAssertEqual(rendered.prefix(5), Array(repeating: whole, count: 5)[...])
        XCTAssertEqual(Array(rendered.dropFirst(5)), Array(repeating: [
            ["", "9"], ["Table reduced: 1 of 300 rows and 1 of 300 columns", ""], ["7", "Liver"],
        ], count: 7))

        // Forty tables of 200 x 50 are within the limit of a report.
        let ordinary = DicomSRTable(rowCount: 200, columnCount: 50, cells: [.init(row: 1, column: 1, value: .text("Lung"))])
        XCTAssertEqual(tables(ordinary, count: 40),
                       Array(repeating: DicomStructuredReportRenderer.tableRows(ordinary), count: 40))
    }

    func test_tableAfterTheLimitOfTheReport_isItsNotice() {
        let table = DicomSRTable(rowCount: 2, columnCount: 3, cells: [.init(row: 1, column: 1, value: .text("Lung"))])
        var remainingTexts = 12
        XCTAssertEqual(DicomStructuredReportRenderer.tableRows(table, remainingTexts: &remainingTexts),
                       DicomStructuredReportRenderer.tableRows(table))
        XCTAssertEqual(remainingTexts, 0)
        XCTAssertEqual(DicomStructuredReportRenderer.tableRows(table, remainingTexts: &remainingTexts) { "\($0) x \($1)" },
                       [[""], ["0 x 0"]])
        XCTAssertEqual(remainingTexts, 0)
    }

    func test_denseTable_rendersEveryCellAndTheFirstOfRepeatedCells() {
        func concept(_ value: String) -> DicomCodedConcept { .init(codeValue: value, codingSchemeDesignator: "99ISIS") }
        var cells = (1...200).flatMap { row in
            (1...50).map { column in
                DicomSRTable.Cell(row: row, column: column, value: .numeric(Double(row * 100 + column)),
                                  measurementUnits: column == 3 ? concept("own") : nil)
            }
        }
        cells.append(.init(row: 1, column: 1, value: .text("repeated")))
        let table = DicomSRTable(
            rowCount: 200, columnCount: 50,
            rowDefinitions: [.init(number: nil, conceptName: nil, measurementUnits: concept("row"))],
            columnDefinitions: [.init(number: 2, conceptName: concept("C2"), measurementUnits: concept("column")),
                                .init(number: 2, conceptName: concept("repeated"))],
            cells: cells
        )

        let rows = DicomStructuredReportRenderer.tableRows(table)
        XCTAssertEqual(rows.count, 201)
        XCTAssertEqual(rows[0], ["", "1", "C2"] + (3...50).map { String($0) })
        for row in 1...200 {
            let values = (1...50).map { column -> String in
                let units = column == 3 ? "own" : column == 2 ? "column" : "row"
                return "\(row * 100 + column) \(units)"
            }
            XCTAssertEqual(rows[row], [String(row)] + values)
        }
    }

    private static func code(_ value: String, _ scheme: String, _ meaning: String) -> DicomDataSet {
        DicomDataSet(elements: [
            DicomDataElement(tag: DicomTag.codeValue.rawValue, vr: .SH, value: .strings([value])),
            DicomDataElement(tag: DicomTag.codingSchemeDesignator.rawValue, vr: .SH, value: .strings([scheme])),
            DicomDataElement(tag: DicomTag.codeMeaning.rawValue, vr: .LO, value: .strings([meaning])),
        ])
    }

    private static func sequence(_ tag: Int, _ items: [DicomDataSet]) -> DicomDataElement {
        DicomDataElement(tag: tag, vr: .SQ, value: .sequence(items.map { DicomSequenceItem(dataSet: $0) }))
    }

    private static func table(rows: Int, columns: Int, rowDefinitions: [DicomDataSet] = [],
                              columnDefinitions: [DicomDataSet] = [], cells: [DicomDataSet]) -> DicomDataElement {
        sequence(0x0040A801, [DicomDataSet(elements: [
            DicomDataElement(tag: 0x0040A802, vr: .UL, value: .unsignedIntegers([UInt(rows)])),
            DicomDataElement(tag: 0x0040A803, vr: .UL, value: .unsignedIntegers([UInt(columns)])),
            sequence(0x0040A806, rowDefinitions),
            sequence(0x0040A807, columnDefinitions),
            sequence(0x0040A808, cells),
        ])])
    }

    private static func cell(row: Int, column: Int, _ value: [DicomDataElement]) -> DicomDataSet {
        DicomDataSet(elements: [
            DicomDataElement(tag: 0x0040A804, vr: .UL, value: .unsignedIntegers([UInt(row)])),
            DicomDataElement(tag: 0x0040A805, vr: .UL, value: .unsignedIntegers([UInt(column)])),
        ] + value)
    }

    private static func number(_ value: UInt) -> [DicomDataElement] {
        [DicomDataElement(tag: 0x00720050, vr: .CS, value: .strings(["US"])),
         DicomDataElement(tag: 0x0072007A, vr: .US, value: .unsignedIntegers([value]))]
    }

    private static func axis(_ numberTag: Int, _ number: Int, _ concept: DicomDataSet, units: DicomDataSet? = nil) -> DicomDataSet {
        DicomDataSet(elements: [
            DicomDataElement(tag: numberTag, vr: .UL, value: .unsignedIntegers([UInt(number)])),
            sequence(0x0040A043, [concept]),
        ] + (units.map { [sequence(0x004008EA, [$0])] } ?? []))
    }

    static func reportWithTable() throws -> Data {
        let millimetres = code("mm", "UCUM", "millimeter")
        let lesions =
            table(rows: 2, columns: 3,
                  rowDefinitions: [axis(0x0040A804, 1, code("L1", "99ISIS", "Lesion 1")),
                                   axis(0x0040A804, 2, code("L2", "99ISIS", "Lesion 2"))],
                  columnDefinitions: [axis(0x0040A805, 1, code("LA", "99ISIS", "Long axis"), units: millimetres),
                                      axis(0x0040A805, 2, code("SA", "99ISIS", "Short axis"), units: millimetres),
                                      axis(0x0040A805, 3, code("ST", "99ISIS", "Site"))],
                  cells: [
                      DicomDataSet(elements: [
                          DicomDataElement(tag: 0x0040A804, vr: .UL, value: .unsignedIntegers([1])),
                          DicomDataElement(tag: 0x0040A805, vr: .UL, value: .unsignedIntegers([1])),
                          DicomDataElement(tag: 0x00720050, vr: .CS, value: .strings(["DS"])),
                          DicomDataElement(tag: 0x00720072, vr: .DS, value: .strings(["12.5"])),
                      ]),
                      DicomDataSet(elements: [
                          DicomDataElement(tag: 0x0040A804, vr: .UL, value: .unsignedIntegers([2])),
                          DicomDataElement(tag: 0x0040A805, vr: .UL, value: .unsignedIntegers([1])),
                          DicomDataElement(tag: 0x00720050, vr: .CS, value: .strings(["FD"])),
                          DicomDataElement(tag: 0x00720074, vr: .FD, value: .floats([8])),
                      ]),
                      DicomDataSet(elements: [
                          DicomDataElement(tag: 0x0040A805, vr: .UL, value: .unsignedIntegers([2])),
                          DicomDataElement(tag: 0x00720050, vr: .CS, value: .strings(["US"])),
                          DicomDataElement(tag: 0x0072007A, vr: .US, value: .unsignedIntegers([7, 6])),
                      ]),
                      DicomDataSet(elements: [
                          DicomDataElement(tag: 0x0040A804, vr: .UL, value: .unsignedIntegers([1])),
                          DicomDataElement(tag: 0x0040A805, vr: .UL, value: .unsignedIntegers([3])),
                          DicomDataElement(tag: 0x00720050, vr: .CS, value: .strings(["SQ"])),
                          sequence(0x0040A168, [code("T-28000", "SRT", "Lung")]),
                      ]),
                      DicomDataSet(elements: [
                          DicomDataElement(tag: 0x0040A804, vr: .UL, value: .unsignedIntegers([2])),
                          DicomDataElement(tag: 0x0040A805, vr: .UL, value: .unsignedIntegers([3])),
                          DicomDataElement(tag: 0x00720050, vr: .CS, value: .strings(["UC"])),
                          DicomDataElement(tag: 0x0072006F, vr: .UC, value: .strings(["Liver"])),
                      ]),
                  ])
        return try report(with: lesions)
    }

    /// A Comprehensive SR whose root contains one TABLE item with this Tabulated Values Sequence.
    private static func report(with table: DicomDataElement) throws -> Data {
        let tableItem = DicomDataSet(elements: [
            DicomDataElement(tag: DicomTag.relationshipType.rawValue, vr: .CS, value: .strings(["CONTAINS"])),
            DicomDataElement(tag: DicomTag.valueType.rawValue, vr: .CS, value: .strings(["TABLE"])),
            sequence(DicomTag.conceptNameCodeSequence.rawValue, [code("99TBL", "99ISIS", "Lesions")]),
            table,
        ])
        let sopInstanceUID = "2.25.30210001"
        let dataSet = DicomDataSet(elements: [
            DicomDataElement(tag: DicomTag.sopClassUID.rawValue, vr: .UI,
                             value: .strings([DicomSRDocument.comprehensiveSRStorageSOPClassUID])),
            DicomDataElement(tag: DicomTag.sopInstanceUID.rawValue, vr: .UI, value: .strings([sopInstanceUID])),
            DicomDataElement(tag: DicomTag.studyInstanceUID.rawValue, vr: .UI, value: .strings(["2.25.30210002"])),
            DicomDataElement(tag: DicomTag.seriesInstanceUID.rawValue, vr: .UI, value: .strings(["2.25.30210003"])),
            DicomDataElement(tag: DicomTag.modality.rawValue, vr: .CS, value: .strings(["SR"])),
            DicomDataElement(tag: DicomTag.valueType.rawValue, vr: .CS, value: .strings(["CONTAINER"])),
            DicomDataElement(tag: DicomTag.continuityOfContent.rawValue, vr: .CS, value: .strings(["SEPARATE"])),
            sequence(DicomTag.conceptNameCodeSequence.rawValue, [code("126000", "DCM", "Imaging Measurement Report")]),
            DicomDataElement(tag: DicomTag.completionFlag.rawValue, vr: .CS, value: .strings(["COMPLETE"])),
            DicomDataElement(tag: DicomTag.verificationFlag.rawValue, vr: .CS, value: .strings(["UNVERIFIED"])),
            sequence(DicomTag.contentSequence.rawValue, [tableItem]),
        ])
        return try DicomDataSetWriter.part10Data(from: dataSet, options: DicomPart10WriterOptions(
            transferSyntax: .explicitVRLittleEndian,
            mediaStorageSOPClassUID: DicomSRDocument.comprehensiveSRStorageSOPClassUID,
            mediaStorageSOPInstanceUID: sopInstanceUID
        ))
    }
}
