//
//  DicomTransferSyntaxRegistry.swift
//  DicomData
//
//  Explicit package behavior for a compressed or referenced pixel transfer syntax.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import Foundation

public enum DicomTransferSyntaxCodec: String, Equatable, Sendable {
    case native
    case deflate
    case jpip
    case rle
    case jpegBaseline
    case jpegExtended
    /// Retired progressive DCT processes with Huffman coding (Spectral Selection and Full Progression).
    case jpegProgressive
    /// Retired DCT processes with arithmetic coding (Extended, Spectral Selection and Full Progression; SOF9, SOF10).
    case jpegArithmetic
    /// Retired lossless process with arithmetic coding (SOF11): registered, not decoded.
    case jpegLosslessArithmetic
    /// Retired hierarchical processes (differential frames): registered, not decoded.
    case jpegHierarchical
    case jpegLossless
    case jpegLS
    case jpeg2000
    case jpeg2000Part2
    case jpegXL
    case mpeg2
    case h264
    case hevc
    case htj2k
    /// Deflated Image Frame Compression: raw DEFLATE of each native frame, one fragment per frame.
    case deflatedFrames
}

public enum DicomTransferSyntaxCompression: Equatable, Sendable {
    case none
    case lossless
    case lossy
    case nearLossless

    public var isLossy: Bool {
        switch self {
        case .lossy, .nearLossless:
            return true
        case .none, .lossless:
            return false
        }
    }
}

public enum DicomTransferSyntaxPixelEncoding: Equatable, Sendable {
    case native
    case encapsulated
    case referenced
}

public enum DicomTransferSyntaxFragmentation: Equatable, Sendable {
    case contiguousNative
    case encapsulatedFragments
    case referencedURL
}

public enum DicomCodecSupport: Equatable, Sendable {
    case supported
    case bestEffort(String)
    case unavailable(String)

    public var isSupported: Bool {
        if case .supported = self {
            return true
        }
        return false
    }
}

/// Explicit package behavior for a compressed or referenced pixel transfer syntax.
public enum DicomCompressedPixelSupportStatus: String, Codable, Equatable, Sendable {
    /// DicomCore decodes the compressed frame natively.
    case decoded

    /// DicomCore delegates decode to a platform or optional runtime backend.
    case delegated

    /// DicomCore exposes encoded or referenced data, but does not decode native frames.
    case streamedOnly = "streamed-only"

    /// DicomCore rejects native frame decode with a stable unsupported-transfer diagnostic.
    case unsupported

    /// DicomCore exposes a feature-gated codec route that has not completed clinical qualification.
    case experimental

    /// The syntax is compressed at the dataset level, not a compressed pixel codec.
    case outOfScope = "out-of-scope"
}

/// Support matrix row for a compressed, referenced, or video pixel transfer syntax.
public struct DicomCompressedPixelSupport: Equatable, Sendable {
    /// Transfer syntax covered by this row.
    public let syntax: DicomTransferSyntax

    /// DICOM transfer syntax name.
    public let name: String

    /// Codec family used by the transfer syntax.
    public let codec: DicomTransferSyntaxCodec

    /// Pixel support status.
    public let status: DicomCompressedPixelSupportStatus

    /// Stable diagnostic describing the backend or limitation.
    public let diagnostic: String

    /// Transfer syntax UID.
    public var uid: String {
        syntax.rawValue
    }

    /// Creates a compressed pixel support matrix row.
    public init(
        syntax: DicomTransferSyntax,
        name: String,
        codec: DicomTransferSyntaxCodec,
        status: DicomCompressedPixelSupportStatus,
        diagnostic: String
    ) {
        self.syntax = syntax
        self.name = name
        self.codec = codec
        self.status = status
        self.diagnostic = diagnostic
    }
}

/// Explicit package behavior for writing a dataset with a transfer syntax.
public enum DicomTransferSyntaxWriteStatus: String, Codable, Equatable, Sendable {
    /// DicomCore writes native uncompressed dataset elements directly.
    case nativeDataset = "native-dataset"

    /// DicomCore writes explicit VR little endian dataset elements and deflates the dataset payload.
    case deflatedDataset = "deflated-dataset"

    /// DicomCore preserves caller-provided encapsulated Pixel Data without encoding compressed frames.
    case encapsulatedPassThrough = "encapsulated-pass-through"

    /// DicomCore writes referenced pixel metadata without generating local pixel payloads.
    case referencedDataset = "referenced-dataset"

    /// DicomCore cannot write this transfer syntax.
    case unsupported
}

/// Support matrix row for writing a DICOM dataset with a transfer syntax.
public struct DicomTransferSyntaxWriteSupport: Equatable, Sendable {
    /// Transfer syntax covered by this row.
    public let syntax: DicomTransferSyntax

    /// DICOM transfer syntax name.
    public let name: String

    /// Codec family used by the transfer syntax.
    public let codec: DicomTransferSyntaxCodec

    /// Writer support status.
    public let status: DicomTransferSyntaxWriteStatus

    /// Encoder availability advertised by the registry.
    public let encoderSupport: DicomCodecSupport

    /// Stable diagnostic describing what the writer can and cannot do.
    public let diagnostic: String

    /// Transfer syntax UID.
    public var uid: String {
        syntax.rawValue
    }

    /// True when `DicomDataSetWriter` can write this syntax under the documented conditions.
    public var supportsFileWriting: Bool {
        status != .unsupported
    }

    /// True when writing requires an already encapsulated Pixel Data element.
    public var requiresEncapsulatedPixelData: Bool {
        status == .encapsulatedPassThrough
    }

    /// Creates a transfer syntax writer support matrix row.
    public init(
        syntax: DicomTransferSyntax,
        name: String,
        codec: DicomTransferSyntaxCodec,
        status: DicomTransferSyntaxWriteStatus,
        encoderSupport: DicomCodecSupport,
        diagnostic: String
    ) {
        self.syntax = syntax
        self.name = name
        self.codec = codec
        self.status = status
        self.encoderSupport = encoderSupport
        self.diagnostic = diagnostic
    }
}

