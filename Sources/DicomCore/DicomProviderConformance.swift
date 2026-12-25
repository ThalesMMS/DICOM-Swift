//
//  DicomProviderConformance.swift
//  DicomCore
//
//  A conformance kit for the back ends a host plugs into `DicomDIMSEServer`: checks that a
//  `DicomQueryProviding` answers C-FIND identifiers and a `DicomRetrieveProviding` answers C-MOVE and
//  C-GET identifiers as PS3.4 Annex C asks, over a catalog the host loads into its own store. The kit
//  talks to the provider, not to a server on the wire, and reports every check that fails.
//
//  The idea of a reusable kit a host runs against its own archive follows DcmSwift
//  (OPALE-dev/DcmSwift, Sources/DcmSwiftArchiveConformance), MIT License,
//  Copyright (c) 2019-2026 OPALE, https://www.opale.fr. The checks are written for this package's
//  provider protocols.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// Checks a host's query and retrieve providers against the instances the host says they hold.
///
/// The host stores `standardDataSets` (or its own instances) in the store its providers read, then calls
/// `queryFailures` and `retrieveFailures` with the same data sets. An empty result means every check passed;
/// `check` throws the failures instead. Expected answers are computed from the data sets by the kit itself,
/// without `DicomQueryMatcher`, so a provider built on the matcher is not compared with itself.
public enum DicomProviderConformance {
    /// One check that did not hold.
    public struct Failure: Equatable, Sendable, CustomStringConvertible {
        /// Stable name of the check, such as `find.studyRoot.study.singleUID`.
        public let check: String
        /// What was expected and what the provider gave. It holds identifiers of the catalog passed in.
        public let detail: String

        public init(check: String, detail: String) {
            self.check = check
            self.detail = detail
        }

        public var description: String { "\(check): \(detail)" }
    }

    /// The failures of a run, thrown by `check`.
    public struct Failures: Error, Equatable, Sendable, CustomStringConvertible {
        public let failures: [Failure]

        public var description: String { failures.map(\.description).joined(separator: "\n") }
    }

    /// Five synthetic Secondary Capture instances in two patients (one with an accented name), three studies and
    /// four series, with distinct Study Dates, Accession Numbers and Modalities, and a series of two instances.
    public static var standardDataSets: [DicomDataSet] {
        let rows: [(patient: String, name: String, study: Int, date: String, accession: String, series: Int,
                    modality: String, instance: Int)] = [
            ("KIT-PAT-1", "Kit^Alpha", 1, "20240105", "KIT-ACC-1", 1, "CT", 1),
            ("KIT-PAT-1", "Kit^Alpha", 1, "20240105", "KIT-ACC-1", 1, "CT", 2),
            ("KIT-PAT-1", "Kit^Alpha", 1, "20240105", "KIT-ACC-1", 2, "SR", 1),
            ("KIT-PAT-1", "Kit^Alpha", 2, "20240210", "KIT-ACC-2", 1, "MR", 1),
            ("KIT-PAT-2", "Conceição^João", 3, "20240315", "KIT-ACC-3", 1, "US", 1)
        ]
        return rows.map { row in
            let study = "2.25.34140600.\(row.study)", series = "\(study).\(row.series)"
            let strings: [(Int, DicomVR, String)] = [
                (0x00080005, .CS, "ISO_IR 192"), (0x00080016, .UI, "1.2.840.10008.5.1.4.1.1.7"),
                (0x00080018, .UI, "\(series).\(row.instance)"), (0x00080020, .DA, row.date),
                (0x00080050, .SH, row.accession), (0x00080060, .CS, row.modality), (0x00080064, .CS, "WSD"),
                (0x00100010, .PN, row.name), (0x00100020, .LO, row.patient), (0x0020000D, .UI, study),
                (0x0020000E, .UI, series), (0x00200013, .IS, String(row.instance))
            ]
            return DicomDataSet(elements: strings.map { .init(tag: $0.0, vr: $0.1, value: .strings([$0.2])) })
        }
    }

