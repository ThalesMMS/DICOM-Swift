//
//  DicomLifecyclePublisher.swift
//  DicomCore
//
//  Publishes DICOM lifecycle events to the configured event consumers.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation

public struct DicomLifecyclePublication: Sendable {
    /// One plan per routed subject, in the order the host supplied them; empty without an evaluator.
    public let plans: [DicomRoutingPlan]
    /// The plan of the first subject, the only one unless the host supplies `subjectsProvider`.
    public var plan: DicomRoutingPlan? { plans.first }
    public let outcome: DicomLifecycleRecordOutcome
    public let dryRun: Bool
}

public actor DicomLifecyclePublisher {
    public enum PublicationError: Error { case missingSubject, invalidDestination, missingObjects }
    private let sink: any DicomLifecycleEventSink
    private let evaluator: DicomRoutingEvaluator?
    private let destinations: [String: DicomRoutingDestination]
    private let subjectsProvider: @Sendable (DicomLifecycleEvent) -> [DicomRoutingSubject]
    private let objectURLs: @Sendable (DicomLifecycleEvent, DicomRoutingSubject) -> [URL]
    private let idempotency: @Sendable (DicomLifecycleEvent, String) -> String
    private let authorizer: (any DicomAuthorizing)?
    private let principal: DicomPrincipal?
    private let audit: DicomAuditRecorder?
    private let dryRun: Bool

    /// `subjectsProvider` replaces `subjectProvider` for an event whose objects do not share their routing
    /// attributes: rules are evaluated per subject, and a destination receives one obligation with the
    /// `objectURLs` of every subject routed to it.
    public init(sink: any DicomLifecycleEventSink, evaluator: DicomRoutingEvaluator? = nil,
                destinations: [String: DicomRoutingDestination] = [:],
                subjectProvider: @escaping @Sendable (DicomLifecycleEvent) -> DicomRoutingSubject? = { _ in nil },
                idempotency: @escaping @Sendable (DicomLifecycleEvent, String) -> String = { "\($0.eventID)@\($1)" },
                dryRun: Bool = false,
                objectURLs: @escaping @Sendable (DicomLifecycleEvent, DicomRoutingSubject) -> [URL] = { _, _ in [] },
                authorizer: (any DicomAuthorizing)? = nil, principal: DicomPrincipal? = nil,
                audit: DicomAuditRecorder? = nil,
                subjectsProvider: (@Sendable (DicomLifecycleEvent) -> [DicomRoutingSubject])? = nil) {
        self.authorizer = authorizer; self.principal = principal; self.audit = audit
        self.sink = sink
        self.evaluator = evaluator
        self.destinations = destinations
        self.subjectsProvider = subjectsProvider ?? { event in subjectProvider(event).map { [$0] } ?? [] }
        self.idempotency = idempotency
        self.dryRun = dryRun
        self.objectURLs = objectURLs
    }

    public func publish(_ event: DicomLifecycleEvent) async throws -> DicomLifecyclePublication {
        var event = event
        var plans: [DicomRoutingPlan] = []
        var obligations: [DicomDeliveryItem] = []
        if let evaluator {
            let subjects = subjectsProvider(event)
            guard !subjects.isEmpty else { throw PublicationError.missingSubject }
            for subject in subjects {
                plans.append(try await evaluator.evaluate(subject, dryRun: dryRun, now: event.occurredAt,
                    authorizer: authorizer, principal: principal, audit: audit))
            }
            event.routingDecisions = plans.flatMap(\.decisions)
            let routes = try Self.routes(in: plans)
            for route in routes where !dryRun {
                let id = route.destinationID
                guard let destination = destinations[id], destination.id == id, destination.enabled else {
                    throw PublicationError.invalidDestination
                }
                let kind: DicomDeliveryDestinationKind
                let payload: DicomDeliveryItem.Payload
                let byteCount: Int64
                switch destination.kind {
                case .webhook:
                    kind = .webhook
                    let webhook = try event.webhookEvent(source: event.sourceKind)
                    payload = .event(webhook)
                    byteCount = Int64(try DicomWebhookCanonicalJSON.encode(webhook).count)
                case .dimseStore, .stowRS:
                    kind = destination.kind == .dimseStore ? .dimseStore : .stowRS
                    let urls = route.subjects.flatMap { objectURLs(event, $0) }
                    guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { throw PublicationError.missingObjects }
                    payload = .objects(urls)
                    byteCount = try urls.reduce(Int64(0)) { total, url in
                        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                            throw PublicationError.missingObjects
                        }
                        return total + Int64(size)
                    }
                }
                obligations.append(.init(eventID: event.eventID, destinationID: id, destinationKind: kind,
                    idempotencyKey: idempotency(event, id), priority: route.isStat ? .stat : .routine,
                    payload: payload, byteCount: byteCount, now: event.occurredAt,
                    resource: .init(kind: .study, id: route.subjects[0].studyInstanceUID)))
            }
        }
        let outcome = try await sink.record(event, obligations: obligations)
        return .init(plans: plans, outcome: outcome, dryRun: dryRun)
    }

    private struct Route {
        let destinationID: String
        var subjects: [DicomRoutingSubject]
        var isStat: Bool
    }

    /// The routed subjects of each destination, in the order the plans first reach it. The most urgent route
    /// sets the priority of the whole obligation.
    private static func routes(in plans: [DicomRoutingPlan]) throws -> [Route] {
        var routes: [Route] = []
        for plan in plans {
            for decision in plan.routed {
                guard let id = decision.destinationID else { throw PublicationError.invalidDestination }
                let isStat = (decision.priority ?? plan.subject.priority) == .stat
                if let index = routes.firstIndex(where: { $0.destinationID == id }) {
                    routes[index].subjects.append(plan.subject)
                    routes[index].isStat = routes[index].isStat || isStat
                } else {
                    routes.append(.init(destinationID: id, subjects: [plan.subject], isStat: isStat))
                }
            }
        }
        return routes
    }
}