public struct DicomTransferSyntaxRegistryEntry: Equatable, Sendable {
    public let syntax: DicomTransferSyntax
    public let name: String
    public let codec: DicomTransferSyntaxCodec
    public let compression: DicomTransferSyntaxCompression
    public let pixelEncoding: DicomTransferSyntaxPixelEncoding
    public let fragmentation: DicomTransferSyntaxFragmentation
    public let decoderSupport: DicomCodecSupport
    public let encoderSupport: DicomCodecSupport

    public init(
        syntax: DicomTransferSyntax,
        name: String,
        codec: DicomTransferSyntaxCodec,
        compression: DicomTransferSyntaxCompression,
        pixelEncoding: DicomTransferSyntaxPixelEncoding,
        fragmentation: DicomTransferSyntaxFragmentation,
        decoderSupport: DicomCodecSupport,
        encoderSupport: DicomCodecSupport
    ) {
        self.syntax = syntax
        self.name = name
        self.codec = codec
        self.compression = compression
        self.pixelEncoding = pixelEncoding
        self.fragmentation = fragmentation
        self.decoderSupport = decoderSupport
        self.encoderSupport = encoderSupport
    }

    public var uid: String {
        syntax.rawValue
    }

    public var isCompressed: Bool {
        compression != .none
    }

    public var isEncapsulated: Bool {
        pixelEncoding == .encapsulated
    }

    /// Whether reading or writing Pixel Data takes a codec step: a compressed syntax, or frames encapsulated
    /// without compression.
    package var needsPixelCodec: Bool {
        isCompressed || isEncapsulated
    }

    public var isLossy: Bool {
        compression.isLossy
    }

    public var isLossless: Bool {
        !compression.isLossy
    }

    /// Format-level permission, independent of encoder availability or the caller's chosen intent.
    /// The general JPEG 2000, HTJ2K, and JPEG XL UIDs permit both reversible and irreversible codestreams.
    public var allowsReversibleEncoding: Bool {
        switch syntax {
        case .jpeg2000, .jpeg2000Part2Multicomponent, .htj2k, .jpegXL:
            return true
        default:
            return !isLossy
        }
    }

    public var supportsFragmentation: Bool {
        fragmentation == .encapsulatedFragments
    }
}

public enum DicomTranscodePlanStatus: Equatable, Sendable {
    case supported
    case ambiguous
    case unsupported
}

public enum DicomTranscodeRoute: Equatable, Sendable {
    case passThrough
    case rewriteNative
    case reference
    case decompress
    case compress
    case recompress
}

public enum DicomTranscodeDiagnosticSeverity: Equatable, Sendable {
    case info
    case warning
    case error
}

public struct DicomTranscodeDiagnostic: Equatable, Sendable {
    public let severity: DicomTranscodeDiagnosticSeverity
    public let message: String

    public init(severity: DicomTranscodeDiagnosticSeverity, message: String) {
        self.severity = severity
        self.message = message
    }
}

public struct DicomTranscodePlan: Equatable, Sendable {
    public let source: DicomTransferSyntaxRegistryEntry
    public let destination: DicomTransferSyntaxRegistryEntry
    public let route: DicomTranscodeRoute
    public let status: DicomTranscodePlanStatus
    public let diagnostics: [DicomTranscodeDiagnostic]

    public init(
        source: DicomTransferSyntaxRegistryEntry,
        destination: DicomTransferSyntaxRegistryEntry,
        route: DicomTranscodeRoute,
        status: DicomTranscodePlanStatus,
        diagnostics: [DicomTranscodeDiagnostic]
    ) {
        self.source = source
        self.destination = destination
        self.route = route
        self.status = status
        self.diagnostics = diagnostics
    }

    public var canTranscode: Bool {
        status == .supported
    }

    public var requiresDecompression: Bool {
        route == .decompress || route == .recompress
    }

    public var requiresCompression: Bool {
        route == .compress || route == .recompress
    }
}

public struct DicomTransferSyntaxRegistry: Sendable {
    public static let standard = DicomTransferSyntaxRegistry(entries: standardEntries)

    public let entries: [DicomTransferSyntaxRegistryEntry]
    private let entriesBySyntax: [DicomTransferSyntax: DicomTransferSyntaxRegistryEntry]

    public init(entries: [DicomTransferSyntaxRegistryEntry]) {
        self.entries = entries
        self.entriesBySyntax = Dictionary(uniqueKeysWithValues: entries.map { ($0.syntax, $0) })
    }

    public func entry(for syntax: DicomTransferSyntax) -> DicomTransferSyntaxRegistryEntry? {
        entriesBySyntax[syntax]
    }

    public func entry(forUID uid: String) -> DicomTransferSyntaxRegistryEntry? {
        guard let syntax = DicomTransferSyntax(uid: uid) else { return nil }
        return entry(for: syntax)
    }

    /// Matrix of compressed, referenced, and video pixel transfer syntax behavior.
    public var compressedPixelSupportMatrix: [DicomCompressedPixelSupport] {
        entries.compactMap(DicomCompressedPixelSupport.init(entry:))
    }

    /// Returns the compressed pixel support row for a transfer syntax, if applicable.
    public func compressedPixelSupport(for syntax: DicomTransferSyntax) -> DicomCompressedPixelSupport? {
        guard let entry = entry(for: syntax) else { return nil }
        return DicomCompressedPixelSupport(entry: entry)
    }

    /// Matrix of dataset and Part 10 file writing behavior for every transfer syntax.
    public var writeSupportMatrix: [DicomTransferSyntaxWriteSupport] {
        entries.map(DicomTransferSyntaxWriteSupport.init(entry:))
    }

    /// Returns the writer support row for a transfer syntax.
    public func writeSupport(for syntax: DicomTransferSyntax) -> DicomTransferSyntaxWriteSupport? {
        guard let entry = entry(for: syntax) else { return nil }
        return DicomTransferSyntaxWriteSupport(entry: entry)
    }

