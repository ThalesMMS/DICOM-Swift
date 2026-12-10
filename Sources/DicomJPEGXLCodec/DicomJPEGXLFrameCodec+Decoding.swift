//
//  DicomJPEGXLFrameCodec+Decoding.swift
//  DicomJPEGXLCodec
//
//  Decodes one JPEG XL frame under the DICOM frame contract: padding byte, contract refusals, routing of frames that
//  rebuild a JPEG, the reversible Modular core or the general decoder, and the conversion to native Pixel Data.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomJPEGXL
import Foundation

extension DicomJPEGXLFrameCodec {
    /// Decodes one frame, refusing an unsupported descriptor, a fragment above 512 MiB and a frame above the sample
    /// limit before decoding. Throws ``Failure``, or `CancellationError` from a cancelled task.
    package static func decode(_ fragment: Data, descriptor: FrameDescriptor) throws -> DecodedFrame {
        try validate(descriptor)
        guard fragment.count <= maximumCompressedFrameBytes else {
            throw Failure(.unsupported, "the compressed frame exceeds the 512 MiB safety limit")
        }
        _ = try checkedByteCount(descriptor)
        let uid = descriptor.transferSyntaxUID
        if uid == Syntax.jpegRecompression.rawValue {
            // A fragment that does not parse, or carries no reconstruction data, is left to the reconstruction,
            // which reports it as damage.
            let decoder = JXLDecoder()
            if let prepared = try? decodingInput(fragment, validate: { data in try decoder.inspect(data) }),
               decoder.carriesJPEGReconstruction(prepared.input) {
                try checkReconstructionSize(prepared.value, descriptor: descriptor)
            }
            return .jpeg(try reconstructJPEG(fragment))
        }
        let decoder = JXLDecoder()
        let frameData: Data
        let header: JXLInspection
        do {
            let prepared = try decodingInput(fragment) { data in try decoder.inspect(data) }
            frameData = prepared.input
            header = prepared.value
        } catch let error as DecoderError {
            throw codestreamFailure(error)
        } catch {
            throw Failure(.malformed, "the frame is not a JPEG XL codestream or container: \(error)", origin: .codestream)
        }
        // Features the DICOM frame contract cannot carry are refused rather than rendered differently from libjxl
        // (embedded-ICC XYB, orientation, layers). The check runs before the JPEG reconstruction route too: a `.112`
        // frame's pixels are the JPEG XL image, which libjxl orients, while the rebuilt JPEG is unoriented, so a
        // `.112` frame with reconstruction data and a non-identity orientation is refused instead of being shown
        // rotated or mirrored.
        if let refusal = decoder.dicomFrameContractRefusal(frameData) {
            throw Failure(.unsupported, refusal)
        }
        // A `.112` frame that carries JPEG reconstruction data decodes as the JPEG it rebuilds, the way `.111` does.
        if uid == Syntax.jpegXL.rawValue, decoder.carriesJPEGReconstruction(frameData) {
            try checkReconstructionSize(header, descriptor: descriptor)
            return .jpeg(try reconstructJPEG(fragment))
        }
        let structure = decoder.inspectFrameStructure(frameData)
        let general = structure.encoding == .varDCT || decoder.requiresGeneralDecode(frameData)
        if uid == Syntax.lossless.rawValue, general {
            throw Failure(.mismatch, "the lossless-only transfer syntax does not contain a reversible Modular frame")
        }
        let headerMatches = Int(header.xsize) == descriptor.columns && Int(header.ysize) == descriptor.rows
        if general {
            // VarDCT, progressive DC sequences and XYB Modular frames take the general decoder; the image header
            // must agree with the descriptor before anything is allocated.
            guard headerMatches else {
                throw Failure(.mismatch, "codestream dimensions \(header.xsize)x\(header.ysize) do not match the DICOM descriptor "
                    + "\(descriptor.columns)x\(descriptor.rows)")
            }
            try checkImageHeader(header, descriptor: descriptor, generalRoute: true)
            let image: ImageFrame
            do {
                image = try decoder.decode(frameData)
            } catch let error as DecoderError {
                throw codestreamFailure(error)
            }
            return .pixels(try pixels(
                from: image, descriptor: descriptor, codedBits: Int(header.metadata?.bitDepth.bitsPerSample ?? 0)))
        }
        // The Modular decoder refuses a size other than Rows and Columns itself, before it allocates the planes.
        try checkImageHeader(header, descriptor: descriptor, generalRoute: false)
        let frame: MDModularFrame
        do {
            frame = try decoder.decodeModularFrame(
                frameData,
                expectedSize: (descriptor.columns, descriptor.rows),
                maximumSamples: maximumDecodedSamples
            )
        } catch let error as DecoderError {
            throw codestreamFailure(error, dimensionsDiffer: !headerMatches)
        }
        return .pixels(try pixels(from: frame, descriptor: descriptor))
    }

