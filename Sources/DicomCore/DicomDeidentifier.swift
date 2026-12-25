//
//  DicomDeidentifier.swift
//  DicomCore
//
//  PS3.15 Annex E de-identification driven by the versioned Table E.1-1 / E.3.10-1 resource:
//  explicit action per attribute and context, recursive over sequences and structured content,
//  cohort-consistent UID and date handling through a session, dry-run reports without PHI, and
//  honest classification.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import CryptoKit
import Foundation

/// The Basic Application Level Confidentiality Profile plus the options a caller enables, with the
/// policies the Standard leaves to the implementation stated explicitly.
public struct DicomDeidentificationProfile: Equatable, Sendable {
    public typealias Option = DicomDeidentificationTable.Option

    /// What to do when Pixel Data may carry identifying text that this toolkit does not clean.
    public enum BurnedInPolicy: String, Equatable, Sendable, CaseIterable {
        /// Refuse the instance (default when Burned In Annotation says YES).
        case reject
        /// Produce the instance and classify it as incomplete.
        case flag
        /// Produce the instance; the caller asserts that pixels were reviewed.
        case accept
    }

    /// Caller overrides for individual attributes (applied at every nesting level after the table).
    public enum Override: Equatable, Sendable {
        case keep
        case remove
        /// A value. `{hash}` in it stands for a pseudonym of the original value: 16 hexadecimal digits of
        /// HMAC-SHA-256 under the session's pseudonym key, or `{hash:N}` for N digits (4 to 64). The same
        /// original under the same key gives the same pseudonym in every export.
        case replace(String)
        /// DA and DT values moved by the session's date shift, whatever the options say; other VRs are kept.
        case shiftDate
        /// UI values replaced through the session's UID map even under Retain UIDs; a sequence is emptied and
        /// any other VR receives a dummy.
        case replaceUID
    }

    /// A private attribute named by its Private Creator: the block a file reserves for a creator varies, so the
    /// tag alone does not say which attribute it is (PS3.5 7.8.1).
    public struct PrivateAttribute: Hashable, Sendable {
        public let group: Int
        /// Private Creator, compared without surrounding spaces and without case.
        public let creator: String
        /// The low byte of the element number, the part the creator defines: 0x99 for (gggg,xx99).
        public let element: Int

        public init(group: Int, creator: String, element: Int) {
            self.group = group
            self.creator = creator.trimmingCharacters(in: .whitespaces).uppercased()
            self.element = element & 0xFF
        }
    }

    public var options: Set<Option>
    /// Burned In Annotation (0028,0301) = YES.
    public var burnedInAnnotationPolicy: BurnedInPolicy
    /// Pixel Data present and Burned In Annotation absent or not NO.
    public var unknownBurnedInPolicy: BurnedInPolicy
    /// Private elements not covered by the Retain Safe Private Option: removed unless the caller keeps them. A Siemens
    /// CSA header kept this way is scrubbed of its uninitialised bytes, or removed when its layout cannot be read.
    public var keepsUnlistedPrivateElements: Bool
    /// DA/DT/TM elements Table E.1-1 does not list: removed, shifted with the modified-dates option or kept
    /// with the full-dates option, so an attribute added to the Standard after the table cannot leak a date.
    public var removesUnlistedTemporalAttributes: Bool
    public var overrides: [Int: Override]
    /// Caller overrides for private attributes addressed by creator, in whichever block the file reserves for
    /// it. An override in `overrides` for the same tag wins. `DicomDeidentifier.plannedAction(forTag:vr:)` has no
    /// data set to read the creator from and does not report them.
    public var privateOverrides: [PrivateAttribute: Override]
    /// Free text recorded in De-identification Method (0012,0063) besides the profile and option names.
    public var methodDescription: String?
    /// Clean Pixel Data Option: regions the caller knows to carry burned-in information, blanked in every frame.
    public var pixelRedactionRegions: [DicomPixelEdit.Region]
    /// Clean Pixel Data Option: device templates consulted after the caller's regions and the ultrasound regions.
    public var pixelRedactionTemplates: [DicomPixelRedactionTemplate]

    public init(options: Set<Option> = [], burnedInAnnotationPolicy: BurnedInPolicy = .reject, unknownBurnedInPolicy: BurnedInPolicy = .flag,
                keepsUnlistedPrivateElements: Bool = false, removesUnlistedTemporalAttributes: Bool = true,
                overrides: [Int: Override] = [:], privateOverrides: [PrivateAttribute: Override] = [:], methodDescription: String? = nil, pixelRedactionRegions: [DicomPixelEdit.Region] = [],
                pixelRedactionTemplates: [DicomPixelRedactionTemplate] = DicomPixelRedactionTemplate.verified) {
        self.options = options
        self.burnedInAnnotationPolicy = burnedInAnnotationPolicy
        self.unknownBurnedInPolicy = unknownBurnedInPolicy
        self.keepsUnlistedPrivateElements = keepsUnlistedPrivateElements
        self.removesUnlistedTemporalAttributes = removesUnlistedTemporalAttributes
        self.overrides = overrides
        self.privateOverrides = privateOverrides
        self.methodDescription = methodDescription
        self.pixelRedactionRegions = pixelRedactionRegions
        self.pixelRedactionTemplates = pixelRedactionTemplates
    }

    /// Basic profile, no options.
    public static let basic = DicomDeidentificationProfile()

    /// Option combinations the Standard does not allow together.
    public func validate() throws {
        if options.contains(.retainLongitudinalFullDates), options.contains(.retainLongitudinalModifiedDates) {
            throw DicomDeidentificationError.conflictingOptions([.retainLongitudinalFullDates, .retainLongitudinalModifiedDates])
        }
        for tag in overrides.keys where tag >> 16 == 0x0002 || DicomDeidentifier.structuralTags.contains(tag) {
            throw DicomDeidentificationError.overrideNotAllowed(tag: tag)
        }
    }
}

public enum DicomDeidentificationError: Error, Equatable, Sendable, CustomStringConvertible {
    case conflictingOptions([DicomDeidentificationTable.Option])
    case overrideNotAllowed(tag: Int)
    case invalidUIDRoot
    case tableUnavailable
    case notPart10
    case unreadable(String)
    case rejected(DicomDeidentificationReport.Rejection)
    case writeFailed(String)

    public var description: String {
        switch self {
        case .conflictingOptions(let options): return "options cannot be combined: \(options.map(\.rawValue).joined(separator: ", "))"
        case .overrideNotAllowed(let tag): return String(format: "override of (%04X,%04X) is not allowed", tag >> 16 & 0xFFFF, tag & 0xFFFF)
        case .invalidUIDRoot: return "UID root must contain non-empty numeric components without leading zeros"
        case .tableUnavailable: return "the PS3.15 table resource is unavailable"
        case .notPart10: return "input is not a Part 10 file"
        case .unreadable(let reason): return "input could not be decoded: \(reason)"
        case .rejected(let rejection): return "instance rejected: \(rejection.rawValue)"
        case .writeFailed(let reason): return "de-identified instance could not be written: \(reason)"
        }
    }
}

