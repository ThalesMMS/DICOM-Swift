//
//  DicomDataSet.swift
//  DicomData
//
//  The data set value types: the data element, the sequence item and the data set, and the typed
//  views of a value (multiplicity, UID, Person Name, age, date, time, date-time, verbatim text).
//
//  Thales Matheus Mendonça Santos — June 2026
//

import Foundation

public struct DicomVM: Equatable, Hashable, Sendable {
    public let count: Int

    public init(count: Int) {
        self.count = max(0, count)
    }

    public static let zero = DicomVM(count: 0)
    public static let one = DicomVM(count: 1)
}

public struct DicomUID: Equatable, Hashable, Sendable {
    public let rawValue: String

    public init?(_ rawValue: String) {
        let trimmed = rawValue.dicomTrimmedValue
        guard !trimmed.isEmpty else { return nil }
        self.rawValue = trimmed
    }
}

public struct DicomPersonName: Equatable, Hashable, Sendable {
    public let rawValue: String
    public let alphabetic: String
    public let ideographic: String?
    public let phonetic: String?
    public let familyName: String?
    public let givenName: String?
    public let middleName: String?
    public let namePrefix: String?
    public let nameSuffix: String?

    public init?(_ rawValue: String) {
        let trimmed = rawValue.dicomTrimmedValue
        guard !trimmed.isEmpty else { return nil }
        let representationGroups = trimmed.split(separator: "=", omittingEmptySubsequences: false).map(String.init)
        let alphabetic = representationGroups.first ?? trimmed
        let components = alphabetic.split(separator: "^", omittingEmptySubsequences: false).map(String.init)

        self.rawValue = trimmed
        self.alphabetic = alphabetic
        self.ideographic = representationGroups.count > 1 ? representationGroups[1].nilIfEmpty : nil
        self.phonetic = representationGroups.count > 2 ? representationGroups[2].nilIfEmpty : nil
        self.familyName = components[safe: 0]?.nilIfEmpty
        self.givenName = components[safe: 1]?.nilIfEmpty
        self.middleName = components[safe: 2]?.nilIfEmpty
        self.namePrefix = components[safe: 3]?.nilIfEmpty
        self.nameSuffix = components[safe: 4]?.nilIfEmpty
    }
}

public struct DicomAge: Equatable, Hashable, Sendable {
    public enum Unit: Character, Sendable {
        case days = "D"
        case weeks = "W"
        case months = "M"
        case years = "Y"
    }

    public let rawValue: String
    public let value: Int
    public let unit: Unit

    public init?(_ rawValue: String) {
        let trimmed = rawValue.dicomTrimmedValue
        guard trimmed.count == 4,
              let unitCharacter = trimmed.last,
              let unit = Unit(rawValue: unitCharacter),
              let value = Int(trimmed.prefix(3)) else {
            return nil
        }
        self.rawValue = trimmed
        self.value = value
        self.unit = unit
    }
}

/// A DA value. Reading also accepts the retired ACR-NEMA form `YYYY.MM.DD`
/// (PS3.5 Table 6.2-1, note on DA); `rawValue` is always the current
/// `YYYYMMDD` form, so a value read in the old form is written in the current
/// one (issue #3391).
public struct DicomDate: Equatable, Hashable, Sendable {
    public let rawValue: String
    public let year: Int
    public let month: Int
    public let day: Int

    public init?(_ rawValue: String) {
        var trimmed = rawValue.dicomTrimmedValue
        if trimmed.count == 10, trimmed.dropFirst(4).first == ".", trimmed.dropFirst(7).first == "." {
            trimmed.removeAll { $0 == "." }
        }
        guard trimmed.count == 8,
              let year = Int(trimmed.prefix(4)),
              let month = Int(trimmed.dropFirst(4).prefix(2)),
              let day = Int(trimmed.dropFirst(6).prefix(2)),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return nil
        }
        self.rawValue = trimmed
        self.year = year
        self.month = month
        self.day = day
    }
}

/// A TM value. Reading also accepts the retired ACR-NEMA form
/// `HH:MM[:SS[.F]]` (PS3.5 Table 6.2-1, note on TM); `rawValue` is always the
/// current form without colons (issue #3391).
public struct DicomTime: Equatable, Hashable, Sendable {
    public let rawValue: String
    public let hour: Int
    public let minute: Int?
    public let second: Int?
    public let fractionalSeconds: Double?

