//
//  DicomJPEGXLFrameCodec+FrameDescriptor.swift
//  DicomJPEGXLCodec
//
//  The DICOM attributes of a JPEG XL frame and the PS3.5 Table 8.2.15-1 rules they must meet.
//
//  Thales Matheus Mendonça Santos — December 2026
//

extension DicomJPEGXLFrameCodec {
    /// The DICOM attributes the frame contract reads. DicomCore passes its own descriptor; the public entry points
    /// derive one from a ``FrameShape`` (High Bit = Bits Stored − 1, MONOCHROME2 or RGB, Planar Configuration 0).
    package struct FrameDescriptor: Sendable {
        package let transferSyntaxUID: String
        package let rows: Int
        package let columns: Int
        package let bitsAllocated: Int
        package let bitsStored: Int
        package let highBit: Int
        package let pixelRepresentation: Int
        package let samplesPerPixel: Int
        package let photometricInterpretation: String
        package let planarConfiguration: Int?

        package init(
            transferSyntaxUID: String, rows: Int, columns: Int, bitsAllocated: Int, bitsStored: Int, highBit: Int,
            pixelRepresentation: Int, samplesPerPixel: Int, photometricInterpretation: String, planarConfiguration: Int?
        ) {
            self.transferSyntaxUID = transferSyntaxUID
            self.rows = rows
            self.columns = columns
            self.bitsAllocated = bitsAllocated
            self.bitsStored = bitsStored
            self.highBit = highBit
            self.pixelRepresentation = pixelRepresentation
            self.samplesPerPixel = samplesPerPixel
            self.photometricInterpretation = photometricInterpretation
            self.planarConfiguration = planarConfiguration
        }

        init(syntax: Syntax, shape: FrameShape) {
            self.init(
                transferSyntaxUID: syntax.rawValue, rows: shape.rows, columns: shape.columns,
                bitsAllocated: shape.bitsAllocated, bitsStored: shape.bitsStored, highBit: shape.bitsStored &- 1,
                pixelRepresentation: shape.isSigned ? 1 : 0, samplesPerPixel: shape.samplesPerPixel,
                photometricInterpretation: shape.samplesPerPixel == 1 ? "MONOCHROME2" : "RGB", planarConfiguration: 0)
        }
    }

    // MARK: - Descriptor rules (PS3.5 Table 8.2.15-1)

    /// Refuses a frame description the own JPEG XL frame model does not qualify.
    package static func validate(_ descriptor: FrameDescriptor) throws(Failure) {
        guard descriptor.rows > 0,
              descriptor.columns > 0,
              descriptor.rows <= maximumDimension,
              descriptor.columns <= maximumDimension else {
            throw Failure(.unsupported, "Rows and Columns must be within 1...\(maximumDimension)")
        }
        let photometric = descriptor.photometricInterpretation.uppercased()
        if descriptor.transferSyntaxUID == Syntax.jpegRecompression.rawValue {
            let monochrome = descriptor.samplesPerPixel == 1 && photometric == "MONOCHROME2"
            let color = descriptor.samplesPerPixel == 3
                && ["RGB", "YBR_FULL_422"].contains(photometric)
                && descriptor.planarConfiguration == 0
            guard descriptor.bitsAllocated == 8,
                  descriptor.bitsStored == 8,
                  descriptor.highBit == 7,
                  descriptor.pixelRepresentation == 0,
                  monochrome || color else {
                throw Failure(.unsupported,
                              "JPEG recompression is qualified only for unsigned JPEG Baseline 8-bit MONOCHROME2 or RGB/YBR_FULL_422")
            }
            return
        }
        guard descriptor.bitsAllocated == 8 || descriptor.bitsAllocated == 16 else {
            throw Failure(.unsupported,
                          "Bits Allocated must be 8 or 16 (1-bit and 24-bit containers are outside the own frame model)")
        }
        guard descriptor.bitsStored >= 1,
              descriptor.bitsStored <= descriptor.bitsAllocated,
              descriptor.highBit == descriptor.bitsStored - 1 else {
            throw Failure(.unsupported, "Bits Stored must be 1...Bits Allocated with High Bit = Bits Stored - 1")
        }
        guard descriptor.pixelRepresentation == 0 || descriptor.pixelRepresentation == 1 else {
            throw Failure(.unsupported, "Pixel Representation must be 0 or 1")
        }
        if descriptor.samplesPerPixel == 1 {
            guard photometric.isEmpty || photometric == "MONOCHROME1" || photometric == "MONOCHROME2" else {
                throw Failure(.unsupported,
                              "single-component JPEG XL does not accept \(descriptor.photometricInterpretation)")
            }
        } else {
            // RGB of 9 to 16 bits in a 16-bit container is decoded as 16-bit RGB.
            guard descriptor.samplesPerPixel == 3,
                  descriptor.bitsAllocated == 8 ? descriptor.bitsStored == 8 : descriptor.bitsStored > 8,
                  descriptor.pixelRepresentation == 0,
                  photometric == "RGB",
                  descriptor.planarConfiguration == 0 else {
                throw Failure(.unsupported,
                              "multi-component JPEG XL is qualified for unsigned interleaved RGB (Planar Configuration 0) of 8 bits, or of 9 to 16 bits in a 16-bit container")
            }
        }
    }

    /// The descriptor rules plus the encoder's: colour frames are encoded only at 8 bits.
    package static func validateEncodable(_ descriptor: FrameDescriptor) throws(Failure) {
        try validate(descriptor)
        guard descriptor.samplesPerPixel == 1 || descriptor.bitsAllocated == 8 else {
            throw Failure(.unsupported, "multi-component JPEG XL above 8 bits is decoded, not encoded")
        }
    }

    /// Bytes of the frame's native Pixel Data, refusing a product that overflows or exceeds the sample limit.
    package static func checkedByteCount(_ descriptor: FrameDescriptor) throws(Failure) -> Int {
        let pixels = descriptor.rows.multipliedReportingOverflow(by: descriptor.columns)
        let samples = pixels.partialValue.multipliedReportingOverflow(by: descriptor.samplesPerPixel)
        let bytes = samples.partialValue.multipliedReportingOverflow(by: descriptor.bitsAllocated / 8)
        guard !pixels.overflow, !samples.overflow, !bytes.overflow,
              samples.partialValue <= maximumDecodedSamples else {
            throw Failure(.unsupported, "the frame dimensions exceed the addressable sample range")
        }
        return bytes.partialValue
    }
}
