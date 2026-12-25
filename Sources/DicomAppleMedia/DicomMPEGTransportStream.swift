//
//  DicomMPEGTransportStream.swift
//  DicomAppleMedia
//
//  Recognizes an MPEG transport stream in a DICOM video and reads the video elementary stream out of
//  it (ISO/IEC 13818-1 2.4).
//
//  Thales Matheus Mendonça Santos — December 2026
//

import DicomCore
import Foundation

/// Recognizes an MPEG transport stream in a DICOM video and reads the video elementary stream out of it
/// (ISO/IEC 13818-1 2.4).
///
/// PS3.5 8.2.5 and the clauses for H.264 and HEVC leave the container of the bit stream unconstrained. The packets are
/// 188 bytes, or 188 bytes with a 4-byte time code before each (192) or 16 bytes of parity after each (204). Taken for
/// an elementary stream, the packet headers stay inside the pictures and corrupt them.
enum DicomMPEGTransportStream {
    static let packetSize = 188
    private static let syncByte: UInt8 = 0x47

    struct Layout: Equatable {
        /// The distance between the sync bytes of two packets.
        let stride: Int
        /// The offset of the first sync byte.
        let start: Int
    }

    /// Where the packets of a transport stream are; nil for anything else. One sync byte is not evidence: every one of
    /// the first five packets must have it, and the first may be cut.
    static func layout(of stream: Data) -> Layout? {
        stream.withUnsafeBytes { bytes in
            guard bytes.count >= 2 * packetSize else { return nil }
            // An elementary stream, a Program Stream and PES packets begin with a start code, and so may a time code.
            let mayBeStartCode = bytes[0] == 0 && bytes[1] == 0
            for stride in [188, 192, 204] {
                for start in 0..<stride where bytes[start] == syncByte {
                    let isAligned = start == (stride == 192 ? 4 : 0)
                    let whole = (bytes.count - start - packetSize) / stride + 1
                    guard whole >= (isAligned && !mayBeStartCode ? 2 : 5) else { continue }
                    if (0..<min(whole, 5)).allSatisfy({ bytes[start + $0 * stride] == syncByte }) {
                        return Layout(stride: stride, start: start)
                    }
                }
            }
            return nil
        }
    }

    /// Hands over the 188-byte packets of the stream in blocks, the whole stream unchanged when it has nothing else.
    static func writePackets(of stream: Data, layout: Layout, to append: (Data) throws -> Void) throws {
        guard layout != Layout(stride: packetSize, start: 0) else { return try append(stream) }
        var block = Data(capacity: 4096 * packetSize)
        var offset = stream.startIndex + layout.start
        while offset + packetSize <= stream.endIndex {
            guard stream[offset] == syncByte else { throw DicomVideoRemuxError.malformedTransportStream(codec: .mpeg2) }
            block.append(stream[offset..<(offset + packetSize)])
            if block.count == 4096 * packetSize {
                try append(block)
                block.removeAll(keepingCapacity: true)
            }
            offset += layout.stride
        }
        if !block.isEmpty { try append(block) }
    }

    /// The video elementary stream of a transport stream, nil when `stream` is not one. Missing, damaged or scrambled
    /// packets are refused: the pictures they leave incomplete would play as if the exam were damaged.
    static func videoElementaryStream(from stream: Data, codec: DicomVideoCodec) throws -> Data? {
        guard let layout = Self.layout(of: stream) else { return nil }
        let failure = DicomVideoRemuxError.malformedTransportStream(codec: codec)
        return try stream.withUnsafeBytes { bytes in
            var packets: [Packet] = []
            packets.reserveCapacity((bytes.count - layout.start) / layout.stride + 1)
            var offset = layout.start
            while offset + packetSize <= bytes.count {
                guard let packet = Packet(bytes, at: offset) else { throw failure }
                packets.append(packet)
                offset += layout.stride
            }
            // Only the byte that makes the length of the DICOM value even may follow the last packet.
            guard offset >= bytes.count || bytes[offset...].allSatisfy({ $0 == 0 }) else { throw failure }
            guard let videoPID = Self.videoPID(in: bytes, packets: packets, codec: codec) else { throw failure }
            return try elementaryStream(of: videoPID, in: bytes, packets: packets, failure: failure)
        }
    }

