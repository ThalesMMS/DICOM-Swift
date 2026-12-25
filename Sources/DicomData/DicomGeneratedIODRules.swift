//
//  DicomGeneratedIODRules.swift
//  DicomData
//
//  Applies the generated PS3.3 tables to a data set: the Types 1 and 2 of the mandatory modules of
//  the IOD of its SOP Class. Coverage for SOP Classes without hand-written module rules; it is
//  narrower than those rules and says so in the report.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// Applies the generated PS3.3 tables (`DicomIODTable`) to a data set.
///
/// Only what the tables state without a condition is evaluated: the Types 1 and 2 of the modules whose usage is M,
/// through the tables they include and into the items of the Sequences that are present. Modules with usage C or U,
/// conditional inclusions, Types 1C and 2C, Enumerated Values, Functional Group Macros and whatever an IOD section
/// specializes in prose are not evaluated, so the attributes layer stays incomplete.
public enum DicomGeneratedIODRules {
    /// The SOP Common Module has hand-written rules that every instance already goes through.
    private static let handWrittenSections: Set<String> = ["C.12.1"]

    /// The SOP Classes the generated table knows.
    public static var sopClassUIDs: Set<String> { Set(DicomIODTable.standard.sopClasses.keys) }

    /// Nil when the table has no IOD for the SOP Class.
    ///
    /// The report always carries one `generatedModuleRule` limitation at SOP Class UID whose detail names the
    /// edition, the IOD section and how many of its modules were evaluated. Every other diagnostic names the
    /// generated table its requirement was read from in `detail`.
    public static func validate(_ dataSet: DicomDataSet, sopClassUID: String, table: DicomIODTable = .standard,
                                limits: DicomAttributeValidator.Limits = .init()) -> DicomValidationReport? {
        guard let (section, iod) = table.iod(forSOPClassUID: sopClassUID) else { return nil }
        let source = "generated from PS3.3 \(table.edition)"
        var diagnostics: [DicomValidationReport.Diagnostic] = []
        var evaluations = 0, evaluated = 0, stopped = false
        for module in iod.modules where module.usage == .mandatory {
            if handWrittenSections.contains(module.section) { evaluated += 1; continue }
            guard !stopped, let identifier = module.table else { continue }
            let rules = table.rules(forTable: identifier)
            evaluated += 1
            guard !rules.isEmpty else { continue }
            let result = DicomAttributeValidator.evaluate(dataSet, rules: rules, limits: .init(
                maximumDepth: limits.maximumDepth,
                maximumRuleEvaluations: max(0, limits.maximumRuleEvaluations - evaluations),
                maximumDiagnostics: max(1, limits.maximumDiagnostics - 1 - diagnostics.count)))
            evaluations += result.evaluations
            diagnostics += result.report.diagnostics.map {
                .init(code: $0.code, severity: $0.severity, layer: $0.layer, path: $0.path, requirement: $0.requirement,
                      detail: "\(source), Table \(identifier) (\(module.name) Module)")
            }
            stopped = result.report.diagnostics.contains { $0.code == .evaluationLimitReached }
        }
        let mandatory = iod.modules.filter { $0.usage == .mandatory }.count
        let marker = DicomValidationReport.Diagnostic(
            code: .generatedModuleRule, severity: .limitation, layer: .attributes, path: [.tag(0x00080016)],
            detail: "\(source), \(section) \(iod.name): Types 1 and 2 of \(evaluated) of \(mandatory) mandatory modules"
                + " (\(iod.modules.count) modules in the IOD); conditions and usage C or U not evaluated")
        return .init(evaluatedLayers: [.attributes], diagnostics: [marker] + diagnostics)
    }
}
