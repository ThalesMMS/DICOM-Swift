//
//  DicomStructuredReportRenderer.swift
//  DicomCore
//
//  Deterministic text, HTML and JSON renderings of an SR content tree. HTML escapes every value and
//  never emits links or scripts; JSON mirrors the tree with value-type specific fields only.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation

/// Deterministic text, HTML and JSON renderings of an SR content tree. HTML escapes every value and
/// never emits links or scripts; JSON mirrors the tree with value-type specific fields only.
public enum DicomStructuredReportRenderer {
    public struct Node: Codable, Equatable, Sendable {
        public let relationship: String?
        public let valueType: String
        public let concept: String?
        public let conceptCode: String?
        public let conceptScheme: String?
        public let text: String?
        public let code: String?
        public let codeMeaning: String?
        public let numeric: Double?
        public let units: String?
        public let dateTime: String?
        public let uid: String?
        public let personName: String?
        public let referencedSOPInstanceUIDs: [String]
        public let graphicType: String?
        public let children: [Node]
        /// A TABLE item's grid: a header row of column concepts, then each row's concept and cell texts.
        public var table: [[String]]? = nil
    }

    public struct Document: Codable, Equatable, Sendable {
        public let sopClassUID: String?
        public let sopInstanceUID: String?
        public let completionFlag: String?
        public let verificationFlag: String?
        public let templateIdentifier: String?
        public let evidenceStudyUIDs: [String]
        public let root: Node
        public let contentItemCount: Int
    }

    public static func node(_ item: DicomSRContentItem) -> Node {
        var remainingTexts = maximumTableTextCountPerDocument
        return node(item, remainingTexts: &remainingTexts)
    }

    private static func node(_ item: DicomSRContentItem, remainingTexts: inout Int) -> Node {
        let table = item.table.map { tableRows($0, remainingTexts: &remainingTexts) }
        let children = item.children.map { node($0, remainingTexts: &remainingTexts) }
        return Node(relationship: item.relationshipType, valueType: item.valueType, concept: item.conceptName?.codeMeaning,
             conceptCode: item.conceptName?.codeValue, conceptScheme: item.conceptName?.codingSchemeDesignator,
             text: item.textValue, code: item.codeValue?.codeValue, codeMeaning: item.codeValue?.codeMeaning,
             numeric: item.numericValue, units: item.measurementUnits?.codeValue,
             dateTime: item.dateTimeValue?.rawValue ?? item.dateValue?.rawValue ?? item.timeValue?.rawValue,
             uid: item.uidValue, personName: item.personNameValue?.rawValue,
             referencedSOPInstanceUIDs: item.referencedSOPs.compactMap(\.referencedSOPInstanceUID),
             graphicType: item.graphicType, children: children, table: table)
    }

    /// The most cells `tableRows` renders of one table: the counts of the file reach 4,294,967,295 rows and columns,
    /// whatever it holds (issue #3992).
    static let maximumTableCellCount = 100_000

    /// The most texts, titles included, rendered of the tables of one document: a file may hold thousands of sparse
    /// tables, each within `maximumTableCellCount`.
    public static let maximumTableTextCountPerDocument = 500_000

    /// A TABLE value as rows of text (PS3.3 C.18.10): a header of column concepts, then for each row its concept
    /// and its cells, empty where the sparse table has none.
    ///
    /// A table of more than `maximumTableCellCount` cells is reduced to the rows and columns that have a cell or a
    /// definition, and to that limit. `reductionNotice` then titles a row after the header, without cell texts; it
    /// takes the number of rows and of columns rendered.
    public static func tableRows(
        _ table: DicomSRTable,
        reductionNotice: ((_ rows: Int, _ columns: Int) -> String)? = nil
    ) -> [[String]] {
        var remainingTexts = maximumTableTextCountPerDocument
        return tableRows(table, remainingTexts: &remainingTexts, reductionNotice: reductionNotice)
    }