/// Cohort state shared by every instance of one de-identification operation: the UID map (every reference
/// to a remapped UID receives the same replacement across files) and the date shift. Mappings created while
/// processing an instance are committed only when that instance succeeds, so a failed or cancelled file
/// never leaves a mapping that a retry would reuse incorrectly.
/// The lock protects the map throughout each synchronous rewrite and commit, including concurrent callers.
public final class DicomDeidentificationSession: @unchecked Sendable {
    /// Exportable reversal material, produced only when the caller asks for it and never written into outputs.
    public struct ReversalKey: Codable, Equatable, Sendable {
        public var uidMap: [String: String]
        public var dateShiftDays: Int
        public var uidRoot: String
        public var pseudonymKey: Data
    }

    private let lock = NSLock()
    private var uidMap: [String: String]
    public let dateShiftDays: Int
    public let uidRoot: String
    /// The HMAC key of `{hash}` pseudonyms. Reusing it in a later session gives each original value the same pseudonym.
    public let pseudonymKey: Data

    /// A fresh session; the date shift is random in [-3650, -1] days and the pseudonym key is 256 random bits unless given.
    public init(uidRoot: String = "2.25", dateShiftDays: Int? = nil, pseudonymKey: Data? = nil) {
        self.uidRoot = uidRoot
        self.dateShiftDays = dateShiftDays ?? -Int.random(in: 1...3650)
        self.pseudonymKey = pseudonymKey ?? SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        uidMap = [:]
    }

    /// Resumes a session from reversal material (same mappings, same shift, same pseudonym key).
    public init(reversalKey: ReversalKey) {
        uidRoot = reversalKey.uidRoot
        dateShiftDays = reversalKey.dateShiftDays
        pseudonymKey = reversalKey.pseudonymKey
        uidMap = reversalKey.uidMap
    }

    /// The pseudonym of a value: the first `digits` (4 to 64) uppercase hexadecimal digits of its HMAC-SHA-256
    /// under `pseudonymKey`. Padding spaces and NULs around the value do not change it.
    public func pseudonym(for value: String, digits: Int = 16) -> String {
        let trimmed = value.trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
        let code = HMAC<SHA256>.authenticationCode(for: Data(("value:" + trimmed).utf8), using: SymmetricKey(data: pseudonymKey))
        return String(code.map { String(format: "%02X", $0) }.joined().prefix(min(64, max(4, digits))))
    }

    /// `template` with every `{hash}` and `{hash:N}` replaced by the pseudonym of `original`.
    public func pseudonymized(_ template: String, original: String) -> String {
        var result = template
        while let range = result.range(of: #"\{hash(:[0-9]+)?\}"#, options: .regularExpression) {
            let digits = Int(result[range].dropFirst(6).dropLast()) ?? 16
            result.replaceSubrange(range, with: pseudonym(for: original, digits: digits))
        }
        return result
    }

    /// Seeds mappings decided by the caller (for example catalog identities chosen before the rewrite).
    public func seed(_ replacements: [String: String]) {
        lock.lock(); defer { lock.unlock() }
        uidMap.merge(replacements) { _, new in new }
    }

    public var mappingCount: Int { lock.lock(); defer { lock.unlock() }; return uidMap.count }

    public func replacement(for original: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return uidMap[original]
    }

    public func reversalKey() -> ReversalKey {
        lock.lock(); defer { lock.unlock() }
        return ReversalKey(uidMap: uidMap, dateShiftDays: dateShiftDays, uidRoot: uidRoot, pseudonymKey: pseudonymKey)
    }

    func withUIDMap<Result>(_ body: (inout [String: String]) throws -> Result) rethrows -> Result {
        lock.lock(); defer { lock.unlock() }
        return try body(&uidMap)
    }

    /// A fresh UID under the session root (2.25 UUID-derived, or the root plus the UUID digits).
    public func makeUID() throws -> String {
        guard uidRoot.count <= DicomRewritePolicy.maximumUIDRootLength else {
            throw DicomRewritePolicyError.uidRootTooLong(root: uidRoot, maximumLength: DicomRewritePolicy.maximumUIDRootLength)
        }
        let components = uidRoot.split(separator: ".", omittingEmptySubsequences: false)
        guard components.allSatisfy({ component in
            !component.isEmpty && component.utf8.allSatisfy { (0x30...0x39).contains($0) }
                && (component.count == 1 || component.first != "0")
        }) else { throw DicomDeidentificationError.invalidUIDRoot }
        let generated = DicomDataSetWriter.makeUID()
        return uidRoot == "2.25" ? generated : "\(uidRoot).\(generated.dropFirst(5))"
    }
}

/// What happened to one instance. Paths and tags only; original values never appear.
public struct DicomDeidentificationReport: Equatable, Sendable {
    public enum Classification: String, Equatable, Sendable {
        /// Every attribute received its profile action; nothing was left for review.
        case deidentifiedPerProfile
        /// The instance was produced but items remain that the toolkit could not process or verify.
        case incomplete
        /// The instance was not produced.
        case rejected
    }

    public enum Rejection: String, Equatable, Sendable {
        case burnedInAnnotation
        case unknownBurnedInAnnotation
    }

    /// Something the profile could not resolve by itself; listed for the operator.
    public struct Finding: Equatable, Sendable {
        public enum Kind: String, Equatable, Sendable {
            case burnedInAnnotation, unknownBurnedInAnnotation, descriptorRetained, encapsulatedDocumentReplaced
            case graphicsRemoved, privateRetained, unlistedTemporalRemoved, structuredContentReplaced
            case profileActionOverridden, temporalValueReplaced, pixelDataNotCleaned
            /// A Siemens CSA header kept by policy: scrubbed of its uninitialised bytes, or removed when it cannot be.
            case csaHeaderScrubbed, csaHeaderRemoved
        }

        public let kind: Kind
        public let path: String
        public let detail: String
    }

    public let sopClassUID: String
    public let classification: Classification
    public let rejection: Rejection?
    public let actions: [DicomRewriteAuditEntry]
    public let findings: [Finding]
    /// UID replacements this instance introduced or reused (original → replacement).
    public let uidReplacements: [String: String]
    public let dateShiftDays: Int?

    public var counts: [DicomRewriteAuditEntry.Disposition: Int] {
        Dictionary(actions.map { ($0.disposition, 1) }, uniquingKeysWith: +)
    }
}

/// Applies a `DicomDeidentificationProfile` to Part 10 instances through a shared session.
public struct DicomDeidentifier: Sendable {
    public typealias ActionCode = DicomDeidentificationTable.ActionCode

    static let structuralTags: Set<Int> = [
        DicomTag.sopClassUID.rawValue, DicomTag.rows.rawValue, DicomTag.columns.rawValue, DicomTag.bitsAllocated.rawValue,
        DicomTag.bitsStored.rawValue, DicomTag.highBit.rawValue, DicomTag.pixelRepresentation.rawValue, DicomTag.samplesPerPixel.rawValue,
        DicomTag.photometricInterpretation.rawValue, DicomTag.numberOfFrames.rawValue, DicomTag.pixelData.rawValue, DicomTag.transferSyntaxUID.rawValue,
        DicomTag.specificCharacterSet.rawValue, 0x0028_0006, 0x0028_0301
    ]
    static let temporalVRs: Set<DicomVR> = [.DA, .DT, .TM]
    static let textVRs: Set<DicomVR> = [.LO, .SH, .ST, .LT, .UT, .UC, .PN, .CS, .AE]

