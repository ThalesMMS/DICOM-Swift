//
//  CDAStructuredReportTransformer.swift
//  HL7v3CDA
//
//  A Basic Diagnostic Imaging Report (PS3.16 TID 2000) as an HL7 CDA Release 2 document and back,
//  following the mapping of PS3.20: the report title and the section headings keep their codes,
//  the sections carry the narrative and the coded and numeric observations, and a DICOM Object
//  Catalog section (121181, DCM) lists the evidence. The PS3.20 and C-CDA template identifiers
//  are not written, so the result is not claimed to conform to those templates.
//
//  The mapping is ported from DcmSwift (OPALE-dev/DcmSwift,
//  Sources/DcmSwift/Semantic/DICOMReportCDA.swift, commit c2c9517), MIT License,
//  Copyright (c) 2019-2026 OPALE, https://www.opale.fr. It is rewritten over this package's SR
//  content tree and lossless CDA model, and reports what each direction maps, changes and loses.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomCore
import Foundation

/// Converts between a TID 2000 report SR and a CDA document with a structured body, without an intermediate
/// clinical model. Each direction returns a `CDATransformReport`; with `CDATransformOptions.strict` a loss throws.
public enum CDAStructuredReportTransformer {
    /// The patient of the CDA document. The SR content tree does not carry it: the caller reads it from the
    /// Patient module of the SR instance.
    public struct Patient: Equatable, Sendable {
        public var id: String
        /// Issuer of Patient ID as an OID, the root of the CDA identifier. A CDA identifier cannot carry an extension
        /// without a root: with any other value, or none, the identifier is written with a null flavor (the value as
        /// its assigning authority name) and the Patient ID is reported as lost.
        public var issuer: String?
        /// DICOM Person Name, Family^Given.
        public var name: String
        /// DA, YYYYMMDD.
        public var birthDate: String?
        /// M, F or O.
        public var sex: String?

        public init(id: String, issuer: String? = nil, name: String, birthDate: String? = nil, sex: String? = nil) {
            self.id = id
            self.issuer = issuer
            self.name = name
            self.birthDate = birthDate
            self.sex = sex
        }
    }

    /// What the CDA header needs beyond the SR content tree.
    public struct Header: Equatable, Sendable {
        /// Document id, a UID.
        public var documentID: String
        /// DT, YYYYMMDDHHMMSS.
        public var effectiveTime: String
        public var patient: Patient
        /// Name of the custodian organization.
        public var custodian: String
        public var studyInstanceUID: String?
        public var accessionNumber: String?
        /// Set and version of a document that replaces an earlier one.
        public var setID: String?
        public var version: Int?

        public init(documentID: String, effectiveTime: String, patient: Patient, custodian: String,
                    studyInstanceUID: String? = nil, accessionNumber: String? = nil, setID: String? = nil, version: Int? = nil) {
            self.documentID = documentID
            self.effectiveTime = effectiveTime
            self.patient = patient
            self.custodian = custodian
            self.studyInstanceUID = studyInstanceUID
            self.accessionNumber = accessionNumber
            self.setID = setID
            self.version = version
        }
    }

    public static let templateIdentifier = "2000"

    // MARK: SR to CDA