    /// Runs `queryFailures` and `retrieveFailures` for the providers given and throws `Failures` if any check fails.
    public static func check(query: (any DicomQueryProviding)? = nil, retrieve: (any DicomRetrieveProviding)? = nil,
                             holding dataSets: [DicomDataSet],
                             models: [DicomQueryInformationModel] = [.studyRoot, .patientRoot],
                             requiresResource: Bool = false) async throws {
        var failures: [Failure] = []
        if let query { failures += await queryFailures(of: query, holding: dataSets, models: models) }
        if let retrieve {
            failures += await retrieveFailures(of: retrieve, holding: dataSets, models: models,
                                               requiresResource: requiresResource)
        }
        if !failures.isEmpty { throw Failures(failures: failures) }
    }

    // MARK: - Query

    /// Checks a C-FIND provider that holds exactly `dataSets`, under each Query/Retrieve model given.
    ///
    /// Per model: at STUDY level, universal matching, Single Value matching on a UID and on Patient ID, List of UID
    /// matching, a UID nothing holds, wild card matching on Patient's Name, Range matching on Study Date and the
    /// return of requested keys; at SERIES level, the series of one study and Single Value matching on Modality; at
    /// IMAGE level, the instances of one series; under Patient Root, the PATIENT level. Every response must carry
    /// the requested Query/Retrieve Level and its unique key, must not repeat an entity and must be encodable in
    /// Implicit VR Little Endian, the encoding a C-FIND response can always use.
    ///
    /// Wild card matching on Patient's Name may be case-sensitive or not (PS3.4 C.2.2.2): either answer passes.
    /// A requested key listed in the provider's `unsupportedOptionalKeys` is not required in a response.
    public static func queryFailures(of provider: any DicomQueryProviding, holding dataSets: [DicomDataSet],
                                     models: [DicomQueryInformationModel] = [.studyRoot, .patientRoot]) async -> [Failure] {
        let catalog = dataSets.map(Entry.init)
        guard let first = catalog.first else { return [Failure(check: "catalog", detail: "no instance to check with")] }
        var run = QueryRun(provider: provider)
        for model in models where model != .modalityWorklist {
            let name = "find.\(model.rawValue)"
            let studies = Set(catalog.map(\.study))
            await run.expect("\(name).study.universal", model, .study, [(Tag.study, .UI, [""])], studies)
            await run.expect("\(name).study.singleUID", model, .study, [(Tag.study, .UI, [first.study])], [first.study])
            if let other = studies.subtracting([first.study]).sorted().first {
                await run.expect("\(name).study.uidList", model, .study, [(Tag.study, .UI, [first.study, other])],
                                 [first.study, other])
            }
            await run.expect("\(name).study.unknownUID", model, .study, [(Tag.study, .UI, [unknownUID])], [])
            await run.expect("\(name).study.patientID", model, .study,
                             [(Tag.study, .UI, [""]), (Tag.patientID, .LO, [first.patientID])],
                             Set(catalog.filter { $0.patientID == first.patientID }.map(\.study)))
            if first.patientName.count >= 2 {
                let prefix = String(first.patientName.prefix(2))
                let exact = Set(catalog.filter { $0.patientName.hasPrefix(prefix) }.map(\.study))
                let folded = Set(catalog.filter { $0.patientName.lowercased().hasPrefix(prefix.lowercased()) }.map(\.study))
                await run.expect("\(name).study.wildcard", model, .study,
                                 [(Tag.study, .UI, [""]), (Tag.patientName, .PN, [prefix + "*"])], exact, or: folded)
            }
            if !first.studyDate.isEmpty {
                // DA values of the same length order as text.
                let dated = catalog.filter { !$0.studyDate.isEmpty }
                let earliest = dated.map(\.studyDate).min() ?? first.studyDate
                await run.expect("\(name).study.dateRange", model, .study,
                                 [(Tag.study, .UI, [""]), (Tag.studyDate, .DA, ["\(earliest)-\(first.studyDate)"])],
                                 Set(dated.filter { $0.studyDate <= first.studyDate }.map(\.study)))
            }
            await run.returnKeys("\(name).study.returnKeys", model, first)

            let ofStudy = catalog.filter { $0.study == first.study }
            let parents: [Key] = model == .patientRoot
                ? [(Tag.patientID, .LO, [first.patientID]), (Tag.study, .UI, [first.study])]
                : [(Tag.study, .UI, [first.study])]
            await run.expect("\(name).series.ofStudy", model, .series, parents + [(Tag.series, .UI, [""])],
                             Set(ofStudy.map(\.series)))
            if !first.modality.isEmpty {
                await run.expect("\(name).series.modality", model, .series,
                                 parents + [(Tag.series, .UI, [""]), (Tag.modality, .CS, [first.modality])],
                                 Set(ofStudy.filter { $0.modality == first.modality }.map(\.series)))
            }
            await run.expect("\(name).image.ofSeries", model, .image,
                             parents + [(Tag.series, .UI, [first.series]), (Tag.instance, .UI, [""])],
                             Set(ofStudy.filter { $0.series == first.series }.map(\.instance)))
            if model == .patientRoot {
                await run.expect("\(name).patient.universal", model, .patient, [(Tag.patientID, .LO, [""])],
                                 Set(catalog.map(\.patientID)))
            }
        }
        return run.failures
    }