    public func canTranscode(from source: DicomTransferSyntax, to destination: DicomTransferSyntax) -> Bool {
        transcodePlan(from: source, to: destination).canTranscode
    }

    public func transcodePlan(from source: DicomTransferSyntax, to destination: DicomTransferSyntax) -> DicomTranscodePlan {
        guard let sourceEntry = entry(for: source), let destinationEntry = entry(for: destination) else {
            preconditionFailure("DicomTransferSyntaxRegistry.standard must cover every DicomTransferSyntax case.")
        }

        if source == destination {
            return DicomTranscodePlan(
                source: sourceEntry,
                destination: destinationEntry,
                route: .passThrough,
                status: .supported,
                diagnostics: [
                    DicomTranscodeDiagnostic(
                        severity: .info,
                        message: "Source and destination transfer syntaxes are identical; no transcode is required."
                    )
                ]
            )
        }

        if sourceEntry.pixelEncoding == .referenced || destinationEntry.pixelEncoding == .referenced {
            return DicomTranscodePlan(
                source: sourceEntry,
                destination: destinationEntry,
                route: .reference,
                status: .unsupported,
                diagnostics: [
                    DicomTranscodeDiagnostic(
                        severity: .error,
                        message: "JPIP referenced transfer syntaxes use Pixel Data Provider URL and are not converted by the local pixel transcode planner."
                    )
                ]
            )
        }

        if !sourceEntry.needsPixelCodec && !destinationEntry.needsPixelCodec {
            return DicomTranscodePlan(
                source: sourceEntry,
                destination: destinationEntry,
                route: .rewriteNative,
                status: .supported,
                diagnostics: [
                    DicomTranscodeDiagnostic(
                        severity: .info,
                        message: "Native uncompressed transfer syntax rewrite is supported."
                    )
                ]
            )
        }

        if sourceEntry.needsPixelCodec && !destinationEntry.needsPixelCodec {
            return makePlan(
                source: sourceEntry,
                destination: destinationEntry,
                route: .decompress,
                requirements: [
                    codecRequirement(.decoder, sourceEntry.decoderSupport, syntaxName: sourceEntry.name),
                    codecRequirement(.encoder, destinationEntry.encoderSupport, syntaxName: destinationEntry.name)
                ]
            )
        }

        if !sourceEntry.needsPixelCodec && destinationEntry.needsPixelCodec {
            return makePlan(
                source: sourceEntry,
                destination: destinationEntry,
                route: .compress,
                requirements: [
                    codecRequirement(.encoder, destinationEntry.encoderSupport, syntaxName: destinationEntry.name)
                ]
            )
        }

        return makePlan(
            source: sourceEntry,
            destination: destinationEntry,
            route: .recompress,
            requirements: [
                codecRequirement(.decoder, sourceEntry.decoderSupport, syntaxName: sourceEntry.name),
                codecRequirement(.encoder, destinationEntry.encoderSupport, syntaxName: destinationEntry.name)
            ]
        )
    }
}

public extension DicomTransferSyntax {
    var registryEntry: DicomTransferSyntaxRegistryEntry {
        guard let entry = DicomTransferSyntaxRegistry.standard.entry(for: self) else {
            preconditionFailure("DicomTransferSyntaxRegistry.standard must cover every DicomTransferSyntax case.")
        }
        return entry
    }

    var isEncapsulated: Bool {
        registryEntry.isEncapsulated
    }

    var isLossy: Bool {
        registryEntry.isLossy
    }

    var isLossless: Bool {
        registryEntry.isLossless
    }

    var decoderSupport: DicomCodecSupport {
        registryEntry.decoderSupport
    }

    var encoderSupport: DicomCodecSupport {
        registryEntry.encoderSupport
    }

    /// Compressed pixel support matrix row for this transfer syntax, if applicable.
    var compressedPixelSupport: DicomCompressedPixelSupport? {
        DicomTransferSyntaxRegistry.standard.compressedPixelSupport(for: self)
    }

    /// Dataset and Part 10 file writing support row for this transfer syntax.
    var writeSupport: DicomTransferSyntaxWriteSupport {
        guard let support = DicomTransferSyntaxRegistry.standard.writeSupport(for: self) else {
            preconditionFailure("DicomTransferSyntaxRegistry.standard must cover every DicomTransferSyntax case.")
        }
        return support
    }

    static func canTranscode(from source: DicomTransferSyntax, to destination: DicomTransferSyntax) -> Bool {
        DicomTransferSyntaxRegistry.standard.canTranscode(from: source, to: destination)
    }

    static func transcodePlan(from source: DicomTransferSyntax, to destination: DicomTransferSyntax) -> DicomTranscodePlan {
        DicomTransferSyntaxRegistry.standard.transcodePlan(from: source, to: destination)
    }
}

private enum CodecRequirementKind {
    case decoder
    case encoder

    var label: String {
        switch self {
        case .decoder:
            return "Decoder"
        case .encoder:
            return "Encoder"
        }
    }
}

private struct CodecRequirement {
    let kind: CodecRequirementKind
    let support: DicomCodecSupport
    let syntaxName: String
}

private extension DicomTransferSyntaxWriteSupport {
    init(entry: DicomTransferSyntaxRegistryEntry) {
        self.init(
            syntax: entry.syntax,
            name: entry.name,
            codec: entry.codec,
            status: Self.status(for: entry),
            encoderSupport: entry.encoderSupport,
            diagnostic: Self.diagnostic(for: entry)
        )
    }

    static func status(for entry: DicomTransferSyntaxRegistryEntry) -> DicomTransferSyntaxWriteStatus {
        if entry.syntax.usesDataSetDeflate && entry.pixelEncoding == .native {
            return .deflatedDataset
        }

        switch entry.pixelEncoding {
        case .native:
            return .nativeDataset
        case .encapsulated:
            return .encapsulatedPassThrough
        case .referenced:
            return .referencedDataset
        }
    }