    public init?(_ rawValue: String) {
        var trimmed = rawValue.dicomTrimmedValue
        if trimmed.count >= 5, trimmed.dropFirst(2).first == ":", trimmed.last != ":",
           trimmed.count == 5 || trimmed.dropFirst(5).first == ":" {
            trimmed.removeAll { $0 == ":" }
        }
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let digits = String(parts[0])
        guard digits.count >= 2,
              digits.count <= 6,
              digits.count % 2 == 0,
              let hour = Int(digits.prefix(2)),
              (0...23).contains(hour) else {
            return nil
        }

        let minute: Int?
        if digits.count >= 4 {
            guard let parsed = Int(digits.dropFirst(2).prefix(2)), (0...59).contains(parsed) else {
                return nil
            }
            minute = parsed
        } else {
            minute = nil
        }

        let second: Int?
        if digits.count == 6 {
            guard let parsed = Int(digits.dropFirst(4).prefix(2)), (0...60).contains(parsed) else {
                return nil
            }
            second = parsed
        } else {
            second = nil
        }

        let fractionalSeconds: Double?
        if parts.count == 2 {
            let fractionDigits = String(parts[1])
            guard !fractionDigits.isEmpty,
                  fractionDigits.allSatisfy({ $0.isNumber }),
                  let parsed = Double("0." + fractionDigits) else {
                return nil
            }
            fractionalSeconds = parsed
        } else {
            fractionalSeconds = nil
        }

        self.rawValue = trimmed
        self.hour = hour
        self.minute = minute
        self.second = second
        self.fractionalSeconds = fractionalSeconds
    }
}

/// A DT value, at any precision PS3.5 allows: `YYYY[MM[DD[HH[MM[SS[.F]]]]]][&ZZXX]`.
public struct DicomDateTime: Equatable, Hashable, Sendable {
    public let rawValue: String
    public let year: Int
    public let month: Int?
    /// The calendar date, nil when the value stops at the year or the month.
    public let date: DicomDate?
    public let time: DicomTime?
    public let timeZoneOffsetMinutes: Int?

    public init?(_ rawValue: String) {
        let trimmed = rawValue.dicomTrimmedValue

        let zone: String?
        let body: String
        let suffix = trimmed.suffix(5)
        if suffix.count == 5, suffix.first == "+" || suffix.first == "-",
           suffix.dropFirst().allSatisfy({ $0.isNumber }) {
            zone = String(suffix)
            body = String(trimmed.dropLast(5))
        } else {
            zone = nil
            body = trimmed
        }

        let dateBody = body.prefix(8)
        guard [4, 6, 8].contains(dateBody.count), dateBody.allSatisfy({ $0.isASCII && $0.isNumber }),
              let year = Int(dateBody.prefix(4)) else { return nil }
        let month: Int?
        if dateBody.count >= 6 {
            guard let parsed = Int(dateBody.dropFirst(4).prefix(2)), (1...12).contains(parsed) else { return nil }
            month = parsed
        } else {
            month = nil
        }
        let date: DicomDate?
        if dateBody.count == 8 {
            guard let parsed = DicomDate(String(dateBody)) else { return nil }
            date = parsed
        } else {
            date = nil
        }
        // The ACR-NEMA colons belong to TM alone; DT never had them.
        let timeBody = String(body.dropFirst(8))
        let time = timeBody.isEmpty || timeBody.contains(":") ? nil : DicomTime(timeBody)
        if !timeBody.isEmpty && time == nil {
            return nil
        }

        let offsetMinutes: Int?
        if let zone {
            let sign = zone.first == "-" ? -1 : 1
            guard let hours = Int(zone.dropFirst().prefix(2)),
                  let minutes = Int(zone.dropFirst(3).prefix(2)),
                  (0...23).contains(hours),
                  (0...59).contains(minutes) else {
                return nil
            }
            offsetMinutes = sign * (hours * 60 + minutes)
        } else {
            offsetMinutes = nil
        }

        self.rawValue = trimmed
        self.year = year
        self.month = month
        self.date = date
        self.time = time
        self.timeZoneOffsetMinutes = offsetMinutes
    }
}

