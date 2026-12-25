//
//  DicomDecimalString.swift
//  DicomData
//
//  Parses DICOM decimal strings into numeric values.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation

/// Exact bounded DS/IS conversion shared by image calibration and plane validation.
package enum DicomDecimalString {
    package enum Failure: Error { case invalid, unavailable }

    package static func parse(_ string: String, vr: DicomVR = .DS) throws -> Decimal {
        guard string.utf8.count <= (vr == .IS ? 12 : 16) else { throw Failure.invalid }
        let text = string.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        let pattern = vr == .IS ? #"\A[+-]?[0-9]+\z"# : #"\A[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[Ee][+-]?[0-9]+)?\z"#
        guard text.range(of: pattern, options: .regularExpression) != nil else { throw Failure.invalid }
        let parts = text.split(whereSeparator: { $0 == "e" || $0 == "E" })
        guard var value = Decimal(string: String(parts[0]), locale: Locale(identifier: "en_US_POSIX")), !value.isNaN else {
            throw Failure.unavailable
        }
        if parts.count == 2 && value != 0 {
            guard let exponent = Int16(parts[1]) else { throw Failure.unavailable }
            var scaled = Decimal()
            guard NSDecimalMultiplyByPowerOf10(&scaled, &value, exponent, .plain) == .noError else { throw Failure.unavailable }
            value = scaled
        }
        return value
    }

    /// Whether the writer accepts every component of an encoded DS value, its padding aside: a decimal number in at
    /// most 16 bytes, or none (PS3.5 6.2). One pass over the bytes, because a contour has a value per coordinate.
    package static func isWritable(_ value: Data) -> Bool {
        value.withUnsafeBytes { bytes in
            var start = 0
            for index in 0...bytes.count where index == bytes.count || bytes[index] == 0x5C {
                guard isWritableComponent(of: bytes, from: start, to: index) else { return false }
                start = index + 1
            }
            return true
        }
    }

    private static func isWritableComponent(of bytes: UnsafeRawBufferPointer, from start: Int, to end: Int) -> Bool {
        func isPadding(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0 || (0x09...0x0D).contains(byte) }
        var position = start
        var end = end
        while position < end, isPadding(bytes[position]) { position += 1 }
        while end > position, isPadding(bytes[end - 1]) { end -= 1 }
        if position == end { return true }
        guard end - position <= 16 else { return false }
        func skipSign() { if position < end, bytes[position] == 0x2B || bytes[position] == 0x2D { position += 1 } }
        func skipDigits() -> Int {
            let first = position
            while position < end, (0x30...0x39).contains(bytes[position]) { position += 1 }
            return position - first
        }
        skipSign()
        var digits = skipDigits()
        if position < end, bytes[position] == 0x2E {
            position += 1
            digits += skipDigits()
        }
        guard digits > 0 else { return false }
        if position < end, bytes[position] == 0x45 || bytes[position] == 0x65 {
            position += 1
            let isNegative = position < end && bytes[position] == 0x2D
            skipSign()
            let first = position
            var exponent = 0
            while position < end, (0x30...0x39).contains(bytes[position]) {
                exponent = min(1000, exponent * 10 + Int(bytes[position] - 0x30))
                position += 1
            }
            // The mantissa has at most 14 digits: up to here the number is finite as a Double.
            guard position > first, isNegative || exponent <= 290 else { return false }
        }
        return position == end
    }
}
