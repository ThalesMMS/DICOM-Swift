//
//  DicomDataSetReadResult.swift
//  DicomData
//
//  Represents DICOM Data Set Read Result metadata and state.
//
//  Thales Matheus Mendonça Santos — September 2026
//

public struct DicomDataSetReadResult: Sendable {
    public struct Diagnostic: Error, Equatable, Sendable {
        public enum Reason: String, Error, Sendable {
            case invalidTextEncoding
            case invalidTextValue
            case unsupportedCharacterSet
            case invalidBinaryLength
            case invalidValueLength
            case invalidMultiplicity
            case invalidPrivateCreator
            case duplicatePrivateCreator
            case duplicateElement
            case ambiguousVR
            case incompatibleVR
            /// Recovery only: the bytes from `offset` on follow a complete root Pixel Data element and are not data
            /// elements of the data set, which ends where the Pixel Data value ends (issue #3039).
            case trailingBytesAfterPixelData
            /// Recovery only: the explicit VR field names no known VR; the element was read by the layout of
            /// `DicomVR.unknownExplicitLayout` and is kept as UN (issue #3344).
            case unknownVR
            /// Recovery only: the transfer syntax is Explicit VR Little Endian and the data set is encoded in Implicit
            /// VR; it was read as Implicit VR Little Endian (issue #3387). `tag` is the first element.
            case implicitVRInExplicitTransferSyntax
            /// Recovery only: an ISO 2022 text value reached a delimiter or its end without returning to the initial
            /// repertoire (PS3.5 6.1.2.5.3); the text was read with the repertoire reset there (issue #3389).
            case textNotReturnedToInitialRepertoire
            /// Partial reads only (`DicomDataSetParser.readPartial`): the root element `tag`, whose header starts at
            /// `offset`, cannot be read, because the data ends inside it or its structure is invalid. The root
            /// elements before it are kept and nothing from `offset` on is read. `tag` is `0xFFFF_FFFF` when the
            /// data ends inside the element header (issue #3390).
            case unreadableElement
        }

        public let tag: Int
        /// Value offset in the decoded dataset bytes (after dataset-level inflation).
        public let offset: Int
        public let reason: Reason
        /// Sequence tags and zero-based item indexes, followed by the affected attribute.
        public let path: [DicomValidationReport.PathComponent]

        public init(tag: Int, offset: Int, reason: Reason, path: [DicomValidationReport.PathComponent]? = nil) {
            self.tag = tag
            self.offset = offset
            self.reason = reason
            self.path = path ?? [.tag(tag)]
        }
    }

    public let dataSet: DicomDataSet
    /// Recoveries contain no original strings, patient identifiers or pixel data.
    public let diagnostics: [Diagnostic]
    /// The root data set's Pixel Data header (`valueLength` is `UInt32.max` when encapsulated), when it has one. The
    /// value itself is skipped, never read.
    public let pixelDataHeader: DicomPixelDataHeaderEvidence?

    public init(dataSet: DicomDataSet, diagnostics: [Diagnostic], pixelDataHeader: DicomPixelDataHeaderEvidence? = nil) {
        self.dataSet = dataSet
        self.diagnostics = diagnostics
        self.pixelDataHeader = pixelDataHeader
    }
}
