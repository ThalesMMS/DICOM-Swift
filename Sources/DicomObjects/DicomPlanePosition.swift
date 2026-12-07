//
//  DicomPlanePosition.swift
//  DicomObjects
//
//  Plane Position Functional Group values in patient coordinates.
//
//  Thales Matheus Mendonça Santos — December 2026
//

/// Plane Position Functional Group values in patient coordinates.
public struct DicomPlanePosition: Equatable, Sendable {
    public let imagePositionPatient: SIMD3<Double>

    public init(imagePositionPatient: SIMD3<Double>) {
        self.imagePositionPatient = imagePositionPatient
    }
}
