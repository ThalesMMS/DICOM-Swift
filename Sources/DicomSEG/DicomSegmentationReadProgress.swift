//
//  DicomSegmentationReadProgress.swift
//  DicomSEG
//
//  What a long read of a segmentation reports and asks: how much of its frames is decoded, and whether to stop.
//
//  Thales Matheus Mendonça Santos — December 2026
//

/// Reported and asked while the frames of a segmentation are decoded and checked: a binary object of many
/// segments holds thousands of frames. `report` gets the fraction done, from 0 to 1; when `isCancelled` answers
/// true the read stops with `CancellationError`.
public struct DicomSegmentationReadProgress: Sendable {
    public let isCancelled: @Sendable () -> Bool
    public let report: @Sendable (Double) -> Void

    public init(isCancelled: @escaping @Sendable () -> Bool = { false },
                report: @escaping @Sendable (Double) -> Void = { _ in }) {
        self.isCancelled = isCancelled
        self.report = report
    }

    /// Asks whether to stop, and reports `done` of `total` steps about every hundredth of them.
    func step(_ done: Int, of total: Int) throws {
        if isCancelled() { throw CancellationError() }
        let every = max(1, total / 100)
        if done % every == 0 { report(Double(done) / Double(max(1, total))) }
    }
}