    // MARK: - Packets

    private struct Packet {
        let pid: Int
        let startsUnit: Bool
        let isScrambled: Bool
        let isDiscontinuity: Bool
        let continuityCounter: UInt8
        /// Empty in a packet of adaptation field alone.
        let payload: Range<Int>

        init?(_ bytes: UnsafeRawBufferPointer, at offset: Int) {
            guard bytes[offset] == syncByte, bytes[offset + 1] & 0x80 == 0 else { return nil }
            pid = Int(bytes[offset + 1] & 0x1F) << 8 | Int(bytes[offset + 2])
            startsUnit = bytes[offset + 1] & 0x40 != 0
            isScrambled = bytes[offset + 3] & 0xC0 != 0
            continuityCounter = bytes[offset + 3] & 0x0F
            let end = offset + packetSize
            var start = offset + 4
            var isDiscontinuity = false
            if bytes[offset + 3] & 0x20 != 0 {
                let length = Int(bytes[start])
                if length > 0 { isDiscontinuity = bytes[start + 1] & 0x80 != 0 }
                start += 1 + length
            }
            guard start <= end else { return nil }
            self.isDiscontinuity = isDiscontinuity
            payload = bytes[offset + 3] & 0x10 != 0 ? start..<end : end..<end
        }
    }

    // MARK: - Program tables

    /// The packet identifier of the first video of `codec` that a program map lists.
    private static func videoPID(in bytes: UnsafeRawBufferPointer, packets: [Packet], codec: DicomVideoCodec) -> Int? {
        let streamTypes: Set<UInt8>
        switch codec {
        case .mpeg2: streamTypes = [0x01, 0x02]
        case .h264: streamTypes = [0x1B]
        case .hevc: streamTypes = [0x24]
        case .unknown: return nil
        }
        var programMapPIDs: Set<Int> = []
        var sections: [Int: [UInt8]] = [:]
        for packet in packets where packet.pid == 0 || programMapPIDs.contains(packet.pid) {
            guard !packet.isScrambled, !packet.payload.isEmpty else { continue }
            var payload = packet.payload
            if packet.startsUnit {
                let first = payload.lowerBound + 1 + Int(bytes[payload.lowerBound])
                guard first <= payload.upperBound else { continue }
                payload = first..<payload.upperBound
                sections[packet.pid] = []
            }
            guard var section = sections[packet.pid] else { continue }
            section.append(contentsOf: bytes[payload])
            sections[packet.pid] = section
            guard section.count >= 3 else { continue }
            let length = 3 + (Int(section[1] & 0x0F) << 8 | Int(section[2]))
            guard section.count >= length, length >= 12 else { continue }
            sections[packet.pid] = nil
            if packet.pid == 0, section[0] == 0x00 {
                for entry in stride(from: 8, through: length - 8, by: 4)
                    where section[entry] != 0 || section[entry + 1] != 0 {
                    programMapPIDs.insert(Int(section[entry + 2] & 0x1F) << 8 | Int(section[entry + 3]))
                }
            } else if section[0] == 0x02 {
                var entry = 12 + (Int(section[10] & 0x0F) << 8 | Int(section[11]))
                while entry + 5 <= length - 4 {
                    if streamTypes.contains(section[entry]) {
                        return Int(section[entry + 1] & 0x1F) << 8 | Int(section[entry + 2])
                    }
                    entry += 5 + (Int(section[entry + 3] & 0x0F) << 8 | Int(section[entry + 4]))
                }
            }
        }
        return nil
    }