/// A value as the data set holds it. OB, OW, OV and UN are views of the bytes they were read from; the numeric
/// VRs, OF, OD and OL included, are decoded into one array of `Double`, `Int` or `UInt`, so a 64 MiB OF or OL value
/// costs about 130 MiB and an OD value about 66 MiB (release build, synthetic data, issue #3422).
///
/// There is no case that references a large OF, OD or OL value in its file by offset and length, by decision
/// (issue #3422): such a case would reach every exhaustive switch over this enum, in this package and in its
/// users, and each of them (writers, JSON and XML codecs, validators, comparison) would need the file to still be
/// there and unchanged to produce the value. The pixels, which are the large values a metadata read meets, are
/// already left unread: Pixel Data always, Float and Double Float Pixel Data on request
/// (`skippingFloatingPointPixelData`). What remains is surface, tractography and long LUT data at twice its size
/// at most, for the lifetime of the data set.
public indirect enum DicomDataValue: Equatable, Sendable {
    case empty
    case strings([String])
    case signedIntegers([Int])
    case unsignedIntegers([UInt])
    case floats([Double])
    case bytes(Data)
    case sequence([DicomSequenceItem])

    public var vm: DicomVM {
        switch self {
        case .empty:
            return .zero
        case .strings(let values):
            return DicomVM(count: values.count)
        case .signedIntegers(let values):
            return DicomVM(count: values.count)
        case .unsignedIntegers(let values):
            return DicomVM(count: values.count)
        case .floats(let values):
            return DicomVM(count: values.count)
        case .bytes(let data):
            return data.isEmpty ? .zero : .one
        case .sequence(let items):
            return DicomVM(count: items.count)
        }
    }
}

/// The bytes a text element was read from, kept when its value cannot be
/// written back in the data set's declared Specific Character Set (issue
/// #3255): a declaration this toolkit cannot encode, such as
/// `ISO_2022_IR_6`, or characters outside the declared repertoire. A DS value
/// the writer refuses, such as a number longer than 16 bytes or one with a
/// decimal comma, keeps its bytes too (issue #4417). While the
/// element still holds `value`, the writer emits `bytes` unchanged instead of
/// refusing the whole data set; a new value is validated as usual.
public struct DicomVerbatimText: Equatable, Sendable {
    public let bytes: Data
    public let value: DicomDataValue

    public init(bytes: Data, value: DicomDataValue) {
        self.bytes = bytes
        self.value = value
    }
}

extension DicomVerbatimText {
    /// The text VRs whose values are written in the declared character set.
    package static let extendedTextVRs: Set<DicomVR> = [.SH, .LO, .PN, .LT, .ST, .UC, .UT]

    /// The verbatim bytes to keep for a decoded text value, or nil when the
    /// writer can encode the value itself. Values that are plain ASCII under a
    /// declaration this toolkit encodes cost one scan of the bytes.
    package static func capture(tag: Int, vr: DicomVR, bytes: Data, value: DicomDataValue,
                                characterSet: DicomSpecificCharacterSet) -> DicomVerbatimText? {
        if vr == .DS {
            guard case .strings = value, !DicomDecimalString.isWritable(bytes) else { return nil }
            return DicomVerbatimText(bytes: bytes, value: value)
        }
        // File meta information is always in the default repertoire (PS3.10 7.1).
        guard tag >> 16 != 0x0002, extendedTextVRs.contains(vr), case .strings(let values) = value else { return nil }
        // So is a Private Creator, whatever the data set declares (PS3.5 7.8.1): the bytes of one that is not in it
        // are kept (issue #4573).
        let characterSet: DicomSpecificCharacterSet = DicomPrivateDictionary.isCreatorTag(tag) ? .defaultCharacterSet : characterSet
        let nonASCII = bytes.contains { $0 >= 0x80 || $0 == 0x1B }
        guard nonASCII || (try? characterSet.validateDeclaration()) == nil else { return nil }
        guard (try? characterSet.encodeValidated(values.joined(separator: "\\"), vr: vr)) == nil else { return nil }
        return DicomVerbatimText(bytes: bytes, value: value)
    }
}

