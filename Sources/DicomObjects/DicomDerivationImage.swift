//
//  DicomDerivationImage.swift
//  DicomObjects
//
//  Derivation Image Functional Group source references.
//
//  Thales Matheus Mendonça Santos — December 2026
//

/// Derivation Image Functional Group source references.
public struct DicomDerivationImage: Equatable, Sendable {
    public let sourceImages: [DicomSourceImageReference]

    public init(sourceImages: [DicomSourceImageReference]) {
        self.sourceImages = sourceImages
    }
}