    static func diagnostic(for entry: DicomTransferSyntaxRegistryEntry) -> String {
        switch status(for: entry) {
        case .nativeDataset:
            return "DicomDataSetWriter serializes native uncompressed dataset elements directly; "
                + "it does not preserve encapsulated compressed Pixel Data as native pixels."
        case .deflatedDataset:
            return "DicomDataSetWriter serializes explicit VR little endian dataset elements and "
                + "deflates the dataset payload with zlib; this is dataset compression, not pixel recompression."
        case .encapsulatedPassThrough:
            return "DicomDataSetWriter does not encode compressed frames; it preserves already encapsulated "
                + "Pixel Data for this transfer syntax and rejects native pixels."
        case .referencedDataset:
            return "DicomDataSetWriter serializes referenced pixel metadata and Pixel Data Provider URL; "
                + "it does not generate JPIP transport payloads or rewrite local Pixel Data."
        case .unsupported:
            return "DicomDataSetWriter cannot write this transfer syntax."
        }
    }
}

private extension DicomCompressedPixelSupport {
    init?(entry: DicomTransferSyntaxRegistryEntry) {
        guard entry.isCompressed || entry.pixelEncoding == .referenced else {
            return nil
        }

        self.init(
            syntax: entry.syntax,
            name: entry.name,
            codec: entry.codec,
            status: Self.status(for: entry),
            diagnostic: Self.diagnostic(for: entry)
        )
    }

    /// The support status an entry's codec reports in the compressed pixel support matrix.
    static func status(for entry: DicomTransferSyntaxRegistryEntry) -> DicomCompressedPixelSupportStatus {
        switch entry.codec {
        case .deflate:
            return .outOfScope
        case .jpegLossless, .rle, .jpegExtended, .jpegProgressive, .jpegArithmetic, .jpegLosslessArithmetic, .deflatedFrames:
            return .decoded
        case .jpegHierarchical:
            // Issue #3394: known syntaxes without a decoder, refused with their own message.
            return .unsupported
        case .jpegBaseline, .jpegLS, .jpeg2000:
            return .delegated
        case .jpeg2000Part2:
            // Own Annex J collection codec, qualified against Kakadu 8.4.1 in both directions (issue #3246).
            return .decoded
        case .jpegXL:
            // Own codec, qualified against libjxl 0.12 (issue #3245).
            return .decoded
        case .jpip, .mpeg2, .h264, .hevc:
            return .streamedOnly
        case .htj2k:
            return .delegated
        case .native:
            return .outOfScope
        }
    }

    /// How an entry's codec is handled, in words, reported next to its status in the support matrix.
    static func diagnostic(for entry: DicomTransferSyntaxRegistryEntry) -> String {
        switch entry.codec {
        case .deflate:
            return "Dataset deflate is handled by DicomDeflatedDataSetCodec; "
                + "it is not a compressed pixel codec."
        case .jpegLossless:
            return "Decoded natively by JPEGLosslessDecoder: 2- to 16-bit grayscale, RGB up to 16 bits and 8-bit "
                + "YBR_FULL and YBR_FULL_422, in one interleaved scan or one scan per component, with restart "
                + "intervals; other color shapes are rejected with stable diagnostics."
        case .rle:
            return "Decoded natively by DicomRLELosslessDecoder."
        case .deflatedFrames:
            return "Each fragment is inflated by DicomDeflatedFrameCodec to exactly the native frame length "
                + "and read as native pixels; the codec is byte oriented, so any Bits Allocated is carried."
        case .jpegBaseline:
            return "8-bit grayscale and colour frames are decoded by the own DicomJPEG backend, exact against "
                + "libjpeg-turbo; ImageIO is the fallback when that backend is disabled (DICOM_JPEGSWIFT_MODE=disabled)."
        case .jpegExtended:
            return "8- and 12-bit grayscale and colour frames are decoded by the own DicomJPEG backend, exact against "
                + "libjpeg-turbo (12-bit colour as 16-bit RGB); with that backend disabled (DICOM_JPEGSWIFT_MODE=disabled) "
                + "12-bit grayscale falls back to JPEGExtendedDecoder and 8-bit frames to ImageIO."
        case .jpegProgressive:
            return "Retired progressive DCT syntax: SOF2 Huffman frames (8- and 12-bit grayscale, 8-bit colour) are "
                + "decoded by the own DicomJPEG backend; the syntax is never written."
        case .jpegArithmetic:
            return "Retired arithmetic-coded DCT syntax: SOF9 and SOF10 frames (8- and 12-bit grayscale and colour) are "
                + "decoded by the own DicomJPEG backend, exact against libjpeg-turbo; the syntax is never written."
        case .jpegLosslessArithmetic:
            return "Retired lossless JPEG with arithmetic coding: SOF11 frames (2- to 16-bit grayscale, RGB up to 16 bits "
                + "and 8-bit YBR_FULL, predictors 1 to 7, restart intervals) are decoded by the own DicomJPEG decoder, "
                + "exact against the ISO/IEC 10918-1 reference codec; the syntax is never written."
        case .jpegHierarchical:
            return "Unsupported: retired hierarchical JPEG (DHP, EXP and differential frames, SOF5 to SOF7 and SOF13 to "
                + "SOF15) has no decoder. The processes are refused by decision: no known DICOM writer or archive "
                + "produces them, so a multi-frame pyramid decoder would be carried without a clinical object to read."
        case .jpegLS:
            return "Delegated to the preflighted CharLS runtime when "
                + "DicomCodecRuntimePreflight reports it available."
        case .jpeg2000:
            return "Delegated to the preflighted OpenJPEG runtime up to 16-bit "
                + "grayscale; ImageIO fallback is limited to 8-bit frames."
        case .jpeg2000Part2:
            return "Own DicomJPEG2000 Annex J multi-component codec (frames as components, one fragment per collection), its "
                + "array-based transformations qualified against Kakadu 8.4.1 in both directions; " + "wavelet-based collections (5-3 and 9-7 kernels) decoded and checked against stored Kakadu 8.4.1 codestreams."
        case .jpip:
            return "Metadata and Pixel Data Provider URL are parsed; "
                + "progressive frame data is streamed through caller-provided transport."
        case .mpeg2, .h264, .hevc:
            return "Encoded video payload is exposed for a player backend; "
                + "DicomCore does not decode native video frames."
        case .htj2k:
            return "Decoded by the own DicomJPEG2000 HT decoder (j2kswift-cpu, preferred); "
                + "the preflighted OpenJPEG runtime with the HTJ2K block decoder (version 2.5 or newer) "
                + "is the fallback; ImageIO JPEG 2000 fallback is never used for HTJ2K."
        case .jpegXL:
            return "Own DicomJPEG XL codec (vendored JXLSwift 1.4.0 core), qualified against libjxl 0.12 and "
                + "preferred by default (DICOM_JXLSWIFT_MODE=disabled rolls it back); DIMSE negotiation is the "
                + "caller's policy."
        case .native:
            return "Native uncompressed transfer syntax is outside the compressed pixel codec matrix."
        }
    }
}

