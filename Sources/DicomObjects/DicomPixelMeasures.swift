//
//  DicomPixelMeasures.swift
//  DicomObjects
//
//  Pixel Measures Functional Group values for physical pixel geometry.
//
//  Thales Matheus Mendonça Santos — December 2026
//

/// Pixel Measures Functional Group values for physical pixel geometry.
public struct DicomPixelMeasures: Equatable, Sendable {
    public let pixelSpacing: SIMD2<Double>?
    public let sliceThickness: Double?
    public let spacingBetweenSlices: Double?

    public init(
        pixelSpacing: SIMD2<Double>?,
        sliceThickness: Double?,
        spacingBetweenSlices: Double?
    ) {
        self.pixelSpacing = pixelSpacing
        self.sliceThickness = sliceThickness
        self.spacingBetweenSlices = spacingBetweenSlices
    }
}
