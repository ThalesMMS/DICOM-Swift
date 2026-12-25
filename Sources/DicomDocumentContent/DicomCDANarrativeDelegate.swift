//
//  DicomCDANarrativeDelegate.swift
//  DicomDocumentContent
//
//  Collects section narrative content while parsing CDA XML documents.
//
//  Thales Matheus Mendonça Santos — August 2026
//

import Foundation

final class DicomCDANarrativeDelegate: NSObject, XMLParserDelegate {
    private struct SectionAccumulator {
        let id: Int
        var title = ""
        var text = ""
        var titleDepth = 0
        var textDepth = 0
    }

    /// An open element whose text has its own form, which is written once the element ends.
    private struct SpanAccumulator {
        enum Kind { case raised, lowered, deleted, inserted }

        let kind: Kind
        let depth: Int
        var text = ""
    }

    private static let maximumSections = 512
    private static let maximumCharacters = 2_000_000
    private static let suppressedElements: Set<String> = [
        "embed", "iframe", "image", "img", "link", "linkhtml", "object",
        "rendermultimedia", "script", "style"
    ]
    private static let narrativeBreakElements: Set<String> = [
        "br", "caption", "item", "list", "paragraph", "tbody", "td", "tfoot",
        "th", "thead", "tr"
    ]
    private static let superscripts: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "\u{2212}": "⁻", "=": "⁼", "(": "⁽", ")": "⁾"
    ]
    private static let subscripts: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "\u{2212}": "₋", "=": "₌", "(": "₍", ")": "₎"
    ]

    private(set) var documentTitle = ""
    private(set) var hasStructuredBody = false
    private var documentTitleDepth = 0
    private var depth = 0
    private var accumulators: [SectionAccumulator] = []
    private var spans: [SpanAccumulator] = []
    private let revisionLabels: DicomCDARevisionLabels
    private var suppressedDepth = 0
    private var characterCount = 0
    private var hasSeenRootElement = false
    private var nextSectionID = 0

    private(set) var sections: [DicomCDASection] = []
    private(set) var failure: DicomCDAContentError?
    private(set) var foundClinicalDocument = false

    init(revisionLabels: DicomCDARevisionLabels) {
        self.revisionLabels = revisionLabels
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI _: String?,
        qualifiedName _: String?,
        attributes: [String: String] = [:]
    ) {
        depth += 1
        let name = elementName.lowercased()
        if !hasSeenRootElement {
            hasSeenRootElement = true
            foundClinicalDocument = name == "clinicaldocument"
        }

        if name == "structuredbody" { hasStructuredBody = true }
        if name == "title", depth == 2 { documentTitleDepth = depth }
        if suppressedDepth > 0 {
            suppressedDepth += 1
            return
        }
        if Self.suppressedElements.contains(name) {
            suppressedDepth = 1
            return
        }
        if name == "section" {
            guard nextSectionID < Self.maximumSections else {
                fail(.documentTooLarge, parser: parser)
                return
            }
            accumulators.append(SectionAccumulator(id: nextSectionID))
            nextSectionID += 1
            return
        }
        if isCollectingText, let kind = spanKind(of: name, attributes: attributes) {
            spans.append(SpanAccumulator(kind: kind, depth: depth))
        }
        guard !accumulators.isEmpty else { return }

        if name == "title" {
            accumulators[accumulators.count - 1].titleDepth += 1
        }
        if name == "text" {
            accumulators[accumulators.count - 1].textDepth += 1
        } else if accumulators[accumulators.count - 1].textDepth > 0,
                  Self.narrativeBreakElements.contains(name) {
            appendNarrativeBreak()
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI _: String?,
        qualifiedName _: String?
    ) {
        if let span = spans.last, span.depth == depth {
            spans.removeLast()
            append(formattedText(of: span))
        }
        if documentTitleDepth == depth { documentTitleDepth = 0 }
        depth -= 1
        if suppressedDepth > 0 {
            suppressedDepth -= 1
            return
        }

        let name = elementName.lowercased()
        guard !accumulators.isEmpty else { return }
        if name == "section" {
            let accumulator = accumulators.removeLast()
            let title = normalizedInlineText(accumulator.title)
            let text = normalizedNarrativeText(accumulator.text)
            if !text.isEmpty {
                sections.append(DicomCDASection(
                    id: accumulator.id,
                    title: title.isEmpty ? nil : title,
                    text: text
                ))
            }
            return
        }
        if name == "title" {
            accumulators[accumulators.count - 1].titleDepth = max(
                0,
                accumulators[accumulators.count - 1].titleDepth - 1
            )
        }
        if name == "text" {
            accumulators[accumulators.count - 1].textDepth = max(
                0,
                accumulators[accumulators.count - 1].textDepth - 1
            )
        } else if accumulators[accumulators.count - 1].textDepth > 0,
                  Self.narrativeBreakElements.contains(name) {
            appendNarrativeBreak()
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard suppressedDepth == 0 else { return }
        characterCount += string.count
        guard characterCount <= Self.maximumCharacters else {
            fail(.documentTooLarge, parser: parser)
            return
        }

        append(string)
    }

    func parser(
        _ parser: XMLParser,
        foundExternalEntityDeclarationWithName _: String,
        publicID _: String?,
        systemID _: String?
    ) {
        fail(.unsafeXML, parser: parser)
    }

    func parser(
        _ parser: XMLParser,
        foundInternalEntityDeclarationWithName _: String,
        value _: String?
    ) {
        fail(.unsafeXML, parser: parser)
    }

    func parser(_ parser: XMLParser, resolveExternalEntityName _: String, systemID _: String?) -> Data? {
        fail(.unsafeXML, parser: parser)
        return nil
    }

    func parser(_ parser: XMLParser, parseErrorOccurred _: Error) {
        if failure == nil {
            failure = .malformedXML
        }
        parser.abortParsing()
    }

    private var isCollectingText: Bool {
        if documentTitleDepth > 0 { return true }
        guard let section = accumulators.last else { return false }
        return section.titleDepth > 0 || section.textDepth > 0
    }

    private func append(_ string: String) {
        if !spans.isEmpty {
            spans[spans.count - 1].text.append(string)
            return
        }
        if documentTitleDepth > 0 { documentTitle.append(string) }
        guard !accumulators.isEmpty else { return }
        let index = accumulators.count - 1
        if accumulators[index].titleDepth > 0 {
            accumulators[index].title.append(string)
        } else if accumulators[index].textDepth > 0 {
            accumulators[index].text.append(string)
        }
    }

    private func spanKind(of name: String, attributes: [String: String]) -> SpanAccumulator.Kind? {
        let kind: SpanAccumulator.Kind
        switch (name, attributes["revised"]?.lowercased()) {
        case ("sup", _): return .raised
        case ("sub", _): return .lowered
        case ("content", "delete"): kind = .deleted
        case ("content", "insert"): kind = .inserted
        default: return nil
        }
        // Text already inside a deletion or an insertion needs no second mark of the same kind.
        return spans.contains { $0.kind == kind } ? nil : kind
    }

    private func formattedText(of span: SpanAccumulator) -> String {
        switch span.kind {
        case .raised: scriptText(span.text, characters: Self.superscripts, prefix: "^")
        case .lowered: scriptText(span.text, characters: Self.subscripts, prefix: "_")
        case .deleted: revisedText(span.text, label: revisionLabels.deleted)
        case .inserted: revisedText(span.text, label: revisionLabels.inserted)
        }
    }

    /// `9` as `⁹`; text with a character that has no such form as `^(...)`.
    private func scriptText(_ text: String, characters: [Character: Character], prefix: String) -> String {
        aroundInlineText(text) { inline in
            let converted = inline.compactMap { characters[$0] }
            return converted.count == inline.count ? String(converted) : "\(prefix)(\(inline))"
        }
    }

    /// Marks each line by itself, so that no line of a deletion reads as current text.
    private func revisedText(_ text: String, label: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in aroundInlineText(String(line)) { "[\(label): \($0)]" } }
            .joined(separator: "\n")
    }

    /// Transforms the text without the whitespace at its ends, which stays outside.
    private func aroundInlineText(_ text: String, transform: (String) -> String) -> String {
        let inline = normalizedInlineText(text)
        guard !inline.isEmpty else { return text }
        return (text.first?.isWhitespace == true ? " " : "") + transform(inline)
            + (text.last?.isWhitespace == true ? " " : "")
    }

    private func appendNarrativeBreak() {
        if !spans.isEmpty {
            if !spans[spans.count - 1].text.hasSuffix("\n") { append("\n") }
            return
        }
        let index = accumulators.count - 1
        if !accumulators[index].text.hasSuffix("\n") {
            accumulators[index].text.append("\n")
        }
    }

    private func fail(_ error: DicomCDAContentError, parser: XMLParser) {
        failure = error
        parser.abortParsing()
    }

    private func normalizedInlineText(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func normalizedNarrativeText(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { normalizedInlineText(String($0)) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}
