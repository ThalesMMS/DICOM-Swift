//
//  CDAStructuredReportResult.swift
//  HL7v3CDA
//
//  The report SR read from a CDA document, with what the conversion mapped, changed and lost.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomCore
import Foundation

/// The result of `CDAStructuredReportTransformer.structuredReport(from:options:)`.
public struct CDAStructuredReportResult: Sendable {
    public let document: DicomSRDocument
    public let report: CDATransformReport

    public init(document: DicomSRDocument, report: CDATransformReport) {
        self.document = document
        self.report = report
    }
}
