//
//  DicomSourceImageReference.swift
//  DicomObjects
//
//  Source image reference for a derived Enhanced Multi-frame frame.
//
//  Thales Matheus Mendonça Santos — December 2026
//

/// Source image reference for a derived Enhanced Multi-frame frame.
public struct DicomSourceImageReference: Equatable, Sendable {
    public let referencedSOPClassUID: String?
    public let referencedSOPInstanceUID: String?
    public let referencedFrameNumbers: [Int]
    public let referencedSegmentNumbers: [Int]
    public let referencedWaveformChannels: [Int]
    public let derivationCode: DicomCodedConcept?
    public let purposeOfReferenceCode: DicomCodedConcept?

    public init(
        referencedSOPClassUID: String?,
        referencedSOPInstanceUID: String?,
        referencedFrameNumbers: [Int] = [],
        referencedSegmentNumbers: [Int] = [],
        referencedWaveformChannels: [Int] = [],
        derivationCode: DicomCodedConcept? = nil,
        purposeOfReferenceCode: DicomCodedConcept? = nil
    ) {
        self.referencedSOPClassUID = referencedSOPClassUID
        self.referencedSOPInstanceUID = referencedSOPInstanceUID
        self.referencedFrameNumbers = referencedFrameNumbers
        self.referencedSegmentNumbers = referencedSegmentNumbers
        self.referencedWaveformChannels = referencedWaveformChannels
        self.derivationCode = derivationCode
        self.purposeOfReferenceCode = purposeOfReferenceCode
    }
}
