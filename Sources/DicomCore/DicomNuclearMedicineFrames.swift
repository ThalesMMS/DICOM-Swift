//
//  DicomNuclearMedicineFrames.swift
//  DicomCore
//
//  What the frames of a multi-frame Nuclear Medicine object are, by Image Type and the vectors its
//  Frame Increment Pointer names (PS3.3 C.8.4.8 and C.8.4.9): only a reconstruction stacks into
//  volumes, one for each phase when it is gated.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

public enum DicomNuclearMedicineFrames: Equatable, Sendable {
    /// `RECON TOMO`: the slices of one volume, in stored order.
    case slices
    /// `RECON GATED TOMO`: the frame indices of each phase in slice order, the phases by R-R interval and time slot.
    case phases([[Int]])
    /// `RECON GATED TOMO` whose vectors do not give every phase the same slices, once each.
    case unplacedPhases
    /// Projections, planar, dynamic, gated or whole body images: no frame is a slice.
    case notReconstructed
    /// Image Type has no value 3, or one the standard does not define.
    case undeclared

    /// Image Type (0008,0008) value 3 of the objects that are not reconstructions.
    private static let notReconstructedTypes: Set<String> = [
        "STATIC", "DYNAMIC", "GATED", "WHOLE BODY", "TOMO", "GATED TOMO"
    ]

    /// Nil for an object of another SOP Class or of a single frame.
    public init?(dataSet: DicomDataSet, sopClassUID: String, frameCount: Int) {
        let sopClassUID = sopClassUID.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "\0")))
        guard sopClassUID == DicomSOPClassGeometry.nuclearMedicineSOPClassUID, frameCount > 1 else { return nil }
        let imageType = dataSet.strings(for: 0x0008_0008)
        let kind = imageType.count > 2 ? imageType[2].trimmingCharacters(in: .whitespaces).uppercased() : ""
        switch kind {
        case "RECON TOMO":
            self = .slices
        case "RECON GATED TOMO":
            if let phases = Self.framesOfPhases(in: dataSet, frameCount: frameCount) {
                self = .phases(phases)
            } else {
                self = .unplacedPhases
            }
        default:
            self = Self.notReconstructedTypes.contains(kind) ? .notReconstructed : .undeclared
        }
    }

    /// The frames by R-R Interval Vector (0054,0060) and Time Slot Vector (0054,0070), each phase by Slice Vector
    /// (0054,0080). An object of one R-R interval may leave its vector out: a second interval would then repeat the
    /// slices of a phase. Nil when a vector does not have one value for each frame, or the phases are not the same
    /// consecutive slices.
    private static func framesOfPhases(in dataSet: DicomDataSet, frameCount: Int) -> [[Int]]? {
        struct Phase: Hashable {
            let interval: Int
            let timeSlot: Int
        }
        let slices = dataSet.ints(for: 0x0054_0080)
        let timeSlots = dataSet.ints(for: 0x0054_0070)
        let intervals = dataSet.ints(for: 0x0054_0060)
        guard slices.count == frameCount, timeSlots.count == frameCount,
              intervals.isEmpty || intervals.count == frameCount else { return nil }
        let framesByPhase = Dictionary(grouping: 0..<frameCount) { frame in
            Phase(interval: intervals.isEmpty ? 1 : intervals[frame], timeSlot: timeSlots[frame])
        }
        let phases = framesByPhase.sorted {
            ($0.key.interval, $0.key.timeSlot) < ($1.key.interval, $1.key.timeSlot)
        }.map { $0.value.sorted { slices[$0] < slices[$1] } }
        guard let first = phases.first?.map({ slices[$0] }),
              zip(first, first.dropFirst()).allSatisfy({ $1 &- $0 == 1 }),
              phases.allSatisfy({ $0.map { slices[$0] } == first }) else { return nil }
        return phases
    }
}
