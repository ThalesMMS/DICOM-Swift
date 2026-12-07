//
//  DicomSourceImageReferenceIdentity.swift
//  DicomObjects
//
//  Represents DICOM Source Image Reference Identity metadata and state.
//
//  Thales Matheus Mendonça Santos — August 2026
//

import Foundation

package struct DicomSourceImageReferenceIdentity: Hashable, Sendable {
    package let referencedSOPClassUID: String?
    package let referencedSOPInstanceUID: String?
    package let referencedFrameNumbers: [Int]
    package let referencedSegmentNumbers: [Int]
    package let referencedWaveformChannels: [Int]

    package init(_ reference: DicomSourceImageReference, includesFrames: Bool = true, includesContentSelectors: Bool = true) {
        referencedSOPClassUID = reference.referencedSOPClassUID
        referencedSOPInstanceUID = reference.referencedSOPInstanceUID
        referencedFrameNumbers = includesFrames ? reference.referencedFrameNumbers : []
        referencedSegmentNumbers = includesContentSelectors ? reference.referencedSegmentNumbers : []
        referencedWaveformChannels = includesContentSelectors ? reference.referencedWaveformChannels : []
    }
}
