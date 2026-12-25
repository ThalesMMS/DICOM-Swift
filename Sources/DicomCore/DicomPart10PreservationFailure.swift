//
//  DicomPart10PreservationFailure.swift
//  DicomCore
//
//  A property that changed during a Part 10 metadata rewrite.
//
//  Thales Matheus Mendonça Santos — August 2026
//

/// A property that changed during a Part 10 metadata rewrite.
public enum DicomPart10PreservationFailure: Equatable, Sendable {
    /// The reopened transfer syntax differs from the source.
    case transferSyntax
    /// The dataset SOP Class differs from the source.
    case sopClassUID
    /// File Meta Information does not carry the intended SOP Class.
    case mediaStorageSOPClassUID
    /// File Meta Information does not carry the intended SOP Instance UID.
    case mediaStorageSOPInstanceUID
    /// The complete Pixel Data value differs from the source.
    case pixelData(beforeByteCount: Int?, afterByteCount: Int?)
    /// A top-level element the rewrite was not asked to change is gone or has another value, itself or in an item.
    case element(tag: Int)
    /// The source or the rewritten data set cannot be parsed whole, so its values cannot be compared.
    case unreadableDataSet
}