private extension DicomTransferSyntaxRegistry {
    static let standardEntries: [DicomTransferSyntaxRegistryEntry] = [
        native(.implicitVRLittleEndian, name: "Implicit VR Little Endian"),
        native(.explicitVRLittleEndian, name: "Explicit VR Little Endian"),
        DicomTransferSyntaxRegistryEntry(
            syntax: .encapsulatedUncompressedExplicitVRLittleEndian,
            name: "Encapsulated Uncompressed Explicit VR Little Endian",
            codec: .native,
            compression: .none,
            pixelEncoding: .encapsulated,
            fragmentation: .encapsulatedFragments,
            decoderSupport: .supported,
            encoderSupport: .supported
        ),
        DicomTransferSyntaxRegistryEntry(
            syntax: .deflatedExplicitVRLittleEndian,
            name: "Deflated Explicit VR Little Endian",
            codec: .deflate,
            compression: .lossless,
            pixelEncoding: .native,
            fragmentation: .contiguousNative,
            decoderSupport: .supported,
            encoderSupport: .supported
        ),
        native(.explicitVRBigEndian, name: "Explicit VR Big Endian"),
        compressed(
            .jpegBaseline,
            name: "JPEG Baseline (Process 1)",
            codec: .jpegBaseline,
            compression: .lossy,
            decoderSupport: .bestEffort("8-bit payloads decode through the own DicomJPEG backend; the ImageIO fallback is limited to platform-supported single-frame 8-bit payloads.")
        ),
        compressed(
            .jpegExtended,
            name: "JPEG Extended (Process 2 and 4)",
            codec: .jpegExtended,
            compression: .lossy,
            decoderSupport: .bestEffort("8- and 12-bit payloads decode through the own DicomJPEG backend with preserved precision; the fallback is the native 12-bit grayscale decoder and ImageIO for <=8-bit payloads.")
        ),
        compressed(
            .jpegSpectralSelection,
            name: "JPEG Spectral Selection, Non-Hierarchical (Process 6 and 8) (Retired)",
            codec: .jpegProgressive,
            compression: .lossy,
            decoderSupport: .supported
        ),
        compressed(
            .jpegFullProgression,
            name: "JPEG Full Progression, Non-Hierarchical (Process 10 and 12) (Retired)",
            codec: .jpegProgressive,
            compression: .lossy,
            decoderSupport: .supported
        ),
        compressed(
            .jpegExtendedArithmetic,
            name: "JPEG Extended, Non-Hierarchical (Process 3 and 5) (Retired)",
            codec: .jpegArithmetic,
            compression: .lossy,
            decoderSupport: .supported
        ),
        compressed(
            .jpegSpectralSelectionArithmetic,
            name: "JPEG Spectral Selection, Non-Hierarchical (Process 7 and 9) (Retired)",
            codec: .jpegArithmetic,
            compression: .lossy,
            decoderSupport: .supported
        ),
        compressed(
            .jpegFullProgressionArithmetic,
            name: "JPEG Full Progression, Non-Hierarchical (Process 11 and 13) (Retired)",
            codec: .jpegArithmetic,
            compression: .lossy,
            decoderSupport: .supported
        ),
        compressed(
            .jpegLosslessArithmetic,
            name: "JPEG Lossless, Non-Hierarchical (Process 15) (Retired)",
            codec: .jpegLosslessArithmetic,
            compression: .lossless,
            decoderSupport: .supported
        ),
        compressed(
            .jpegExtendedHierarchical,
            name: "JPEG Extended, Hierarchical (Process 16 and 18) (Retired)",
            codec: .jpegHierarchical,
            compression: .lossy,
            decoderSupport: .unavailable("Hierarchical JPEG (differential frames, SOF5 to SOF7 and SOF13 to SOF15) has no decoder.")
        ),
        compressed(
            .jpegExtendedHierarchicalArithmetic,
            name: "JPEG Extended, Hierarchical (Process 17 and 19) (Retired)",
            codec: .jpegHierarchical,
            compression: .lossy,
            decoderSupport: .unavailable("Hierarchical JPEG (differential frames, SOF5 to SOF7 and SOF13 to SOF15) has no decoder.")
        ),
        compressed(
            .jpegSpectralSelectionHierarchical,
            name: "JPEG Spectral Selection, Hierarchical (Process 20 and 22) (Retired)",
            codec: .jpegHierarchical,
            compression: .lossy,
            decoderSupport: .unavailable("Hierarchical JPEG (differential frames, SOF5 to SOF7 and SOF13 to SOF15) has no decoder.")
        ),
        compressed(
            .jpegSpectralSelectionHierarchicalArithmetic,
            name: "JPEG Spectral Selection, Hierarchical (Process 21 and 23) (Retired)",
            codec: .jpegHierarchical,
            compression: .lossy,
            decoderSupport: .unavailable("Hierarchical JPEG (differential frames, SOF5 to SOF7 and SOF13 to SOF15) has no decoder.")
        ),
        compressed(
            .jpegFullProgressionHierarchical,
            name: "JPEG Full Progression, Hierarchical (Process 24 and 26) (Retired)",
            codec: .jpegHierarchical,
            compression: .lossy,
            decoderSupport: .unavailable("Hierarchical JPEG (differential frames, SOF5 to SOF7 and SOF13 to SOF15) has no decoder.")
        ),
        compressed(
            .jpegFullProgressionHierarchicalArithmetic,
            name: "JPEG Full Progression, Hierarchical (Process 25 and 27) (Retired)",
            codec: .jpegHierarchical,
            compression: .lossy,
            decoderSupport: .unavailable("Hierarchical JPEG (differential frames, SOF5 to SOF7 and SOF13 to SOF15) has no decoder.")
        ),
        compressed(
            .jpegLosslessHierarchical,
            name: "JPEG Lossless, Hierarchical (Process 28) (Retired)",
            codec: .jpegHierarchical,
            compression: .lossless,
            decoderSupport: .unavailable("Hierarchical JPEG (differential frames, SOF5 to SOF7 and SOF13 to SOF15) has no decoder.")
        ),
        compressed(
            .jpegLosslessHierarchicalArithmetic,
            name: "JPEG Lossless, Hierarchical (Process 29) (Retired)",
            codec: .jpegHierarchical,
            compression: .lossless,
            decoderSupport: .unavailable("Hierarchical JPEG (differential frames, SOF5 to SOF7 and SOF13 to SOF15) has no decoder.")
        ),
        compressed(
            .jpegLossless,
            name: "JPEG Lossless, Non-Hierarchical (Process 14)",
            codec: .jpegLossless,
            compression: .lossless,
            decoderSupport: .supported
        ),
        compressed(
            .jpegLosslessFirstOrder,
            name: "JPEG Lossless, Non-Hierarchical, First-Order Prediction",
            codec: .jpegLossless,
            compression: .lossless,
            decoderSupport: .supported
        ),
        compressed(
            .jpegLSLossless,
            name: "JPEG-LS Lossless Image Compression",
            codec: .jpegLS,
            compression: .lossless,
            decoderSupport: .bestEffort("Native JPEG-LS decoding uses the CharLS runtime library when it is available."),
            encoderSupport: .bestEffort("Async DicomTranscoder uses linked JLSwift lossless encoding; the legacy synchronous encoder requires CharLS.")
        ),
        compressed(
            .jpegLSNearLossless,
            name: "JPEG-LS Lossy Near-Lossless Image Compression",
            codec: .jpegLS,
            compression: .nearLossless,
            decoderSupport: .bestEffort("JPEG-LS near-lossless decode uses the qualified JLSwift rollout or the CharLS runtime."),
            encoderSupport: .bestEffort("Async DicomTranscoder uses linked JLSwift with explicit JPEG-LS NEAR intent.")
        ),
        compressed(
            .jpeg2000Lossless,
            name: "JPEG 2000 Image Compression (Lossless Only)",
            codec: .jpeg2000,
            compression: .lossless,
            decoderSupport: .bestEffort("Explicit OpenJPEG backend decodes single-frame JPEG 2000 up to 16-bit grayscale when the runtime library is available; ImageIO is limited to 8-bit fallback."),
            encoderSupport: .bestEffort("J2KSwift CPU encoding is executable through the async DicomTranscoder route.")
        ),
        compressed(
            .jpeg2000,
            name: "JPEG 2000 Image Compression",
            codec: .jpeg2000,
            compression: .lossy,
            decoderSupport: .bestEffort("Explicit OpenJPEG backend decodes single-frame JPEG 2000 up to 16-bit grayscale when the runtime library is available; ImageIO is limited to 8-bit fallback."),
            encoderSupport: .bestEffort("J2KSwift CPU encoding is executable through the async DicomTranscoder route.")
        ),
        compressed(
            .jpeg2000Part2MulticomponentLossless,
            name: "JPEG 2000 Part 2 Multi-component Image Compression (Lossless Only)",
            codec: .jpeg2000Part2,
            compression: .lossless,
            decoderSupport: .bestEffort("Own DicomJPEG2000 Annex J decoder (frames as components): reversible dependency and SERM transformations, exact against Kakadu 8.4.1; reversible wavelet-based collections (5-3 and 9-7 kernels) decoded and checked against stored Kakadu 8.4.1 codestreams."),
            encoderSupport: .bestEffort("Own DicomJPEG2000 Annex J encoder: reversible dependency transformation across collections of up to 64 frames, one fragment per collection, decoded exactly by Kakadu 8.4.1, through the async DicomTranscoder route.")
        ),
        compressed(
            .jpeg2000Part2Multicomponent,
            name: "JPEG 2000 Part 2 Multi-component Image Compression",
            codec: .jpeg2000Part2,
            compression: .lossy,
            decoderSupport: .bestEffort("Own DicomJPEG2000 Annex J decoder (frames as components): dependency, SERM and decorrelation-matrix transformations, checked against Kakadu 8.4.1; wavelet-based collections (5-3 and 9-7 kernels) decoded and checked against stored Kakadu 8.4.1 codestreams."),
            encoderSupport: .bestEffort("Own DicomJPEG2000 Annex J encoder across collections of frames: reversible dependency transformation, or an irreversible decorrelation matrix with an explicit irreversible intent, decoded by Kakadu 8.4.1, through the async DicomTranscoder route.")
        ),
        referenced(
            .jpipReferenced,
            name: "DICOM JPIP Referenced Transfer Syntax",
            compression: .none,
            decoderSupport: .bestEffort("Metadata parsing exposes Pixel Data Provider URL; progressive pixel data requires an injected JPIP transport.")
        ),
        referenced(
            .jpipReferencedDeflate,
            name: "DICOM JPIP Referenced Deflate Transfer Syntax",
            compression: .lossless,
            decoderSupport: .bestEffort("Metadata parsing inflates the dataset and exposes Pixel Data Provider URL; progressive pixel data requires an injected JPIP transport.")
        ),
        video(
            .mpeg2MainProfileMainLevel,
            name: "MPEG2 Main Profile / Main Level",
            codec: .mpeg2
        ),
        video(
            .mpeg2MainProfileMainLevelFragmentable,
            name: "Fragmentable MPEG2 Main Profile / Main Level",
            codec: .mpeg2
        ),
        video(
            .mpeg2MainProfileHighLevel,
            name: "MPEG2 Main Profile / High Level",
            codec: .mpeg2
        ),
        video(
            .mpeg2MainProfileHighLevelFragmentable,
            name: "Fragmentable MPEG2 Main Profile / High Level",
            codec: .mpeg2
        ),
        video(
            .mpeg4AVCH264HighProfileLevel41,
            name: "MPEG-4 AVC/H.264 High Profile / Level 4.1",
            codec: .h264
        ),
        video(
            .mpeg4AVCH264HighProfileLevel41Fragmentable,
            name: "Fragmentable MPEG-4 AVC/H.264 High Profile / Level 4.1",
            codec: .h264
        ),
        video(
            .mpeg4AVCH264BDCompatibleHighProfileLevel41,
            name: "MPEG-4 AVC/H.264 BD-compatible High Profile / Level 4.1",
            codec: .h264
        ),
        video(
            .mpeg4AVCH264BDCompatibleHighProfileLevel41Fragmentable,
            name: "Fragmentable MPEG-4 AVC/H.264 BD-compatible High Profile / Level 4.1",
            codec: .h264
        ),
        video(
            .mpeg4AVCH264HighProfileLevel42For2DVideo,
            name: "MPEG-4 AVC/H.264 High Profile / Level 4.2 For 2D Video",
            codec: .h264
        ),
        video(
            .mpeg4AVCH264HighProfileLevel42For2DVideoFragmentable,
            name: "Fragmentable MPEG-4 AVC/H.264 High Profile / Level 4.2 For 2D Video",
            codec: .h264
        ),
        video(
            .mpeg4AVCH264HighProfileLevel42For3DVideo,
            name: "MPEG-4 AVC/H.264 High Profile / Level 4.2 For 3D Video",
            codec: .h264
        ),
        video(
            .mpeg4AVCH264HighProfileLevel42For3DVideoFragmentable,
            name: "Fragmentable MPEG-4 AVC/H.264 High Profile / Level 4.2 For 3D Video",
            codec: .h264
        ),
        video(
            .mpeg4AVCH264StereoHighProfileLevel42,
            name: "MPEG-4 AVC/H.264 Stereo High Profile / Level 4.2",
            codec: .h264
        ),
        video(
            .mpeg4AVCH264StereoHighProfileLevel42Fragmentable,
            name: "Fragmentable MPEG-4 AVC/H.264 Stereo High Profile / Level 4.2",
            codec: .h264
        ),
        video(
            .hevcH265MainProfileLevel51,
            name: "HEVC/H.265 Main Profile / Level 5.1",
            codec: .hevc
        ),
        video(
            .hevcH265Main10ProfileLevel51,
            name: "HEVC/H.265 Main 10 Profile / Level 5.1",
            codec: .hevc
        ),
        compressed(
            .jpegXLLossless,
            name: "JPEG XL Lossless",
            codec: .jpegXL,
            compression: .lossless,
            decoderSupport: .bestEffort("Own Modular decoder, exact against libjxl 0.12 (async frame reader; DICOM_JXLSWIFT_MODE=disabled rolls it back)."),
            encoderSupport: .bestEffort("Own reversible Modular encoder, exact against libjxl 0.12, through the async DicomTranscoder API.")
        ),
        compressed(
            .jpegXLJPEGRecompression,
            name: "JPEG XL JPEG Recompression",
            codec: .jpegXL,
            compression: .lossless,
            decoderSupport: .bestEffort("Own JPEG reconstruction, byte-exact against the source and djxl 0.12 for qualified JPEG Baseline/Extended frames."),
            encoderSupport: .bestEffort("Own JPEG recompression of qualified 8-bit JPEG Baseline/Extended frames, verified byte-for-byte before output.")
        ),
        compressed(
            .jpegXL,
            name: "JPEG XL",
            codec: .jpegXL,
            compression: .lossy,
            decoderSupport: .bestEffort("Own Modular (exact) and VarDCT (within one code of libjxl 0.12) decoders through the async frame reader."),
            encoderSupport: .bestEffort("Own encoder through the async DicomTranscoder API with explicit reversible or irreversible intent.")
        ),
        compressed(
            .htj2kLossless,
            name: "HTJ2K Image Compression (Lossless Only)",
            codec: .htj2k,
            compression: .lossless,
            decoderSupport: .bestEffort("Own DicomJPEG2000 HT decoder (j2kswift-cpu) is preferred; the preflighted OpenJPEG runtime version 2.5 or newer (HT block decoder) is the fallback; ImageIO JPEG 2000 fallback is not used."),
            encoderSupport: .bestEffort("Conformant HTJ2K encoding by the own DicomJPEG2000 encoder is executable through the async DicomTranscoder route.")
        ),
        compressed(
            .htj2kLosslessRPCL,
            name: "HTJ2K Image Compression (Lossless RPCL)",
            codec: .htj2k,
            compression: .lossless,
            decoderSupport: .bestEffort("Own DicomJPEG2000 HT decoder (j2kswift-cpu) is preferred; the preflighted OpenJPEG runtime version 2.5 or newer (HT block decoder) is the fallback; ImageIO JPEG 2000 fallback is not used."),
            encoderSupport: .bestEffort("Conformant HTJ2K encoding by the own DicomJPEG2000 encoder with the PS3.5 10.18.1 RPCL options (RPCL order, TLM marker, <= 64-sample thumbnail) is executable through the async DicomTranscoder route.")
        ),
        compressed(
            .htj2k,
            name: "HTJ2K Image Compression",
            codec: .htj2k,
            compression: .lossy,
            decoderSupport: .bestEffort("Own DicomJPEG2000 HT decoder (j2kswift-cpu) is preferred; the preflighted OpenJPEG runtime version 2.5 or newer (HT block decoder) is the fallback; ImageIO JPEG 2000 fallback is not used."),
            encoderSupport: .bestEffort("Conformant HTJ2K encoding by the own DicomJPEG2000 encoder is executable through the async DicomTranscoder route.")
        ),
        referenced(
            .jpipHTJ2KReferenced,
            name: "DICOM JPIP HTJ2K Referenced Transfer Syntax",
            compression: .none,
            decoderSupport: .bestEffort("Metadata parsing exposes Pixel Data Provider URL; the stateless JPIP transport requests cumulative HTJ2K image entities.")
        ),
        referenced(
            .jpipHTJ2KReferencedDeflate,
            name: "DICOM JPIP HTJ2K Referenced Deflate Transfer Syntax",
            compression: .lossless,
            decoderSupport: .bestEffort("Metadata parsing inflates the dataset and exposes Pixel Data Provider URL; the stateless JPIP transport requests cumulative HTJ2K image entities.")
        ),
        compressed(
            .rleLossless,
            name: "RLE Lossless",
            codec: .rle,
            compression: .lossless,
            decoderSupport: .supported,
            encoderSupport: .supported
        ),
        compressed(
            .deflatedImageFrameCompression,
            name: "Deflated Image Frame Compression",
            codec: .deflatedFrames,
            compression: .lossless,
            decoderSupport: .supported,
            encoderSupport: .supported
        )
    ]