public struct DicomDataElement: Equatable, Sendable {
    public let tag: Int
    public let vr: DicomVR
    public let name: String?
    public let value: DicomDataValue
    /// Set only by the reader, for a text value it could decode but not
    /// re-encode under the declared character set or the rules of DS.
    public let verbatimText: DicomVerbatimText?
    /// Set only by the reader, for an OB or OW value outside the root Pixel Data that was encoded with undefined length
    /// as a run of fragment items (a private element such as Bioclinica's (7FE1,1060), or the image of an icon).
    /// `value` holds the item stream with its Sequence Delimitation Item, opaque, as encapsulated Pixel Data is held,
    /// and the writer emits it with undefined length again (issue #3343).
    public let hasUndefinedLengthFragments: Bool

    public init(tag: Int, vr: DicomVR, value: DicomDataValue, name: String? = nil,
                verbatimText: DicomVerbatimText? = nil, hasUndefinedLengthFragments: Bool = false) {
        self.tag = tag
        self.vr = vr
        self.name = name
        self.value = value
        self.verbatimText = verbatimText
        self.hasUndefinedLengthFragments = hasUndefinedLengthFragments
    }

    public var group: Int {
        (tag >> 16) & 0xFFFF
    }

    public var element: Int {
        tag & 0xFFFF
    }

    /// PS3.5 7.1: an odd group is private, except 0001, 0003, 0005, 0007 and FFFF, which may not be used.
    /// De-identification removes every odd group with its own rule.
    public var isPrivate: Bool {
        (group & 1) == 1 && group > 0x0007 && group != 0xFFFF
    }

    public var vm: DicomVM {
        if vr == .SQ { return .one }
        if [.OB, .OD, .OF, .OL, .OV, .OW, .UN].contains(vr) { return value.vm.count == 0 ? .zero : .one }
        return value.vm
    }

    public var stringValue: String? {
        stringValues.first
    }

    public var stringValues: [String] {
        switch value {
        case .empty:
            return []
        case .strings(let values):
            return values
        case .signedIntegers(let values):
            return values.map { String($0) }
        case .unsignedIntegers(let values):
            return values.map { String($0) }
        case .floats(let values):
            return values.map { String($0) }
        case .bytes:
            return []
        case .sequence:
            return []
        }
    }

    public var intValue: Int? {
        intValues.first
    }

    public var intValues: [Int] {
        switch value {
        case .signedIntegers(let values):
            return values
        case .unsignedIntegers(let values):
            return values.compactMap { Int(exactly: $0) }
        default:
            return stringValues.compactMap { Int($0.dicomTrimmedValue) }
        }
    }

    public var floatValue: Double? {
        floatValues.first
    }

    public var floatValues: [Double] {
        switch value {
        case .floats(let values):
            return values
        default:
            return stringValues.compactMap { Double($0.dicomTrimmedValue) }
        }
    }

    public var dateValue: DicomDate? {
        stringValue.flatMap(DicomDate.init)
    }

    public var timeValue: DicomTime? {
        stringValue.flatMap(DicomTime.init)
    }

    public var dateTimeValue: DicomDateTime? {
        stringValue.flatMap(DicomDateTime.init)
    }

    public var personNameValue: DicomPersonName? {
        stringValue.flatMap(DicomPersonName.init)
    }

    public var uidValue: DicomUID? {
        stringValue.flatMap(DicomUID.init)
    }

    public var ageValue: DicomAge? {
        stringValue.flatMap(DicomAge.init)
    }

    public var decimalStringValue: Double? {
        floatValue
    }

    public var decimalStringValues: [Double] {
        floatValues
    }

    public var integerStringValue: Int? {
        intValue
    }

    public var integerStringValues: [Int] {
        intValues
    }

    public var sequenceItems: [DicomSequenceItem] {
        if case .sequence(let items) = value {
            return items
        }
        return []
    }

    public var bytesValue: Data? {
        if case .bytes(let data) = value {
            return data
        }
        return nil
    }
}

public struct DicomSequenceItem: Equatable, Sendable {
    public let dataSet: DicomDataSet

    public init(dataSet: DicomDataSet) {
        self.dataSet = dataSet
    }

    public subscript(tag: Int) -> DicomDataElement? {
        dataSet.element(for: tag)
    }