    public let profile: DicomDeidentificationProfile
    public let session: DicomDeidentificationSession
    public let table: DicomDeidentificationTable

    public init(profile: DicomDeidentificationProfile, session: DicomDeidentificationSession, table: DicomDeidentificationTable = .standard) throws {
        try profile.validate()
        guard !table.entries.isEmpty else { throw DicomDeidentificationError.tableUnavailable }
        self.profile = profile
        self.session = session
        self.table = table
    }

    /// Dry run: the report the instance would receive; the session is not changed.
    public func plan(_ data: Data) throws -> DicomDeidentificationReport {
        try process(data, commit: false).report
    }

    /// Produces the de-identified instance and commits new UID mappings to the session.
    public func apply(_ data: Data) throws -> (fileData: Data, report: DicomDeidentificationReport) {
        let outcome = try process(data, commit: true)
        guard let fileData = outcome.fileData else { throw DicomDeidentificationError.rejected(outcome.report.rejection ?? .burnedInAnnotation) }
        return (fileData, outcome.report)
    }

    public func apply(contentsOf url: URL) throws -> (fileData: Data, report: DicomDeidentificationReport) {
        try apply(try Data(contentsOf: url, options: .mappedIfSafe))
    }

    // MARK: - Planned action

    /// The action an attribute receives under this profile, and what decides it.
    public struct PlannedAction: Equatable, Sendable {
        public enum Origin: Equatable, Sendable {
            /// A caller override; `action` is what the profile would have done without it.
            case override
            /// An attribute the rewrite depends on (pixel description, SOP Class, character set): always kept.
            case structural
            /// The column of an enabled option of Table E.1-1.
            case option(DicomDeidentificationTable.Option)
            /// The Basic Profile column of Table E.1-1.
            case basicProfile
            /// A private attribute: removed, or kept by `keepsUnlistedPrivateElements`. A Retain Safe Private
            /// listing depends on the Private Creator and is decided per data set.
            case privatePolicy
            /// A DA/DT/TM attribute outside Table E.1-1, decided by `removesUnlistedTemporalAttributes` and the date options.
            case unlistedTemporalPolicy
            /// Not in Table E.1-1: kept.
            case notListed
        }

        /// The profile's action; compound codes are resolved as the rewrite resolves them.
        public let action: ActionCode
        public let override: DicomDeidentificationProfile.Override?
        public let origin: Origin

        public init(action: ActionCode, override: DicomDeidentificationProfile.Override?, origin: Origin) {
            self.action = action
            self.override = override
            self.origin = origin
        }
    }

    /// The action planned for a tag without a data set, in the order the rewrite decides it. `vr` matters only
    /// for attributes outside Table E.1-1, whose date and time VRs follow the unlisted temporal policy.
    public func plannedAction(forTag tag: Int, vr: DicomVR? = nil) -> PlannedAction {
        let planned = plannedProfileAction(forTag: tag, vr: vr)
        guard let override = profile.overrides[tag] else { return planned }
        return PlannedAction(action: planned.action, override: override, origin: .override)
    }

    private func plannedProfileAction(forTag tag: Int, vr: DicomVR?) -> PlannedAction {
        if Self.structuralTags.contains(tag) { return PlannedAction(action: .keep, override: nil, origin: .structural) }
        if (tag >> 16).isMultiple(of: 2) == false {
            return PlannedAction(action: profile.keepsUnlistedPrivateElements ? .keep : .remove, override: nil, origin: .privatePolicy)
        }
        guard let entry = table.entry(forTag: tag) else {
            if let vr, Self.temporalVRs.contains(vr), profile.removesUnlistedTemporalAttributes {
                return PlannedAction(action: unlistedAction(for: DicomDataElement(tag: tag, vr: vr, value: .empty)), override: nil,
                                     origin: .unlistedTemporalPolicy)
            }
            return PlannedAction(action: .keep, override: nil, origin: .notListed)
        }
        // Same precedence as `Entry.action(with:)`: an enabled option that keeps, then one that cleans, then the basic column.
        let enabled = profile.options.sorted { $0.rawValue < $1.rawValue }
        for winning in [ActionCode.keep, .clean] {
            if let option = enabled.first(where: { entry.options[$0] == winning }) {
                return PlannedAction(action: winning, override: nil, origin: .option(option))
            }
        }
        return PlannedAction(action: entry.basic, override: nil, origin: .basicProfile)
    }

    // MARK: - Processing

    private struct State {
        var actions: [DicomRewriteAuditEntry] = []
        var findings: [DicomDeidentificationReport.Finding] = []
        var pendingUIDs: [String: String] = [:]
        var usedUIDs: [String: String] = [:]
        var known: [String: String]
        var textCleaner = DicomDeidentificationTextCleaner(identifiers: [])
    }

    private func process(_ data: Data, commit: Bool) throws -> (fileData: Data?, report: DicomDeidentificationReport) {
        try session.withUIDMap { known in
            try process(data, commit: commit, known: &known)
        }
    }