    /// `tableRows` for a table of a document whose tables share `remainingTexts`, which starts at
    /// `maximumTableTextCountPerDocument`. A table with more cells than remain is reduced to them, as one above
    /// `maximumTableCellCount` is; once none remain, a table is its notice.
    public static func tableRows(
        _ table: DicomSRTable,
        remainingTexts: inout Int,
        reductionNotice: ((_ rows: Int, _ columns: Int) -> String)? = nil
    ) -> [[String]] {
        func label(_ definition: DicomSRTable.AxisDefinition?, _ number: Int) -> String {
            definition?.conceptName.map { $0.codeMeaning ?? $0.codeValue } ?? String(number)
        }
        func cellText(_ cell: DicomSRTable.Cell, units: DicomCodedConcept?) -> String {
            switch cell.value {
            case .text(let text): return text
            case .dateTime(let value): return value
            case .code(let code): return code.codeMeaning ?? code.codeValue
            case .reference(let identifier): return "→ " + identifier.map(String.init).joined(separator: ".")
            case .unavailable(let qualifier): return "— (" + (qualifier.codeMeaning ?? qualifier.codeValue) + ")"
            case .numeric(let value):
                let formatted = Int(exactly: value).map(String.init) ?? String(value)
                return formatted + (units.map { " " + $0.codeValue } ?? "")
            }
        }
        let shown = shownAxes(of: table, cellLimit: min(maximumTableCellCount, remainingTexts))
        remainingTexts = max(0, remainingTexts - (shown.rows.count + 1) * (shown.columns.count + 1))
        let columns = zip(shown.columns, DicomSRTable.definitions(table.columnDefinitions, of: shown.columns))
        let rows = zip(shown.rows, DicomSRTable.definitions(table.rowDefinitions, of: shown.rows))
        let cellsByRow = Dictionary(grouping: table.cells, by: \.row)
        var grid = [[""] + columns.map { label($1, $0) }]
        if shown.isReduced {
            let notice = reductionNotice?(shown.rows.count, shown.columns.count)
                ?? "Table reduced: \(shown.rows.count) of \(table.rowCount) rows and "
                + "\(shown.columns.count) of \(table.columnCount) columns"
            grid.append([notice] + shown.columns.map { _ in "" })
        }
        return grid + rows.map { row, rowDefinition in
            // The first of repeated cells, as `cell(row:column:)`.
            let cells = Dictionary((cellsByRow[row] ?? []).map { ($0.column, $0) }, uniquingKeysWith: { first, _ in first })
            return [label(rowDefinition, row)] + columns.map { column, columnDefinition in
                cells[column].map { cell in
                    cellText(cell, units: cell.measurementUnits ?? columnDefinition?.measurementUnits
                        ?? rowDefinition?.measurementUnits)
                } ?? ""
            }
        }
    }

    /// The rows and columns `tableRows` renders: all of them within `cellLimit`, else those with a cell, then those
    /// with a definition, as many as fit in it.
    private static func shownAxes(of table: DicomSRTable,
                                  cellLimit: Int) -> (rows: [Int], columns: [Int], isReduced: Bool) {
        let (cellCount, overflow) = table.rowCount.multipliedReportingOverflow(by: table.columnCount)
        guard overflow || cellCount > cellLimit else {
            return (Array(1...table.rowCount), Array(1...table.columnCount), false)
        }
        func used(_ cells: [Int], _ definitions: [DicomSRTable.AxisDefinition], count: Int) -> [Int] {
            let withCell = Set(cells)
            let defined = Set(definitions.compactMap(\.number)).subtracting(withCell)
            return (withCell.sorted() + defined.sorted()).filter { (1...count).contains($0) }
        }
        let usedRows = used(table.cells.map(\.row), table.rowDefinitions, count: table.rowCount)
        let usedColumns = used(table.cells.map(\.column), table.columnDefinitions, count: table.columnCount)
        // Neither axis takes the place of the other: the columns get at least the side of a square table.
        let side = Int(Double(cellLimit).squareRoot())
        let columns = usedColumns.prefix(max(side, cellLimit / max(usedRows.count, 1)))
        let rows = usedRows.prefix(cellLimit / max(columns.count, 1))
        return (rows.sorted(), columns.sorted(), true)
    }