    /// The CDA document of a TID 2000 report. The root must be a titled CONTAINER; its CONTAINS containers become
    /// sections, its language modifier the document language, its person observers the authors, and the evidence
    /// of the SR document the DICOM Object Catalog.
    public static func document(from report: DicomSRDocument, header: Header,
                                options: CDATransformOptions = .init()) throws -> CDATransformResult {
        guard report.root.valueType == "CONTAINER", let title = report.root.conceptName else { throw CDATransformError.invalidDocument }
        var log = CDATransformReport()
        var root = XMLNode("ClinicalDocument")
        root.namespaces[""] = CDANamespace.hl7
        root.namespaces["xsi"] = CDANamespace.xsi
        var children: [XMLNode] = [
            XMLNode("typeId", attributes: ["root": "2.16.840.1.113883.1.3", "extension": "POCD_HD000040"]),
            XMLNode("id", attributes: ["root": header.documentID]),
            code("code", title, path: "root", log: &log),
            XMLNode("title", text: title.codeMeaning ?? title.codeValue),
            XMLNode("effectiveTime", attributes: ["value": header.effectiveTime]),
            XMLNode("confidentialityCode", attributes: ["code": "N", "codeSystem": "2.16.840.1.113883.5.25"])
        ]
        log.add(.mapped("root/conceptName", "ClinicalDocument/code"))

        var authors: [XMLNode] = [], sections: [XMLNode] = []
        for (index, item) in report.root.children.enumerated() {
            let path = "content[\(index + 1)]"
            switch (item.relationshipType, item.valueType) {
            case ("HAS CONCEPT MOD", "CODE") where item.conceptName.map { same($0, Codes.language) } == true:
                guard let language = item.codeValue else { log.add(.lost(path, reason: "languageWithoutValue")); continue }
                children.append(XMLNode("languageCode", attributes: ["code": language.codeValue]))
                log.add(.mapped(path, "ClinicalDocument/languageCode"))
            case ("HAS OBS CONTEXT", "PNAME") where item.conceptName.map { same($0, Codes.personObserverName) } == true:
                guard let name = item.personNameValue else { log.add(.lost(path, reason: "observerWithoutName")); continue }
                authors.append(XMLNode("author", children: [
                    XMLNode("time", attributes: ["value": header.effectiveTime]),
                    XMLNode("assignedAuthor", children: [
                        XMLNode("id", attributes: ["nullFlavor": "UNK"]),
                        XMLNode("assignedPerson", children: [personName(name.alphabetic)])
                    ])
                ]))
                log.add(.mapped(path, "ClinicalDocument/author"))
            case ("HAS OBS CONTEXT", "CODE") where item.conceptName.map { same($0, Codes.observerType) } == true:
                // Person or device: the author element says it.
                continue
            case ("CONTAINS", "CONTAINER"):
                sections.append(section(item, number: sections.count + 1, path: path, log: &log))
            default:
                log.add(.lost(path, reason: "notInReportShape:\(item.relationshipType ?? "-") \(item.valueType)"))
            }
        }
        if let setID = header.setID { children.append(XMLNode("setId", attributes: ["root": setID])) }
        if let version = header.version { children.append(XMLNode("versionNumber", attributes: ["value": String(version)])) }
        children.append(recordTarget(header.patient))
        if !isOID(header.patient.issuer ?? "") { log.add(.lost("header/patient/id", reason: "issuerIsNotAnOID")) }
        if authors.isEmpty {
            // CDA requires an author; without a person observer the custodian's system stands for it.
            authors.append(XMLNode("author", children: [
                XMLNode("time", attributes: ["value": header.effectiveTime]),
                XMLNode("assignedAuthor", children: [
                    XMLNode("id", attributes: ["nullFlavor": "UNK"]),
                    XMLNode("assignedAuthoringDevice", children: [XMLNode("softwareName", text: header.custodian)])
                ])
            ]))
            log.add(.absent("ClinicalDocument/author", reason: "noPersonObserver"))
        }
        children += authors
        children.append(XMLNode("custodian", children: [XMLNode("assignedCustodian", children: [
            XMLNode("representedCustodianOrganization", children: [
                XMLNode("id", attributes: ["nullFlavor": "UNK"]), XMLNode("name", text: header.custodian)
            ])
        ])]))
        if let accession = header.accessionNumber, !accession.isEmpty {
            children.append(XMLNode("inFulfillmentOf", children: [XMLNode("order", children: [
                XMLNode("id", attributes: ["root": header.studyInstanceUID ?? header.documentID, "extension": accession])
            ])]))
        }
        if let study = header.studyInstanceUID {
            children.append(XMLNode("documentationOf", children: [
                XMLNode("serviceEvent", attributes: ["classCode": "ACT"], children: [XMLNode("id", attributes: ["root": study])])
            ]))
        }
        if let catalog = objectCatalog(report.evidenceReferences, log: &log) { sections.insert(catalog, at: 0) }
        children.append(XMLNode("component", children: [
            XMLNode("structuredBody", children: sections.map { XMLNode("component", children: [$0]) })
        ]))
        root.children = children
        if options.strict, log.hasLoss { throw CDATransformError.lossNotAllowed(log) }
        return CDATransformResult(document: ClinicalDocument(node: root), report: log)
    }

