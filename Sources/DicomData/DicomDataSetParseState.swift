//
//  DicomDataSetParseState.swift
//  DicomData
//
//  Tracks pixel data locations and omitted values while parsing a DICOM dataset.
//
//  Thales Matheus Mendonça Santos — August 2026
//

import Foundation

struct DicomDataSetParseState {
    let limits: DicomDataSetParseLimits
    let privateDictionary: DicomPrivateDictionary
    let dictionary: DCMDictionary
    let mode: DicomDataSetReadMode?
    let purpose: DicomDataSetPurpose
    let maximumDiagnostics: Int
    private(set) var diagnostics: [DicomDataSetReadResult.Diagnostic] = []
    private(set) var elementCount = 0
    private(set) var itemCount = 0
    let resolvesContext: Bool
    /// The root data set is read through this tag and no further: its elements are in ascending tag order
    /// (PS3.5 7.1), so the first element past it ends the parse with what was read (issue #3277).
    var lastRootTag: Int?
    /// A metadata read does not read the value of the root Float Pixel Data (7FE0,0008) or Double Float Pixel Data
    /// (7FE0,0009): the element is kept, with no value, as evidence that the object has such pixels (issue #3388).
    var skipsFloatingPointPixelData = false
    /// A read for a data set that is written back keeps the Pixel Data (7FE0,0010) found inside a Sequence Item, such
    /// as the icon of an Icon Image Sequence, as an ordinary binary value (issue #3436), or its fragments when it is
    /// encapsulated (issue #4367).
    var keepsNestedPixelData = false
    /// The transfer syntax encapsulates Pixel Data: its items are counted also under a defined length.
    var pixelDataIsEncapsulated = false
    /// Where the root elements after Pixel Data start, for a read that ends the root data set at the first bytes from
    /// there on that no element header can be, such as the padding or junk some files end with (issue #4338).
    var trailingElementsOffset: Int?
    /// A read that compares what two files hold keeps the bytes of every value: a binary value is those bytes in
    /// little endian order, whatever its VR, and a text value has them in `verbatimText` (issue #4364).
    var keepsSourceBytes = false
    /// The set to read the text of the root data set in, whatever it declares, for a file whose declaration is absent
    /// or wrong (issue #4122). An item that declares a set of its own is read in that one.
    var assumedCharacterSet: DicomSpecificCharacterSet?
    /// The set to read text in, in the root data set and in every item, that has no declared set or is not valid in it.
    var fallbackCharacterSet: DicomSpecificCharacterSet?
    /// UIDs of the objects that the data set was made from. An element that repeats one of them keeps it with its
    /// leading zeros, which would change the identity if they were corrected (issue #4191).
    var inheritedUIDs: Set<String> = []
    /// The first element of each tag that repeats an inherited UID with a leading zero.
    private(set) var inheritedUIDPaths: [[DicomValidationReport.PathComponent]] = []
    private var inheritedUIDTags: Set<Int> = []
    var itemPath: [Int] = []
    var contextualValues: [[Int]: DicomContextualVRResolver.PendingValue] = [:]
    var recordsValidationPaths = false
    private(set) var structuralPath: [DicomValidationReport.PathComponent] = []
    private(set) var omittedPixelDataPaths: [[DicomValidationReport.PathComponent]] = []
    private(set) var omittedPixelDataPathsTruncated = false

    /// The root data set's Pixel Data header and the end of its value, once the value was skipped whole (issue #3039).
    private(set) var rootPixelDataHeader: DicomPixelDataHeaderEvidence?
    private(set) var rootPixelDataEnd: Int?

    /// Where the root element being read starts and, once its tag was read, which it is: what a partial read
    /// keeps ends there (issue #3390).
    private(set) var rootElementOffset: Int?
    private(set) var rootElementTag: Int?

    mutating func recordRootElement(offset: Int, tag: Int?) {
        rootElementOffset = offset
        rootElementTag = tag
    }

    mutating func recordRootPixelData(tag: Int, vr: DicomVR, length: UInt32, valueOffset: Int,
                                     end: Int?, fragmentCount: Int? = nil) {
        rootPixelDataHeader = .init(path: [.tag(tag)], vr: vr, valueLength: length,
                                    valueOffset: valueOffset, fragmentCount: fragmentCount)
        rootPixelDataEnd = end
    }

    private(set) var pixelDataHeaders: [DicomPixelDataHeaderEvidence] = []
    private(set) var pixelDataHeadersTruncated = false