    public subscript(tag: DicomTag) -> DicomDataElement? {
        dataSet.element(for: tag)
    }
}

public struct DicomDataSet: Equatable, Sendable {
    private var elementsByTag: [Int: DicomDataElement]

    public init(elements: [DicomDataElement] = []) {
        var storage: [Int: DicomDataElement] = [:]
        for element in elements {
            storage[element.tag] = element
        }
        self.elementsByTag = storage
    }

    public var elements: [DicomDataElement] {
        elementsByTag.keys.sorted().compactMap { elementsByTag[$0] }
    }

    public var count: Int {
        elementsByTag.count
    }

    public var isEmpty: Bool {
        elementsByTag.isEmpty
    }

    public subscript(tag: Int) -> DicomDataElement? {
        element(for: tag)
    }

    public subscript(tag: DicomTag) -> DicomDataElement? {
        element(for: tag)
    }

    public func contains(_ tag: Int) -> Bool {
        elementsByTag[tag] != nil
    }

    public func contains(_ tag: DicomTag) -> Bool {
        contains(tag.rawValue)
    }

    public mutating func set(_ element: DicomDataElement) {
        elementsByTag[element.tag] = element
    }

    public func setting(_ element: DicomDataElement) -> DicomDataSet {
        var copy = self
        copy.set(element)
        return copy
    }

    public mutating func remove(_ tag: Int) {
        elementsByTag.removeValue(forKey: tag)
    }

    public mutating func remove(_ tag: DicomTag) {
        remove(tag.rawValue)
    }

    public func removing(_ tag: Int) -> DicomDataSet {
        var copy = self
        copy.remove(tag)
        return copy
    }

    public func removing(_ tag: DicomTag) -> DicomDataSet {
        removing(tag.rawValue)
    }

    public func element(for tag: Int) -> DicomDataElement? {
        elementsByTag[tag]
    }

    public func element(for tag: DicomTag) -> DicomDataElement? {
        element(for: tag.rawValue)
    }

    public func vm(for tag: Int) -> DicomVM? {
        element(for: tag)?.vm
    }

    public func vm(for tag: DicomTag) -> DicomVM? {
        vm(for: tag.rawValue)
    }

    public func string(for tag: Int) -> String? {
        element(for: tag)?.stringValue
    }

    public func string(for tag: DicomTag) -> String? {
        string(for: tag.rawValue)
    }

    public func strings(for tag: Int) -> [String] {
        element(for: tag)?.stringValues ?? []
    }

    public func strings(for tag: DicomTag) -> [String] {
        strings(for: tag.rawValue)
    }

    public func int(for tag: Int) -> Int? {
        element(for: tag)?.intValue
    }

    public func int(for tag: DicomTag) -> Int? {
        int(for: tag.rawValue)
    }

    public func ints(for tag: Int) -> [Int] {
        element(for: tag)?.intValues ?? []
    }

    public func ints(for tag: DicomTag) -> [Int] {
        ints(for: tag.rawValue)
    }

    public func float(for tag: Int) -> Double? {
        element(for: tag)?.floatValue
    }

    public func float(for tag: DicomTag) -> Double? {
        float(for: tag.rawValue)
    }

    public func floats(for tag: Int) -> [Double] {
        element(for: tag)?.floatValues ?? []
    }

    public func floats(for tag: DicomTag) -> [Double] {
        floats(for: tag.rawValue)
    }

    /// The numbers of an element that holds coordinates, or none when one of its values is not a number: `floats(for:)`
    /// leaves out that value alone, and the ones after it would form other points.
    package func coordinates(for tag: Int) -> [Double] {
        guard let element = element(for: tag) else { return [] }
        let values = element.floatValues
        return values.count == element.value.vm.count ? values : []
    }

    /// `coordinates(for:)` for an element that holds sample positions.
    package func integerCoordinates(for tag: Int) -> [Int] {
        guard let element = element(for: tag) else { return [] }
        let values = element.intValues
        return values.count == element.value.vm.count ? values : []
    }

    /// `coordinates(for:)` for an element that holds dates and times.
    package func dateTimeCoordinates(for tag: Int) -> [DicomDateTime] {
        let texts = strings(for: tag)
        let values = texts.compactMap { DicomDateTime($0) }
        return values.count == texts.count ? values : []
    }

