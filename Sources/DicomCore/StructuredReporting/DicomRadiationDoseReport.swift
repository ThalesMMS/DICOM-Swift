//
//  DicomRadiationDoseReport.swift
//  DicomCore
//
//  Typed reading of X-Ray Radiation Dose SR: CT (PS3.16 TID 10011) and projection X-ray (TID 10001), with
//  the accumulated totals and the values of each irradiation event (issue #3406).
//
//  The reading of events and accumulated values is ported from DcmSwift's DICOMRadiationDoseReport.swift,
//  MIT License, Copyright (c) 2019-2026 OPALE, https://www.opale.fr.
//

import Foundation

/// An X-Ray Radiation Dose SR: CT (PS3.16 TID 10011) or projection X-ray (TID 10001). Every numeric value is
/// kept with its concept and units, so a consumer can show values this type gives no accessor for.
public struct DicomRadiationDoseReport: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case ct, projectionXRay
    }

    /// A numeric value with its concept name and units.
    public struct Value: Equatable, Sendable {
        public let concept: DicomCodedConcept
        public let value: Double
        public let units: DicomCodedConcept?

        public init(concept: DicomCodedConcept, value: Double, units: DicomCodedConcept?) {
            self.concept = concept
            self.value = value
            self.units = units
        }
    }

    /// One irradiation event: a CT acquisition (TID 10013) or an X-ray irradiation (TID 10003).
    public struct Event: Equatable, Sendable {
        /// The event container's concept, such as (113819, DCM, "CT Acquisition").
        public let concept: DicomCodedConcept?
        /// Irradiation Event UID (113769).
        public let uid: String?
        /// Acquisition Protocol (125203).
        public let protocolName: String?
        /// Target Region (123014).
        public let targetRegion: DicomCodedConcept?
        /// CT Acquisition Type (113820) or Irradiation Event Type (113721).
        public let type: DicomCodedConcept?
        /// DateTime Started (111526).
        public let startedAt: DicomDateTime?
        /// The numeric values of the event and of its containers, depth first.
        public let values: [Value]

        /// The first value whose concept is this DCM code.
        public func value(_ code: String) -> Value? { values.first { DicomRadiationDoseReport.isDCM($0.concept, code) } }

        /// Mean CTDIvol (113830), in mGy.
        public var meanCTDIvol: Value? { value("113830") }
        /// DLP (113838), in mGy.cm.
        public var doseLengthProduct: Value? { value("113838") }
        /// Dose Area Product (122130), in Gy.m2.
        public var doseAreaProduct: Value? { value("122130") }
        /// Dose (RP) (113738), in Gy.
        public var doseRP: Value? { value("113738") }
    }

    public let kind: Kind
    /// Root concept: (113701, DCM, "X-Ray Radiation Dose Report").
    public let title: DicomCodedConcept
    /// Procedure Reported (121058).
    public let procedure: DicomCodedConcept?
    /// Study Instance UID (110180) of the Scope of Accumulation (113705), when the scope is a study.
    public let studyInstanceUID: String?
    /// The numeric values outside the events, depth first: the accumulated dose data (TID 10002, 10012).
    public let accumulated: [Value]
    public let events: [Event]

    /// Reads a dose report: nil unless the root is the X-Ray Radiation Dose Report title or the document declares
    /// TID 10001 or 10011.
    public init?(document: DicomSRDocument) {
        let root = document.root
        func children(_ item: DicomSRContentItem, _ code: String) -> [DicomSRContentItem] {
            item.children.filter { Self.isDCM($0.conceptName, code) }
        }
        let template = document.templateIdentifier ?? root.contentTemplate?.templateIdentifier
        guard let title = root.conceptName else { return nil }
        let procedure = children(root, "121058").first?.codeValue
        switch template {
        case "10011": kind = .ct
        case "10001": kind = .projectionXRay
        default:
            guard Self.isDCM(title, "113701") else { return nil }
            let isCT = !children(root, "113811").isEmpty || ["77477000", "P5-08000"].contains(procedure?.codeValue ?? "")
            kind = isCT ? .ct : .projectionXRay
        }
        self.title = title
        self.procedure = procedure
        studyInstanceUID = children(root, "113705").first.flatMap { children($0, "110180").first?.uidValue }

        func isEvent(_ item: DicomSRContentItem) -> Bool {
            guard item.valueType == "CONTAINER" else { return false }
            return Self.isDCM(item.conceptName, "113819") || Self.isDCM(item.conceptName, "113706") || !children(item, "113769").isEmpty
        }
        func numeric(_ item: DicomSRContentItem) -> Value? {
            guard item.valueType == "NUM", let concept = item.conceptName, let value = item.numericValue else { return nil }
            return Value(concept: concept, value: value, units: item.measurementUnits)
        }
        var accumulated: [Value] = []
        var events: [Event] = []
        // (item, the index of the event it belongs to); a stack keeps deep reports off the call stack.
        var pending: [(DicomSRContentItem, Int?)] = root.children.reversed().map { ($0, nil) }
        var eventValues: [[Value]] = []
        var eventItems: [DicomSRContentItem] = []
        while let (item, owner) = pending.popLast() {
            var event = owner
            if event == nil, isEvent(item) {
                event = eventItems.count
                eventItems.append(item)
                eventValues.append([])
            }
            if let value = numeric(item) {
                if let event { eventValues[event].append(value) } else { accumulated.append(value) }
            }
            pending += item.children.reversed().map { ($0, event) }
        }
        for (item, values) in zip(eventItems, eventValues) {
            events.append(Event(
                concept: item.conceptName, uid: children(item, "113769").first?.uidValue,
                protocolName: children(item, "125203").first?.textValue, targetRegion: children(item, "123014").first?.codeValue,
                type: (children(item, "113820") + children(item, "113721")).first?.codeValue,
                startedAt: children(item, "111526").first?.dateTimeValue, values: values))
        }
        self.accumulated = accumulated
        self.events = events
    }

    static func isDCM(_ concept: DicomCodedConcept?, _ code: String) -> Bool {
        concept?.codeValue == code && concept?.codingSchemeDesignator == "DCM"
    }

    /// The first accumulated value whose concept is this DCM code.
    public func accumulated(_ code: String) -> Value? { accumulated.first { Self.isDCM($0.concept, code) } }

    /// The sum of the values of one concept; nil when there is none or their units differ.
    private static func sum(_ values: [Value]) -> Value? {
        guard let first = values.first, values.allSatisfy({ $0.units?.codeValue == first.units?.codeValue }) else { return nil }
        return Value(concept: first.concept, value: values.reduce(0) { $0 + $1.value }, units: first.units)
    }

    private func total(accumulated code: String, events eventCode: String) -> Value? {
        let totals = accumulated.filter { Self.isDCM($0.concept, code) }
        return totals.isEmpty ? Self.sum(events.compactMap { $0.value(eventCode) }) : Self.sum(totals)
    }

    /// Total DLP of a CT report, in mGy.cm: CT Dose Length Product Total (113813), else the sum of the events' DLP.
    public var doseLengthProductTotal: Value? { total(accumulated: "113813", events: "113838") }

    /// Total dose area product of a projection X-ray report, in Gy.m2: Dose Area Product Total (113722) summed over
    /// the planes, else the sum of the events' Dose Area Product.
    public var doseAreaProductTotal: Value? { total(accumulated: "113722", events: "122130") }

    /// Total dose at the reference point of a projection X-ray report, in Gy: Dose (RP) Total (113725) summed over
    /// the planes, else the sum of the events' Dose (RP).
    public var doseRPTotal: Value? { total(accumulated: "113725", events: "113738") }
}

public extension DCMDecoder {
    /// The X-Ray Radiation Dose SR this file holds, when it is one.
    var radiationDoseReport: DicomRadiationDoseReport? {
        structuredReport.flatMap(DicomRadiationDoseReport.init(document:))
    }
}
