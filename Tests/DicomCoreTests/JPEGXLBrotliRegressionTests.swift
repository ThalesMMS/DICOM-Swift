//
//  JPEGXLBrotliRegressionTests.swift
//  DicomCoreTests
//
//  Checks Brotli dictionary boundaries and final empty metadata blocks against reference decoding.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation
import XCTest
@testable import DicomJPEGXL

final class JPEGXLBrotliRegressionTests: XCTestCase {
    func test_dictionaryWordBeyondTheData_returnsAnEmptyBody() {
        let end = BrotliStaticDictionary.data.count
        for offset in [end, end + 1] {
            XCTAssertEqual(BrotliStaticDictionary.transformWord(wordOffset: offset, length: 4, transformIdx: 0), [])
        }
    }

    func test_emptyFinalMetadataBlock_matchesTheReferenceDecoder() throws {
        // WBITS=16, ISLAST=1, ISLASTEMPTY=0, MNIBBLES=0, MSKIPBYTES=0.
        // Reference Brotli (Node zlib.brotliDecompressSync) accepts this stream.
        XCTAssertEqual(try BrotliDecoder.decode(Data([0x1A])), Data())
    }
    /// RFC 7932 §3.4 (issue #3010): with three symbols the first one in the stream takes the 1-bit
    /// code even when it is not the smallest. The stream is the upstream SwiftJXL regression case.
    func test_simplePrefixCodeWithThreeSymbols_assignsLengthsInStreamOrder() throws {
        let stream = Data([0x42, 0x00, 0x00, 0x00, 0x64, 0x50, 0x80, 0x40, 0x60, 0x10, 0x80, 0x06])
        XCTAssertEqual(try BrotliDecoder.decode(stream), Data([0x41, 0x01, 0x02]))
    }

    func test_metadata_isSkippedBetweenUncompressedBlocks() throws {
        var writer = BitWriter()
        writer.writeBit(false) // WBITS = 16
        appendMetadata([], to: &writer)
        appendUncompressed([65, 66], to: &writer)
        appendMetadata([97, 98, 99], to: &writer)
        appendUncompressed([67], to: &writer)
        writer.writeBit(true)
        writer.writeBit(true) // ISLASTEMPTY
        let bytes = writer.finishToData()
        let slice = (Data([255]) + bytes).dropFirst()
        XCTAssertEqual(try BrotliDecoder.decode(slice), Data([65, 66, 67]))
    }

    func test_maxOutputSize_refusesTheMetaBlockThatWouldPassIt() throws {
        var writer = BitWriter()
        writer.writeBit(false) // WBITS = 16
        appendUncompressed([65, 66], to: &writer)
        appendUncompressed([67], to: &writer)
        writer.writeBit(true)
        writer.writeBit(true) // ISLASTEMPTY
        let stream = writer.finishToData()
        XCTAssertEqual(try BrotliDecoder.decode(stream, maxOutputSize: 3), Data([65, 66, 67]))
        XCTAssertThrowsError(try BrotliDecoder.decode(stream, maxOutputSize: 2)) { error in
            XCTAssertEqual(error as? BrotliError, .outputBufferOverflow(needed: 3, capacity: 2))
        }
    }

    /// 809 bytes that expand to 1 GiB of zeros (the reference `brotli` tool's output). With a limit, the decoder
    /// stops at the first 16 MiB meta-block instead of allocating the whole output.
    func test_maxOutputSize_stopsAStreamThatExpandsToAGibibyte() throws {
        let stream = try XCTUnwrap(Data(base64Encoded: Self.zerosGibibyte))
        XCTAssertEqual(stream.count, 809)
        XCTAssertThrowsError(try BrotliDecoder.decode(stream, maxOutputSize: 1 << 20)) { error in
            guard case BrotliError.outputBufferOverflow(_, let capacity) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(capacity, 1 << 20)
        }
    }