    private func process(_ data: Data, commit: Bool, known: inout [String: String]) throws -> (fileData: Data?, report: DicomDeidentificationReport) {
        guard DicomPart10FileMetaParser.hasPart10Prefix(data) else { throw DicomDeidentificationError.notPart10 }
        let decoder: DCMDecoder
        let source: DicomDataSet
        do {
            decoder = try DCMDecoder(data: data)
            source = try DicomPart10PixelDataPreserver.dataSet(from: decoder)
        } catch is CancellationError {
            throw CancellationError()
        } catch { throw DicomDeidentificationError.unreadable((error as? LocalizedError)?.errorDescription ?? "\(error)") }
        let sopClassUID = decoder.info(for: .sopClassUID)
        var state = State(known: known)
        state.textCleaner = DicomDeidentificationTextCleaner(dataSet: source)
        var findings: [DicomDeidentificationReport.Finding] = []
        var rejection: DicomDeidentificationReport.Rejection?
        var redaction: (pixels: DicomDataElement, sources: [DicomPixelRedactionPlan.Source])?
        if source.contains(.pixelData) {
            let annotation = (source.string(for: 0x0028_0301) ?? "").trimmingCharacters(in: .whitespaces).uppercased()
            var unresolved: String?
            if profile.options.contains(.cleanPixelData) {
                switch cleanedPixelData(decoder: decoder, source: source) {
                case .success(let cleaned): redaction = cleaned
                case .failure(let reason): unresolved = reason.description
                }
            }
            if redaction == nil {
                if annotation == "YES" {
                    if profile.burnedInAnnotationPolicy == .reject { rejection = .burnedInAnnotation }
                    if profile.burnedInAnnotationPolicy != .accept { findings.append(.init(kind: .burnedInAnnotation, path: "(0028,0301)", detail: "Burned In Annotation is YES; pixels are not cleaned")) }
                } else if annotation != "NO" {
                    if profile.unknownBurnedInPolicy == .reject { rejection = .unknownBurnedInAnnotation }
                    if profile.unknownBurnedInPolicy != .accept { findings.append(.init(kind: .unknownBurnedInAnnotation, path: "(0028,0301)", detail: "Burned In Annotation absent or not NO; pixels are not verified")) }
                }
                // The option was requested but nothing was blanked: the instance never passes as cleaned.
                if let unresolved, annotation != "NO" {
                    findings.append(.init(kind: .pixelDataNotCleaned, path: "(7FE0,0010)", detail: "Clean Pixel Data not applied: \(unresolved)"))
                }
            }
        }
        if let rejection {
            return (nil, DicomDeidentificationReport(sopClassUID: sopClassUID, classification: .rejected, rejection: rejection, actions: [], findings: findings,
                                                     uidReplacements: [:], dateShiftDays: nil))
        }
        try Task.checkCancellation()
        var output = try rewrite(source, path: "", state: &state, topLevel: true)
        // The profile could not reach what it holds, and `source` has it empty (issue #4341).
        if let unreadable = decoder.unreadableSequences.first(where: { output.contains($0.tag) }) {
            throw DicomDeidentificationError.unreadable(
                String(format: "the sequence (%04X,%04X) could not be read whole", unreadable.tag >> 16, unreadable.tag & 0xFFFF))
        }
        if let redaction {
            output.set(redaction.pixels)
            output.set(DicomDataElement(tag: 0x0028_0301, vr: .CS, value: .strings(["NO"])))
            // The icon is derived from the uncleaned pixels and overlays are not inspected: neither survives cleaning.
            for element in output.elements where element.tag == 0x0088_0200 || (0x6000...0x601E).contains(element.group) && element.group.isMultiple(of: 2) {
                output.remove(element.tag)
                state.actions.append(.init(path: Self.component(element.tag), tag: element.tag, disposition: .removed, note: "Clean Pixel Data"))
            }
            let sources = redaction.sources.map { source -> String in
                switch source {
                case .caller: return "caller regions"
                case .ultrasoundRegions: return "outside ultrasound regions"
                case .template(let name): return "template \(name)"
                }
            }
            state.actions.append(.init(path: "(7FE0,0010)", tag: DicomTag.pixelData.rawValue, disposition: .changed,
                                       note: "Clean Pixel Data: " + sources.joined(separator: ", ")))
        }
        var recorded = profile.options
        if redaction == nil { recorded.remove(.cleanPixelData) }
        // Clean Descriptors is claimed only when no descriptor was kept uncleaned.
        if state.findings.contains(where: { $0.kind == .descriptorRetained }) { recorded.remove(.cleanDescriptors) }
        record(in: &output, options: recorded, retainedByOverride: state.findings.contains { $0.kind == .profileActionOverridden })
        let transferSyntax = DicomTransferSyntax(uid: decoder.info(for: .transferSyntaxUID)) ?? .explicitVRLittleEndian
        let fileData: Data
        do {
            fileData = try DicomDataSetWriter.part10Data(from: output, options: DicomPart10WriterOptions(
                transferSyntax: transferSyntax, mediaStorageSOPClassUID: output.string(for: .sopClassUID) ?? sopClassUID,
                mediaStorageSOPInstanceUID: output.string(for: .sopInstanceUID) ?? decoder.info(for: .sopInstanceUID)))
        } catch { throw DicomDeidentificationError.writeFailed("\(error)") }
        try verify(fileData, pixels: output.element(for: .pixelData)?.bytesValue, output: output, replacements: state.usedUIDs)
        try Task.checkCancellation()
        if commit { known.merge(state.pendingUIDs) { existing, _ in existing } }
        let allFindings = findings + state.findings
        let report = DicomDeidentificationReport(
            sopClassUID: sopClassUID,
            classification: allFindings.isEmpty ? .deidentifiedPerProfile : .incomplete,
            rejection: nil, actions: state.actions, findings: allFindings,
            uidReplacements: state.usedUIDs,
            dateShiftDays: profile.options.contains(.retainLongitudinalModifiedDates) || profile.overrides.values.contains(.shiftDate)
                ? session.dateShiftDays : nil)
        return (fileData, report)
    }

    /// Every UID that was remapped must be gone from the output; identity, pixel bytes and transfer syntax must survive.
    private func verify(_ fileData: Data, pixels: Data?, output: DicomDataSet, replacements: [String: String]) throws {
        let reopened: DCMDecoder
        let reread: DicomDataSet
        do {
            reopened = try DCMDecoder(data: fileData)
            reread = try DicomPart10PixelDataPreserver.dataSet(from: reopened)
        } catch is CancellationError {
            throw CancellationError()
        } catch { throw DicomDeidentificationError.writeFailed("reopen failed: \(error)") }
        // Under Retain UIDs a UID replaced by a caller override may be kept, by the option, in another attribute:
        // only the overridden attributes must be free of it (issue #3430).
        let replaced = Set(profile.overrides.filter { $0.value == .replaceUID }.keys)
        let outputUIDs = profile.options.contains(.retainUIDs)
            ? Self.uidValues(in: reread, tags: replaced)
            : DicomDataSetEditor.uidValues(in: reread)
        for original in replacements.keys where outputUIDs.contains(original) {
            throw DicomDeidentificationError.writeFailed("replaced UID still present")
        }
        guard reopened.info(for: 0x0002_0003) == output.string(for: .sopInstanceUID) else { throw DicomDeidentificationError.writeFailed("file meta identity differs") }
        guard reread.element(for: .pixelData)?.bytesValue == pixels else { throw DicomDeidentificationError.writeFailed("pixel bytes changed") }
        for element in reread.elements where element.group != 0x0002 && element.element != 0 && !Self.structuralTags.contains(element.tag) {
            guard let intended = output[element.tag], intended.vr == element.vr else { throw DicomDeidentificationError.writeFailed("element set differs after reopen") }
        }
    }

