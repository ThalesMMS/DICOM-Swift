//
//  DicomDisplayTransform.swift
//  DicomCore
//
//  Why one VOI LUT Sequence item was rejected (issue #1865 phase A). The silent profile path simply
//  drops such items; this names the defect so a caller can log or surface it without failing the
//  whole decode.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import Foundation

public enum DicomPresentationLUTShape: String, Equatable, Hashable, Sendable {
    case identity = "IDENTITY"
    case inverse = "INVERSE"

    public init?(dicomValue: String?) {
        guard let normalized = dicomValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased(),
              !normalized.isEmpty else {
            return nil
        }
        self.init(rawValue: normalized)
    }
}

public struct DicomLUTDescriptor: Equatable, Hashable, Sendable {
    public let storedEntryCount: Int
    public let firstMappedValue: Int
    public let bitsPerEntry: Int

    public var entryCount: Int {
        storedEntryCount == 0 ? 65_536 : storedEntryCount
    }

    public init?(storedEntryCount: Int, firstMappedValue: Int, bitsPerEntry: Int) {
        guard storedEntryCount >= 0, bitsPerEntry > 0 else { return nil }
        self.storedEntryCount = storedEntryCount
        self.firstMappedValue = firstMappedValue
        self.bitsPerEntry = bitsPerEntry
    }

    func clampedIndex(for inputValue: Int, availableEntryCount: Int) -> Int? {
        guard availableEntryCount > 0 else { return nil }
        let (requestedIndex, overflow) = inputValue.subtractingReportingOverflow(firstMappedValue)
        if overflow { return inputValue < 0 ? 0 : availableEntryCount - 1 }
        return min(max(requestedIndex, 0), availableEntryCount - 1)
    }
}

public struct DicomLookupTable: Equatable, Sendable {
    public let descriptor: DicomLUTDescriptor
    public let explanation: String?
    public let lutType: String?
    public let data: [UInt16]

    public init(descriptor: DicomLUTDescriptor,
                explanation: String?,
                lutType: String?,
                data: [UInt16]) {
        self.descriptor = descriptor
        self.explanation = explanation
        self.lutType = lutType
        self.data = data
    }

    public func value(for inputValue: Int) -> UInt16? {
        guard let index = descriptor.clampedIndex(for: inputValue, availableEntryCount: data.count) else {
            return nil
        }
        return data[index]
    }

    public func normalizedValue(for inputValue: Int) -> Double? {
        guard let value = value(for: inputValue) else { return nil }
        let outputBits = min(max(descriptor.bitsPerEntry, 1), 16)
        let maximum = Double((1 << outputBits) - 1)
        guard maximum > 0 else { return nil }
        return min(max(Double(value) / maximum, 0.0), 1.0)
    }
}

/// Why one VOI LUT Sequence item was rejected (issue #1865 phase A). The
/// silent profile path simply drops such items; this names the defect so a
/// caller can log or surface it without failing the whole decode.
public enum DicomVOILUTValidationError: Error, Equatable, Sendable {
    /// The item carries no LUT Descriptor (0028,3002).
    case missingDescriptor
    /// The descriptor has fewer than three values, a negative entry count,
    /// or a non-positive bit depth.
    case malformedDescriptor([Int])
    /// Bits per entry outside the 8...16 range this build can apply.
    case unsupportedBitsPerEntry(Int)
    /// The item carries no LUT Data (0028,3006), or it parsed to nothing.
    case emptyData
    /// LUT Data holds fewer entries than the descriptor declares.
    case entryCountShortfall(declared: Int, actual: Int)
}

enum DicomVOILUTValidator {
    static func validate(
        items: [DicomSequenceItem],
        littleEndian: Bool
    ) -> (accepted: [DicomLookupTable], rejected: [DicomVOILUTValidationError]) {
        var accepted: [DicomLookupTable] = []
        var rejected: [DicomVOILUTValidationError] = []
        for item in items {
            do {
                accepted.append(try table(from: item.dataSet, littleEndian: littleEndian))
            } catch let error as DicomVOILUTValidationError {
                rejected.append(error)
            } catch {
                rejected.append(.emptyData)
            }
        }
        return (accepted, rejected)
    }