    static func native(_ syntax: DicomTransferSyntax, name: String) -> DicomTransferSyntaxRegistryEntry {
        DicomTransferSyntaxRegistryEntry(
            syntax: syntax,
            name: name,
            codec: .native,
            compression: .none,
            pixelEncoding: .native,
            fragmentation: .contiguousNative,
            decoderSupport: .supported,
            encoderSupport: .supported
        )
    }

    static func compressed(
        _ syntax: DicomTransferSyntax,
        name: String,
        codec: DicomTransferSyntaxCodec,
        compression: DicomTransferSyntaxCompression,
        decoderSupport: DicomCodecSupport,
        encoderSupport: DicomCodecSupport? = nil
    ) -> DicomTransferSyntaxRegistryEntry {
        DicomTransferSyntaxRegistryEntry(
            syntax: syntax,
            name: name,
            codec: codec,
            compression: compression,
            pixelEncoding: .encapsulated,
            fragmentation: .encapsulatedFragments,
            decoderSupport: decoderSupport,
            encoderSupport: encoderSupport ?? .unavailable("DICOM \(name) encoder is not implemented.")
        )
    }

    static func video(
        _ syntax: DicomTransferSyntax,
        name: String,
        codec: DicomTransferSyntaxCodec
    ) -> DicomTransferSyntaxRegistryEntry {
        DicomTransferSyntaxRegistryEntry(
            syntax: syntax,
            name: name,
            codec: codec,
            compression: .lossy,
            pixelEncoding: .encapsulated,
            fragmentation: .encapsulatedFragments,
            decoderSupport: .bestEffort("Encoded video stream is exposed as encapsulated Pixel Data for a player backend; native frame decode is not implemented."),
            encoderSupport: .bestEffort("Video builders can encapsulate caller-provided bitstreams; video encoding is not implemented.")
        )
    }