    // MARK: - Retrieve

    /// Checks a C-MOVE and C-GET provider that holds exactly `dataSets`, under each Query/Retrieve model given.
    ///
    /// Per model: the instances of one study, of one series, one instance, a List of UID of two instances and a
    /// UID nothing holds. Every instance returned must be one of the catalog with its SOP Class, must offer at
    /// least one Transfer Syntax and none twice, and its `byteSource` must give, for each Transfer Syntax offered,
    /// a data set in that encoding (no Part 10 preamble, no File Meta) with the same SOP Class and SOP Instance
    /// UIDs. With `requiresResource`, as a server composed with an authorizer needs, each instance must name its
    /// resource: kind `instance`, the SOP Instance UID as identifier and its study among the ancestors.
    public static func retrieveFailures(of provider: any DicomRetrieveProviding, holding dataSets: [DicomDataSet],
                                        models: [DicomQueryInformationModel] = [.studyRoot, .patientRoot],
                                        requiresResource: Bool = false) async -> [Failure] {
        let catalog = dataSets.map(Entry.init)
        guard let first = catalog.first else { return [Failure(check: "catalog", detail: "no instance to check with")] }
        var run = RetrieveRun(provider: provider, catalog: catalog, requiresResource: requiresResource)
        for model in models where model != .modalityWorklist {
            let name = "retrieve.\(model.rawValue)"
            let patient: [Key] = model == .patientRoot ? [(Tag.patientID, .LO, [first.patientID])] : []
            let ofStudy = catalog.filter { $0.study == first.study }
            let ofSeries = ofStudy.filter { $0.series == first.series }
            await run.expect("\(name).study", model, .study, patient + [(Tag.study, .UI, [first.study])],
                             Set(ofStudy.map(\.instance)))
            await run.expect("\(name).series", model, .series,
                             patient + [(Tag.study, .UI, [first.study]), (Tag.series, .UI, [first.series])],
                             Set(ofSeries.map(\.instance)))
            let image: [Key] = patient + [(Tag.study, .UI, [first.study]), (Tag.series, .UI, [first.series])]
            await run.expect("\(name).image", model, .image, image + [(Tag.instance, .UI, [first.instance])],
                             [first.instance])
            if ofSeries.count > 1 {
                let pair = [ofSeries[0].instance, ofSeries[1].instance]
                await run.expect("\(name).image.uidList", model, .image, image + [(Tag.instance, .UI, pair)], Set(pair))
            }
            await run.expect("\(name).study.unknownUID", model, .study, patient + [(Tag.study, .UI, [unknownUID])], [])
        }
        return run.failures
    }

    // MARK: - Internals

    typealias Key = (tag: Int, vr: DicomVR, values: [String])

    static let unknownUID = "2.25.34140699.404"

    enum Tag {
        static let level = 0x00080052, sopClass = 0x00080016, instance = 0x00080018, studyDate = 0x00080020
        static let accession = 0x00080050, modality = 0x00080060, patientName = 0x00100010, patientID = 0x00100020
        static let study = 0x0020000D, series = 0x0020000E
    }

    /// What the kit reads of an instance the host holds.
    struct Entry {
        let patientID, patientName, study, studyDate, accession, series, modality, sopClass, instance: String