    private static func table(
        from dataSet: DicomDataSet,
        littleEndian: Bool
    ) throws -> DicomLookupTable {
        guard let descriptorValues = dataSet.element(for: .lutDescriptor)?.intValues else {
            throw DicomVOILUTValidationError.missingDescriptor
        }
        guard descriptorValues.count >= 3,
              let descriptor = DicomLUTDescriptor(
                storedEntryCount: descriptorValues[0],
                firstMappedValue: descriptorValues[1],
                bitsPerEntry: descriptorValues[2]
              ) else {
            throw DicomVOILUTValidationError.malformedDescriptor(descriptorValues)
        }
        guard (8...16).contains(descriptor.bitsPerEntry) else {
            throw DicomVOILUTValidationError.unsupportedBitsPerEntry(descriptor.bitsPerEntry)
        }
        guard let element = dataSet.element(for: .lutData) else {
            throw DicomVOILUTValidationError.emptyData
        }
        let data = values(from: element, descriptor: descriptor, littleEndian: littleEndian)
        guard !data.isEmpty else {
            throw DicomVOILUTValidationError.emptyData
        }
        guard data.count >= descriptor.entryCount else {
            throw DicomVOILUTValidationError.entryCountShortfall(
                declared: descriptor.entryCount,
                actual: data.count
            )
        }
        return DicomLookupTable(
            descriptor: descriptor,
            explanation: dataSet.string(for: .lutExplanation)?.nilIfBlank,
            lutType: nil,
            data: data
        )
    }