    mutating func recordPixelDataHeader(tag: Int, vr: DicomVR, length: UInt32, valueOffset: Int) {
        guard recordsValidationPaths else { return }
        guard pixelDataHeaders.count < maximumDiagnostics else { pixelDataHeadersTruncated = true; return }
        pixelDataHeaders.append(.init(path: pathComponents(itemPath + [tag]), vr: vr, valueLength: length, valueOffset: valueOffset))
    }

    mutating func recordOmittedPixelData(tag: Int) {
        guard recordsValidationPaths else { return }
        guard omittedPixelDataPaths.count < maximumDiagnostics else {
            omittedPixelDataPathsTruncated = true
            return
        }
        omittedPixelDataPaths.append(pathComponents(itemPath + [tag]))
    }

    /// Keep the last operation's location independently of the recursion stack,
    /// whose item paths unwind before a caller receives a structural failure.
    mutating func recordStructuralLocation(tag: Int? = nil, item: Int? = nil) {
        guard recordsValidationPaths else { return }
        structuralPath = pathComponents(itemPath)
        if let tag { structuralPath.append(.tag(tag)) }
        if let item { structuralPath.append(.item(item)) }
    }

    init(limits: DicomDataSetParseLimits, privateDictionary: DicomPrivateDictionary = .standard,
         mode: DicomDataSetReadMode? = nil, maximumDiagnostics: Int = 128, resolvesContext: Bool = false,
         dictionary: DCMDictionary = DCMDictionary(), purpose: DicomDataSetPurpose = .instance) {
        self.limits = limits
        self.privateDictionary = privateDictionary
        self.dictionary = dictionary
        self.mode = mode
        self.purpose = purpose
        self.maximumDiagnostics = max(0, maximumDiagnostics)
        self.resolvesContext = resolvesContext
    }

    func diagnostic(_ reason: DicomDataSetReadResult.Diagnostic.Reason, tag: Int, offset: Int,
                    path: [Int]? = nil) -> DicomDataSetReadResult.Diagnostic {
        .init(tag: tag, offset: offset, reason: reason, path: pathComponents(path ?? (itemPath + [tag])))
    }

    private func pathComponents(_ path: [Int]) -> [DicomValidationReport.PathComponent] {
        path.enumerated().map { index, value in
            index.isMultiple(of: 2) ? DicomValidationReport.PathComponent.tag(value) : .item(value)
        }
    }

    /// The values of a UI element that is invalid only because it repeats inherited UIDs with leading zeros.
    mutating func inheritedUIDValues(tag: Int, bytes: Data) -> [String]? {
        guard !inheritedUIDs.isEmpty, var text = String(bytes: bytes, encoding: .ascii) else { return nil }
        if text.last == "\0" { text.removeLast() }
        let values = text.components(separatedBy: "\\")
        guard values.allSatisfy({ dicomIsValidUID($0) || inheritedUIDs.contains($0) && dicomIsUIDAllowingLeadingZeros($0) }) else {
            return nil
        }
        if recordsValidationPaths, inheritedUIDTags.insert(tag).inserted {
            inheritedUIDPaths.append(pathComponents(itemPath + [tag]))
        }
        return values
    }

    /// A recovery stopped because its diagnostic budget was spent, not because of what it read.
    private(set) var diagnosticBudgetExhausted = false

    mutating func diagnose(_ reason: DicomDataSetReadResult.Diagnostic.Reason, tag: Int, offset: Int,
                           path: [Int]? = nil) throws {
        let diagnostic = diagnostic(reason, tag: tag, offset: offset, path: path)
        guard mode == .recover else { throw diagnostic }
        guard diagnostics.count < maximumDiagnostics else {
            diagnosticBudgetExhausted = true
            throw diagnostic
        }
        diagnostics.append(diagnostic)
    }

    mutating func consumeElement() throws {
        guard elementCount < limits.maximumElementCount else {
            throw DicomDataSetParseError.maximumElementCountExceeded(limit: limits.maximumElementCount)
        }
        elementCount += 1
    }

    mutating func consumeItem() throws {
        guard itemCount < limits.maximumItemCount else {
            throw DicomDataSetParseError.maximumItemCountExceeded(limit: limits.maximumItemCount)
        }
        itemCount += 1
    }

    func nestedSequenceDepth(after currentDepth: Int) throws -> Int {
        guard currentDepth < limits.maximumSequenceDepth else {
            throw DicomDataSetParseError.maximumSequenceDepthExceeded(limit: limits.maximumSequenceDepth)
        }
        return currentDepth + 1
    }
}