    public func date(for tag: Int) -> DicomDate? {
        element(for: tag)?.dateValue
    }

    public func date(for tag: DicomTag) -> DicomDate? {
        date(for: tag.rawValue)
    }

    public func time(for tag: Int) -> DicomTime? {
        element(for: tag)?.timeValue
    }

    public func time(for tag: DicomTag) -> DicomTime? {
        time(for: tag.rawValue)
    }

    public func dateTime(for tag: Int) -> DicomDateTime? {
        element(for: tag)?.dateTimeValue
    }

    public func dateTime(for tag: DicomTag) -> DicomDateTime? {
        dateTime(for: tag.rawValue)
    }

    public func personName(for tag: Int) -> DicomPersonName? {
        element(for: tag)?.personNameValue
    }

    public func personName(for tag: DicomTag) -> DicomPersonName? {
        personName(for: tag.rawValue)
    }

    public func uid(for tag: Int) -> DicomUID? {
        element(for: tag)?.uidValue
    }

    public func uid(for tag: DicomTag) -> DicomUID? {
        uid(for: tag.rawValue)
    }

    public func age(for tag: Int) -> DicomAge? {
        element(for: tag)?.ageValue
    }

    public func age(for tag: DicomTag) -> DicomAge? {
        age(for: tag.rawValue)
    }

    public func decimalString(for tag: Int) -> Double? {
        element(for: tag)?.decimalStringValue
    }

    public func decimalString(for tag: DicomTag) -> Double? {
        decimalString(for: tag.rawValue)
    }

    public func decimalStrings(for tag: Int) -> [Double] {
        element(for: tag)?.decimalStringValues ?? []
    }

    public func decimalStrings(for tag: DicomTag) -> [Double] {
        decimalStrings(for: tag.rawValue)
    }

    public func integerString(for tag: Int) -> Int? {
        element(for: tag)?.integerStringValue
    }

    public func integerString(for tag: DicomTag) -> Int? {
        integerString(for: tag.rawValue)
    }

    public func integerStrings(for tag: Int) -> [Int] {
        element(for: tag)?.integerStringValues ?? []
    }

    public func integerStrings(for tag: DicomTag) -> [Int] {
        integerStrings(for: tag.rawValue)
    }

    public func sequenceItems(for tag: Int) -> [DicomSequenceItem] {
        element(for: tag)?.sequenceItems ?? []
    }

    public func sequenceItems(for tag: DicomTag) -> [DicomSequenceItem] {
        sequenceItems(for: tag.rawValue)
    }

    /// The frames that Number of Frames (0028,0008) declares: 1 when the element is absent, empty or only spaces, nil
    /// when its value is not one positive whole number. The import and the frame index both count by it (issue #4419).
    public var declaredNumberOfFrames: Int? {
        guard let element = element(for: .numberOfFrames) else { return 1 }
        switch element.value {
        case .empty: return 1
        case .bytes(let bytes): return bytes.isEmpty ? 1 : nil
        case .floats, .sequence: return nil
        case .strings, .signedIntegers, .unsignedIntegers:
            let text = element.stringValues.map { $0.dicomTrimmedValue }.joined(separator: "\\")
            guard !text.isEmpty else { return 1 }
            return Int(text).flatMap { $0 > 0 ? $0 : nil }
        }
    }
}

public extension DicomVR {
    init?(code: String) {
        let bytes = Array(code.utf8)
        guard bytes.count == 2 else { return nil }
        let rawValue = Int(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        self.init(rawValue: rawValue)
    }

    var code: String {
        guard self != .unknown else { return "UN" }
        let high = UInt8((rawValue >> 8) & 0xFF)
        let low = UInt8(rawValue & 0xFF)
        return String(bytes: [high, low], encoding: .ascii) ?? "UN"
    }
}

extension String {
    fileprivate var dicomTrimmedValue: String {
        trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
    }

    package var dicomMultiValues: [String] {
        let trimmed = dicomTrimmedValue
        guard !trimmed.isEmpty else { return [] }
        return trimmed
            .split(separator: "\\", omittingEmptySubsequences: false)
            .map { String($0).dicomTrimmedValue }
    }

    fileprivate var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