    static func values(
        from element: DicomDataElement,
        descriptor: DicomLUTDescriptor,
        littleEndian: Bool
    ) -> [UInt16] {
        let entryLimit = descriptor.entryCount
        switch element.value {
        case .unsignedIntegers(let values):
            return values.lazy.prefix(entryLimit).compactMap(UInt16.init(exactly:))
        case .signedIntegers(let values):
            return values.lazy.prefix(entryLimit).map { UInt16(truncatingIfNeeded: $0) }
        case .bytes(let data):
            if descriptor.bitsPerEntry == 8 {
                if data.count >= entryLimit * MemoryLayout<UInt16>.size {
                    let lowByteOffset = littleEndian ? 0 : 1
                    let highByteOffset = littleEndian ? 1 : 0
                    let usesOneWordPerEntry = (0..<entryLimit).allSatisfy {
                        data[$0 * MemoryLayout<UInt16>.size + highByteOffset] == 0
                    }
                    if usesOneWordPerEntry {
                        return (0..<entryLimit).map {
                            UInt16(data[$0 * MemoryLayout<UInt16>.size + lowByteOffset])
                        }
                    }
                }
                return data.lazy.prefix(entryLimit).map(UInt16.init)
            }
            return Data(data.prefix(entryLimit * MemoryLayout<UInt16>.size))
                .readUInt16Values(littleEndian: littleEndian)
        default:
            return element.stringValues.lazy.prefix(entryLimit).compactMap {
                UInt16($0.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }
}

public enum DicomDisplayWindowSource: Equatable, Hashable, Sendable {
    case dicom(index: Int)
    case preset(MedicalPreset)
    case autoPercentile(lower: Double, upper: Double)
}

public struct DicomDisplayWindow: Equatable, Hashable, Sendable {
    public let settings: WindowSettings
    public let explanation: String?
    public let source: DicomDisplayWindowSource

    public init(settings: WindowSettings,
                explanation: String?,
                source: DicomDisplayWindowSource) {
        self.settings = settings
        self.explanation = explanation
        self.source = source
    }
}

/// VOI LUT Function (0028,1056), how a window maps values to grays (PS3.3 C.11.2.1.3).
public enum DicomVOILUTFunction: String, Hashable, Sendable {
    case linear = "LINEAR"
    case linearExact = "LINEAR_EXACT"
    case sigmoid = "SIGMOID"

    /// Absent or unknown means LINEAR.
    init(dicomValue: String?) {
        self = dicomValue.flatMap {
            Self(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
        } ?? .linear
    }
}

public enum DicomDisplaySelection: Equatable, Hashable, Sendable {
    case window(index: Int)
    case voiLUT(index: Int)
    case preset(MedicalPreset)
    case customWindow(WindowSettings)
}

public struct DicomDisplayTransformProfile: Equatable, Sendable {
    public let rescaleParameters: RescaleParameters
    public let rescaleType: String?
    public let modalityLUTs: [DicomLookupTable]
    public let windows: [DicomDisplayWindow]
    public let voiLUTs: [DicomLookupTable]
    public let presentationLUT: DicomLookupTable?
    public let presentationLUTShape: DicomPresentationLUTShape?
    public let photometricInterpretation: String
    public let suggestedPresets: [MedicalPreset]
    /// The profile presents an image under a presentation state, whose Presentation LUT alone decides the inversion
    /// (PS3.3 C.11.6.1.2, issue #4254).
    public let presentationStateApplied: Bool
    /// The function of `windows`.
    public let voiLUTFunction: DicomVOILUTFunction
    /// The function of a window the operator sets, a preset included: LINEAR in the place of a VOI LUT, else the
    /// function of the image, as in the viewer.
    public let manualWindowFunction: DicomVOILUTFunction

    public init(rescaleParameters: RescaleParameters = RescaleParameters(intercept: 0, slope: 1),
                rescaleType: String? = nil,
                modalityLUTs: [DicomLookupTable] = [],
                windows: [DicomDisplayWindow] = [],
                voiLUTs: [DicomLookupTable] = [],
                presentationLUTShape: DicomPresentationLUTShape? = nil,
                photometricInterpretation: String = "MONOCHROME2",
                suggestedPresets: [MedicalPreset] = [],
                presentationLUT: DicomLookupTable? = nil,
                presentationStateApplied: Bool = false,
                voiLUTFunction: DicomVOILUTFunction = .linear,
                manualWindowFunction: DicomVOILUTFunction? = nil) {
        self.voiLUTFunction = voiLUTFunction
        self.manualWindowFunction = manualWindowFunction ?? (voiLUTs.isEmpty ? voiLUTFunction : .linear)
        self.presentationLUT = presentationLUT
        self.presentationStateApplied = presentationStateApplied
        self.rescaleParameters = rescaleParameters
        self.rescaleType = rescaleType
        self.modalityLUTs = modalityLUTs
        self.windows = windows
        self.voiLUTs = voiLUTs
        self.presentationLUTShape = presentationLUTShape
        self.photometricInterpretation = photometricInterpretation
        self.suggestedPresets = suggestedPresets
    }

    public static let identity = DicomDisplayTransformProfile()

    public var isMonochrome1: Bool {
        photometricInterpretation.uppercased() == "MONOCHROME1"
    }

    /// The inversion the photometric interpretation of the image asks for.
    private var isPhotometricInverted: Bool {
        isMonochrome1 && !presentationStateApplied
    }

    /// In an image, INVERSE states the inversion that MONOCHROME1 already asks for (PS3.3 C.8.11.3.1.2 requires the
    /// pair), so the two do not cancel out.
    public var isPresentationInverted: Bool {
        isPhotometricInverted || presentationLUTShape == .inverse
    }

    public var defaultSelection: DicomDisplaySelection? {
        if !voiLUTs.isEmpty {
            return .voiLUT(index: 0)
        }
        if !windows.isEmpty {
            return .window(index: 0)
        }
        return nil
    }

    public func modalityValue(forStoredPixelValue storedValue: Double) -> Double {
        if let lut = modalityLUTs.first,
           let input = Int(exactly: storedValue.rounded()),
           let mapped = lut.value(for: input) {
            return Double(mapped)
        }
        return rescaleParameters.apply(to: storedValue)
    }

    public func displayValue(forStoredPixelValue storedValue: Double,
                             selection: DicomDisplaySelection? = nil) -> UInt8? {
        let selected = selection ?? defaultSelection
        let modalityValue = modalityValue(forStoredPixelValue: storedValue)
        let normalized: Double?
        var function = DicomVOILUTFunction.linear
        var window: WindowSettings?

        switch selected {
        case .window(let index):
            function = voiLUTFunction
            window = windows.indices.contains(index) ? windows[index].settings : nil
            normalized = window.flatMap { Self.normalizedWindowValue(modalityValue, settings: $0, function: function) }
        case .voiLUT(let index):
            // `Int(_:)` traps on a non-finite or out-of-range value (#3326).
            normalized = voiLUTs.indices.contains(index)
                ? Int(exactly: modalityValue.rounded()).flatMap { voiLUTs[index].normalizedValue(for: $0) }
                : nil
        case .preset(let preset):
            function = manualWindowFunction
            window = DCMWindowingProcessor.getPresetValuesV2(preset: preset)
            normalized = window.flatMap { Self.normalizedWindowValue(modalityValue, settings: $0, function: function) }
        case .customWindow(let settings):
            function = manualWindowFunction
            window = settings
            normalized = Self.normalizedWindowValue(modalityValue, settings: settings, function: function)
        case nil:
            normalized = nil
        }

        guard let normalized else { return nil }
        if let lut = presentationLUT {
            guard !lut.data.isEmpty else { return nil }
            let lastIndex = Double(lut.data.count - 1)
            let scaled = min(max(normalized, 0), 1) * lastIndex
            let index = Int((isPhotometricInverted ? lastIndex - scaled : scaled).rounded())
            let maximum = (1 << min(lut.descriptor.bitsPerEntry, 16)) - 1
            return UInt8((min(Int(lut.data[index]), maximum) * 255) / maximum)
        }
        let byte: UInt8
        if let window, function != .linear {
            byte = Self.gray(modalityValue, settings: window, function: function)
        } else {
            byte = UInt8(Int(min(max(normalized, 0.0), 1.0) * 255.0))
        }
        return isPresentationInverted ? 255 - byte : byte
    }

    private static func normalizedWindowValue(
        _ value: Double, settings: WindowSettings, function: DicomVOILUTFunction
    ) -> Double? {
        guard value.isFinite, settings.isValid else { return nil }
        switch function {
        case .linearExact:
            return min(max((value - (settings.center - settings.width / 2)) / settings.width, 0), 1)
        case .sigmoid:
            return 1 / (1 + exp(-4 * (value - settings.center) / settings.width))
        case .linear:
            if settings.width <= 1 {
                return value <= settings.center - 0.5 ? 0 : 1
            }
            let lower = settings.center - 0.5 - (settings.width - 1) / 2
            return min(max((value - lower) / (settings.width - 1), 0), 1)
        }
    }

    /// The gray of LINEAR_EXACT and SIGMOID in the viewer's single precision and truncation, so that the film and the
    /// screen have the same bytes (issue #4258).
    private static func gray(_ value: Double, settings: WindowSettings, function: DicomVOILUTFunction) -> UInt8 {
        let value = Float(value), center = Float(settings.center), width = Float(settings.width)
        let normalized: Float
        if function == .sigmoid {
            normalized = 1 / (1 + exp(-4 * (value - center) / width))
        } else {
            // The vector division of the viewer multiplies by the reciprocal, which differs in the last bit.
            normalized = (value - (center - width / 2)) * (1 / width)
        }
        return normalized > 0 ? UInt8(min(normalized * 255, 255)) : 0
    }
}

extension DCMDecoder {
    public var displayTransformProfile: DicomDisplayTransformProfile {
        synchronized {
            makeDisplayTransformProfileUnsafe()
        }
    }

    /// The profile of one zero-based frame: the rescale and the VOI of its Enhanced functional groups, else of the
    /// shared ones, else of the object (issue #4255). An object without functional groups has one profile.
    public func displayTransformProfile(forFrame frameIndex: Int) -> DicomDisplayTransformProfile {
        let object = displayTransformProfile
        guard let frame = try? DicomDecodedFrameReader(decoder: self).metadata(forFrame: frameIndex) else { return object }
        let groups = [frame.perFrameVOI, frame.sharedFrameVOI].compactMap { $0 }
        let voi = groups.first { !$0.windows.isEmpty || !$0.voiLUTs.isEmpty }
        let function = DicomVOILUTFunction(dicomValue: frame.voiLUTFunction)
        let hasVOILUT = !object.voiLUTs.isEmpty || groups.contains { !$0.voiLUTs.isEmpty }
        return DicomDisplayTransformProfile(
            rescaleParameters: frame.rescaleParameters,
            rescaleType: frame.rescaleType,
            modalityLUTs: object.modalityLUTs,
            windows: voi.map {
                $0.windows.enumerated().map { index, window in
                    DicomDisplayWindow(settings: WindowSettings(center: window.center, width: window.width),
                                       explanation: window.explanation, source: .dicom(index: index))
                }
            } ?? object.windows,
            voiLUTs: voi?.voiLUTs ?? object.voiLUTs,
            presentationLUTShape: object.presentationLUTShape,
            photometricInterpretation: object.photometricInterpretation,
            suggestedPresets: object.suggestedPresets,
            presentationLUT: object.presentationLUT,
            voiLUTFunction: function,
            manualWindowFunction: hasVOILUT ? .linear : function
        )
    }

    /// The Modality LUT Sequence (0028,3000) items that form lookup tables, as `displayTransformProfile` reads
    /// them, without building the rest of the profile (issue #3037).
    public var modalityLookupTables: [DicomLookupTable] {
        synchronized {
            makeLookupTablesUnsafe(sequenceTag: .modalityLUTSequence, typeTag: .modalityLUTType)
        }
    }

    /// The VOI LUT Sequence (0028,3010), item by item, with a typed reason
    /// for every rejected item (issue #1865 phase A). Accepted tables are the
    /// ones `displayTransformProfile.voiLUTs` keeps; the rejections are what
    /// that silent path drops.
    public func validatedVOILookupTables() -> (accepted: [DicomLookupTable],
                                               rejected: [DicomVOILUTValidationError]) {
        synchronized {
            validatedVOILookupTablesUnsafe()
        }
    }

    private func validatedVOILookupTablesUnsafe() -> (accepted: [DicomLookupTable],
                                                       rejected: [DicomVOILUTValidationError]) {
        DicomVOILUTValidator.validate(
            items: parseDisplaySequenceItemsUnsafe(for: .voiLUTSequence),
            littleEndian: littleEndian
        )
    }

    public func storedPixelValue(at pixelIndex: Int, frame: Int = 0, sample: Int = 0) -> Int? {
        synchronized {
            guard let descriptor = pixelDataDescriptor else { return nil }
            return storedPixelValueUnsafe(
                at: pixelIndex,
                frame: frame,
                sample: sample,
                descriptor: descriptor
            )
        }
    }

    /// Stored pixel values of one frame/sample read under a single lock acquisition. Callers that walk every pixel
    /// (display rendering, export, statistics) must use this instead of `storedPixelValue(at:)` per pixel, which
    /// pays the synchronisation cost per sample (measured at ~3 s for a 512x512 frame in #2367).
    /// Returns nil before allocating when the Int buffer exceeds the output byte budget (256 MiB by default).
    public func storedPixelValues(frame: Int = 0, sample: Int = 0, maximumOutputBytes: Int = 256 * 1_024 * 1_024) -> [Int]? {
        synchronized {
            guard let descriptor = pixelDataDescriptor else { return nil }
            let pixelsPerFrame = descriptor.rows * descriptor.columns
            guard (0..<descriptor.numberOfFrames).contains(frame),
                  (0..<descriptor.samplesPerPixel).contains(sample), maximumOutputBytes >= 0,
                  pixelsPerFrame <= maximumOutputBytes / MemoryLayout<Int>.stride else { return nil }
            var values = [Int](repeating: 0, count: pixelsPerFrame)
            for pixelIndex in 0..<pixelsPerFrame {
                guard let value = storedPixelValueUnsafe(at: pixelIndex, frame: frame, sample: sample, descriptor: descriptor) else { return nil }
                values[pixelIndex] = value
            }
            return values
        }
    }

    public func modalityPixelValue(at pixelIndex: Int, frame: Int = 0, sample: Int = 0) -> Double? {
        synchronized {
            guard let descriptor = pixelDataDescriptor,
                  let storedValue = storedPixelValueUnsafe(
                    at: pixelIndex,
                    frame: frame,
                    sample: sample,
                    descriptor: descriptor
                  ) else {
                return nil
            }
            return makeDisplayTransformProfileUnsafe()
                .modalityValue(forStoredPixelValue: Double(storedValue))
        }
    }

    public func calculatePercentileWindow(lower: Double = 0.01,
                                          upper: Double = 0.99) -> WindowSettings? {
        synchronized {
            guard lower >= 0,
                  upper <= 1,
                  lower < upper,
                  let descriptor = pixelDataDescriptor,
                  descriptor.samplesPerPixel > 0 else {
                return nil
            }

            let pixelsPerFrame = descriptor.rows * descriptor.columns
            let profile = makeDisplayTransformProfileUnsafe()
            var values: [Double] = []
            values.reserveCapacity(pixelsPerFrame * descriptor.numberOfFrames)

            for frame in 0..<descriptor.numberOfFrames {
                for pixelIndex in 0..<pixelsPerFrame {
                    guard let storedValue = storedPixelValueUnsafe(
                        at: pixelIndex,
                        frame: frame,
                        sample: 0,
                        descriptor: descriptor
                    ) else {
                        return nil
                    }
                    values.append(profile.modalityValue(forStoredPixelValue: Double(storedValue)))
                }
            }

            return Self.percentileWindow(sorting: &values, lower: lower, upper: upper)
        }
    }

    /// The window of a frame that states none: the central 98% of its values, in the units of `profile`.
    func percentileWindow(forFrame frameIndex: Int, profile: DicomDisplayTransformProfile) -> WindowSettings? {
        // Compressed Pixel Data has no values to read in place.
        let values = compressedImage
            ? (try? DicomDecodedFrameReader(decoder: self).frame(at: frameIndex))?.storedGrayValues()
            : storedPixelValues(frame: frameIndex)
        return values.flatMap { Self.percentileWindow(ofStoredValues: $0, profile: profile) }
    }

    /// Counts the values of 16 bits or fewer instead of sorting them: a second buffer of 8 bytes a pixel for each of
    /// the images of a film does not fit a phone (issue #4255).
    static func percentileWindow(ofStoredValues values: [Int], profile: DicomDisplayTransformProfile) -> WindowSettings? {
        let lower = 0.01, upper = 0.99
        guard let least = values.min(), let greatest = values.max(), greatest - least < 1 << 16 else {
            var mapped = values.map { profile.modalityValue(forStoredPixelValue: Double($0)) }
            return percentileWindow(sorting: &mapped, lower: lower, upper: upper)
        }
        var counts = [Int](repeating: 0, count: greatest - least + 1)
        for value in values { counts[value - least] += 1 }
        let levels = counts.indices.filter { counts[$0] > 0 }
            .map { (value: profile.modalityValue(forStoredPixelValue: Double(least + $0)), count: counts[$0]) }
            .sorted { $0.value < $1.value }
        return percentileWindow(count: values.count, lower: lower, upper: upper) { index in
            var passed = 0
            return levels.first { level in
                passed += level.count
                return passed > index
            }?.value ?? 0
        }
    }

    /// The window between two percentiles of `values`, which are in the units the window is applied to.
    static func percentileWindow(sorting values: inout [Double], lower: Double, upper: Double) -> WindowSettings? {
        values.sort()
        return percentileWindow(count: values.count, lower: lower, upper: upper) { values[$0] }
    }

    /// `value` gives the value at an index of the sorted `count` values.
    private static func percentileWindow(
        count: Int, lower: Double, upper: Double, value: (Int) -> Double
    ) -> WindowSettings? {
        guard count > 0 else { return nil }
        let lowerIndex = Int((Double(count - 1) * lower).rounded(.down))
        let upperIndex = Int((Double(count - 1) * upper).rounded(.up))
        let low = value(max(0, min(count - 1, lowerIndex)))
        let high = value(max(0, min(count - 1, upperIndex)))
        let width = max(high - low, 1.0)
        return WindowSettings(center: (low + high) / 2.0, width: width)
    }

    private func makeDisplayTransformProfileUnsafe() -> DicomDisplayTransformProfile {
        let dataSet = self.dataSet
        let photometric = photometricInterpretation.isEmpty ? "MONOCHROME2" : photometricInterpretation
        let modality = dataSet.string(for: .modality) ?? info(for: .modality)
        let bodyPart = dataSet.string(for: .bodyPartExamined) ?? info(for: .bodyPartExamined)
        let validatedVOILUTs = validatedVOILookupTablesUnsafe().accepted

        return DicomDisplayTransformProfile(
            rescaleParameters: rescaleParametersV2,
            rescaleType: dataSet.string(for: .rescaleType)?.nilIfBlank,
            modalityLUTs: makeLookupTablesUnsafe(sequenceTag: .modalityLUTSequence, typeTag: .modalityLUTType),
            windows: makeDisplayWindowsUnsafe(dataSet: dataSet),
            voiLUTs: validatedVOILUTs,
            presentationLUTShape: DicomPresentationLUTShape(
                dicomValue: dataSet.string(for: .presentationLUTShape) ?? info(for: .presentationLUTShape)
            ),
            photometricInterpretation: photometric,
            suggestedPresets: DCMWindowingProcessor.suggestPresets(for: modality, bodyPart: bodyPart.nilIfBlank),
            presentationLUT: makeLookupTablesUnsafe(sequenceTag: .presentationLUTSequence, typeTag: nil).first,
            voiLUTFunction: DicomVOILUTFunction(dicomValue: dataSet.string(for: .voiLUTFunction))
        )
    }

    private func makeDisplayWindowsUnsafe(dataSet: DicomDataSet) -> [DicomDisplayWindow] {
        let centers = dataSet.decimalStrings(for: .windowCenter)
        let widths = dataSet.decimalStrings(for: .windowWidth)
        let explanations = dataSet.strings(for: .windowCenterWidthExplanation)
        let pairCount = min(centers.count, widths.count)

        var windows: [DicomDisplayWindow] = []
        windows.reserveCapacity(pairCount)
        for index in 0..<pairCount {
            let settings = WindowSettings(center: centers[index], width: widths[index])
            guard settings.isValid else { continue }
            windows.append(DicomDisplayWindow(
                settings: settings,
                explanation: explanations[safe: index]?.nilIfBlank,
                source: .dicom(index: index)
            ))
        }

        if windows.isEmpty, windowSettingsV2.isValid {
            windows.append(DicomDisplayWindow(
                settings: windowSettingsV2,
                explanation: nil,
                source: .dicom(index: 0)
            ))
        }
        return windows
    }

    private func makeLookupTablesUnsafe(sequenceTag: DicomTag,
                                        typeTag: DicomTag?) -> [DicomLookupTable] {
        parseDisplaySequenceItemsUnsafe(for: sequenceTag).compactMap {
            lookupTable(from: $0.dataSet, typeTag: typeTag)
        }
    }

    private func parseDisplaySequenceItemsUnsafe(for tag: DicomTag) -> [DicomSequenceItem] {
        let limit: DicomSequenceValueParser.ValueLengthLimit? = if tag == .voiLUTSequence { Self.voiLUTValueLengthLimit } else { nil }
        return sequenceItemsUnsafe(for: tag, valueLengthLimit: limit, context: contextualVRContextUnsafe())
    }

    static func voiLUTValueLengthLimit(
        tag: Int,
        vr: DicomVR,
        precedingElements: [DicomDataElement]
    ) -> Int? {
        guard tag == DicomTag.lutData.rawValue,
              let descriptorValues = precedingElements.last(where: {
                  $0.tag == DicomTag.lutDescriptor.rawValue
              })?.intValues,
              descriptorValues.count >= 3,
              let descriptor = DicomLUTDescriptor(
                  storedEntryCount: descriptorValues[0],
                  firstMappedValue: descriptorValues[1],
                  bitsPerEntry: descriptorValues[2]
              ) else {
            return nil
        }
        guard (8...16).contains(descriptor.bitsPerEntry) else { return 0 }

        let bytesPerEntry: Int
        switch vr {
        case .US, .SS:
            bytesPerEntry = MemoryLayout<UInt16>.size
        case .UL, .SL:
            bytesPerEntry = MemoryLayout<UInt32>.size
        case .OW:
            // Standard 8-bit OW data uses one byte per entry, but the DICOM
            // compatibility note explicitly permits detecting legacy writers
            // that allocated one word per entry from the Value Length.
            bytesPerEntry = MemoryLayout<UInt16>.size
        case .OB, .OV, .UN:
            bytesPerEntry = descriptor.bitsPerEntry == 8 ? 1 : MemoryLayout<UInt16>.size
        default:
            return nil
        }
        return descriptor.entryCount * bytesPerEntry
    }

    func lookupTable(from dataSet: DicomDataSet,
                             typeTag: DicomTag?) -> DicomLookupTable? {
        DicomLookupTableParser.lookupTable(from: dataSet, typeTag: typeTag, littleEndian: littleEndian)
    }

    private func lutDataValues(
        from element: DicomDataElement,
        descriptor: DicomLUTDescriptor? = nil
    ) -> [UInt16] {
        DicomLookupTableParser.lutDataValues(from: element, descriptor: descriptor, littleEndian: littleEndian)
    }

    private func storedPixelValueUnsafe(at pixelIndex: Int,
                                        frame: Int,
                                        sample: Int,
                                        descriptor: DicomPixelDataDescriptor) -> Int? {
        guard pixelIndex >= 0,
              frame >= 0,
              frame < descriptor.numberOfFrames,
              sample >= 0,
              sample < descriptor.samplesPerPixel,
              descriptor.bytesPerSample <= 4 else {
            return nil
        }

        let pixelsPerFrame = descriptor.rows * descriptor.columns
        guard pixelIndex < pixelsPerFrame else { return nil }

        let sampleIndex: Int
        if descriptor.planarConfiguration == 1 && descriptor.samplesPerPixel > 1 {
            sampleIndex = sample * pixelsPerFrame + pixelIndex
        } else {
            sampleIndex = pixelIndex * descriptor.samplesPerPixel + sample
        }
        let byteOffset = descriptor.frameBitOffset(frame) / 8 + sampleIndex * descriptor.bytesPerSample
        guard byteOffset >= 0,
              byteOffset + descriptor.bytesPerSample <= dicomData.count else {
            return nil
        }

        let rawValue: Int
        switch descriptor.bytesPerSample {
        case 1:
            rawValue = Int(dicomData[byteOffset])
        case 2:
            rawValue = Int(dicomData.readUInt16(at: byteOffset, littleEndian: littleEndian))
        case 4:
            rawValue = Int(dicomData.readUInt32(at: byteOffset, littleEndian: littleEndian))
        default:
            return nil
        }

        let shift = max(0, descriptor.highBit - descriptor.bitsStored + 1)
        let mask = (1 << descriptor.bitsStored) - 1
        let storedBits = (rawValue >> shift) & mask

        guard descriptor.isSigned else {
            return storedBits
        }

        let signBit = 1 << (descriptor.bitsStored - 1)
        return (storedBits & signBit) != 0
            ? storedBits - (1 << descriptor.bitsStored)
            : storedBits
    }
}

private extension Data {
    func readUInt16(at offset: Int, littleEndian: Bool) -> UInt16 {
        let b0 = UInt16(self[offset])
        let b1 = UInt16(self[offset + 1])
        return littleEndian ? (b1 << 8 | b0) : (b0 << 8 | b1)
    }

    func readUInt16Values(littleEndian: Bool) -> [UInt16] {
        stride(from: 0, to: count - count % 2, by: 2).map {
            readUInt16(at: $0, littleEndian: littleEndian)
        }
    }

    func readUInt32(at offset: Int, littleEndian: Bool) -> UInt32 {
        let b0 = UInt32(self[offset])
        let b1 = UInt32(self[offset + 1])
        let b2 = UInt32(self[offset + 2])
        let b3 = UInt32(self[offset + 3])
        return littleEndian
            ? (b3 << 24 | b2 << 16 | b1 << 8 | b0)
            : (b0 << 24 | b1 << 16 | b2 << 8 | b3)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

private extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// LUT item parsing shared by the decoder's display-transform profile and the presentation-state parsers
/// (issue #2396: per-item Modality LUTs of Blending states).
enum DicomLookupTableParser {
    static func lookupTable(from dataSet: DicomDataSet,
                            typeTag: DicomTag?,
                            littleEndian: Bool) -> DicomLookupTable? {
        guard let descriptorValues = dataSet.element(for: .lutDescriptor)?.intValues,
              descriptorValues.count >= 3,
              let descriptor = DicomLUTDescriptor(
                storedEntryCount: descriptorValues[0],
                firstMappedValue: descriptorValues[1],
                bitsPerEntry: descriptorValues[2]
              ),
              let lutData = dataSet.element(for: .lutData).map({ lutDataValues(from: $0, descriptor: descriptor, littleEndian: littleEndian) }),
              !lutData.isEmpty else {
            return nil
        }

        return DicomLookupTable(
            descriptor: descriptor,
            explanation: dataSet.string(for: .lutExplanation)?.nilIfBlank,
            lutType: typeTag.flatMap { dataSet.string(for: $0)?.nilIfBlank },
            data: lutData
        )
    }


    static func lutDataValues(
        from element: DicomDataElement,
        descriptor: DicomLUTDescriptor? = nil,
        littleEndian: Bool
    ) -> [UInt16] {
        let entryLimit = descriptor?.entryCount ?? .max
        switch element.value {
        case .unsignedIntegers(let values):
            return values.lazy.prefix(entryLimit).compactMap(UInt16.init(exactly:))
        case .signedIntegers(let values):
            return values.lazy.prefix(entryLimit).map { UInt16(truncatingIfNeeded: $0) }
        case .bytes(let data):
            if descriptor?.bitsPerEntry == 8 {
                if data.count >= entryLimit * 2 {
                    let words = Data(data.prefix(entryLimit * 2)).readUInt16Values(littleEndian: littleEndian)
                    if words.allSatisfy({ $0 <= 255 }) { return words }
                }
                return data.lazy.prefix(entryLimit).map(UInt16.init)
            }
            let boundedData = descriptor.map {
                Data(data.prefix($0.entryCount * MemoryLayout<UInt16>.size))
            } ?? data
            return boundedData.readUInt16Values(littleEndian: littleEndian)
        default:
            return element.stringValues.lazy.prefix(entryLimit).compactMap {
                UInt16($0.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }
}
