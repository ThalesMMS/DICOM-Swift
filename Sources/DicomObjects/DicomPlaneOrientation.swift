//
//  DicomPlaneOrientation.swift
//  DicomObjects
//
//  Plane Orientation Functional Group direction cosines in patient coordinates.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import simd

/// Plane Orientation Functional Group direction cosines in patient coordinates.
public struct DicomPlaneOrientation: Equatable, Sendable {
    public let row: SIMD3<Double>
    public let column: SIMD3<Double>

    public init(row: SIMD3<Double>, column: SIMD3<Double>) {
        self.row = row
        self.column = column
    }

    public var normal: SIMD3<Double> {
        simd_cross(row, column)
    }
}