    public static func document(_ document: DicomSRDocument) -> Document {
        let root = node(document.root)
        func count(_ node: Node) -> Int { 1 + node.children.reduce(0) { $0 + count($1) } }
        return Document(sopClassUID: document.sopClassUID, sopInstanceUID: document.sopInstanceUID, completionFlag: document.completionFlag,
                        verificationFlag: document.verificationFlag, templateIdentifier: document.templateIdentifier,
                        evidenceStudyUIDs: Array(Set(document.evidenceReferences.compactMap(\.studyInstanceUID))).sorted(),
                        root: root, contentItemCount: count(root))
    }

    static func valueText(_ node: Node) -> String {
        switch node.valueType {
        case "TEXT": return node.text ?? ""
        case "NUM":
            guard let numeric = node.numeric else { return "" }
            let formatted = Int(exactly: numeric).map(String.init) ?? String(numeric)
            return formatted + (node.units.map { " " + $0 } ?? "")
        case "CODE": return [node.codeMeaning, node.code.map { "(" + $0 + ")" }].compactMap { $0 }.joined(separator: " ")
        case "DATETIME", "DATE", "TIME": return node.dateTime ?? ""
        case "UIDREF": return node.uid ?? ""
        case "PNAME": return node.personName ?? ""
        case "IMAGE", "COMPOSITE", "WAVEFORM": return node.referencedSOPInstanceUIDs.joined(separator: ", ")
        case "SCOORD", "SCOORD3D", "TCOORD": return node.graphicType ?? node.valueType
        case "CONTAINER": return ""
        case "TABLE":
            guard let rows = node.table else { return "" }
            return rows.dropFirst().map { row in
                (row.first ?? "") + ": " + zip(rows[0].dropFirst(), row.dropFirst()).map { $0 + " " + $1 }.joined(separator: " | ")
            }.joined(separator: "; ")
        default: return node.text ?? ""
        }
    }

    public static func text(_ document: DicomSRDocument) -> String {
        var lines: [String] = []
        func walk(_ node: Node, depth: Int) {
            let indent = String(repeating: "  ", count: depth)
            let label = node.concept ?? node.valueType
            let value = valueText(node)
            lines.append(indent + (node.relationship.map { $0 + " " } ?? "") + node.valueType + " " + label + (value.isEmpty ? "" : ": " + value))
            for child in node.children { walk(child, depth: depth + 1) }
        }
        walk(node(document.root), depth: 0)
        return lines.joined(separator: "\n") + "\n"
    }

    static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    public static func html(_ document: DicomSRDocument) -> String {
        var output = "<section class=\"dicom-sr\">"
        func walk(_ node: Node) {
            let label = escape(node.concept ?? node.valueType)
            let value = escape(valueText(node))
            output += "<li><span class=\"vt\">" + escape(node.valueType) + "</span> <b>" + label + "</b>"
            if let rows = node.table {
                output += "<table>" + rows.enumerated().map { index, row in
                    "<tr>" + row.map { (index == 0 ? "<th>" : "<td>") + escape($0) + (index == 0 ? "</th>" : "</td>") }.joined() + "</tr>"
                }.joined() + "</table>"
            } else if !value.isEmpty {
                output += ": " + value
            }
            if !node.children.isEmpty {
                output += "<ul>"
                for child in node.children { walk(child) }
                output += "</ul>"
            }
            output += "</li>"
        }
        output += "<ul>"
        walk(node(document.root))
        output += "</ul></section>"
        return output
    }

    public static func jsonData(_ document: DicomSRDocument, pretty: Bool = true) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        // The value of a NUM may be NaN or infinite, which JSON has no number for: it goes as the text renderings give it.
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return try encoder.encode(Self.document(document))
    }
}
