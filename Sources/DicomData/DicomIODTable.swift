//
//  DicomIODTable.swift
//  DicomData
//
//  PS3.3 IOD module tables and module attribute tables of the storage SOP Classes of PS3.4, loaded
//  from the generated, versioned resource (Scripts/IOD/generate_iod_tables.py). The table is data:
//  structure, usage and Types as printed, without the conditions.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// PS3.3 IOD module tables and module attribute tables of the storage SOP Classes, for one edition of the Standard.
/// Structure, usage and Types are as printed; conditions are not part of the table.
public struct DicomIODTable: Sendable {
    public enum Usage: String, Sendable, Decodable {
        case mandatory = "M", conditional = "C", userOption = "U"
    }

    /// One row of an IOD module table.
    public struct Module: Sendable, Decodable {
        public let informationEntity: String
        public let name: String
        /// The PS3.3 section that defines the module, such as `C.7.1.1`.
        public let section: String
        public let usage: Usage
        /// The attribute table of the section; nil when the section has none in the tabular form.
        public let table: String?

        private enum CodingKeys: String, CodingKey {
            case informationEntity = "ie", name, section, usage, table
        }
    }

    /// One IOD module table of PS3.3 Annex A.
    public struct IOD: Sendable, Decodable {
        public let name: String
        public let modules: [Module]
    }

    /// One row of an attribute table.
    public enum Entry: Sendable, Equatable {
        /// An attribute at a nesting depth (the `>` marks) with its Type as printed.
        case attribute(tag: Int, depth: Int, requirement: DicomAttributeRule.Requirement)
        /// "Include Table ...": the rows of another table at this depth. `conditional` rows state a condition.
        case include(table: String, depth: Int, conditional: Bool)
    }

    /// One module or macro attribute table.
    public struct AttributeTable: Sendable {
        public let name: String
        public let entries: [Entry]
    }

    /// The edition of PS3.3 and PS3.4 the table was generated from, such as `2026e`.
    public let edition: String
    /// The PS3.3 section of the IOD module table of each SOP Class UID.
    public let sopClasses: [String: String]
    public let iods: [String: IOD]
    public let tables: [String: AttributeTable]

    /// The edition shipped with the package. Empty when the resource cannot be loaded.
    public static let standard: DicomIODTable = (try? loadStandard())
        ?? .init(edition: "", sopClasses: [:], iods: [:], tables: [:])

    /// The IOD of a SOP Class, with the section of its module table.
    public func iod(forSOPClassUID uid: String) -> (section: String, iod: IOD)? {
        guard let section = sopClasses[uid], let iod = iods[section] else { return nil }
        return (section, iod)
    }

    /// The Types 1 and 2 of a table and of the tables it includes unconditionally, as attribute rules.
    ///
    /// Conditions are not evaluated, so nothing conditional can fail: Types 1C, 2C and 3 produce no requirement
    /// of their own and are kept only as containers whose items are checked when the Sequence is present, and a
    /// conditional inclusion contributes nothing. An inclusion of a table that includes itself stops at the cycle.
    public func rules(forTable identifier: String) -> [DicomAttributeRule] {
        var rows: [(tag: Int, depth: Int, requirement: DicomAttributeRule.Requirement)] = []
        var budget = 50_000
        flatten(identifier, depth: 0, stack: [], budget: &budget, into: &rows)
        var index = 0
        return Self.tree(rows, index: &index, depth: 0)
    }

    private func flatten(_ identifier: String, depth: Int, stack: [String], budget: inout Int,
                         into rows: inout [(tag: Int, depth: Int, requirement: DicomAttributeRule.Requirement)]) {
        guard let table = tables[identifier], !stack.contains(identifier), stack.count < 16 else { return }
        for entry in table.entries {
            guard budget > 0 else { return }
            budget -= 1
            switch entry {
            case .attribute(let tag, let own, let requirement):
                rows.append((tag, depth + own, requirement))
            case .include(let included, let own, let conditional):
                if !conditional {
                    flatten(included, depth: depth + own, stack: stack + [identifier], budget: &budget, into: &rows)
                }
            }
        }
    }

    private static func tree(_ rows: [(tag: Int, depth: Int, requirement: DicomAttributeRule.Requirement)],
                             index: inout Int, depth: Int) -> [DicomAttributeRule] {
        var rules: [DicomAttributeRule] = []
        var seen: Set<Int> = []
        while index < rows.count, rows[index].depth >= depth {
            let row = rows[index]
            index += 1
            // A row deeper than its predecessor's items has no container in the table: it states nothing here.
            guard row.depth == depth else { continue }
            let items = tree(rows, index: &index, depth: depth + 1)
            // A tag listed twice at one level (a module and a macro it includes) is a choice the table does not
            // resolve: neither row is applied.
            guard seen.insert(row.tag).inserted else {
                rules.removeAll { $0.tag == row.tag }
                continue
            }
            switch row.requirement {
            case .type1, .type2:
                rules.append(.init(tag: row.tag, requirement: row.requirement, itemRules: items))
            case .type1C, .type2C, .type3:
                // Neither required nor forbidden, and an empty Sequence is not judged: only present items are checked.
                guard !items.isEmpty else { continue }
                rules.append(.init(tag: row.tag, requirement: row.requirement == .type1C ? .type1C : .type2C,
                                   condition: .known(.unsatisfied), mayBePresentOtherwise: true, itemRules: items))
            }
        }
        return rules
    }

    // MARK: - Loading

    private struct Archive: Decodable {
        struct Table: Decodable {
            let name: String
            let entries: [String]
        }

        let edition: String
        let sopClasses: [String: String]
        let iods: [String: IOD]
        let tables: [String: Table]
    }

    public enum LoadError: Error, Sendable, LocalizedError {
        case resourceNotFound(bundle: String)
        case invalidTable(String)

        public var errorDescription: String? {
            switch self {
            case .resourceNotFound(let bundle): return "PS3.3 IOD table lookup failed in \(bundle)"
            case .invalidTable(let reason): return "PS3.3 IOD table decode failed: \(reason)"
            }
        }
    }

    /// Loads the packaged table while preserving whether lookup or decoding failed.
    public static func loadStandard() throws -> DicomIODTable {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: "DicomIODTable", withExtension: "json") else {
            throw LoadError.resourceNotFound(bundle: bundle.bundlePath)
        }
        do { return try decode(Data(contentsOf: url)) } catch { throw LoadError.invalidTable(String(describing: error)) }
    }

    static func decode(_ data: Data) throws -> DicomIODTable {
        let archive = try JSONDecoder().decode(Archive.self, from: data)
        let tables = try archive.tables.mapValues { table in
            AttributeTable(name: table.name, entries: try table.entries.map(entry))
        }
        return .init(edition: archive.edition, sopClasses: archive.sopClasses, iods: archive.iods, tables: tables)
    }

    /// `tag/depth/type` for an attribute, `@table/depth` or `@table/depth/c` for an inclusion.
    private static func entry(_ text: String) throws -> Entry {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        if text.hasPrefix("@"), parts.count == 2 || (parts.count == 3 && parts[2] == "c"), let depth = Int(parts[1]) {
            return .include(table: String(parts[0].dropFirst()), depth: depth, conditional: parts.count == 3)
        }
        if parts.count == 3, parts[0].count == 8, let tag = Int(parts[0], radix: 16), let depth = Int(parts[1]),
           let requirement = DicomAttributeRule.Requirement(rawValue: String(parts[2])) {
            return .attribute(tag: tag, depth: depth, requirement: requirement)
        }
        throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "entry \(text)"))
    }
}
