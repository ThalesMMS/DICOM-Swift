//
//  DiffCommand.swift
//  dicomtool
//
//  Recursive comparison of two data sets (Part 10, JSON or XML), or of the bytes of two files
//  aligned element by element.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import ArgumentParser
import DicomCore
import Foundation

/// `dicomtool diff <a> <b>`: every element at every nesting level, matched by tag and item position.
/// Exit 1 when the data sets differ (like `diff`), 0 when they agree. `--bytes` compares the files' bytes instead,
/// block by block (`DicomBinaryComparison`).
struct DiffCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "diff",
        abstract: "Compare two DICOM data sets element by element, sequences included",
        discussion: """
            Inputs may be Part 10, DICOM JSON or Native DICOM XML (detected from the bytes). The file meta
            group is ignored unless --include-file-meta is given; --ignore-uids compares derived instances
            without their identities. Exit status 1 means the data sets differ.

            --bytes compares the bytes of two Part 10 files instead: each file is cut into blocks (preamble,
            DICM, each element, Sequence and Item headers, delimitation items, fragments), the blocks are paired
            by their path of tags, and each pair is compared byte for byte. It shows what the element comparison
            cannot: another VR or length encoding, defined against undefined lengths, padding, the order of the
            elements. The filters above do not apply to it.
            """
    )

    enum Format: String, ExpressibleByArgument { case text, json }

    @Argument(help: "First data set", completion: .file()) var first: String
    @Argument(help: "Second data set", completion: .file()) var second: String
    @Flag(name: .long, help: "Ignore every UI element") var ignoreUids = false
    @Flag(name: .long, help: "Ignore private elements") var ignorePrivate = false
    @Flag(name: .long, help: "Compare the file meta group (0002,xxxx) too") var includeFileMeta = false
    @Flag(name: .long, help: "Compare text verbatim (padding and empty forms are significant)") var exact = false
    @Option(name: .long, help: "Tag to ignore, repeatable (ggggeeee)") var ignore: [String] = []
    @Flag(name: .long, help: "Compare the bytes of two Part 10 files, block by block, aligned by element") var bytes = false
    @Option(name: .long, help: "Output format: text or json") var format: Format = .text

    func validate() throws {
        if bytes, ignoreUids || ignorePrivate || includeFileMeta || exact || !ignore.isEmpty {
            throw ValidationError("--bytes compares every byte: it takes no --ignore, --ignore-uids, --ignore-private, --include-file-meta or --exact")
        }
    }

    mutating func run() throws {
        if bytes { return try runBytes() }
        let ignored = try Set(ignore.map { text -> Int in
            guard let tag = try? DicomTagPath(parsing: text).components.first?.tag else {
                throw CLIError.invalidArgument(argument: "--ignore", value: text, reason: "expected ggggeeee or (gggg,eeee)")
            }
            return tag
        })
        let options = DicomDataSetDiff.Options(ignoredTags: ignored, ignoresUIDs: ignoreUids, ignoresPrivate: ignorePrivate,
                                               ignoresFileMeta: !includeFileMeta, normalizesText: !exact)
        let diff = DicomDataSetDiff.compare(try Self.load(first), try Self.load(second), options: options)
        switch format {
        case .text:
            for change in diff.changes { print(change.description) }
        case .json:
            let objects = diff.changes.map { change -> [String: Any] in
                var object: [String: Any] = ["path": change.path.description, "kind": change.kind.rawValue]
                if let before = change.before { object["before"] = ["vr": before.vr.code, "value": DicomDataSetDiff.Change.summary(before)] }
                if let after = change.after { object["after"] = ["vr": after.vr.code, "value": DicomDataSetDiff.Change.summary(after)] }
                return object
            }
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: ["changes": objects], options: [.prettyPrinted, .sortedKeys]))
            FileHandle.standardOutput.write(Data("\n".utf8))
        }
        if !diff.isEmpty { throw ExitCode(1) }
    }

    private func runBytes() throws {
        let comparison = DicomBinaryComparison(left: try Self.bytes(first), right: try Self.bytes(second))
        let differing = comparison.blocks.filter(\.differs)
        let summary = comparison.summary
        switch format {
        case .text:
            for line in Self.lines(differing) { print(line) }
            print("\(summary.equal) byte(s) equal, \(summary.modified) modified, \(summary.inserted) inserted, \(summary.removed) removed; "
                + "\(comparison.leftSize) and \(comparison.rightSize) byte(s); transfer syntax \(comparison.leftTransferSyntaxUID ?? "none") and \(comparison.rightTransferSyntaxUID ?? "none")")
        case .json:
            func segment(_ segment: DicomBinaryComparison.Segment?) -> Any {
                guard let segment else { return NSNull() }
                return ["offset": segment.range.lowerBound, "length": segment.range.count, "vr": segment.vr as Any? ?? NSNull(),
                        "valueLength": segment.length as Any? ?? NSNull()]
            }
            let objects = differing.map { block -> [String: Any] in
                ["path": block.path.description, "role": block.role.rawValue, "kind": block.kind.rawValue,
                 "differingBytes": block.differingBytes, "headerChanged": block.headerChanged, "valueChanged": block.valueChanged,
                 "left": segment(block.left), "right": segment(block.right)]
            }
            let object: [String: Any] = [
                "blocks": objects,
                "summary": ["equal": summary.equal, "modified": summary.modified, "inserted": summary.inserted, "removed": summary.removed],
                "left": ["size": comparison.leftSize, "transferSyntaxUID": comparison.leftTransferSyntaxUID as Any? ?? NSNull()],
                "right": ["size": comparison.rightSize, "transferSyntaxUID": comparison.rightTransferSyntaxUID as Any? ?? NSNull()]
            ]
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]))
            FileHandle.standardOutput.write(Data("\n".utf8))
        }
        if !comparison.isIdentical { throw ExitCode(1) }
    }

    /// One line per block that differs: kind, path, role, and where it lies in each file.
    static func lines(_ blocks: [DicomBinaryComparison.Block]) -> [String] {
        func place(_ segment: DicomBinaryComparison.Segment?) -> String {
            guard let segment else { return "-" }
            return "\(segment.range.lowerBound)+\(segment.range.count)" + (segment.vr.map { " \($0)" } ?? "")
        }
        return blocks.map { block in
            let path = block.path.components.isEmpty ? "" : " " + block.path.description
            var line = "\(block.kind.rawValue)\(path) \(block.role.rawValue): \(place(block.left)) | \(place(block.right))"
            if block.left != nil, block.right != nil {
                let parts = [block.headerChanged ? "header" : nil, block.valueChanged ? "value" : nil].compactMap { $0 }
                line += ", \(block.differingBytes) byte(s) differ" + (parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))")
            }
            return line
        }
    }

    static func bytes(_ path: String) throws -> Data {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else { throw CLIError.fileNotReadable(path: path, reason: "File does not exist") }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    static func load(_ path: String) throws -> DicomDataSet {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else { throw CLIError.fileNotReadable(path: path, reason: "File does not exist") }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try ConvertCommand.decode(data, limits: .init()).dataSet
    }
}