        init(_ dataSet: DicomDataSet) {
            func value(_ tag: Int) -> String { trimmed(dataSet.string(for: tag)) }
            patientID = value(Tag.patientID)
            patientName = value(Tag.patientName)
            study = value(Tag.study)
            studyDate = value(Tag.studyDate)
            accession = value(Tag.accession)
            series = value(Tag.series)
            modality = value(Tag.modality)
            sopClass = value(Tag.sopClass)
            instance = value(Tag.instance)
        }
    }

    static func trimmed(_ value: String?) -> String {
        (value ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
    }

    static func identifier(_ level: DicomQueryLevel, _ keys: [Key]) -> DicomDataSet {
        var elements = [DicomDataElement(tag: Tag.level, vr: .CS, value: .strings([level.rawValue]))]
        elements += keys.map { DicomDataElement(tag: $0.tag, vr: $0.vr, value: .strings($0.values)) }
        return DicomDataSet(elements: elements).declaringCharacterSetForText()
    }

    static func uniqueKey(of level: DicomQueryLevel) -> Int {
        switch level {
        case .patient: return Tag.patientID
        case .study: return Tag.study
        case .series: return Tag.series
        case .image: return Tag.instance
        }
    }

    static func listed(_ values: Set<String>) -> String { "[" + values.sorted().joined(separator: ", ") + "]" }

    struct QueryRun {
        let provider: any DicomQueryProviding
        var failures: [Failure] = []

        /// The responses to one identifier, after the checks every response must pass.
        mutating func responses(_ check: String, _ model: DicomQueryInformationModel, _ level: DicomQueryLevel,
                                _ keys: [Key]) async -> [DicomDataSet]? {
            let request = DicomQueryRequest(model: model, level: level, identifier: identifier(level, keys),
                                            requestingAETitle: "CONFORMANCE")
            var responses: [DicomDataSet] = []
            do {
                for try await response in provider.matches(for: request) { responses.append(response) }
            } catch {
                failures.append(Failure(check: check, detail: "the provider failed: \(error)"))
                return nil
            }
            var seen: Set<String> = []
            for response in responses {
                let key = trimmed(response.string(for: uniqueKey(of: level)))
                if trimmed(response.string(for: Tag.level)) != level.rawValue {
                    failures.append(Failure(check: check, detail: "a response has Query/Retrieve Level "
                        + "'\(trimmed(response.string(for: Tag.level)))', not \(level.rawValue)"))
                }
                if key.isEmpty {
                    failures.append(Failure(check: check, detail: "a response has no unique key of the \(level.rawValue) level"))
                } else if !seen.insert(key).inserted {
                    failures.append(Failure(check: check, detail: "\(key) is returned more than once"))
                }
                do {
                    _ = try DicomDataSetWriter.dataSetData(from: response, transferSyntax: .implicitVRLittleEndian)
                } catch {
                    failures.append(Failure(check: check, detail: "the response of \(key) cannot be encoded: \(error)"))
                }
            }
            return responses
        }

        mutating func expect(_ check: String, _ model: DicomQueryInformationModel, _ level: DicomQueryLevel,
                             _ keys: [Key], _ expected: Set<String>, or alternative: Set<String>? = nil) async {
            guard let responses = await responses(check, model, level, keys) else { return }
            let found = Set(responses.map { trimmed($0.string(for: uniqueKey(of: level))) }.filter { !$0.isEmpty })
            guard found != expected, found != alternative else { return }
            failures.append(Failure(check: check, detail: "expected \(listed(expected)), got \(listed(found))"))
        }

        /// A key asked with an empty value comes back with the value of the entity, unless the provider says it
        /// does not support the key.
        mutating func returnKeys(_ check: String, _ model: DicomQueryInformationModel, _ entry: Entry) async {
            let asked: [(Int, DicomVR, String)] = [
                (Tag.patientName, .PN, entry.patientName), (Tag.patientID, .LO, entry.patientID),
                (Tag.studyDate, .DA, entry.studyDate), (Tag.accession, .SH, entry.accession)
            ]
            let keys: [Key] = [(Tag.study, .UI, [entry.study])] + asked.map { ($0.0, $0.1, [""]) }
            guard let response = await responses(check, model, .study, keys)?.first else {
                failures.append(Failure(check: check, detail: "no response for \(entry.study)"))
                return
            }
            for (tag, _, value) in asked where !provider.unsupportedOptionalKeys.contains(tag) {
                let name = String(format: "(%04X,%04X)", tag >> 16, tag & 0xFFFF)
                guard let element = response[tag] else {
                    failures.append(Failure(check: check, detail: "requested key \(name) is not in the response"))
                    continue
                }
                if trimmed(element.stringValue) != value {
                    failures.append(Failure(check: check, detail: "\(name) is '\(trimmed(element.stringValue))', not '\(value)'"))
                }
            }
        }
    }

    struct RetrieveRun {
        let provider: any DicomRetrieveProviding
        let catalog: [Entry]
        let requiresResource: Bool
        var failures: [Failure] = []
        /// Instances whose bytes were already read, so each is read once.
        var read: Set<String> = []

        mutating func expect(_ check: String, _ model: DicomQueryInformationModel, _ level: DicomQueryLevel,
                             _ keys: [Key], _ expected: Set<String>) async {
            let request = DicomRetrieveRequest(model: model, level: level, identifier: identifier(level, keys),
                                               requestingAETitle: "CONFORMANCE")
            var instances: [DicomRetrievableInstance] = []
            do {
                for try await instance in provider.instances(for: request) { instances.append(instance) }
            } catch {
                failures.append(Failure(check: check, detail: "the provider failed: \(error)"))
                return
            }
            let found = Set(instances.map(\.sopInstanceUID))
            if found.count != instances.count {
                failures.append(Failure(check: check, detail: "an instance is returned more than once"))
            }
            if found != expected {
                failures.append(Failure(check: check, detail: "expected \(listed(expected)), got \(listed(found))"))
            }
            for instance in instances { await inspect(instance, check) }
        }

        mutating func inspect(_ instance: DicomRetrievableInstance, _ check: String) async {
            let uid = instance.sopInstanceUID
            guard let entry = catalog.first(where: { $0.instance == uid }) else { return }
            if instance.sopClassUID != entry.sopClass {
                failures.append(Failure(check: check, detail: "\(uid) has SOP Class \(instance.sopClassUID), not \(entry.sopClass)"))
            }
            if requiresResource {
                let resource = instance.resource
                if resource?.kind != .instance || resource?.id != uid
                    || resource?.ancestry.contains(where: { $0.kind == .study && $0.id == entry.study }) != true {
                    failures.append(Failure(check: check, detail: "\(uid) does not name its instance resource under its study"))
                }
            }
            if instance.transferSyntaxes.isEmpty {
                failures.append(Failure(check: check, detail: "\(uid) offers no Transfer Syntax"))
            }
            if Set(instance.transferSyntaxes.map(\.rawValue)).count != instance.transferSyntaxes.count {
                failures.append(Failure(check: check, detail: "\(uid) offers a Transfer Syntax twice"))
            }
            guard read.insert(uid).inserted else { return }
            for syntax in instance.transferSyntaxes {
                do {
                    let bytes = Data(try await instance.byteSource(syntax))
                    if bytes.count >= 132, bytes[128..<132].elementsEqual("DICM".utf8) {
                        failures.append(Failure(check: check, detail: "\(uid) in \(syntax.rawValue) is a Part 10 file, not a data set"))
                        continue
                    }
                    let dataSet = try DicomDataSetParser.dataSet(from: bytes, transferSyntax: syntax)
                    if dataSet.elements.contains(where: { $0.group == 0x0002 }) {
                        failures.append(Failure(check: check, detail: "\(uid) in \(syntax.rawValue) carries File Meta elements"))
                    }
                    if trimmed(dataSet.string(for: Tag.instance)) != uid
                        || trimmed(dataSet.string(for: Tag.sopClass)) != instance.sopClassUID {
                        failures.append(Failure(check: check, detail: "the data set of \(uid) in \(syntax.rawValue) "
                            + "has another SOP Class or SOP Instance UID"))
                    }
                } catch {
                    failures.append(Failure(check: check, detail: "\(uid) in \(syntax.rawValue) cannot be read: \(error)"))
                }
            }
        }
    }
}