    private static func uidValues(in dataSet: DicomDataSet, tags: Set<Int>) -> Set<String> {
        var values: Set<String> = []
        for element in dataSet.elements {
            if element.vr == .UI, tags.contains(element.tag) {
                values.formUnion(element.stringValues.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\0 ")) })
            }
            if case .sequence(let items) = element.value { items.forEach { values.formUnion(uidValues(in: $0.dataSet, tags: tags)) } }
        }
        return values
    }

    private struct UnresolvedRedaction: Error, CustomStringConvertible {
        let description: String
    }

    /// Clean Pixel Data: the plan for this instance applied to a copy of its native pixel data.
    private func cleanedPixelData(decoder: DCMDecoder, source: DicomDataSet)
        -> Result<(pixels: DicomDataElement, sources: [DicomPixelRedactionPlan.Source]), UnresolvedRedaction> {
        let plan = DicomPixelRedactionPlan(decoder: decoder, dataSet: source, callerRegions: profile.pixelRedactionRegions,
                                           templates: profile.pixelRedactionTemplates)
        guard plan.isResolved else { return .failure(.init(description: "no caller region, ultrasound region or device template applies")) }
        guard !decoder.compressedImage, let element = source.element(for: .pixelData), case .bytes(var pixels) = element.value,
              let descriptor = decoder.pixelDataDescriptor else {
            return .failure(.init(description: "encapsulated pixel data cannot be blanked; transcode to a native syntax first"))
        }
        if let reason = plan.blank(&pixels, descriptor: descriptor) { return .failure(.init(description: reason)) }
        return .success((DicomDataElement(tag: element.tag, vr: element.vr, value: .bytes(pixels), name: element.name), plan.sources))
    }

    // MARK: - Recursive rewrite

    private func rewrite(_ dataSet: DicomDataSet, path: String, state: inout State, topLevel: Bool) throws -> DicomDataSet {
        try Task.checkCancellation()
        var output = DicomDataSet()
        var privateCreators: [Int: DicomDataElement] = [:]
        for element in dataSet.elements {
            let group = element.group
            if group == 0x0002 || element.element == 0 { continue }
            let elementPath = path + Self.component(element.tag)
            // Private creators are decided after their block: kept only when a retained element needs them.
            if group.isMultiple(of: 2) == false, (0x0010...0x00FF).contains(element.element) {
                privateCreators[element.tag] = element
                continue
            }
            if let override = profile.overrides[element.tag] ?? privateOverride(for: element, in: dataSet) {
                try apply(override: override, element, path: elementPath, into: &output, state: &state)
                continue
            }
            if Self.structuralTags.contains(element.tag) {
                output.set(element)
                state.actions.append(.init(path: elementPath, tag: element.tag, disposition: .kept, note: "structural"))
                continue
            }
            if group.isMultiple(of: 2) == false {
                try rewritePrivate(element, in: dataSet, path: elementPath, into: &output, state: &state)
                continue
            }
            if element.tag == 0x0040_0612, profile.options.contains(.cleanStructuredContent), case .sequence(let items) = element.value {
                output.set(try cleanedContentSequence(element, items: items, path: elementPath, state: &state))
                state.actions.append(.init(path: elementPath, tag: element.tag, disposition: .changed, note: "C: structured content cleaned"))
                continue
            }
            let entry = table.entry(forTag: element.tag)
            let code = entry?.action(with: profile.options) ?? unlistedAction(for: element)
            try apply(code: code, entry: entry, element, path: elementPath, into: &output, state: &state)
        }
        let usedPrivateCreators = Set(output.elements.compactMap { element -> Int? in
            guard !element.group.isMultiple(of: 2), element.element >= 0x1000 else { return nil }
            return (element.tag & 0xFFFF_0000) | (element.element >> 8)
        })
        for (tag, creator) in privateCreators.sorted(by: { $0.key < $1.key }) {
            let block = tag & 0xFF
            if usedPrivateCreators.contains((tag & 0xFFFF_0000) | block) {
                output.set(creator)
                state.actions.append(.init(path: path + Self.component(tag), tag: tag, disposition: .kept, note: "private creator of retained elements"))
            } else {
                state.actions.append(.init(path: path + Self.component(tag), tag: tag, disposition: .removed, note: "private creator"))
            }
        }
        return output
    }

    private func privateOverride(for element: DicomDataElement, in dataSet: DicomDataSet) -> DicomDeidentificationProfile.Override? {
        guard !profile.privateOverrides.isEmpty, !element.group.isMultiple(of: 2),
              let creator = dataSet[element.tag & 0xFFFF_0000 | (element.element >> 8)]?.stringValue else { return nil }
        return profile.privateOverrides[.init(group: element.group, creator: creator, element: element.element)]
    }

    private func unlistedAction(for element: DicomDataElement) -> ActionCode {
        if Self.temporalVRs.contains(element.vr), profile.removesUnlistedTemporalAttributes {
            if profile.options.contains(.retainLongitudinalFullDates) { return .keep }
            if profile.options.contains(.retainLongitudinalModifiedDates) { return .clean }
            return .remove
        }
        return .keep
    }

    private func rewritePrivate(_ element: DicomDataElement, in dataSet: DicomDataSet, path: String, into output: inout DicomDataSet, state: inout State) throws {
        let creatorTag = element.tag & 0xFFFF_0000 | (element.element >> 8)
        let creator = dataSet[creatorTag]?.stringValue ?? ""
        if profile.options.contains(.retainSafePrivate), table.isSafePrivate(tag: element.tag, creator: creator) {
            output.set(element)
            state.actions.append(.init(path: path, tag: element.tag, disposition: .kept, note: "safe private attribute"))
            return
        }
        if profile.keepsUnlistedPrivateElements, creator.trimmingCharacters(in: .whitespaces).uppercased() == "SIEMENS CSA HEADER",
           [0x10, 0x20].contains(element.element & 0xFF) {
            // The named values stay; only the bytes the CSA writer left uninitialised, which can hold leftovers of
            // other memory, are cleared. A header that cannot be walked cannot be cleared and is removed.
            if let scrubbed = element.bytesValue.flatMap(SiemensCSAScrubber.scrub) {
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: .bytes(scrubbed.data), name: element.name))
                state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: "Siemens CSA header scrubbed"))
                state.findings.append(.init(kind: .csaHeaderScrubbed, path: path,
                                           detail: "Siemens CSA header retained with \(scrubbed.clearedByteCount) uninitialised byte(s) cleared; its named values are not cleaned"))
            } else {
                state.actions.append(.init(path: path, tag: element.tag, disposition: .removed, note: "Siemens CSA header that cannot be scrubbed"))
                state.findings.append(.init(kind: .csaHeaderRemoved, path: path, detail: "Siemens CSA header removed: its layout cannot be read, so it cannot be scrubbed"))
            }
            return
        }
        if profile.keepsUnlistedPrivateElements {
            if case .sequence(let items) = element.value {
                var rewritten: [DicomSequenceItem] = []
                for (index, item) in items.enumerated() { rewritten.append(DicomSequenceItem(dataSet: try rewrite(item.dataSet, path: path + "[\(index)]/", state: &state, topLevel: false))) }
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: .sequence(rewritten), name: element.name))
            } else {
                output.set(element)
            }
            state.actions.append(.init(path: path, tag: element.tag, disposition: .kept, note: "private element kept by policy"))
            state.findings.append(.init(kind: .privateRetained, path: path, detail: "private element retained without a safe-private listing"))
            return
        }
        state.actions.append(.init(path: path, tag: element.tag, disposition: .removed, note: "private element"))
    }

    private func apply(override: DicomDeidentificationProfile.Override, _ element: DicomDataElement, path: String, into output: inout DicomDataSet, state: inout State) throws {
        let retainsOriginal: Bool
        var replacement = ""
        switch override {
        case .keep: retainsOriginal = true
        case .remove, .replaceUID: retainsOriginal = false
        case .replace(let template):
            replacement = session.pseudonymized(template, original: element.stringValues.joined(separator: "\\"))
            retainsOriginal = !replacement.isEmpty && element.stringValues.contains(replacement)
        // A shifted date is still a date: without the Modified Dates option it departs from the profile.
        case .shiftDate:
            retainsOriginal = !(Self.temporalVRs.contains(element.vr) && profile.options.contains(.retainLongitudinalModifiedDates))
        }
        let entry = element.group.isMultiple(of: 2) ? table.entry(forTag: element.tag) : table.privateEntry
        let required = entry?.action(with: profile.options) ?? unlistedAction(for: element)
        if retainsOriginal, required != .keep {
            state.findings.append(.init(kind: .profileActionOverridden, path: path,
                                       detail: "caller override retains an attribute requiring de-identification"))
        }
        switch override {
        case .keep:
            output.set(element)
            state.actions.append(.init(path: path, tag: element.tag, disposition: .kept, note: "caller override"))
        case .remove:
            state.actions.append(.init(path: path, tag: element.tag, disposition: .removed, note: "caller override"))
        case .replace:
            if case .sequence = element.value {
                state.actions.append(.init(path: path, tag: element.tag, disposition: .removed, note: "caller override (sequence cannot take a text value)"))
            } else {
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: replacement.isEmpty ? .empty : .strings([replacement]), name: element.name))
                state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: "caller override"))
            }
        case .shiftDate:
            let shifted = element.stringValues.compactMap { Self.shift($0, vr: element.vr, days: session.dateShiftDays) }
            if [.DA, .DT].contains(element.vr), shifted.count == element.stringValues.count {
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: shifted.allSatisfy(\.isEmpty) ? .empty : .strings(shifted), name: element.name))
                state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: "caller override: date shifted"))
            } else if [.DA, .DT].contains(element.vr) {
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: Self.dummyValue(for: element.vr), name: element.name))
                state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: "caller override: invalid date replaced"))
            } else {
                output.set(element)
                state.actions.append(.init(path: path, tag: element.tag, disposition: .kept, note: "caller override: no date to shift"))
            }
        case .replaceUID:
            if element.vr == .UI {
                try remap(element, path: path, into: &output, state: &state, note: "caller override")
            } else if case .sequence = element.value {
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: .empty, name: element.name))
                state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: "caller override: items removed"))
            } else {
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: Self.dummyValue(for: element.vr), name: element.name))
                state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: "caller override: dummy"))
            }
        }
    }

    private func apply(code: ActionCode, entry: DicomDeidentificationTable.Entry?, _ element: DicomDataElement, path: String,
                       into output: inout DicomDataSet, state: inout State) throws {
        switch code {
        case .keep:
            let note = entry == nil ? "not listed" : "K"
            // K keeps a sequence, not what its items hold: PS3.15 E.1.1 has them cleaned. So does a sequence without a row
            // in the table, such as the Functional Groups (issue #3732).
            if case .sequence(let items) = element.value {
                var rewritten: [DicomSequenceItem] = []
                for (index, item) in items.enumerated() { rewritten.append(DicomSequenceItem(dataSet: try rewrite(item.dataSet, path: path + "[\(index)]/", state: &state, topLevel: false))) }
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: .sequence(rewritten), name: element.name))
                state.actions.append(.init(path: path, tag: element.tag, disposition: .kept, note: "\(note): items cleaned"))
            } else {
                output.set(element)
                state.actions.append(.init(path: path, tag: element.tag, disposition: .kept, note: note))
            }
        case .remove:
            state.actions.append(.init(path: path, tag: element.tag, disposition: .removed, note: entry == nil ? "unlisted temporal attribute" : "X"))
            if entry == nil { state.findings.append(.init(kind: .unlistedTemporalRemoved, path: path, detail: "date/time attribute outside Table E.1-1 removed")) }
        case .zero, .removeOrZero:
            // X/Z: emptying never breaks a Type 2 attribute and carries no identifying value.
            output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: .empty, name: element.name))
            state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: code.rawValue))
        case .dummy, .removeOrDummy, .zeroOrDummy, .removeOrZeroOrDummy:
            // Compound codes ending in D: a dummy satisfies Type 1 and Type 2 alike.
            if element.vr == .SQ, code == .dummy || code == .removeOrZeroOrDummy {
                output.set(DicomDataElement(tag: element.tag, vr: .SQ, value: .empty, name: element.name))
                state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: "\(code.rawValue): items removed"))
                if element.tag == DicomTag.contentSequence.rawValue {
                    state.findings.append(.init(kind: .structuredContentReplaced, path: path, detail: "structured content removed; enable Clean Structured Content to keep cleaned items"))
                }
            } else if element.vr == .UI {
                try remap(element, path: path, into: &output, state: &state, note: code.rawValue)
            } else {
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: Self.dummyValue(for: element.vr), name: element.name))
                state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: "\(code.rawValue): dummy"))
                if element.tag == 0x0042_0011 { state.findings.append(.init(kind: .encapsulatedDocumentReplaced, path: path, detail: "encapsulated document replaced by a dummy payload; documents are not cleaned")) }
            }
        case .replaceUID, .removeOrZeroOrUID:
            if element.vr == .UI {
                try remap(element, path: path, into: &output, state: &state, note: code.rawValue)
            } else if case .sequence(let items) = element.value {
                var rewritten: [DicomSequenceItem] = []
                for (index, item) in items.enumerated() { rewritten.append(DicomSequenceItem(dataSet: try rewrite(item.dataSet, path: path + "[\(index)]/", state: &state, topLevel: false))) }
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: .sequence(rewritten), name: element.name))
                state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: "\(code.rawValue): items rewritten"))
            } else {
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: .empty, name: element.name))
                state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: "\(code.rawValue): zeroed"))
            }
        case .clean:
            try clean(element, entry: entry, path: path, into: &output, state: &state)
        }
    }

    private func remap(_ element: DicomDataElement, path: String, into output: inout DicomDataSet, state: inout State, note: String) throws {
        let originals = element.stringValues.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\0 ")) }
        guard !originals.isEmpty, originals.contains(where: { !$0.isEmpty }) else {
            output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: .empty, name: element.name))
            state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: "\(note): empty UID"))
            return
        }
        let replaced = try originals.map { original -> String in
            if original.isEmpty { return original }
            if let known = state.known[original] { return known }
            if let pending = state.pendingUIDs[original] { return pending }
            let fresh = try session.makeUID()
            state.pendingUIDs[original] = fresh
            return fresh
        }
        for (original, replacement) in zip(originals, replaced) where !original.isEmpty {
            state.usedUIDs[original] = replacement
        }
        output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: .strings(replaced), name: element.name))
        state.actions.append(.init(path: path, tag: element.tag, disposition: .remapped, note: "\(note): uid remapped"))
    }

    private func clean(_ element: DicomDataElement, entry: DicomDeidentificationTable.Entry?, path: String, into output: inout DicomDataSet, state: inout State) throws {
        if Self.temporalVRs.contains(element.vr) {
            guard profile.options.contains(.retainLongitudinalModifiedDates) else {
                // Clean Descriptors/Structured Content may name a date row; without the dates option a dummy applies.
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: Self.dummyValue(for: element.vr), name: element.name))
                state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: "C: dummy date"))
                return
            }
            let shifted = element.stringValues.map { Self.shift($0, vr: element.vr, days: session.dateShiftDays) }
            guard shifted.allSatisfy({ $0 != nil }) else {
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: Self.dummyValue(for: element.vr), name: element.name))
                state.findings.append(.init(kind: .temporalValueReplaced, path: path,
                                           detail: "temporal value could not be shifted; replaced with a VR dummy"))
                state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: "C: invalid date replaced"))
                return
            }
            let values = shifted.compactMap { $0 }
            output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: values.allSatisfy(\.isEmpty) ? .empty : .strings(values), name: element.name))
            state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: "C: date shifted"))
            return
        }
        if case .sequence(let items) = element.value {
            if Self.contentItemSequenceTags.contains(element.tag) {
                output.set(try cleanedContentSequence(element, items: items, path: path, state: &state))
                state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: "C: structured content cleaned"))
            } else {
                var rewritten: [DicomSequenceItem] = []
                for (index, item) in items.enumerated() { rewritten.append(DicomSequenceItem(dataSet: try rewrite(item.dataSet, path: path + "[\(index)]/", state: &state, topLevel: false))) }
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: .sequence(rewritten), name: element.name))
                state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: "C: items cleaned"))
            }
            return
        }
        if element.tag >> 16 >= 0x6000, element.tag >> 16 <= 0x601E {
            // Overlay bitmaps cannot be inspected for burned-in text; Clean Graphics removes them and says so.
            state.actions.append(.init(path: path, tag: element.tag, disposition: .removed, note: "C: overlay graphics removed"))
            state.findings.append(.init(kind: .graphicsRemoved, path: path, detail: "overlay data removed because bitmaps are not inspected"))
            return
        }
        if Self.textVRs.contains(element.vr) {
            // The identifiers the data set itself carries are replaced inside the text; nothing else is detected.
            let cleaned = element.stringValues.map { state.textCleaner.cleaned($0, vr: element.vr) }
            if cleaned == element.stringValues {
                output.set(element)
                state.actions.append(.init(path: path, tag: element.tag, disposition: .kept, note: "C: no known identifier in the text"))
            } else {
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: .strings(cleaned), name: element.name))
                state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: "C: known identifiers replaced"))
            }
            return
        }
        if element.vr == .UN {
            // A value of unknown representation cannot be read as text, so it is kept for review and never claimed clean.
            output.set(element)
            state.actions.append(.init(path: path, tag: element.tag, disposition: .kept, note: "C: retained for review"))
            state.findings.append(.init(kind: .descriptorRetained, path: path, detail: "descriptor of unknown representation retained; it was not cleaned"))
            return
        }
        output.set(element)
        state.actions.append(.init(path: path, tag: element.tag, disposition: .kept, note: "C: no identifying content for this VR"))
    }

    /// Sequences whose items are content items: Content Sequence, Acquisition Context Sequence and Specimen
    /// Preparation Step Content Item Sequence (PS3.15 E.3.4).
    static let contentItemSequenceTags: Set<Int> = [DicomTag.contentSequence.rawValue, 0x0040_0555, 0x0040_0612]
    /// The elements that carry a content item's value (PS3.3 C.17.3 and C.18).
    static let contentItemValueTags: Set<Int> = [0x0040_A160, 0x0040_A123, 0x0040_A121, 0x0040_A122, 0x0040_A120, 0x0040_A124,
                                                0x0040_A168, 0x0040_A300, 0x0008_1199]

    private func cleanedContentSequence(_ element: DicomDataElement, items: [DicomSequenceItem], path: String, state: inout State) throws -> DicomDataElement {
        var cleaned: [DicomSequenceItem] = []
        for (index, item) in items.enumerated() {
            if let dataSet = try cleanContentItem(item.dataSet, path: path + "[\(index)]/", state: &state) {
                cleaned.append(DicomSequenceItem(dataSet: dataSet))
            }
        }
        return DicomDataElement(tag: element.tag, vr: .SQ, value: .sequence(cleaned), name: element.name)
    }

    /// The Table E.3.4-1 action for a content item's value, from its concept name and value type.
    private func structuredContentAction(for item: DicomDataSet, valueType: String) -> (ActionCode, String)? {
        guard let concept = item.sequenceItems(for: 0x0040_A043).first?.dataSet,
              let code = concept.string(for: 0x0008_0100) ?? concept.string(for: 0x0008_0119),
              let scheme = concept.string(for: 0x0008_0102),
              let entry = table.structuredContentEntry(codeValue: code, scheme: scheme, schemeVersion: concept.string(for: 0x0008_0103),
                                                       valueType: valueType) else { return nil }
        let action = entry.action(with: profile.options)
        return (action, "E.3.4-1 \(entry.meaning): \(action.rawValue)")
    }

    /// Clean Structured Content. A concept listed in Table E.3.4-1 receives the table's action: X removes the
    /// content item, K keeps its value, C cleans it, D (and the compound codes) replaces it with a dummy or a
    /// remapped reference. Other items fall back to their value type: identifying value types become dummies or
    /// shifted dates, codes and numerics stay, references are remapped. Nested content is cleaned recursively.
    private func cleanContentItem(_ item: DicomDataSet, path: String, state: inout State) throws -> DicomDataSet? {
        var output = DicomDataSet()
        let valueType = (item.string(for: .valueType) ?? "").trimmingCharacters(in: .whitespaces).uppercased()
        let listed = structuredContentAction(for: item, valueType: valueType)
        if let (action, note) = listed, action == .remove {
            state.actions.append(.init(path: path, tag: 0x0040_A040, disposition: .removed, note: note + " (content item removed)"))
            return nil
        }
        for element in item.elements {
            let elementPath = path + Self.component(element.tag)
            if let (action, note) = listed, Self.contentItemValueTags.contains(element.tag) {
                try applyListed(action, note: note, element, path: elementPath, into: &output, state: &state)
                continue
            }
            switch element.tag {
            case 0x0040_A160 where valueType == "TEXT":
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: .strings(["REMOVED"]), name: element.name))
                state.actions.append(.init(path: elementPath, tag: element.tag, disposition: .changed, note: "C: text content item"))
            case 0x0040_A123:
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: .strings(["ANONYMOUS"]), name: element.name))
                state.actions.append(.init(path: elementPath, tag: element.tag, disposition: .changed, note: "C: person name content item"))
            case 0x0040_A121, 0x0040_A122, 0x0040_A120:
                try apply(code: profile.options.contains(.retainLongitudinalModifiedDates) ? .clean : (profile.options.contains(.retainLongitudinalFullDates) ? .keep : .dummy),
                          entry: nil, element, path: elementPath, into: &output, state: &state)
            case 0x0040_A124:
                try remap(element, path: elementPath, into: &output, state: &state, note: "C")
            case DicomTag.contentSequence.rawValue:
                if case .sequence(let items) = element.value {
                    output.set(try cleanedContentSequence(element, items: items, path: elementPath, state: &state))
                }
            default:
                if element.group.isMultiple(of: 2) == false {
                    try rewritePrivate(element, in: item, path: elementPath, into: &output, state: &state)
                } else if let entry = table.entry(forTag: element.tag) {
                    try apply(code: entry.action(with: profile.options), entry: entry, element, path: elementPath, into: &output, state: &state)
                } else if case .sequence(let items) = element.value {
                    var rewritten: [DicomSequenceItem] = []
                    for (index, child) in items.enumerated() { rewritten.append(DicomSequenceItem(dataSet: try rewrite(child.dataSet, path: elementPath + "[\(index)]/", state: &state, topLevel: false))) }
                    output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: .sequence(rewritten), name: element.name))
                } else {
                    try apply(code: unlistedAction(for: element), entry: nil, element, path: elementPath, into: &output, state: &state)
                }
            }
        }
        return output
    }

    /// A Table E.3.4-1 action on one value element of a listed content item.
    private func applyListed(_ action: ActionCode, note: String, _ element: DicomDataElement, path: String,
                             into output: inout DicomDataSet, state: inout State) throws {
        switch action {
        case .keep:
            output.set(element)
            state.actions.append(.init(path: path, tag: element.tag, disposition: .kept, note: note))
        case .clean:
            try clean(element, entry: nil, path: path, into: &output, state: &state)
        case .zero, .removeOrZero:
            output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: .empty, name: element.name))
            state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: note))
        case .remove, .dummy, .removeOrDummy, .zeroOrDummy, .removeOrZeroOrDummy, .replaceUID, .removeOrZeroOrUID:
            if case .sequence(let items) = element.value {
                // A referenced object or a code keeps its structure; the profile remaps the UIDs inside.
                var rewritten: [DicomSequenceItem] = []
                for (index, item) in items.enumerated() {
                    rewritten.append(DicomSequenceItem(dataSet: try rewrite(item.dataSet, path: path + "[\(index)]/", state: &state, topLevel: false)))
                }
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: .sequence(rewritten), name: element.name))
                state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: note + " (items rewritten)"))
            } else if element.vr == .UI {
                try remap(element, path: path, into: &output, state: &state, note: note)
            } else {
                output.set(DicomDataElement(tag: element.tag, vr: element.vr, value: Self.dummyValue(for: element.vr), name: element.name))
                state.actions.append(.init(path: path, tag: element.tag, disposition: .changed, note: note + " (dummy)"))
            }
        }
    }

    // MARK: - Markers

    private func record(in dataSet: inout DicomDataSet, options: Set<DicomDeidentificationTable.Option>, retainedByOverride: Bool) {
        if retainedByOverride {
            var method = ["Incomplete de-identification: caller overrides retain attributes"]
            if let description = profile.methodDescription, !description.isEmpty { method.append(description) }
            dataSet.set(DicomDataElement(tag: 0x0012_0062, vr: .CS, value: .strings(["NO"])))
            dataSet.set(DicomDataElement(tag: 0x0012_0063, vr: .LO, value: .strings(method.map { String($0.prefix(64)) })))
            dataSet.remove(0x0012_0064)
            dataSet.remove(0x0028_0303)
            return
        }
        var method = ["PS3.15 Basic Application Level Confidentiality Profile (\(table.version))"]
        method += options.sorted { $0.rawValue < $1.rawValue }.map(\.code.meaning)
        if let description = profile.methodDescription, !description.isEmpty { method.append(description) }
        dataSet.set(DicomDataElement(tag: 0x0012_0062, vr: .CS, value: .strings(["YES"])))
        dataSet.set(DicomDataElement(tag: 0x0012_0063, vr: .LO, value: .strings(method.map { String($0.prefix(64)) })))
        var codes: [(String, String)] = [("113100", "Basic Application Confidentiality Profile")]
        codes += options.sorted { $0.rawValue < $1.rawValue }.map { ($0.code.value, $0.code.meaning) }
        dataSet.set(DicomDataElement(tag: 0x0012_0064, vr: .SQ, value: .sequence(codes.map { value, meaning in
            DicomSequenceItem(dataSet: DicomDataSet(elements: [
                DicomDataElement(tag: 0x0008_0100, vr: .SH, value: .strings([value])),
                DicomDataElement(tag: 0x0008_0102, vr: .SH, value: .strings(["DCM"])),
                DicomDataElement(tag: 0x0008_0104, vr: .LO, value: .strings([meaning]))
            ]))
        })))
        let temporal = profile.options.contains(.retainLongitudinalFullDates) ? "UNMODIFIED" : (profile.options.contains(.retainLongitudinalModifiedDates) ? "MODIFIED" : "REMOVED")
        dataSet.set(DicomDataElement(tag: 0x0028_0303, vr: .CS, value: .strings([temporal])))
    }

    // MARK: - Values

    static func dummyValue(for vr: DicomVR) -> DicomDataValue {
        switch vr {
        case .PN: return .strings(["ANONYMOUS"])
        case .DA: return .strings(["19000101"])
        case .TM: return .strings(["000000"])
        case .DT: return .strings(["19000101000000"])
        case .AS: return .strings(["000Y"])
        case .UI: return .strings([DicomDataSetWriter.makeUID()])
        case .IS, .DS: return .strings(["0"])
        case .CS: return .strings(["UNKNOWN"])
        case .US, .UL, .UV, .AT: return .unsignedIntegers([0])
        case .SS, .SL, .SV: return .signedIntegers([0])
        case .FL, .FD: return .floats([0])
        case .OB, .OW, .OD, .OF, .OL, .OV, .UN: return .bytes(Data([0, 0]))
        case .SQ: return .empty
        default: return .strings(["REMOVED"])
        }
    }

    /// Shifts a DA/DT value by whole days at its own precision (YYYY, YYYYMM, YYYYMMDD); TM is unchanged and
    /// the DT time zone offset is preserved, so intervals inside the cohort keep their meaning.
    static func shift(_ value: String, vr: DicomVR, days: Int) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return value }
        switch vr {
        case .DA: return shiftDate(trimmed, days: days)
        case .DT:
            guard DicomTemporalValueValidator.valid(trimmed, vr: .DT, query: false) else { return nil }
            var body = trimmed
            var zone = ""
            if body.count >= 5, let sign = body.dropFirst(body.count - 5).first, sign == "+" || sign == "-" {
                zone = String(body.suffix(5)); body = String(body.dropLast(5))
            }
            let datePart = String(body.prefix(8)), rest = String(body.dropFirst(min(8, body.count)))
            guard let shifted = shiftDate(datePart, days: days) else { return nil }
            return shifted + rest + zone
        default: return trimmed
        }
    }

    private static func shiftDate(_ text: String, days: Int) -> String? {
        let digits = text
        guard [4, 6, 8].contains(digits.count),
              DicomTemporalValueValidator.valid(digits, vr: .DT, query: false),
              let year = Int(digits.prefix(4)) else { return nil }
        let month = digits.count >= 6 ? Int(digits.dropFirst(4).prefix(2)) ?? 1 : 1
        let day = digits.count == 8 ? Int(digits.suffix(2)) ?? 1 : 1
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              let shifted = calendar.date(byAdding: .day, value: days, to: date) else { return nil }
        let components = calendar.dateComponents([.era, .year, .month, .day], from: shifted)
        guard components.era == 1, let shiftedYear = components.year, (1...9999).contains(shiftedYear) else { return nil }
        switch digits.count {
        case 4: return String(format: "%04d", components.year ?? year)
        case 6: return String(format: "%04d%02d", components.year ?? year, components.month ?? month)
        default: return String(format: "%04d%02d%02d", components.year ?? year, components.month ?? month, components.day ?? day)
        }
    }

    static func component(_ tag: Int) -> String {
        String(format: "(%04X,%04X)", tag >> 16 & 0xFFFF, tag & 0xFFFF)
    }
}
