//
//  DicomLabelVolumeAssembly.swift
//  DicomSEG
//
//  Assembles the frames of a segmentation object into one volume of labels on the grid of its planes.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomObjects
import Foundation

extension DicomSegmentation {
    /// The frames of this object as one volume of labels on the grid of its planes; nil when no frame holds one
    /// plane of a known segmentation type.
    ///
    /// The planes are ordered by their position along the normal of the first frame, and a plane the object does
    /// not store between two it does is filled with background. A LABELMAP object gives its stored labels. A BINARY
    /// object gives the segment number of each frame where its bit is set; a FRACTIONAL object does the same from
    /// half of its Maximum Fractional Value up. Where segments overlap, the highest segment number stays. The
    /// volume's `diagnostics` name each of these decisions that was taken.
    public func labelVolume() -> DicomLabelVolume? {
        let pixelCount = rows.multipliedReportingOverflow(by: columns)
        guard rows > 0, columns > 0, !pixelCount.overflow, segmentationType != .unknown else { return nil }
        let usable = frames.filter { frame in
            switch frame.pixelData {
            case .labelmap(let plane):
                return plane.count == pixelCount.partialValue
            case .binary(let values), .fractional(let values, _):
                return values.count == pixelCount.partialValue && frame.segmentAttribution != .unattributed
                    && (1...Int(UInt16.max)).contains(frame.segmentNumber)
            case .uninterpreted:
                return false
            }
        }
        guard !usable.isEmpty else { return nil }
        var diagnostics: [DicomLabelVolumeDiagnostic] = []
        if usable.count != frames.count { diagnostics.append(.framesSkipped(count: frames.count - usable.count)) }

        let stack = DicomLabelVolumeStack(frames: usable, pixelCount: pixelCount.partialValue)
        diagnostics.append(contentsOf: stack.diagnostics)

        let isLabelmap = segmentationType == .labelmap
        let background = isLabelmap ? pixelPaddingValue ?? backgroundSegmentNumber.flatMap(UInt16.init(exactly:)) ?? 0 : 0
        let largest = usable.reduce(background) { largest, frame in
            max(largest, frame.pixelData.labelmapPlane?.maximum ?? UInt16(frame.segmentNumber))
        }
        let threshold = UInt8(clamping: max(1, (maximumFractionalValue + 1) / 2))
        if usable.contains(where: { $0.pixelData.maximumFractionalValue != nil }) {
            diagnostics.append(.fractionalBinarized(threshold: Int(threshold)))
        }

        let labels: DicomLabelmapPlane
        let overlapping: Int
        if largest > UInt16(UInt8.max) {
            let merged = stack.merge(UInt16.self, background: background, fractionalThreshold: threshold)
            (labels, overlapping) = (.uint16(merged.labels), merged.overlapping)
        } else {
            let merged = stack.merge(UInt8.self, background: UInt8(background), fractionalThreshold: threshold)
            (labels, overlapping) = (.uint8(merged.labels), merged.overlapping)
        }
        if overlapping > 0 { diagnostics.append(.overlappingSegments(voxelCount: overlapping)) }

        return DicomLabelVolume(columns: columns, rows: rows, planes: stack.planeCount, labels: labels,
                                geometry: stack.geometry, sourceImages: stack.sourceImages(), diagnostics: diagnostics)
    }
}

/// Which plane of the volume each frame lies on, and where the planes are.
private struct DicomLabelVolumeStack {
    /// Two positions along the normal closer than this, in mm, are one plane.
    private static let samePlaneTolerance = 1e-3
    /// A distance between planes may differ from a multiple of the spacing by this fraction of the spacing.
    private static let spacingTolerance = 0.1
    /// Planes are filled in only up to this many voxels in the volume.
    private static let maximumFilledVoxelCount = 1 << 31

    let frames: [DicomSegmentationFrame]
    let pixelCount: Int
    private(set) var planeOfFrame: [Int] = []
    private(set) var planeCount = 0
    private(set) var geometry: DicomLabelVolumeGeometry?
    private(set) var diagnostics: [DicomLabelVolumeDiagnostic] = []

    init(frames: [DicomSegmentationFrame], pixelCount: Int) {
        self.frames = frames
        self.pixelCount = pixelCount
        if !orderByPosition() { orderByFrame() }
    }

    /// The source images of each plane, each one once; empty when no frame names any.
    func sourceImages() -> [[DicomSourceImageReference]] {
        var images = [[DicomSourceImageReference]](repeating: [], count: planeCount)
        for (frame, plane) in zip(frames, planeOfFrame) {
            for reference in frame.sourceImageReferences where !images[plane].contains(reference) {
                images[plane].append(reference)
            }
        }
        return images.contains { !$0.isEmpty } ? images : []
    }

    /// The labels of every frame on its plane. A voxel two frames claim with different labels keeps the higher one
    /// and is counted once.
    func merge<Label: FixedWidthInteger & UnsignedInteger>(
        _: Label.Type, background: Label, fractionalThreshold: UInt8
    ) -> (labels: [Label], overlapping: Int) {
        var labels = [Label](repeating: background, count: planeCount * pixelCount)
        var contested: [Bool] = []
        var overlapping = 0
        labels.withUnsafeMutableBufferPointer { buffer in
            let labels = buffer
            func place<Values: Sequence>(_ values: Values, on plane: Int, label: (Values.Element) -> Label) {
                var voxel = plane * pixelCount
                for value in values {
                    defer { voxel += 1 }
                    let new = label(value)
                    guard new != background else { continue }
                    let old = labels[voxel]
                    if old == background {
                        labels[voxel] = new
                    } else if old != new {
                        if contested.isEmpty { contested = [Bool](repeating: false, count: labels.count) }
                        if !contested[voxel] {
                            contested[voxel] = true
                            overlapping += 1
                        }
                        labels[voxel] = max(old, new)
                    }
                }
            }
            for (frame, plane) in zip(frames, planeOfFrame) {
                let segment = Label(truncatingIfNeeded: frame.segmentNumber)
                switch frame.pixelData {
                case .labelmap(.uint8(let values)):
                    place(values, on: plane) { Label(truncatingIfNeeded: $0) }
                case .labelmap(.uint16(let values)):
                    place(values, on: plane) { Label(truncatingIfNeeded: $0) }
                case .binary(let values):
                    place(values, on: plane) { $0 == 0 ? background : segment }
                case .fractional:
                    place(frame.pixelData.binarized(threshold: fractionalThreshold), on: plane) {
                        $0 == 0 ? background : segment
                    }
                case .uninterpreted:
                    break
                }
            }
        }
        return (labels, overlapping)
    }

