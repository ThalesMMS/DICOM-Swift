//
//  DicomDicomizedImage.swift
//  DicomCore
//
//  An image from outside DICOM in a new Secondary Capture or VL Photographic Image instance (issue #3413).
//
//  Ported from DcmSwift's DICOMDicomizedImage (MIT License, Copyright (c) 2019-2026 OPALE).
//

import Foundation

/// An image from outside DICOM, such as a scan, a screenshot or a photograph, in a new instance: a Secondary
/// Capture Image (PS3.3 A.8), single-frame or multi-frame, or a VL Photographic Image (A.32.4).
///
/// Its pixels are either decoded samples, stored native, or a JPEG file kept as it is: its bytes are the one
/// fragment of encapsulated Pixel Data under the JPEG transfer syntax of its process (PS3.5 8.2.1, A.4.1), with no
/// decoding and no loss beyond the one the file already holds.
public struct DicomDicomizedImage: Equatable, Sendable {
    /// The IOD of the instance.
    public enum Kind: String, CaseIterable, Sendable {
        /// A single frame is a Secondary Capture Image; several frames, such as the pages of a TIFF file, are a
        /// Multi-frame Grayscale Byte, Grayscale Word or True Color Secondary Capture Image.
        case secondaryCapture
        /// A VL Photographic Image: a single frame of 8-bit samples, in a Photometric Interpretation of
        /// C.8.12.1.1.1 (not YBR_FULL).
        case photograph
    }

    /// Decoded samples: rows × columns × samples per pixel for each frame, color by pixel (R, G, B), 16-bit samples
    /// little endian.
    public struct Samples: Equatable, Sendable {
        public var rows: Int
        public var columns: Int
        /// 1 for grayscale, 3 for RGB.
        public var samplesPerPixel: Int
        /// 8 or 16.
        public var bitsAllocated: Int
        /// The frames, each `rows * columns * samplesPerPixel * bitsAllocated / 8` bytes.
        public var frames: [Data]

        public init(rows: Int, columns: Int, samplesPerPixel: Int, bitsAllocated: Int, frames: [Data]) {
            self.rows = rows
            self.columns = columns
            self.samplesPerPixel = samplesPerPixel
            self.bitsAllocated = bitsAllocated
            self.frames = frames
        }
    }

    public enum Pixels: Equatable, Sendable {
        /// Decoded samples, stored native.
        case samples(Samples)
        /// A JPEG file, kept as it is.
        case jpeg(Data)
    }

    public enum Failure: Error, Equatable, LocalizedError, Sendable {
        /// The samples do not describe an image DICOM can hold here.
        case unsupportedSamples(String)
        /// The JPEG file cannot be kept as it is: its process has no DICOM transfer syntax here, or its structure
        /// is not understood. Decode it and pass its samples instead.
        case unsupportedJPEG(String)
        /// A VL Photographic Image holds one frame of 8-bit samples.
        case notAPhotograph(String)

        public var errorDescription: String? {
            switch self {
            case .unsupportedSamples(let reason): return "Unsupported samples: \(reason)."
            case .unsupportedJPEG(let reason): return "The JPEG file cannot be kept as it is: \(reason)."
            case .notAPhotograph(let reason): return "Not a VL Photographic Image: \(reason)."
            }
        }
    }

    public static let secondaryCaptureSOPClassUID = "1.2.840.10008.5.1.4.1.1.7"
    public static let photographSOPClassUID = "1.2.840.10008.5.1.4.1.1.77.1.4"

    public var kind: Kind
    public var pixels: Pixels
    /// Where the image comes from, such as its file name: Derivation Description (0008,2111) of a Secondary
    /// Capture, Image Comments (0020,4000) of a photograph.
    public var origin: String
    /// The lossy compression decoded samples went through before, as a Lossy Image Compression Method (0028,2114)
    /// such as ISO_10918_1; nil when none. A JPEG kept as it is says so itself.
    public var lossyMethod: String?

    public init(kind: Kind, pixels: Pixels, origin: String = "", lossyMethod: String? = nil) {
        self.kind = kind
        self.pixels = pixels
        self.origin = origin
        self.lossyMethod = lossyMethod
    }