    private static let zerosGibibyte = """
        z///fwAkAOKxQHLv//n//w+ABEAcFoDu/T////8BkACIwwLQvf/n//8/ABIAcVgAuvf//P//B0ACIA4LQPf+n////wBIAMRhAeje\
        //P//x8ACYA4LADd+3/+//8DIAEQhwWge//P//9/ACQA4rAAdO//+f//D4AEQBwWgO79P////wGQAIjDAtC9/+f//z8AEgBxWAC6\
        9//8//8HQAIgDgtA9/6f////AEgAxGEB6N7/8///HwAJgDgsAN37f/7//wMgARCHBaB7/8///38AJADisAB07//5//8PgARAHBaA\
        7v0/////AZAAiMMC0L3/5///PwASAHFYALr3//z//wdAAiAOC0D3/p////8ASADEYQHo3v/z//8fAAmAOCwA3ft//v//AyABEIcF\
        oHv/z///fwAkAOKwAHTv//n//w+ABEAcFoDu/T////8BkACIwwLQvf/n//8/ABIAcVgAuvf//P//B0ACIA4LQPf+n////wBIAMRh\
        Aeje//P//x8ACYA4LADd+3/+//8DIAEQhwWge//P//9/ACQA4rAAdO//+f//D4AEQBwWgO79P////wGQAIjDAtC9/+f//z8AEgBx\
        WAC69//8//8HQAIgDgtA9/6f////AEgAxGEB6N7/8///HwAJgDgsAN37f/7//wMgARCHBaB7/8///38AJADisAB07//5//8PgARA\
        HBaA7v0/////AZAAiMMC0L3/5///PwASAHFYALr3//z//wdAAiAOC0D3/p////8ASADEYQHo3v/z//8fAAmAOCwA3ft//v//AyAB\
        EIcFoHv/z///fwAkAOKwAHTv//n//w+ABEAcFoDu/T////8BkACIwwLQvf/n//8/ABIAcVgAuvf//P//B0ACIA4LQPf+n////wBI\
        AMRhAeje//P//x8ACYA4LADd+3/+//8DIAEQhwWge//P//9/ACQA4rAAdO//+f//D4AEQBwWgO79P////wGQAIjDAtC9/+f//z8A\
        EgBxWAC69//8//8HQAIgDgtA9/6f////AEgAxGEB6N7/8///HwAJgDgsAN37f/7//wMgARCHBaB7/z8=
        """

    func test_metadata_rejectsNonzeroPaddingAndNoncanonicalLength() {
        for noncanonical in [false, true] {
            var writer = BitWriter()
            writer.writeBit(false) // ISLAST
            writer.write(bits: 2, value: 3)
            writer.writeBit(false) // reserved
            writer.write(bits: 2, value: noncanonical ? 2 : 0)
            if noncanonical { writer.write(bits: 16, value: 0) }
            else { writer.write(bits: 2, value: 3) }
            var reader = BitReader(writer.finishToData())
            XCTAssertThrowsError(try BrotliMetaBlockReader.readMetaBlockHeader(from: &reader))
        }
    }

    func test_literalContextMap_isRefusedBeforeReadingDistanceTreeCount() {
        var writer = BitWriter()
        writer.write(bits: 11, value: 0) // three block types, NPOSTFIX, NDIRECT, context mode
        writer.writeBit(true)
        writer.write(bits: 3, value: 0) // NTREESL = 2
        let mapStart = writer.bitCount
        writer.write(bits: 8, value: 255) // CMAPL, not NTREESD
        var reader = BitReader(writer.finishToData())
        XCTAssertThrowsError(try BrotliCompressedMetaBlockHeader.read(from: &reader)) { error in
            guard case BrotliError.notImplemented = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(reader.position, mapStart)
    }

    private func appendMetadata(_ bytes: [UInt8], to writer: inout BitWriter) {
        writer.writeBit(false)
        writer.write(bits: 2, value: 3)
        writer.writeBit(false)
        writer.write(bits: 2, value: bytes.isEmpty ? 0 : 1)
        if !bytes.isEmpty { writer.write(bits: 8, value: UInt32(bytes.count - 1)) }
        writer.alignToByte()
        for byte in bytes { writer.write(bits: 8, value: UInt32(byte)) }
    }

    private func appendUncompressed(_ bytes: [UInt8], to writer: inout BitWriter) {
        writer.writeBit(false)
        writer.write(bits: 2, value: 0)
        writer.write(bits: 16, value: UInt32(bytes.count - 1))
        writer.writeBit(true)
        writer.alignToByte()
        for byte in bytes { writer.write(bits: 8, value: UInt32(byte)) }
    }
}