    /// Orders the planes along the normal of the first frame; false when a frame has no position or orientation.
    private mutating func orderByPosition() -> Bool {
        guard let orientation = frames.first?.geometry?.imageOrientationPatient else { return false }
        let cross = orientation.normal
        let length = (cross * cross).sum().squareRoot()
        guard length > 1e-6 else { return false }
        let normal = cross / length
        var positions: [(frame: Int, position: SIMD3<Double>, distance: Double)] = []
        var parallel = true
        for (index, frame) in frames.enumerated() {
            guard let position = frame.geometry?.imagePositionPatient,
                  let frameOrientation = frame.geometry?.imageOrientationPatient else { return false }
            let rowDifference = frameOrientation.row - orientation.row
            let columnDifference = frameOrientation.column - orientation.column
            if max((rowDifference * rowDifference).max(), (columnDifference * columnDifference).max()) > 1e-8 {
                parallel = false
            }
            positions.append((index, position, (position * normal).sum()))
        }
        positions.sort { $0.distance < $1.distance }

        // The distinct positions, in order, and the frames on each.
        var distances: [Double] = []
        var origins: [SIMD3<Double>] = []
        var distinctOfFrame = [Int](repeating: 0, count: frames.count)
        for entry in positions {
            if let last = distances.last, entry.distance - last <= Self.samePlaneTolerance {
                distinctOfFrame[entry.frame] = distances.count - 1
            } else {
                distinctOfFrame[entry.frame] = distances.count
                distances.append(entry.distance)
                origins.append(entry.position)
            }
        }
        let gaps = zip(distances.dropFirst(), distances).map { $0 - $1 }
        var planeOfDistinct = Array(distances.indices)
        if let smallest = gaps.min(), let largest = gaps.max() {
            // The spacing is the span over the number of steps, counted first in units of the smallest distance.
            let span = distances[distances.count - 1] - distances[0]
            let roughSteps = gaps.reduce(0.0) { $0 + max(1, ($1 / smallest).rounded()) }
            let spacing = span / roughSteps
            let steps = gaps.map { max(1, ($0 / spacing).rounded()) }
            let even = zip(gaps, steps).allSatisfy { abs($0 / spacing - $1) <= Self.spacingTolerance }
            let filledPlanes = steps.reduce(1.0, +)
            if even, filledPlanes * Double(pixelCount) <= Double(Self.maximumFilledVoxelCount) {
                var plane = 0
                planeOfDistinct = [0] + steps.map { step in
                    plane += Int(step)
                    return plane
                }
                let missing = plane + 1 - distances.count
                if missing > 0 { diagnostics.append(.missingPlanesFilled(count: missing)) }
            } else {
                diagnostics.append(.planesNotEvenlySpaced(minimum: smallest, maximum: largest))
            }
        }
        planeCount = (planeOfDistinct.last ?? 0) + 1
        planeOfFrame = distinctOfFrame.map { planeOfDistinct[$0] }
        if !parallel { diagnostics.append(.planesNotParallel) }

        let measures = frames.first?.geometry?.pixelMeasures
        guard let pixelSpacing = measures?.pixelSpacing,
              frames.allSatisfy({ $0.geometry?.pixelMeasures?.pixelSpacing != nil }) else {
            diagnostics.append(.frameGeometryMissing)
            return true
        }
        let alignmentTolerance = 0.01 * min(pixelSpacing.x, pixelSpacing.y)
        let aligned = zip(origins, distances).allSatisfy { origin, distance in
            let offset = origin - (origins[0] + normal * (distance - distances[0]))
            return (offset * offset).sum().squareRoot() <= max(alignmentTolerance, 1e-6)
        }
        if !aligned { diagnostics.append(.planesNotAligned) }
        let declaredSpacing = measures?.spacingBetweenSlices ?? measures?.sliceThickness ?? 0
        let spacing = planeCount > 1 ? (distances[distances.count - 1] - distances[0]) / Double(planeCount - 1)
            : declaredSpacing
        let thickness = measures?.sliceThickness
        geometry = DicomLabelVolumeGeometry(origin: origins[0], orientation: orientation, pixelSpacing: pixelSpacing,
                                            spacingBetweenPlanes: spacing,
                                            sliceThickness: thickness == spacing ? nil : thickness)
        return true
    }

    /// Without positions, the frames of one segment are its planes in the order the object stores them. A LABELMAP
    /// frame is a plane by itself.
    private mutating func orderByFrame() {
        var framesOfSegment: [Int: Int] = [:]
        planeOfFrame = frames.enumerated().map { index, frame in
            if frame.pixelData.labelmapPlane != nil { return index }
            defer { framesOfSegment[frame.segmentNumber, default: 0] += 1 }
            return framesOfSegment[frame.segmentNumber, default: 0]
        }
        planeCount = (planeOfFrame.max() ?? 0) + 1
        diagnostics.append(.frameGeometryMissing)
    }
}