    private static func section(_ container: DicomSRContentItem, number: Int, path: String, log: inout CDATransformReport) -> XMLNode {
        var paragraphs: [XMLNode] = [], entries: [XMLNode] = []
        func paragraph(_ text: String, linked: Bool) -> String {
            let identifier = "sr-\(number)-\(paragraphs.count + 1)"
            var node = XMLNode("paragraph", attributes: linked ? ["ID": identifier] : [:])
            // A line break inside a paragraph is a <br/>.
            for (index, line) in text.components(separatedBy: "\n").enumerated() {
                if index > 0 { node.content.append(.element(XMLNode("br"))) }
                node.content.append(.text(line))
            }
            paragraphs.append(node)
            return identifier
        }
        func observation(_ concept: DicomCodedConcept, value: XMLNode, reference: String, path: String) -> XMLNode {
            XMLNode("entry", children: [XMLNode("observation", attributes: ["classCode": "OBS", "moodCode": "EVN"], children: [
                code("code", concept, path: path, log: &log),
                XMLNode("text", children: [XMLNode("reference", attributes: ["value": "#" + reference])]),
                value
            ])])
        }
        let heading = container.conceptName
        for (index, item) in container.children.enumerated() {
            let itemPath = "\(path)/content[\(index + 1)]"
            let label = item.conceptName.map { $0.codeMeaning ?? $0.codeValue } ?? ""
            guard item.relationshipType == "CONTAINS" else {
                log.add(.lost(itemPath, reason: "notInReportShape:\(item.relationshipType ?? "-") \(item.valueType)"))
                continue
            }
            switch item.valueType {
            case "TEXT":
                for text in (item.textValue ?? "").components(separatedBy: "\n\n")
                    where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    _ = paragraph(text, linked: false)
                }
                // A paragraph does not carry the concept of its TEXT item: the way back names it after the heading.
                if let heading, let concept = item.conceptName, !same(concept, element(for: heading)) {
                    log.add(.changed(itemPath, "section/text/paragraph", transformation: "conceptNameNotCarried"))
                } else {
                    log.add(.mapped(itemPath, "section/text/paragraph"))
                }
            case "CODE":
                guard let concept = item.conceptName, let value = item.codeValue else {
                    log.add(.lost(itemPath, reason: "codeWithoutConceptOrValue")); continue
                }
                let identifier = paragraph("\(label): \(value.codeMeaning ?? value.codeValue)", linked: true)
                var typed = code("value", value, path: itemPath, log: &log)
                typed.attributes[XMLName("type", namespaceURI: CDANamespace.xsi, prefix: "xsi")] = "CD"
                entries.append(observation(concept, value: typed, reference: identifier, path: itemPath))
                log.add(.mapped(itemPath, "section/entry/observation"))
            case "NUM":
                guard let concept = item.conceptName, let number = item.numericValue else {
                    log.add(.lost(itemPath, reason: "numberWithoutConceptOrValue")); continue
                }
                let unit = item.measurementUnits?.codeValue ?? "1"
                let identifier = paragraph("\(label): \(lexical(number)) \(unit)", linked: true)
                var typed = XMLNode("value", attributes: ["value": lexical(number), "unit": unit])
                typed.attributes[XMLName("type", namespaceURI: CDANamespace.xsi, prefix: "xsi")] = "PQ"
                entries.append(observation(concept, value: typed, reference: identifier, path: itemPath))
                if let units = item.measurementUnits, units.codingSchemeDesignator != "UCUM" {
                    log.add(.changed(itemPath, "section/entry/observation/value/@unit", transformation: "unitNotUCUM:\(units.codingSchemeDesignator)"))
                } else {
                    log.add(.mapped(itemPath, "section/entry/observation"))
                }
            case "PNAME", "DATE", "TIME", "DATETIME":
                let value = item.personNameValue?.alphabetic.replacingOccurrences(of: "^", with: " ")
                    ?? item.dateValue?.rawValue ?? item.timeValue?.rawValue ?? item.dateTimeValue?.rawValue ?? ""
                _ = paragraph("\(label): \(value)", linked: false)
                log.add(.changed(itemPath, "section/text/paragraph", transformation: "valueWrittenAsNarrative"))
            default:
                log.add(.lost(itemPath, reason: "valueTypeNotMapped:\(item.valueType)"))
                continue
            }
            if !item.children.isEmpty { log.add(.lost(itemPath + "/content", reason: "descendantsNotMapped")) }
        }
        var children: [XMLNode] = []
        if let heading {
            children.append(code("code", heading, path: path, log: &log))
            children.append(XMLNode("title", text: heading.codeMeaning ?? heading.codeValue))
        } else {
            log.add(.absent("section/code", reason: "containerWithoutConceptName"))
        }
        children.append(XMLNode("text", children: paragraphs))
        return XMLNode("section", children: children + entries)
    }

    /// The evidence of the SR document as the DICOM Object Catalog: study, series and instance acts.
    private static func objectCatalog(_ references: [DicomKeyObjectReference], log: inout CDATransformReport) -> XMLNode? {
        var studies: [(uid: String, series: [(uid: String, instances: [DicomKeyObjectReference])])] = []
        for (index, reference) in references.enumerated() {
            guard let study = reference.studyInstanceUID, let series = reference.seriesInstanceUID,
                  reference.referencedSOPClassUID != nil, reference.referencedSOPInstanceUID != nil else {
                log.add(.lost("evidence[\(index + 1)]", reason: "referenceWithoutStudySeriesClassOrInstance"))
                continue
            }
            let studyIndex = studies.firstIndex { $0.uid == study } ?? { studies.append((study, [])); return studies.count - 1 }()
            let seriesIndex = studies[studyIndex].series.firstIndex { $0.uid == series }
                ?? { studies[studyIndex].series.append((series, [])); return studies[studyIndex].series.count - 1 }()
            studies[studyIndex].series[seriesIndex].instances.append(reference)
            if !reference.referencedFrameNumbers.isEmpty {
                log.add(.changed("evidence[\(index + 1)]", "DICOM Object Catalog", transformation: "frameNumbersNotCarried"))
            } else {
                log.add(.mapped("evidence[\(index + 1)]", "DICOM Object Catalog"))
            }
        }
        guard !studies.isEmpty else { return nil }
        func act(_ uid: String, _ concept: DicomCodedConcept, _ parts: [XMLNode]) -> XMLNode {
            XMLNode("act", attributes: ["classCode": "ACT", "moodCode": "EVN"], children: [
                XMLNode("id", attributes: ["root": uid]), plainCode("code", concept)
            ] + parts.map { XMLNode("entryRelationship", attributes: ["typeCode": "COMP"], children: [$0]) })
        }
        let entries = studies.map { study in
            XMLNode("entry", children: [act(study.uid, Codes.study, study.series.map { series in
                act(series.uid, Codes.series, series.instances.map { instance in
                    XMLNode("observation", attributes: ["classCode": "DGIMG", "moodCode": "EVN"], children: [
                        XMLNode("id", attributes: ["root": instance.referencedSOPInstanceUID ?? ""]),
                        XMLNode("code", attributes: ["code": instance.referencedSOPClassUID ?? "", "codeSystem": sopClassCodeSystem,
                                                     "codeSystemName": "DCMUID"])
                    ])
                })
            })])
        }
        return XMLNode("section", children: [
            plainCode("code", Codes.objectCatalog), XMLNode("title", text: "DICOM Object Catalog"), XMLNode("text")
        ] + entries)
    }

    private static func recordTarget(_ patient: Patient) -> XMLNode {
        let issuer = patient.issuer ?? ""
        var id = ["extension": patient.id]
        // An II is a root with an extension, or a null flavor without either: without an OID the Patient ID is not written.
        if isOID(issuer) { id["root"] = issuer } else { id = ["nullFlavor": "UNK"] }
        if !issuer.isEmpty, !isOID(issuer) { id["assigningAuthorityName"] = issuer }
        let gender = ["M", "F"].contains(patient.sex ?? "")
            ? XMLNode("administrativeGenderCode", attributes: ["code": patient.sex ?? "", "codeSystem": "2.16.840.1.113883.5.1"])
            : XMLNode("administrativeGenderCode", attributes: ["nullFlavor": "UNK"])
        let birth = (patient.birthDate ?? "").isEmpty ? XMLNode("birthTime", attributes: ["nullFlavor": "UNK"])
            : XMLNode("birthTime", attributes: ["value": patient.birthDate ?? ""])
        return XMLNode("recordTarget", children: [XMLNode("patientRole", children: [
            XMLNode("id", attributes: id), XMLNode("patient", children: [personName(patient.name), gender, birth])
        ])])
    }

    private static func personName(_ dicomName: String) -> XMLNode {
        let parts = dicomName.split(separator: "^", omittingEmptySubsequences: false).map(String.init)
        var name = XMLNode("name")
        if parts.count > 1, !parts[1].isEmpty { name.content.append(.element(XMLNode("given", text: parts[1]))) }
        name.content.append(.element(XMLNode("family", text: parts.first ?? "")))
        return name
    }

    // MARK: CDA to SR

    /// The TID 2000 report of a CDA document with a structured body: the document code is the title, each coded
    /// section a container, each paragraph a TEXT item named after its heading (CID 7001 to CID 7002), each
    /// observation entry with a CD or PQ value a CODE or NUM item, and the DICOM Object Catalog the evidence.
    /// The header (patient, custodian, order) belongs to the modules of the SR instance, which the caller writes.
    public static func structuredReport(from document: ClinicalDocument,
                                        options: CDATransformOptions = .init()) throws -> CDAStructuredReportResult {
        guard case .structured(let body) = document.body else { throw CDATransformError.invalidDocument }
        var log = CDATransformReport()
        var children: [DicomSRContentItem] = []
        if let language = document.languageCode?.code, !language.isEmpty {
            children.append(DicomSRContentItem(relationshipType: "HAS CONCEPT MOD", valueType: "CODE", conceptName: Codes.language,
                codeValue: DicomCodedConcept(codeValue: language, codingSchemeDesignator: "RFC5646", codeMeaning: language)))
            log.add(.mapped("ClinicalDocument/languageCode", "content/language"))
        }
        for author in document.node.elements("author") {
            guard let name = author.first("assignedAuthor")?.first("assignedPerson")?.first("name") else { continue }
            let family = name.first("family")?.textContent ?? "", given = name.first("given")?.textContent ?? ""
            guard let value = DicomPersonName(given.isEmpty ? family : "\(family)^\(given)") else { continue }
            children.append(DicomSRContentItem(relationshipType: "HAS OBS CONTEXT", valueType: "CODE", conceptName: Codes.observerType,
                                               codeValue: Codes.person))
            children.append(DicomSRContentItem(relationshipType: "HAS OBS CONTEXT", valueType: "PNAME",
                                               conceptName: Codes.personObserverName, personNameValue: value))
            log.add(.mapped("ClinicalDocument/author", "content/observer"))
        }
        var evidence: [DicomKeyObjectReference] = []
        var hasNumbers = false
        for (index, section) in body.sections.enumerated() {
            let path = "structuredBody/section[\(index + 1)]"
            guard let heading = section.code.flatMap(concept) else { log.add(.lost(path, reason: "sectionWithoutCode")); continue }
            if same(heading, Codes.objectCatalog) {
                evidence += catalogReferences(section)
                log.add(.mapped(path, "evidence"))
                continue
            }
            var items: [DicomSRContentItem] = []
            let linked = Set(section.entries.flatMap { $0.node.descendants().flatMap(CDALinks.references) })
            for (paragraph, node) in narrativeParagraphs(section.narrative).enumerated() {
                if let identifier = node.identifier, linked.contains(identifier) { continue }
                let text = node.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                items.append(DicomSRContentItem(relationshipType: "CONTAINS", valueType: "TEXT", conceptName: element(for: heading), textValue: text))
                log.add(.mapped("\(path)/text/paragraph[\(paragraph + 1)]", "content/TEXT"))
            }
            for (entry, node) in section.entries.enumerated() {
                let entryPath = "\(path)/entry[\(entry + 1)]"
                guard let observation = node.node.first("observation").map(Observation.init(node:)),
                      let name = observation.code.flatMap(concept), let value = observation.values.first else {
                    log.add(.lost(entryPath, reason: "notACodedObservation")); continue
                }
                switch value {
                case .cd(let coded):
                    guard let code = concept(coded) else { log.add(.lost(entryPath, reason: "valueWithoutCode")); continue }
                    items.append(DicomSRContentItem(relationshipType: "CONTAINS", valueType: "CODE", conceptName: name, codeValue: code))
                case .pq(let quantity):
                    guard let number = quantity.value.flatMap(Double.init) else { log.add(.lost(entryPath, reason: "invalidNumeric")); continue }
                    let unit = quantity.unit ?? "1"
                    items.append(DicomSRContentItem(relationshipType: "CONTAINS", valueType: "NUM", conceptName: name, numericValue: number,
                        measurementUnits: DicomCodedConcept(codeValue: unit, codingSchemeDesignator: "UCUM", codeMeaning: unit == "1" ? "no units" : unit)))
                    hasNumbers = true
                default:
                    log.add(.lost(entryPath, reason: "valueTypeNotMapped")); continue
                }
                log.add(.mapped(entryPath, "content/\(items.last?.valueType ?? "")"))
            }
            if !section.sections.isEmpty { log.add(.lost("\(path)/component", reason: "nestedSectionsNotMapped")) }
            guard !items.isEmpty else { log.add(.absent("content/\(heading.codeValue)", reason: "sectionWithoutContent")); continue }
            children.append(DicomSRContentItem(relationshipType: "CONTAINS", valueType: "CONTAINER", conceptName: heading,
                                               continuityOfContent: "SEPARATE", children: items))
        }
        let title: DicomCodedConcept
        if let code = document.code.flatMap(concept) {
            title = code
            log.add(.mapped("ClinicalDocument/code", "root/conceptName"))
        } else {
            title = Codes.diagnosticImagingReport
            log.add(.absent("root/conceptName", reason: "documentWithoutCode"))
        }
        if options.strict, log.hasLoss { throw CDATransformError.lossNotAllowed(log) }
        // Basic Text SR holds every content of TID 2000 but numbers (PS3.3 A.35.1.3.1.1).
        let sopClassUID = hasNumbers ? DicomSRDocument.enhancedSRStorageSOPClassUID : DicomSRDocument.basicTextSRStorageSOPClassUID
        let root = DicomSRContentItem(valueType: "CONTAINER", conceptName: title, continuityOfContent: "SEPARATE", children: children)
        return CDAStructuredReportResult(
            document: DicomSRDocument(sopClassUID: sopClassUID, modality: "SR", completionFlag: "COMPLETE", verificationFlag: "UNVERIFIED",
                                      templateIdentifier: templateIdentifier, root: root, evidenceReferences: evidence),
            report: log)
    }

    /// The paragraphs of a section narrative; text outside paragraphs is one more.
    private static func narrativeParagraphs(_ narrative: XMLNode?) -> [(identifier: String?, text: String)] {
        guard let narrative else { return [] }
        func text(_ node: XMLNode) -> String {
            node.content.map { content -> String in
                switch content {
                case .text(let value): return value
                case .element(let child): return child.name.localName == "br" ? "\n" : text(child)
                default: return ""
                }
            }.joined()
        }
        var result: [(String?, String)] = []
        var loose = ""
        for content in narrative.content {
            switch content {
            case .element(let child) where child.name.localName == "paragraph": result.append((child[attribute: "ID"], text(child)))
            case .element(let child): loose += child.name.localName == "br" ? "\n" : text(child)
            case .text(let value): loose += value
            default: break
            }
        }
        if !loose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append((nil, loose)) }
        return result
    }

    private static func catalogReferences(_ section: Section) -> [DicomKeyObjectReference] {
        section.entries.flatMap { entry -> [DicomKeyObjectReference] in
            guard let study = entry.node.first("act"), let studyUID = study.first("id")?[attribute: "root"] else { return [] }
            return study.elements("entryRelationship").compactMap { $0.first("act") }.flatMap { series -> [DicomKeyObjectReference] in
                guard let seriesUID = series.first("id")?[attribute: "root"] else { return [] }
                return series.elements("entryRelationship").compactMap { $0.first("observation") }.compactMap { instance in
                    guard let instanceUID = instance.first("id")?[attribute: "root"],
                          let classUID = instance.first("code")?[attribute: "code"] else { return nil }
                    return DicomKeyObjectReference(studyInstanceUID: studyUID, seriesInstanceUID: seriesUID,
                                                   referencedSOPClassUID: classUID, referencedSOPInstanceUID: instanceUID)
                }
            }
        }
    }

    // MARK: Codes

    enum Codes {
        static func dcm(_ value: String, _ meaning: String) -> DicomCodedConcept {
            DicomCodedConcept(codeValue: value, codingSchemeDesignator: "DCM", codeMeaning: meaning)
        }
        static let language = dcm("121049", "Language of Content Item and Descendants")
        static let observerType = dcm("121005", "Observer Type")
        static let person = dcm("121006", "Person")
        static let personObserverName = dcm("121008", "Person Observer Name")
        static let objectCatalog = dcm("121181", "DICOM Object Catalog")
        static let study = dcm("113014", "Study")
        static let series = dcm("113015", "Series")
        static let diagnosticImagingReport = DicomCodedConcept(codeValue: "18748-4", codingSchemeDesignator: "LN",
                                                               codeMeaning: "Diagnostic imaging study")
        /// Section headings (CID 7001) and the concept of their text items (CID 7002); a heading not listed names its own items.
        static let elements: [String: DicomCodedConcept] = [
            "121064": dcm("121065", "Procedure Description"), "121066": dcm("121065", "Procedure Description"),
            "121068": dcm("121069", "Previous Finding"), "121070": dcm("121071", "Finding"),
            "121072": dcm("121073", "Impression"), "121074": dcm("121075", "Recommendation"),
            "121076": dcm("121077", "Conclusion"), "121078": dcm("121079", "Addendum")
        ]
    }

    /// The concept of the text items under a section heading.
    static func element(for heading: DicomCodedConcept) -> DicomCodedConcept {
        heading.codingSchemeDesignator == "DCM" ? Codes.elements[heading.codeValue] ?? heading : heading
    }

    static let sopClassCodeSystem = "1.2.840.10008.2.6.1"
    /// Coding Scheme Designators (PS3.16 Section 8) and their HL7 OIDs.
    static let codeSystems: [String: String] = [
        "LN": "2.16.840.1.113883.6.1", "DCM": "1.2.840.10008.2.16.4", "SCT": "2.16.840.1.113883.6.96",
        "UCUM": "2.16.840.1.113883.6.8", "RADLEX": "2.16.840.1.113883.6.256"
    ]

    private static func same(_ first: DicomCodedConcept, _ second: DicomCodedConcept) -> Bool {
        first.codeValue == second.codeValue && first.codingSchemeDesignator == second.codingSchemeDesignator
    }

    private static func isOID(_ text: String) -> Bool {
        text.range(of: #"^[0-2](\.(0|[1-9][0-9]*))+$"#, options: .regularExpression) != nil
    }

    private static func plainCode(_ element: String, _ concept: DicomCodedConcept) -> XMLNode {
        var attributes = ["code": concept.codeValue, "codeSystemName": concept.codingSchemeDesignator]
        if let system = codeSystems[concept.codingSchemeDesignator] { attributes["codeSystem"] = system }
        if let meaning = concept.codeMeaning { attributes["displayName"] = meaning }
        return XMLNode(element, attributes: attributes)
    }

    /// A coded element; a designator without a known OID is kept as the code system name alone, and reported.
    private static func code(_ element: String, _ concept: DicomCodedConcept, path: String, log: inout CDATransformReport) -> XMLNode {
        var node = plainCode(element, concept)
        if node[attribute: "codeSystem"] == nil {
            if isOID(concept.codingSchemeDesignator) {
                node[attribute: "codeSystem"] = concept.codingSchemeDesignator
                node[attribute: "codeSystemName"] = nil
            } else {
                log.add(.changed(path, "\(element)/@codeSystem", transformation: "codeSystemOIDUnknown:\(concept.codingSchemeDesignator)"))
            }
        }
        return node
    }

    private static func concept<T: CodedDataType>(_ value: T) -> DicomCodedConcept? {
        guard let code = value.code, !code.isEmpty else { return nil }
        let system = value.codeSystem ?? ""
        let designator = codeSystems.first { $0.value == system }?.key ?? value.codeSystemName ?? system
        guard !designator.isEmpty else { return nil }
        return DicomCodedConcept(codeValue: code, codingSchemeDesignator: designator, codeMeaning: value.displayName ?? code)
    }

    /// A decimal string without an exponent or a trailing ".0".
    private static func lexical(_ number: Double) -> String {
        number == number.rounded() && abs(number) < 1e15 ? String(Int64(number)) : String(number)
    }
}
