//
//  DicomLocalDateTime.swift
//  DicomData
//
//  The date and time that a new object states for its own creation.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation

/// The date and time a new object states for its creation, for the builders of DICOM objects.
///
/// They are local time, as a DA and a TM without a Timezone Offset From UTC are read. An offset would also apply to
/// the Study and Series Date and Time that an object copies from its source.
package enum DicomLocalDateTime {
    package static func values(
        of date: Date = Date(), in timeZone: TimeZone = NSTimeZone.default
    ) -> (date: String, time: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd"
        let day = formatter.string(from: date)
        formatter.dateFormat = "HHmmss"
        return (day, formatter.string(from: date))
    }

    /// The offset of the time zone at `date` as Timezone Offset From UTC (0008,0201) states it, such as `-0300`, for
    /// an object whose dates and times are all its own.
    package static func offsetFromUTC(at date: Date, in timeZone: TimeZone = NSTimeZone.default) -> String {
        let minutes = timeZone.secondsFromGMT(for: date) / 60
        return String(format: "%@%02d%02d", minutes < 0 ? "-" : "+", abs(minutes) / 60, abs(minutes) % 60)
    }
}
