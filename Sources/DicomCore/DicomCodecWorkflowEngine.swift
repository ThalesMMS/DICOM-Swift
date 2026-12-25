//
//  DicomCodecWorkflowEngine.swift
//  DicomCore
//
//  Shared in-memory codec workflow surface for apps, dicomtool, tests, and automation.
//
//  Thales Matheus Mendonça Santos — July 2026
//

import Foundation

/// Shared in-memory codec, validation, comparison, and transcoding engine.
public struct DicomCodecWorkflowEngine: Sendable {
    /// Creates a stateless codec workflow engine.
    public init() {}

    /// Reports every registered codec backend and its live process capability.
    public func capabilities(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> DicomCodecStructuredReport {
        capabilities(for: DicomCompressedFrameDescriptor(
            transferSyntaxUID: DicomTransferSyntax.explicitVRLittleEndian.rawValue,
            rows: 2, columns: 2, bitsAllocated: 8, bitsStored: 8, highBit: 7, pixelRepresentation: 0,
            samplesPerPixel: 1, photometricInterpretation: "MONOCHROME2", planarConfiguration: nil
        ), environment: environment)
    }

    /// Qualifies all registered destinations against the source object's actual pixel metadata.
    public func capabilities(
        for data: Data,
        intent: DicomEncodingIntent = .reversible,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> DicomCodecStructuredReport {
        let decoder = try makeDecoder(data)
        guard let syntax = DicomTransferSyntax(uid: decoder.transferSyntaxUID) else {
            throw DicomCodecWorkflowError.invalidDICOM(reason: "The source transfer syntax is unrecognized.")
        }
        return capabilities(for: DicomTranscoder.compressedFrameDescriptor(decoder: decoder, syntax: syntax),
                            intent: intent, environment: environment)
    }

    /// Reports the same operation decisions used by preflight for a caller-specified pixel profile.
    public func capabilities(
        for descriptor: DicomCompressedFrameDescriptor,
        intent: DicomEncodingIntent = .reversible,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> DicomCodecStructuredReport {
        DicomCodecStructuredReport(
            operation: .capabilities,
            success: true,
            backends: DicomCodecCapabilities.backendStatuses(environment: environment).map {
                backend($0, role: .available, selected: false)
            },
            decisions: DicomCodecCapabilities.operationMatrix(for: descriptor, intent: intent, environment: environment)
        )
    }

    /// Inspects pixel attributes, encapsulation, and eligible backends without decoding frames.
    public func inspect(
        _ data: Data,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> DicomCodecStructuredReport {
        let decoder = try makeDecoder(data)
        return report(
            operation: .inspect,
            decoder: decoder,
            environment: environment,
            validateEncapsulation: false
        )
    }

    /// Validates pixel attributes, encapsulation, offset tables, and declared frame mapping.
    public func validate(
        _ data: Data,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> DicomCodecStructuredReport {
        let decoder = try makeDecoder(data)
        return report(
            operation: .validate,
            decoder: decoder,
            environment: environment,
            validateEncapsulation: true,
            conformance: try validateInstance(data)
        )
    }

    /// Composes original Part 10 structure, metadata, available modules and actual frame evidence.
    public func validateInstance(_ data: Data, targets: [String: DicomDataSet] = [:],
                                 imageConditions: DicomCompositeImageModules.Conditions = .init(),
                                 limits: DicomInstanceValidator.Limits = .init()) throws -> DicomValidationReport {
        try DicomInstanceValidator.validate(data, targets: targets, imageConditions: imageConditions, limits: limits)
    }

    /// Decodes selected or all frames into a contiguous in-memory pixel artifact.
    public func decode(
        _ data: Data,
        frameIndexes: [Int]? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async throws -> DicomCodecArtifactResult {
        let decoder = try makeDecoder(data)
        let reader = DicomDecodedFrameReader(decoder: decoder)
        let indexes = frameIndexes ?? Array(0..<reader.frameCount)
        guard !indexes.isEmpty else {
            throw DicomCodecWorkflowError.invalidDICOM(reason: "The object has no addressable pixel frames.")
        }

        var decodedData = Data()
        var frameReports: [DicomCodecStructuredReport.Frame] = []
        var backendReports: [DicomCodecStructuredReport.Backend] = []
        for index in indexes {
            guard index >= 0, index < reader.frameCount else {
                throw DicomCodecWorkflowError.invalidFrameIndex(index: index, frameCount: reader.frameCount)
            }
            let execution: DicomDecodedFrameExecution
            do {
                execution = try await reader.frameExecution(at: index, environment: environment)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw mapReadError(error, frameIndex: index, sourceUID: decoder.transferSyntaxUID)
            }
            let bytes = pixelData(execution.frame.pixels)
            decodedData.append(bytes)
            frameReports.append(frame(execution.frame, bytes: bytes))
            appendBackend(execution, to: &backendReports)
        }

        let artifact = DicomCodecStructuredReport.Artifact(
            mediaType: "application/vnd.dicom.decoded-pixels",
            byteCount: decodedData.count,
            contentHash: stableHash(decodedData),
            transferSyntaxUID: nil,
            validationPassed: true,
            comparisonMode: nil,
            comparisonPassed: nil
        )
        let report = DicomCodecStructuredReport(
            operation: .decode,
            success: true,
            sourceObject: object(decoder),
            backends: backendReports,
            frames: frameReports,
            encapsulation: encapsulation(decoder, validatesDeclaredCount: true).value,
            artifact: artifact
        )
        return DicomCodecArtifactResult(data: decodedData, report: report)
    }

    /// Compares candidate and oracle decoded pixels for a JPEG-LS, JPEG 2000, or HTJ2K frame.
    public func compare(
        _ data: Data,
        frameIndex: Int = 0,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async throws -> DicomCodecStructuredReport {
        let decoder = try makeDecoder(data)
        guard let syntax = DicomTransferSyntax(uid: decoder.transferSyntaxUID),
              let family = DicomCodecFamily.family(for: syntax),
              family == .jpeg2000 || family == .htj2k || family == .jpegLS else {
            throw DicomCodecWorkflowError.unsupported(
                sourceUID: decoder.transferSyntaxUID,
                targetUID: nil,
                reasons: ["Candidate/oracle comparison is available for JPEG 2000, HTJ2K, and JPEG-LS frames."]
            )
        }

        var candidateEnvironment = environment
        var oracleEnvironment = environment
        if family == .jpegLS {
            candidateEnvironment[DicomJLSwiftRolloutMode.environmentKey] =
                DicomJLSwiftRolloutMode.forcedForTests.rawValue
            oracleEnvironment[DicomJLSwiftRolloutMode.environmentKey] = DicomJLSwiftRolloutMode.disabled.rawValue
        } else {
            candidateEnvironment[DicomJ2KSwiftRolloutMode.environmentKey] =
                DicomJ2KSwiftRolloutMode.forcedForTests.rawValue
            oracleEnvironment[DicomJ2KSwiftRolloutMode.environmentKey] = DicomJ2KSwiftRolloutMode.disabled.rawValue
        }

        let reader = DicomDecodedFrameReader(decoder: decoder)
        guard frameIndex >= 0, frameIndex < reader.frameCount else {
            throw DicomCodecWorkflowError.invalidFrameIndex(index: frameIndex, frameCount: reader.frameCount)
        }
        let candidate: DicomDecodedFrameExecution
        let oracle: DicomDecodedFrameExecution
        do {
            candidate = try await reader.frameExecution(at: frameIndex, environment: candidateEnvironment)
            oracle = try await reader.frameExecution(at: frameIndex, environment: oracleEnvironment)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw mapReadError(error, frameIndex: frameIndex, sourceUID: decoder.transferSyntaxUID)
        }
        let candidateData = pixelData(candidate.frame.pixels)
        let oracleData = pixelData(oracle.frame.pixels)
        let matches = candidate.frame.metadata.width == oracle.frame.metadata.width
            && candidate.frame.metadata.height == oracle.frame.metadata.height
            && candidateData == oracleData
        let artifact = DicomCodecStructuredReport.Artifact(
            mediaType: "application/vnd.dicom.decoded-pixels",
            byteCount: candidateData.count,
            contentHash: stableHash(candidateData),
            transferSyntaxUID: nil,
            validationPassed: true,
            comparisonMode: "exact-decoded-pixels",
            comparisonPassed: matches
        )
        return DicomCodecStructuredReport(
            operation: .compare,
            success: matches,
            sourceObject: object(decoder),
            backends: [
                backend(candidate, role: .candidate),
                backend(oracle, role: .oracle)
            ],
            frames: [frame(candidate.frame, bytes: candidateData)],
            encapsulation: encapsulation(decoder, validatesDeclaredCount: true).value,
            artifact: artifact,
            diagnostics: matches ? [] : [
                .init(
                    severity: .error,
                    code: "codec.shadow.mismatch",
                    message: "Candidate and oracle decoded pixels differ."
                )
            ]
        )
    }

    /// Transcodes a complete Part 10 object and validates the generated in-memory artifact.
    public func transcode(
        _ data: Data,
        to destination: DicomTransferSyntax,
        intent: DicomEncodingIntent = .reversible,
        jpeg2000Options: DicomJPEG2000EncodingOptions? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        verifyDecodedPixels: Bool = true
    ) async throws -> DicomCodecArtifactResult {
        try await transcode(data, to: destination, intent: intent, jpeg2000Options: jpeg2000Options, environment: environment, verifyDecodedPixels: verifyDecodedPixels,
                            destinationURL: nil, progress: nil)
    }

    /// One warning naming the text elements written as read because the
    /// source's declared Specific Character Set cannot carry them (issue
    /// #3255), or because the number is not a valid DS (issue #4417). It names tags and VRs only, never values.
    static func verbatimTextDiagnostics(_ dataSet: DicomDataSet) -> [DicomCodecStructuredReport.Diagnostic] {
        let elements = DicomDataSetWriter.verbatimTextElements(in: dataSet)
        guard !elements.isEmpty else { return [] }
        let tags = elements.map { String(format: "(%04X,%04X) %@", $0.tag >> 16, $0.tag & 0xFFFF, $0.vr.code) }
        return [DicomCodecStructuredReport.Diagnostic(
            severity: .warning,
            code: "codec.transcode.verbatimText",
            message: "Kept byte for byte, as their values cannot be encoded in the declared Specific Character Set or as a DS: "
                + tags.joined(separator: ", ") + "."
        )]
    }

    /// One warning when the compressed image of an Icon Image Sequence (0088,0200) could not be decoded for the
    /// destination and the sequence, which is optional, was left out (issue #4367).
    static func removedIconDiagnostics(source: DicomDataSet, output: DicomDataSet) -> [DicomCodecStructuredReport.Diagnostic] {
        func icons(in dataSet: DicomDataSet) -> Int {
            dataSet.elements.reduce(0) { count, element in
                element.sequenceItems.reduce(count + (element.tag == DicomTag.iconImageSequence.rawValue ? 1 : 0)) { $0 + icons(in: $1.dataSet) }
            }
        }
        guard icons(in: output) < icons(in: source) else { return [] }
        return [DicomCodecStructuredReport.Diagnostic(
            severity: .warning,
            code: "codec.transcode.iconImageRemoved",
            message: "The Icon Image Sequence (0088,0200) was left out: its compressed image could not be decoded for the destination."
        )]
    }

    /// The executable plan for a transcode, without decoding a frame (dry run for callers and the CLI).
    public func plan(
        _ data: Data,
        to destination: DicomTransferSyntax,
        intent: DicomEncodingIntent = .reversible,
        jpeg2000Options: DicomJPEG2000EncodingOptions? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> DicomTranscodeExecutionPlan {
        _ = try makeDecoder(data)
        do {
            return try DicomTranscoder().plan(data, to: destination, intent: intent, jpeg2000Options: jpeg2000Options, environment: environment)
        } catch let error as DicomTranscoder.TranscodeError {
            throw mapTranscodeError(error)
        } catch let error as DicomTranscoder.ExecutionError {
            throw DicomCodecWorkflowError.unsupported(sourceUID: "", targetUID: destination.rawValue, reasons: [error.description])
        }
    }

    /// Plans and executes with a bounded working set; with `destinationURL` the artifact is streamed to a staged
    /// file and published only after validation, otherwise it is returned in memory. Progress is per frame.
    public func transcode(
        _ data: Data,
        to destination: DicomTransferSyntax,
        intent: DicomEncodingIntent = .reversible,
        jpeg2000Options: DicomJPEG2000EncodingOptions? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        verifyDecodedPixels: Bool = true,
        destinationURL: URL?,
        progress: (@Sendable (DicomTranscodeProgress) -> Void)?
    ) async throws -> DicomCodecArtifactResult {
        let decoder = try makeDecoder(data)
        let source = DicomTransferSyntax(uid: decoder.transferSyntaxUID) ?? .explicitVRLittleEndian
        let plan = DicomTranscoder.executionPlan(from: source, to: destination, intent: intent, jpeg2000Options: jpeg2000Options)
        let output: Data
        let staged = destinationURL.map { $0.deletingLastPathComponent().appendingPathComponent(".\($0.lastPathComponent).unverified-\(UUID().uuidString)") }
        do {
            let executionPlan = try DicomTranscoder().plan(decoder: decoder, inputBytes: data.count, to: destination, intent: intent, environment: environment, jpeg2000Options: jpeg2000Options)
            let execution = try await DicomTranscoder().execute(executionPlan, source: data, destinationURL: staged, environment: environment, progress: progress)
            if let staged {
                output = try Data(contentsOf: staged, options: .mappedIfSafe)
            } else {
                output = execution.data ?? Data()
            }
        } catch is CancellationError {
            if let staged { try? FileManager.default.removeItem(at: staged) }
            throw CancellationError()
        } catch let error as DicomJPEG2000EncodingError {
            if let staged { try? FileManager.default.removeItem(at: staged) }
            throw error
        } catch let error as DicomTranscoder.TranscodeError {
            if let staged { try? FileManager.default.removeItem(at: staged) }
            throw mapTranscodeError(error)
        } catch let error as DicomTranscoder.ExecutionError {
            if let staged { try? FileManager.default.removeItem(at: staged) }
            throw DicomCodecWorkflowError.artifactValidation(reason: error.description)
        } catch {
            if let staged { try? FileManager.default.removeItem(at: staged) }
            throw DicomCodecWorkflowError.artifactValidation(reason: error.localizedDescription)
        }
        defer { if let staged { try? FileManager.default.removeItem(at: staged) } }

        let outputDecoder = try makeDecoder(output)
        guard outputDecoder.transferSyntaxUID == destination.rawValue else {
            throw DicomCodecWorkflowError.artifactValidation(
                reason: "The output declares transfer syntax \(outputDecoder.transferSyntaxUID), "
                    + "expected \(destination.rawValue)."
            )
        }
        let outputEncapsulation = encapsulation(outputDecoder, validatesDeclaredCount: true)
        let outputPixelDiagnostics = pixelDiagnostics(outputDecoder)
        guard outputEncapsulation.valid,
              !outputPixelDiagnostics.contains(where: { $0.severity == .error }) else {
            throw DicomCodecWorkflowError.artifactValidation(
                reason: (outputEncapsulation.diagnostics + outputPixelDiagnostics)
                    .map(\.message)
                    .joined(separator: " ")
            )
        }

        var comparisonMode: String?
        var comparisonPassed: Bool?
        if verifyDecodedPixels {
            comparisonMode = intent.isLossy ? "decoded-shape" : "exact-decoded-pixels"
            if intent.isLossy {
                comparisonPassed = try await everyFrame(of: decoder, and: outputDecoder, environment: environment) {
                    $0.metadata.width == $1.metadata.width && $0.metadata.height == $1.metadata.height
                        && $0.metadata.samplesPerPixel == $1.metadata.samplesPerPixel
                }
            } else {
                comparisonPassed = try await decodesToTheSameSamples(data, output, environment: environment)
            }
            guard comparisonPassed == true else {
                throw DicomCodecWorkflowError.artifactValidation(
                    reason: "Decoded source/output comparison failed in \(comparisonMode ?? "unspecified") mode."
                )
            }
        }

        var backends: [DicomCodecStructuredReport.Backend] = []
        if let encoder = DicomCodecCapabilities.backendStatuses(environment: environment).first(where: {
            $0.isAvailable && $0.encodeTransferSyntaxUIDs.contains(destination.rawValue)
        }) {
            backends.append(backend(encoder, role: .encoder, selected: true))
        }
        let artifact = DicomCodecStructuredReport.Artifact(
            mediaType: "application/dicom",
            byteCount: output.count,
            contentHash: stableHash(output),
            transferSyntaxUID: destination.rawValue,
            validationPassed: true,
            comparisonMode: comparisonMode,
            comparisonPassed: comparisonPassed
        )
        let diagnostics = plan.diagnostics.map {
            DicomCodecStructuredReport.Diagnostic(
                severity: diagnosticSeverity($0.severity),
                code: "codec.transcode.plan",
                message: $0.message
            )
        } + Self.verbatimTextDiagnostics(decoder.dataSet)
            + Self.removedIconDiagnostics(source: decoder.dataSet, output: outputDecoder.dataSet)
        let report = DicomCodecStructuredReport(
            operation: .transcode,
            success: true,
            sourceObject: object(decoder),
            targetTransferSyntaxUID: destination.rawValue,
            transcodeRoute: routeName(plan.route),
            backends: backends,
            encapsulation: outputEncapsulation.value,
            artifact: artifact,
            diagnostics: diagnostics,
            conformance: try validateInstance(output)
        )
        if let staged, let destinationURL {
            do {
                if FileManager.default.fileExists(atPath: destinationURL.path) {
                    _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: staged)
                } else {
                    try FileManager.default.moveItem(at: staged, to: destinationURL)
                }
            } catch {
                throw DicomCodecWorkflowError.artifactValidation(reason: "validated artifact could not be published: \(error.localizedDescription)")
            }
        }
        return DicomCodecArtifactResult(data: output, report: report)
    }

    private func makeDecoder(_ data: Data) throws -> DCMDecoder {
        guard !data.isEmpty else {
            throw DicomCodecWorkflowError.invalidDICOM(reason: "The input is empty.")
        }
        let decoder: DCMDecoder
        do {
            decoder = try DCMDecoder(data: data)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DicomCodecWorkflowError.invalidDICOM(reason: error.localizedDescription)
        }
        guard decoder.fileReadSucceeded else {
            throw DicomCodecWorkflowError.invalidDICOM(reason: "The Part 10 file or dataset could not be parsed.")
        }
        return decoder
    }

    private func report(
        operation: DicomCodecStructuredReport.Operation,
        decoder: DCMDecoder,
        environment: [String: String],
        validateEncapsulation: Bool,
        conformance: DicomValidationReport? = nil
    ) -> DicomCodecStructuredReport {
        let validation = encapsulation(decoder, validatesDeclaredCount: validateEncapsulation)
        let diagnostics = pixelDiagnostics(decoder) + validation.diagnostics
        let valid = validation.valid && !diagnostics.contains { $0.severity == .error }
        let statuses = DicomCodecCapabilities.backendStatuses(environment: environment).filter {
            $0.decodeTransferSyntaxUIDs.contains(decoder.transferSyntaxUID)
        }
        return DicomCodecStructuredReport(
            operation: operation,
            success: valid,
            sourceObject: object(decoder),
            backends: statuses.map { backend($0, role: .available, selected: false) },
            encapsulation: validation.value,
            diagnostics: diagnostics,
            decisions: [DicomCodecCapabilities.resolve(
                .init(operation: .decode, descriptor: DicomTranscoder.compressedFrameDescriptor(
                    decoder: decoder, syntax: DicomTransferSyntax(uid: decoder.transferSyntaxUID) ?? .explicitVRLittleEndian
                )), environment: environment
            )],
            conformance: conformance
        )
    }

    private func pixelDiagnostics(_ decoder: DCMDecoder) -> [DicomCodecStructuredReport.Diagnostic] {
        var diagnostics: [DicomCodecStructuredReport.Diagnostic] = []
        func append(_ condition: Bool, code: String, message: String) {
            if condition {
                diagnostics.append(.init(severity: .error, code: code, message: message))
            }
        }
        let bitsAllocated = decoder.bitDepth
        let bitsStored = decoder.intValue(for: Int(DicomTag.bitsStored.rawValue)) ?? bitsAllocated
        append(decoder.width <= 0, code: "codec.pixel.columns", message: "Columns must be greater than zero.")
        append(decoder.height <= 0, code: "codec.pixel.rows", message: "Rows must be greater than zero.")
        append(bitsAllocated <= 0, code: "codec.pixel.bits-allocated", message: "Bits Allocated must be positive.")
        append(
            bitsStored <= 0 || bitsStored > bitsAllocated,
            code: "codec.pixel.bits-stored",
            message: "Bits Stored must be positive and no greater than Bits Allocated."
        )
        append(
            decoder.pixelRepresentationTagValue != 0 && decoder.pixelRepresentationTagValue != 1,
            code: "codec.pixel.representation",
            message: "Pixel Representation must be zero or one."
        )
        append(
            decoder.samplesPerPixel <= 0,
            code: "codec.pixel.samples",
            message: "Samples Per Pixel must be greater than zero."
        )
        append(
            decoder.photometricInterpretation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            code: "codec.pixel.photometric",
            message: "Photometric Interpretation is required."
        )
        append(
            DicomDecodedFrameReader(decoder: decoder).frameCount <= 0,
            code: "codec.pixel.frames",
            message: "The object has no addressable pixel frames."
        )
        return diagnostics
    }

    private func object(_ decoder: DCMDecoder) -> DicomCodecStructuredReport.Object {
        let syntax = DicomTransferSyntax(uid: decoder.transferSyntaxUID) ?? .explicitVRLittleEndian
        let bitsAllocated = decoder.bitDepth
        let bitsStored = decoder.intValue(for: Int(DicomTag.bitsStored.rawValue)) ?? bitsAllocated
        let frameCount = DicomDecodedFrameReader(decoder: decoder).frameCount
        return DicomCodecStructuredReport.Object(
            transferSyntaxUID: decoder.transferSyntaxUID,
            rows: decoder.height,
            columns: decoder.width,
            bitsAllocated: bitsAllocated,
            bitsStored: bitsStored,
            pixelRepresentation: decoder.pixelRepresentationTagValue,
            samplesPerPixel: decoder.samplesPerPixel,
            photometricInterpretation: decoder.photometricInterpretation,
            frameCount: frameCount,
            compressed: syntax.registryEntry.isCompressed,
            encapsulated: syntax.registryEntry.isEncapsulated
        )
    }

    private func encapsulation(
        _ decoder: DCMDecoder,
        validatesDeclaredCount: Bool
    ) -> (
        value: DicomCodecStructuredReport.Encapsulation?,
        valid: Bool,
        diagnostics: [DicomCodecStructuredReport.Diagnostic]
    ) {
        guard decoder.compressedImage else { return (nil, true, []) }
        if DicomJ2KPart2Profile.isPart2(decoder.transferSyntaxUID) {
            // PS3.5 8.2.4: the fragments are component collections and the frames their components (#2331).
            guard let descriptor = decoder.encapsulatedPixelDataDescriptor, !descriptor.fragments.isEmpty else {
                let diagnostic = DicomCodecStructuredReport.Diagnostic(
                    severity: .error, code: "codec.encapsulation.parser", message: "The Part 2 object carries no component collection.")
                return (nil, false, [diagnostic])
            }
            let bytes = decoder.dicomDataSnapshot()
            let declared = max(1, decoder.nImages)
            do {
                let fragments = try descriptor.fragments.map { fragment -> Data in
                    guard fragment.valueRange.lowerBound >= 0, fragment.valueRange.upperBound <= bytes.count else {
                        throw DicomJ2KPart2LayoutError.invalidCollection(fragmentIndex: 0, reason: "fragment outside Pixel Data")
                    }
                    return bytes.subdata(in: fragment.valueRange)
                }
                let layout = try DicomJ2KPart2ObjectLayout.read(fragments: fragments, declaredFrames: declared)
                return (
                    DicomCodecStructuredReport.Encapsulation(
                        valid: true, declaredFrameCount: declared, mappedFrameCount: layout.frameCount,
                        fragmentCount: descriptor.fragments.count, basicOffsetCount: descriptor.basicOffsetTable.offsets.count,
                        extendedOffsetCount: descriptor.extendedOffsetTable?.offsets.count ?? 0),
                    true, []
                )
            } catch {
                let diagnostic = DicomCodecStructuredReport.Diagnostic(
                    severity: .error, code: "codec.encapsulation.parser", message: (error as? LocalizedError)?.errorDescription ?? "\(error)")
                return (nil, false, [diagnostic])
            }
        }
        do {
            let reader = try decoder.makeEncapsulatedPixelFrameReader()
            if validatesDeclaredCount {
                try reader.validateDeclaredFrameCount()
            }
            let parserDiagnostics = reader.diagnostics.map {
                DicomCodecStructuredReport.Diagnostic(
                    severity: $0.severity == .error ? .error : .warning,
                    code: "codec.encapsulation.parser",
                    message: $0.message
                )
            }
            let valid = !parserDiagnostics.contains { $0.severity == .error }
            return (
                DicomCodecStructuredReport.Encapsulation(
                    valid: valid,
                    declaredFrameCount: reader.declaredNumberOfFrames,
                    mappedFrameCount: reader.frameCount,
                    fragmentCount: reader.descriptor.fragments.count,
                    basicOffsetCount: reader.descriptor.basicOffsetTable.offsets.count,
                    extendedOffsetCount: reader.descriptor.extendedOffsetTable?.offsets.count ?? 0
                ),
                valid,
                parserDiagnostics
            )
        } catch {
            let diagnostic = DicomCodecStructuredReport.Diagnostic(
                severity: .error,
                code: "codec.encapsulation.invalid",
                message: error.localizedDescription
            )
            return (
                DicomCodecStructuredReport.Encapsulation(
                    valid: false,
                    declaredFrameCount: max(1, decoder.nImages),
                    mappedFrameCount: 0,
                    fragmentCount: 0,
                    basicOffsetCount: 0,
                    extendedOffsetCount: 0
                ),
                false,
                [diagnostic]
            )
        }
    }

    private func backend(
        _ status: DicomCodecBackendStatus,
        role: DicomCodecStructuredReport.Backend.Role,
        selected: Bool
    ) -> DicomCodecStructuredReport.Backend {
        DicomCodecStructuredReport.Backend(
            identifier: status.identifier,
            role: role,
            version: status.version,
            source: status.source.rawValue,
            available: status.isAvailable,
            selected: selected,
            rolloutMode: nil,
            reason: status.isAvailable ? nil : "Backend is unavailable in this process.",
            decodeTransferSyntaxUIDs: status.decodeTransferSyntaxUIDs,
            encodeTransferSyntaxUIDs: status.encodeTransferSyntaxUIDs
        )
    }

    private func backend(
        _ execution: DicomDecodedFrameExecution,
        role: DicomCodecStructuredReport.Backend.Role = .production
    ) -> DicomCodecStructuredReport.Backend {
        DicomCodecStructuredReport.Backend(
            identifier: execution.backendIdentifier,
            role: role,
            version: execution.backendVersion,
            source: execution.backendSource.rawValue,
            available: execution.backendSource != .unavailable,
            selected: true,
            rolloutMode: execution.rolloutMode,
            reason: execution.fallbackReason,
            decodeTransferSyntaxUIDs: [execution.frame.metadata.transferSyntaxUID],
            encodeTransferSyntaxUIDs: []
        )
    }

    private func appendBackend(
        _ execution: DicomDecodedFrameExecution,
        to reports: inout [DicomCodecStructuredReport.Backend]
    ) {
        if !reports.contains(where: { $0.identifier == execution.backendIdentifier && $0.role == .production }) {
            reports.append(backend(execution))
        }
        if let shadow = execution.shadowBackendIdentifier,
           !reports.contains(where: { $0.identifier == shadow && $0.role == .shadow }) {
            reports.append(DicomCodecStructuredReport.Backend(
                identifier: shadow,
                role: .shadow,
                version: nil,
                source: DicomCodecBackendSource.packageLinked.rawValue,
                available: true,
                selected: false,
                rolloutMode: execution.rolloutMode,
                reason: nil,
                decodeTransferSyntaxUIDs: [execution.frame.metadata.transferSyntaxUID],
                encodeTransferSyntaxUIDs: []
            ))
        }
    }

    private func frame(
        _ frame: DicomDecodedFrame,
        bytes: Data
    ) -> DicomCodecStructuredReport.Frame {
        DicomCodecStructuredReport.Frame(
            index: frame.index,
            width: frame.metadata.width,
            height: frame.metadata.height,
            bitsPerSample: frame.metadata.bitsStored,
            componentCount: frame.metadata.samplesPerPixel,
            pixelByteCount: bytes.count,
            pixelHash: stableHash(bytes)
        )
    }

    /// Compares the stored samples of every frame: bits outside Bits Stored are not pixel content (PS3.5 8.1.1) and the
    /// encoders drop them (issue #2851), so a lossless transcode is compared on the samples themselves. Colour samples
    /// come with the Photometric Interpretation that describes them: the same bytes under another one are another image
    /// (issue #3846).
    func decodesToTheSameSamples(_ source: Data, _ output: Data, environment: [String: String]) async throws -> Bool {
        let sourceDecoder = try makeDecoder(source), outputDecoder = try makeDecoder(output)
        guard try sourceDecoder.decodedColourPhotometricInterpretation() == outputDecoder.decodedColourPhotometricInterpretation() else {
            return false
        }
        return try await everyFrame(of: sourceDecoder, and: outputDecoder, environment: environment) {
            $0.storedSampleData() == $1.storedSampleData()
        }
    }

    /// Whether both objects have the same number of frames and `matches` holds for each pair. One frame of each side is
    /// decoded at a time, and the first pair that differs ends the comparison (issue #4342).
    private func everyFrame(
        of source: DCMDecoder, and output: DCMDecoder, environment: [String: String],
        matches: (DicomDecodedFrame, DicomDecodedFrame) -> Bool
    ) async throws -> Bool {
        let sourceReader = DicomDecodedFrameReader(decoder: source), outputReader = DicomDecodedFrameReader(decoder: output)
        let frameCount = sourceReader.frameCount
        guard frameCount == outputReader.frameCount else { return false }
        for index in 0 ..< frameCount {
            try Task.checkCancellation()
            let sourceFrame: DicomDecodedFrame, outputFrame: DicomDecodedFrame
            do {
                sourceFrame = try await sourceReader.frameExecution(at: index, environment: environment).frame
                outputFrame = try await outputReader.frameExecution(at: index, environment: environment).frame
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw mapReadError(error, frameIndex: index, sourceUID: source.transferSyntaxUID)
            }
            guard matches(sourceFrame, outputFrame) else { return false }
        }
        return true
    }

    private func pixelData(_ pixels: DicomDecodedFramePixelBuffer) -> Data {
        switch pixels {
        case .gray8(let values), .rgb8(let values):
            return Data(values)
        case .gray16(let values), .rgb16(interleaved: let values):
            var data = Data(capacity: values.count * MemoryLayout<UInt16>.size)
            for value in values {
                var littleEndian = value.littleEndian
                withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
            }
            return data
        }
    }

    private func stableHash(_ data: Data) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        return String(format: "fnv1a64:%016llx", hash)
    }

    private func mapReadError(
        _ error: Error,
        frameIndex: Int,
        sourceUID: String
    ) -> DicomCodecWorkflowError {
        guard let readError = error as? DicomDecodedFrameReader.ReadError else {
            return .corruptFrame(index: frameIndex, reason: error.localizedDescription)
        }
        switch readError {
        case .noPixelData:
            return .invalidDICOM(reason: readError.localizedDescription)
        case .frameIndexOutOfRange(let index, let count):
            return .invalidFrameIndex(index: index, frameCount: count)
        case .unsupportedTransferSyntax(_, let diagnostics):
            return .unsupported(sourceUID: sourceUID, targetUID: nil, reasons: diagnostics)
        case .unusableEncapsulation(let diagnostics):
            return .corruptFrame(index: frameIndex, reason: diagnostics.joined(separator: " "))
        case .decodeFailed(_, let reason):
            return .corruptFrame(index: frameIndex, reason: reason)
        }
    }

    private func mapTranscodeError(_ error: DicomTranscoder.TranscodeError) -> DicomCodecWorkflowError {
        switch error {
        case .routeUnsupported(let source, let destination, let diagnostics):
            return .unsupported(sourceUID: source, targetUID: destination, reasons: diagnostics)
        case .decodeFailed(let source, let reason):
            return .unsupported(sourceUID: source, targetUID: nil, reasons: [reason])
        case .unsupportedPixelShape(let reason):
            return .unsupported(sourceUID: "unknown", targetUID: nil, reasons: [reason])
        case .unreadableOverlay:
            return .unsupported(sourceUID: "unknown", targetUID: nil, reasons: [error.localizedDescription])
        case .encodeFailed(_, let frameIndex, let reason):
            return .corruptFrame(index: frameIndex, reason: reason)
        }
    }

    private func routeName(_ route: DicomTranscodeRoute) -> String {
        switch route {
        case .passThrough: return "pass-through"
        case .rewriteNative: return "rewrite-native"
        case .reference: return "reference"
        case .decompress: return "decompress"
        case .compress: return "compress"
        case .recompress: return "recompress"
        }
    }

    private func diagnosticSeverity(
        _ severity: DicomTranscodeDiagnosticSeverity
    ) -> DicomCodecStructuredReport.Diagnostic.Severity {
        switch severity {
        case .info: return .info
        case .warning: return .warning
        case .error: return .error
        }
    }
}