    /// Validates `data`, or `data` without its last byte when that byte is a zero that pads the fragment to even
    /// length and `data` itself does not validate; the original error is thrown when neither does.
    package static func decodingInput<Value>(
        _ data: Data,
        validate: (Data) throws -> Value
    ) throws -> (input: Data, value: Value) {
        do {
            return (data, try validate(data))
        } catch let originalError {
            guard data.last == 0, !data.isEmpty else {
                throw originalError
            }
            let withoutPadding = Data(data.dropLast())
            do {
                return (withoutPadding, try validate(withoutPadding))
            } catch {
                throw originalError
            }
        }
    }

    /// A codec error as a failure. The codec reports damage and unimplemented features through one error case;
    /// Modular failures that are not a refused feature, and errors the decoder wraps, are damage. A Modular header
    /// whose size differs from Rows and Columns is a mismatch.
    static func codestreamFailure(_ error: DecoderError, dimensionsDiffer: Bool = false) -> Failure {
        let kind: Failure.Kind
        switch error {
        case _ where dimensionsDiffer:
            kind = .mismatch
        case .missingSignature, .container, .bitstream:
            kind = .malformed
        case .notImplemented(let what):
            kind = what.hasPrefix("Modular decode failed") || what.hasPrefix("decode failed") ? .malformed : .unsupported
        }
        return Failure(kind, codecError: error, origin: .codestream)
    }

    // MARK: - Image header against the descriptor

    /// Refuses, before the JPEG is rebuilt, a codestream whose size is not Rows by Columns. The rebuilt JPEG has the
    /// codestream's size, and rebuilding it allocates in proportion to that size.
    static func checkReconstructionSize(_ header: JXLInspection, descriptor: FrameDescriptor) throws(Failure) {
        guard Int(header.xsize) == descriptor.columns, Int(header.ysize) == descriptor.rows else {
            throw Failure(
                .mismatch,
                "codestream dimensions \(header.xsize)x\(header.ysize) do not match the DICOM descriptor "
                    + "\(descriptor.columns)x\(descriptor.rows)",
                origin: .jpegReconstruction)
        }
    }

    /// Refuses, before decoding, what the image header already settles, with the refusal the decoded frame would
    /// get: a colour image without an ICC profile under one sample per pixel, extra channels on the Modular route,
    /// and an integer bit depth other than Bits Stored. The header cannot settle the rest (the colour space of an ICC
    /// profile, a grey image coded with a colour transform, floating-point samples), which the decoded frame meets.
    static func checkImageHeader(
        _ header: JXLInspection, descriptor: FrameDescriptor, generalRoute: Bool
    ) throws(Failure) {
        guard let metadata = header.metadata else {
            return
        }
        // Without a profile a colour space other than grey always decodes to three colour channels.
        if !metadata.colorEncoding.useICC, metadata.colorEncoding.colorSpace != .grayscale,
           descriptor.samplesPerPixel != 3 {
            throw generalRoute
                ? Failure(.mismatch, "codestream dimensions or component count do not match the DICOM descriptor")
                : Failure(.mismatch, "codestream carries 3 colour channel(s) but Samples per Pixel is \(descriptor.samplesPerPixel)")
        }
        if !generalRoute, !metadata.extraChannels.isEmpty {
            throw Failure(.unsupported, "extra channels (alpha, depth, spot colours) are not admissible in the DICOM profile")
        }
        let bits = Int(metadata.bitDepth.bitsPerSample)
        guard metadata.bitDepth.floatingPoint || bits == descriptor.bitsStored else {
            throw Failure(.mismatch, "codestream declares \(bits)-bit samples but Bits Stored is \(descriptor.bitsStored)")
        }
    }

    // MARK: - Native Pixel Data