    static func referenced(
        _ syntax: DicomTransferSyntax,
        name: String,
        compression: DicomTransferSyntaxCompression,
        decoderSupport: DicomCodecSupport
    ) -> DicomTransferSyntaxRegistryEntry {
        DicomTransferSyntaxRegistryEntry(
            syntax: syntax,
            name: name,
            codec: .jpip,
            compression: compression,
            pixelEncoding: .referenced,
            fragmentation: .referencedURL,
            decoderSupport: decoderSupport,
            encoderSupport: .unavailable("DICOM \(name) encoder requires a JPIP pixel data provider.")
        )
    }

    func makePlan(
        source: DicomTransferSyntaxRegistryEntry,
        destination: DicomTransferSyntaxRegistryEntry,
        route: DicomTranscodeRoute,
        requirements: [CodecRequirement]
    ) -> DicomTranscodePlan {
        let diagnostics = requirements.map(diagnostic(for:))
        return DicomTranscodePlan(
            source: source,
            destination: destination,
            route: route,
            status: status(for: diagnostics),
            diagnostics: diagnostics
        )
    }

    func codecRequirement(
        _ kind: CodecRequirementKind,
        _ support: DicomCodecSupport,
        syntaxName: String
    ) -> CodecRequirement {
        CodecRequirement(kind: kind, support: support, syntaxName: syntaxName)
    }

    func diagnostic(for requirement: CodecRequirement) -> DicomTranscodeDiagnostic {
        switch requirement.support {
        case .supported:
            return DicomTranscodeDiagnostic(
                severity: .info,
                message: "\(requirement.kind.label) for \(requirement.syntaxName) is available."
            )
        case .bestEffort(let reason):
            return DicomTranscodeDiagnostic(
                severity: .warning,
                message: "\(requirement.kind.label) for \(requirement.syntaxName) is best-effort: \(reason)"
            )
        case .unavailable(let reason):
            return DicomTranscodeDiagnostic(
                severity: .error,
                message: "\(requirement.kind.label) for \(requirement.syntaxName) is unavailable: \(reason)"
            )
        }
    }

    func status(for diagnostics: [DicomTranscodeDiagnostic]) -> DicomTranscodePlanStatus {
        if diagnostics.contains(where: { $0.severity == .error }) {
            return .unsupported
        }
        if diagnostics.contains(where: { $0.severity == .warning }) {
            return .ambiguous
        }
        return .supported
    }
}