    /// The transfer syntax the pixels need: Explicit VR Little Endian for samples, the JPEG syntax of its process
    /// for a JPEG kept as it is.
    public func transferSyntax() throws -> DicomTransferSyntax {
        try Description(pixels).transferSyntax
    }

    /// A new instance holding the image.
    ///
    /// Burned In Annotation (0028,0301) is written `YES`. The pixels come from outside DICOM — a scanned document,
    /// a screenshot, a photograph — and are not inspected, so the instance cannot claim that they show no
    /// identifying text; `YES` is the value that keeps a de-identifier from passing them unreviewed
    /// (`DicomDeidentificationProfile.burnedInAnnotationPolicy` refuses the instance by default). DcmSwift, which
    /// this type is ported from, writes `NO`; the difference is deliberate (issue #3430). A caller that has
    /// reviewed the pixels sets the element on the returned data set.
    ///
    /// - Parameters:
    ///   - type2Attributes: The Type 2 patient and study values; empty values are written empty.
    ///   - studyInstanceUID: The study of the instance; a new study when nil.
    ///   - seriesInstanceUID: The series of the instance, to gather several images in one series; a new one when nil.
    ///   - sopInstanceUID: The instance; a new UID when nil.
    ///   - date: The date and time of the conversion, written as local time. Its Timezone Offset From UTC (0008,0201)
    ///     is written when `type2Attributes` has no Study Date and Time, which the offset would apply to as well.
    /// - Returns: The data set, to be written under ``transferSyntax()``.
    public func dataSet(
        type2Attributes: DicomMediaAttachmentType2Attributes = .init(manufacturer: "DICOM-Swift"),
        studyInstanceUID: String? = nil,
        seriesInstanceUID: String? = nil,
        sopInstanceUID: String? = nil,
        seriesNumber: Int = 1,
        instanceNumber: Int = 1,
        date: Date = Date()
    ) throws -> DicomDataSet {
        let image = try Description(pixels)
        if kind == .photograph {
            guard image.frames == 1 else { throw Failure.notAPhotograph("\(image.frames) frames") }
            guard image.bitsAllocated == 8 else { throw Failure.notAPhotograph("\(image.bitsAllocated)-bit samples") }
            // C.8.12.1.1.1 has no YBR_FULL: a color JPEG without chrominance subsampling cannot be kept as it is.
            guard image.photometric != "YBR_FULL" else {
                throw Failure.notAPhotograph("a JPEG file without chrominance subsampling is YBR_FULL, which a VL image does not hold")
            }
        }
        let (day, time) = DicomLocalDateTime.values(of: date)

        var dataSet = DicomDataSet(elements: [])
        func set(_ tag: Int, _ vr: DicomVR, _ values: String...) {
            dataSet.set(DicomDataElement(tag: tag, vr: vr, value: .strings(values)))
        }
        func set(_ tag: DicomTag, _ vr: DicomVR, _ values: String...) {
            dataSet.set(DicomDataElement(tag: tag.rawValue, vr: vr, value: .strings(values)))
        }
        func us(_ tag: DicomTag, _ value: Int) {
            dataSet.set(DicomDataElement(tag: tag.rawValue, vr: .US, value: .unsignedIntegers([UInt(value)])))
        }
        set(.specificCharacterSet, .CS, "ISO_IR 192")
        set(.sopClassUID, .UI, sopClassUID(image))
        set(.sopInstanceUID, .UI, sopInstanceUID ?? DicomDataSetWriter.makeUID())
        set(.studyInstanceUID, .UI, studyInstanceUID ?? DicomDataSetWriter.makeUID())
        set(.seriesInstanceUID, .UI, seriesInstanceUID ?? DicomDataSetWriter.makeUID())
        set(.modality, .CS, kind == .photograph ? "XC" : "OT")
        set(.seriesNumber, .IS, String(seriesNumber))
        set(.instanceNumber, .IS, String(instanceNumber))
        set(.instanceCreationDate, .DA, day)
        set(.instanceCreationTime, .TM, time)
        set(.contentDate, .DA, day)
        set(.contentTime, .TM, time)
        // Timezone Offset From UTC applies to Study Date and Time too, and the zone of those given is not known.
        if type2Attributes.studyDate.isEmpty, type2Attributes.studyTime.isEmpty {
            set(0x00080201, .SH, DicomLocalDateTime.offsetFromUTC(at: date))
        }
        // Patient Orientation: Type 2C, unknown.
        dataSet.set(DicomDataElement(tag: 0x00200020, vr: .CS, value: .empty))
        // Burned In Annotation is Type 1 in the multi-frame SC modules. A scan or a screenshot may show identifying
        // text and nothing here inspects the pixels, so its absence is not claimed.
        set(0x00280301, .CS, "YES")
        if kind == .secondaryCapture {
            dataSet.set(DicomDataElement(tag: DicomTag.imageType.rawValue, vr: .CS, value: .strings(["DERIVED", "SECONDARY"])))
            // Workstation: the image was made outside DICOM, then converted (PS3.3 C.8.6.1).
            set(.conversionType, .CS, "WSD")
            set(.dateOfSecondaryCapture, .DA, day)
            set(.timeOfSecondaryCapture, .TM, time)
            if !origin.isEmpty { set(.derivationDescription, .ST, origin) }
        } else {
            dataSet.set(DicomDataElement(tag: DicomTag.imageType.rawValue, vr: .CS, value: .strings(["ORIGINAL", "PRIMARY"])))
            // Acquisition Context: Type 2, no context known.
            dataSet.set(DicomDataElement(tag: 0x00400555, vr: .SQ, value: .sequence([])))
            if !origin.isEmpty { set(0x00204000, .LT, origin) }
        }
        us(.samplesPerPixel, image.samplesPerPixel)
        set(.photometricInterpretation, .CS, image.photometric)
        us(.rows, image.rows)
        us(.columns, image.columns)
        us(.bitsAllocated, image.bitsAllocated)
        us(.bitsStored, image.bitsStored)
        us(.highBit, image.bitsStored - 1)
        us(.pixelRepresentation, 0)
        if image.samplesPerPixel > 1 { us(.planarConfiguration, 0) }
        if image.frames > 1 {
            // Multi-frame and SC Multi-frame Vector: the frames are pages (C.8.6.3, C.8.6.4).
            set(.numberOfFrames, .IS, String(image.frames))
            dataSet.set(DicomDataElement(tag: DicomTag.frameIncrementPointer.rawValue, vr: .AT, value: .unsignedIntegers([0x00182001])))
            dataSet.set(DicomDataElement(tag: 0x00182001, vr: .IS, value: .strings((1...image.frames).map { String($0) })))
            if image.samplesPerPixel == 1 {
                // Grayscale multi-frame SC: identity rescale and presentation, and a window over the stored range.
                set(.rescaleIntercept, .DS, "0")
                set(.rescaleSlope, .DS, "1")
                set(.rescaleType, .LO, "US")
                set(.presentationLUTShape, .CS, "IDENTITY")
                let levels = 1 << image.bitsStored
                set(.windowCenter, .DS, String(levels / 2))
                set(.windowWidth, .DS, String(levels))
            }
        }
        if let method = image.isLossy ? "ISO_10918_1" : lossyMethod {
            // Once lossy, always: the history goes with the pixels (C.7.6.1.1.5).
            set(.lossyImageCompression, .CS, "01")
            set(.lossyImageCompressionMethod, .CS, method)
        } else if kind == .photograph {
            // Type 2 in the VL Image module.
            set(.lossyImageCompression, .CS, "00")
        }
        switch pixels {
        case .samples(let samples):
            let bytes = samples.frames.reduce(into: Data()) { $0.append($1) }
            dataSet.set(DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: samples.bitsAllocated == 8 ? .OB : .OW, value: .bytes(bytes)))
        case .jpeg(let jpeg):
            // An empty Basic Offset Table, then the file as the one fragment of the one frame (PS3.5 A.4).
            let stream = try DicomEncapsulatedPixelDataWriter.encapsulate(fragments: [jpeg], emptyBasicOffsetTable: true).pixelData
            dataSet.set(DicomDataElement(tag: DicomTag.pixelData.rawValue, vr: .OB, value: .bytes(stream)))
        }
        type2Attributes.apply(to: &dataSet)
        return dataSet
    }

    /// The image as a Part 10 file under the transfer syntax its pixels need.
    public func part10Data(
        type2Attributes: DicomMediaAttachmentType2Attributes = .init(manufacturer: "DICOM-Swift"),
        studyInstanceUID: String? = nil,
        seriesInstanceUID: String? = nil,
        sopInstanceUID: String? = nil,
        seriesNumber: Int = 1,
        instanceNumber: Int = 1,
        date: Date = Date()
    ) throws -> Data {
        let dataSet = try dataSet(type2Attributes: type2Attributes, studyInstanceUID: studyInstanceUID,
                                  seriesInstanceUID: seriesInstanceUID, sopInstanceUID: sopInstanceUID,
                                  seriesNumber: seriesNumber, instanceNumber: instanceNumber, date: date)
        return try DicomDataSetWriter.part10Data(from: dataSet, options: DicomPart10WriterOptions(
            transferSyntax: try transferSyntax(),
            mediaStorageSOPClassUID: dataSet.string(for: .sopClassUID),
            mediaStorageSOPInstanceUID: dataSet.string(for: .sopInstanceUID)))
    }

    /// The SOP Class of the instance (PS3.4 B.5).
    private func sopClassUID(_ image: Description) -> String {
        if kind == .photograph { return Self.photographSOPClassUID }
        guard image.frames > 1 else { return Self.secondaryCaptureSOPClassUID }
        if image.samplesPerPixel == 3 { return DicomSCMultiframeModules.Variant.trueColor.sopClassUID }
        return (image.bitsAllocated == 8 ? DicomSCMultiframeModules.Variant.grayscaleByte : .grayscaleWord).sopClassUID
    }

    /// The Image Pixel attributes the pixels call for, and their transfer syntax.
    private struct Description {
        let rows: Int
        let columns: Int
        let samplesPerPixel: Int
        let bitsAllocated: Int
        let bitsStored: Int
        let photometric: String
        let frames: Int
        let transferSyntax: DicomTransferSyntax
        let isLossy: Bool

        init(_ pixels: Pixels) throws {
            switch pixels {
            case .samples(let samples):
                guard (1...0xFFFF).contains(samples.rows), (1...0xFFFF).contains(samples.columns) else {
                    throw Failure.unsupportedSamples("\(samples.rows) × \(samples.columns) pixels")
                }
                guard [1, 3].contains(samples.samplesPerPixel) else {
                    throw Failure.unsupportedSamples("\(samples.samplesPerPixel) samples per pixel")
                }
                guard [8, 16].contains(samples.bitsAllocated) else {
                    throw Failure.unsupportedSamples("\(samples.bitsAllocated)-bit samples")
                }
                let frameLength = samples.rows * samples.columns * samples.samplesPerPixel * samples.bitsAllocated / 8
                guard !samples.frames.isEmpty, samples.frames.allSatisfy({ $0.count == frameLength }) else {
                    throw Failure.unsupportedSamples("frames of the wrong length")
                }
                if samples.frames.count > 1, samples.samplesPerPixel == 3, samples.bitsAllocated == 16 {
                    // No multi-frame Secondary Capture holds 16-bit color (A.8.5).
                    throw Failure.unsupportedSamples("16-bit color in several frames")
                }
                rows = samples.rows
                columns = samples.columns
                samplesPerPixel = samples.samplesPerPixel
                bitsAllocated = samples.bitsAllocated
                bitsStored = samples.bitsAllocated
                photometric = samples.samplesPerPixel == 3 ? "RGB" : "MONOCHROME2"
                frames = samples.frames.count
                transferSyntax = .explicitVRLittleEndian
                isLossy = false
            case .jpeg(let data):
                let header = try DicomJPEGFrameHeader(data)
                rows = header.rows
                columns = header.columns
                samplesPerPixel = header.components
                bitsAllocated = header.precision > 8 ? 16 : 8
                bitsStored = header.precision
                photometric = header.photometricInterpretation
                frames = 1
                transferSyntax = header.transferSyntax
                isLossy = true
            }
        }
    }
}