    // MARK: - Elementary stream

    private static func elementaryStream(
        of pid: Int, in bytes: UnsafeRawBufferPointer, packets: [Packet], failure: DicomVideoRemuxError
    ) throws -> Data {
        var output = Data()
        output.reserveCapacity(bytes.count)
        var unit: [UInt8]?
        var lastCounter: UInt8?
        for packet in packets where packet.pid == pid && !packet.payload.isEmpty {
            guard !packet.isScrambled else { throw failure }
            if let lastCounter, !packet.isDiscontinuity {
                // A packet may be sent twice.
                if packet.continuityCounter == lastCounter { continue }
                guard packet.continuityCounter == (lastCounter + 1) & 0x0F else { throw failure }
            }
            lastCounter = packet.continuityCounter
            if packet.startsUnit {
                if let unit { try appendPayload(ofPES: unit, to: &output, failure: failure) }
                unit = []
            }
            // The end of a unit that began before the recording is no picture.
            unit?.append(contentsOf: bytes[packet.payload])
        }
        if let unit { try appendPayload(ofPES: unit, to: &output, failure: failure) }
        guard !output.isEmpty else { throw failure }
        return output
    }

    private static func appendPayload(
        ofPES unit: [UInt8], to output: inout Data, failure: DicomVideoRemuxError
    ) throws {
        guard unit.count >= 9, unit[0] == 0, unit[1] == 0, unit[2] == 1, unit[6] & 0xF0 == 0x80 else { throw failure }
        let length = Int(unit[4]) << 8 | Int(unit[5])
        // Zero, allowed for video, means that the unit ends where the next one starts.
        let end = length == 0 ? unit.count : 6 + length
        let start = 9 + Int(unit[8])
        guard start <= end, end <= unit.count else { throw failure }
        output.append(contentsOf: unit[start..<end])
    }
}

extension DicomVideoRemuxer {
    /// `video` with its elementary stream in place of the MPEG transport stream that holds it, for what reads
    /// elementary streams. Any other video is returned as it is.
    /// - Throws: ``DicomVideoRemuxError/malformedTransportStream(codec:)`` when the video cannot be read out of it whole.
    public static func unwrappingTransportStream(_ video: DicomVideo) throws -> DicomVideo {
        guard let stream = try DicomMPEGTransportStream.videoElementaryStream(from: video.streamData, codec: video.codec)
        else { return video }
        return DicomVideo(
            sopClassUID: video.sopClassUID, sopInstanceUID: video.sopInstanceUID,
            studyInstanceUID: video.studyInstanceUID, seriesInstanceUID: video.seriesInstanceUID,
            modality: video.modality, patientName: video.patientName, patientID: video.patientID,
            imageType: video.imageType, transferSyntaxUID: video.transferSyntaxUID, transferSyntax: video.transferSyntax,
            columns: video.columns, rows: video.rows, numberOfFrames: video.numberOfFrames,
            lossyImageCompression: video.lossyImageCompression,
            lossyImageCompressionRatio: video.lossyImageCompressionRatio,
            lossyImageCompressionMethod: video.lossyImageCompressionMethod,
            sourceImageReferences: video.sourceImageReferences, streamData: stream,
            // The fragments of the file hold packets, so none of them is a range of the elementary stream.
            encapsulatedPixelDataDescriptor: DicomEncapsulatedPixelDataDescriptor(
                pixelDataOffset: video.encapsulatedPixelDataDescriptor.pixelDataOffset,
                numberOfFrames: video.encapsulatedPixelDataDescriptor.numberOfFrames,
                basicOffsetTable: DicomBasicOffsetTable(offsets: [], byteRange: 0..<0), extendedOffsetTable: nil,
                fragments: [], frameFragmentIndexes: [], diagnostics: []
            ),
            cine: video.cine, anatomicRegion: video.anatomicRegion
        )
    }
}