    /// A decoded Modular frame as native Pixel Data, after checking it against the descriptor: dimensions, colour
    /// channels against Samples per Pixel, no extra channels, coded depth equal to Bits Stored.
    static func pixels(from frame: MDModularFrame, descriptor: FrameDescriptor) throws(Failure) -> Data {
        guard frame.width == descriptor.columns, frame.height == descriptor.rows else {
            throw Failure(.mismatch, "codestream dimensions \(frame.width)x\(frame.height) do not match Rows/Columns \(descriptor.rows)x\(descriptor.columns)")
        }
        guard frame.colourChannels == descriptor.samplesPerPixel else {
            throw Failure(.mismatch, "codestream carries \(frame.colourChannels) colour channel(s) but Samples per Pixel is \(descriptor.samplesPerPixel)")
        }
        guard frame.metadata.extraChannels.isEmpty else {
            throw Failure(.unsupported, "extra channels (alpha, depth, spot colours) are not admissible in the DICOM profile")
        }
        let bits = Int(frame.metadata.bitDepth.bitsPerSample)
        guard bits == descriptor.bitsStored else {
            throw Failure(.mismatch, "codestream declares \(bits)-bit samples but Bits Stored is \(descriptor.bitsStored)")
        }
        let expectedBytes = try checkedByteCount(descriptor)
        let count = frame.width * frame.height
        let components = descriptor.samplesPerPixel
        // The loop below reads the planes without bounds checks in release builds; a short plane is damage.
        guard frame.planes.count >= components, frame.planes.prefix(components).allSatisfy({ $0.count >= count }) else {
            throw Failure(.malformed, "the decoded Modular planes are shorter than the frame", origin: .codestream)
        }
        let signed = descriptor.pixelRepresentation == 1
        let shift: Int32 = signed ? Int32(1) << Int32(bits - 1) : 0
        let maxCoded: Int32 = (Int32(1) << Int32(bits)) - 1
        var out = Data(count: expectedBytes)
        out.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for c in 0..<components {
                frame.planes[c].withUnsafeBufferPointer { plane in
                    for i in 0..<count {
                        // libjxl's output stage clamps to the coded range (lossy Modular planes can overshoot it);
                        // djxl shows the clamped sample, so the frame does too.
                        let coded = min(max(plane[i], 0), maxCoded)
                        let value = coded &- shift
                        let index = i * components + c
                        if descriptor.bitsAllocated == 8 {
                            p[index] = UInt8(truncatingIfNeeded: value)
                        } else {
                            let v = UInt16(truncatingIfNeeded: value)
                            p[index * 2] = UInt8(v & 0xFF)
                            p[index * 2 + 1] = UInt8(v >> 8)
                        }
                    }
                }
            }
        }
        return out
    }

    /// VarDCT / XYB output (`ImageFrame` at the codestream bit depth) as native Pixel Data: Bits Stored equals the
    /// coded depth, samples are clamped to the declared range, signed samples take the same reversible
    /// 2^(Bits Stored − 1) level shift as the Modular route.
    static func pixels(from image: ImageFrame, descriptor: FrameDescriptor, codedBits: Int) throws(Failure) -> Data {
        guard image.width == descriptor.columns,
              image.height == descriptor.rows,
              image.channels == descriptor.samplesPerPixel else {
            throw Failure(.mismatch, "codestream dimensions or component count do not match the DICOM descriptor")
        }
        guard codedBits == descriptor.bitsStored else {
            throw Failure(.mismatch, "codestream declares \(codedBits)-bit samples but Bits Stored is \(descriptor.bitsStored)")
        }
        let expectedType: PixelType = descriptor.bitsAllocated == 8 ? .uint8 : .uint16
        guard image.pixelType == expectedType else {
            throw Failure(.mismatch, "codestream pixel type \(image.pixelType) does not match the DICOM sample representation")
        }
        let expectedBytes = try checkedByteCount(descriptor)
        guard image.data.count == expectedBytes else {
            throw Failure(.mismatch, "decoded byte count is \(image.data.count), expected \(expectedBytes)")
        }
        let bits = descriptor.bitsStored
        let signed = descriptor.pixelRepresentation == 1
        let maxCoded = (1 << bits) - 1
        let shift = signed ? (1 << (bits - 1)) : 0
        var data = Data(image.data)
        data.withUnsafeMutableBytes { raw in
            if descriptor.bitsAllocated == 8 {
                let p = raw.bindMemory(to: UInt8.self)
                for i in 0..<p.count {
                    p[i] = min(p[i], UInt8(truncatingIfNeeded: maxCoded)) &- UInt8(truncatingIfNeeded: shift)
                }
            } else {
                let p = raw.bindMemory(to: UInt16.self)
                for i in 0..<p.count {
                    let v = min(UInt16(littleEndian: p[i]), UInt16(truncatingIfNeeded: maxCoded))
                    p[i] = (v &- UInt16(truncatingIfNeeded: shift)).littleEndian
                }
            }
        }
        return data
    }
}
