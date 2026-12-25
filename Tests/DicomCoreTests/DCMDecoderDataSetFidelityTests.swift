//
//  DCMDecoderDataSetFidelityTests.swift
//  DicomCoreTests
//
//  The data set a decoder rebuilds from a Part 10 file keeps what the file holds: the defects the pydicom
//  differential found in `dicomtool convert` (issue #3436), each over bytes built here.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation
import XCTest
@testable import DicomCore

final class DCMDecoderDataSetFidelityTests: XCTestCase {
    private enum Syntax { case implicitLittle, explicitLittle, explicitBig }

    /// One data element as the syntax encodes it. `vr` nil writes no VR field, as Implicit VR does.
    private func element(_ tag: UInt32, _ vr: String?, _ value: [UInt8], length: UInt32? = nil, _ syntax: Syntax) -> [UInt8] {
        let big = syntax == .explicitBig
        func u16(_ value: UInt16) -> [UInt8] { big ? [UInt8(value >> 8), UInt8(value & 0xFF)] : [UInt8(value & 0xFF), UInt8(value >> 8)] }
        func u32(_ value: UInt32) -> [UInt8] { big ? u16(UInt16(value >> 16)) + u16(UInt16(value & 0xFFFF)) : u16(UInt16(value & 0xFFFF)) + u16(UInt16(value >> 16)) }
        let declared = length ?? UInt32(value.count)
        var bytes = u16(UInt16(tag >> 16)) + u16(UInt16(tag & 0xFFFF))
        if let vr, syntax != .implicitLittle {
            bytes += Array(vr.utf8)
            bytes += ["OB", "OW", "OF", "SQ", "UN"].contains(vr) ? [0, 0] + u32(declared) : u16(UInt16(declared))
        } else {
            bytes += u32(declared)
        }
        return bytes + value
    }

    private func unsigned(_ tag: UInt32, _ value: UInt16, _ syntax: Syntax) -> [UInt8] {
        element(tag, "US", syntax == .explicitBig ? [UInt8(value >> 8), UInt8(value & 0xFF)] : [UInt8(value & 0xFF), UInt8(value >> 8)], syntax)
    }

    /// An item of defined length; item tags have no VR field in any syntax.
    private func item(_ content: [UInt8], _ syntax: Syntax) -> [UInt8] {
        element(0xFFFEE000, nil, content, syntax == .explicitBig ? .explicitBig : .implicitLittle)
    }

    private func part10(_ dataSet: [UInt8], _ syntax: Syntax) -> Data {
        let uid: String
        switch syntax {
        case .implicitLittle: uid = "1.2.840.10008.1.2"
        case .explicitLittle: uid = "1.2.840.10008.1.2.1"
        case .explicitBig: uid = "1.2.840.10008.1.2.2"
        }
        var uidBytes = Array(uid.utf8)
        if !uidBytes.count.isMultiple(of: 2) { uidBytes.append(0) }
        let transferSyntax = element(0x00020010, "UI", uidBytes, .explicitLittle)
        let count = UInt32(transferSyntax.count)
        let groupLength = element(0x00020000, "UL", [UInt8(count & 0xFF), UInt8(count >> 8), 0, 0], .explicitLittle)
        return Data([UInt8](repeating: 0, count: 128) + Array("DICM".utf8) + groupLength + transferSyntax + dataSet)
    }

    /// The image attributes of a native single-frame grayscale image, up to Pixel Data.
    private func imageHeader(rows: UInt16, columns: UInt16, bitsAllocated: UInt16, _ syntax: Syntax) -> [UInt8] {
        unsigned(0x00280002, 1, syntax) + element(0x00280004, "CS", Array("MONOCHROME2 ".utf8), syntax)
            + unsigned(0x00280010, rows, syntax) + unsigned(0x00280011, columns, syntax)
            + unsigned(0x00280100, bitsAllocated, syntax) + unsigned(0x00280101, bitsAllocated, syntax)
            + unsigned(0x00280102, bitsAllocated - 1, syntax) + unsigned(0x00280103, 0, syntax)
    }

    /// Modality SR: an object the decoder loads without Pixel Data.
    private func report(_ syntax: Syntax) -> [UInt8] {
        element(0x00080060, syntax == .implicitLittle ? nil : "CS", Array("SR".utf8), syntax)
    }

    // MARK: - 1. Objects without Pixel Data

    func test_dataSetOnlyLoad_objectWithoutPixelDataOrSOPClass_isReadAndTheImageLoadStillRefusesIt() throws {
        let file = part10(element(0x00100010, "PN", Array("Doe^Jane".utf8), .explicitLittle), .explicitLittle)

        XCTAssertThrowsError(try DCMDecoder(data: file))
        let dataSet = try DCMDecoder(data: file, requiresImage: false).dataSet
        XCTAssertEqual(dataSet.string(for: .patientName), "Doe^Jane")
    }

    func test_dataSetOnlyLoad_privateCreatorOfAnImplicitVRFile_isLO() throws {
        let file = part10(element(0x3F030010, nil, Array("ACME MEDICAL".utf8), .implicitLittle), .implicitLittle)

        let creator = try XCTUnwrap(DCMDecoder(data: file, requiresImage: false).dataSet[0x3F030010])
        XCTAssertEqual(creator.vr, .LO)
        XCTAssertEqual(creator.value, .strings(["ACME MEDICAL"]))
    }

    /// Issue #4365: a Private Creator (LO, up to 64 bytes) of an Implicit VR file is read whole, however long it is,
    /// and in the default repertoire whatever character set the file declares.
    func test_privateCreatorOfAnImplicitVRFile_isReadWholeInTheDefaultRepertoire() throws {
        let syntax = Syntax.implicitLittle
        for creator in [String(repeating: "A", count: 44), "Applicare/Centricity Radiology Web/Version 1.0",
                        "http://www.gemedicalsystems.com/it_solutions/rad_pacs/", String(repeating: "Z", count: 64), "ACME~1"] {
            let nested = element(0x31150010, nil, Array(creator.utf8), syntax)
            let file = part10(element(0x00080005, nil, Array("ISO_IR 13 ".utf8), syntax) + report(syntax)
                              + element(0x00081140, nil, item(nested, syntax), syntax)
                              + element(0x31150010, nil, Array(creator.utf8), syntax), syntax)

            let decoder = try DCMDecoder(data: file)
            XCTAssertEqual(decoder.info(for: 0x31150010), creator)
            XCTAssertEqual(decoder.dataSet[0x31150010]?.value, .strings([creator]))
            XCTAssertEqual(decoder.dataSet.sequenceItems(for: 0x00081140).first?[0x31150010]?.value, .strings([creator]))
        }
    }

    // MARK: - 2. Sequences the file does not encode as SQ

    func test_undefinedLengthPrivateElementOfAnImplicitVRFile_isASequenceWithItsItems() throws {
        let syntax = Syntax.implicitLittle
        let nested = element(0x00100020, nil, Array("ID-1".utf8), syntax)
        let delimiter = element(0xFFFEE0DD, nil, [], syntax)
        let file = part10(element(0x00010001, nil, item(nested, syntax) + delimiter, length: 0xFFFF_FFFF, syntax)
                          + report(syntax) + element(0x00100010, nil, Array("Doe^Jane".utf8), syntax), syntax)

        let dataSet = try DCMDecoder(data: file).dataSet
        let sequence = try XCTUnwrap(dataSet[0x00010001])
        XCTAssertEqual(sequence.vr, .SQ)
        XCTAssertEqual(sequence.sequenceItems.count, 1)
        XCTAssertEqual(sequence.sequenceItems.first?.dataSet.string(for: .patientID), "ID-1")
        XCTAssertEqual(dataSet.string(for: .patientName), "Doe^Jane")
    }

    /// PS3.5 6.2.2: the items of a sequence written with explicit VR UN are in Implicit VR Little Endian.
    func test_sequenceEncodedWithExplicitVRUN_keepsItsImplicitVRItems() throws {
        let syntax = Syntax.explicitLittle
        let nested = element(0x00081150, nil, Array("1.2.840.10008.5.1.4.1.1.481.5\0".utf8), .implicitLittle)
        let delimiter = element(0xFFFEE0DD, nil, [], .implicitLittle)
        let file = part10(report(syntax) + element(0x00100010, "PN", Array("Doe^Jane".utf8), syntax)
                          // Referenced RT Plan Sequence with a defined length, as GDCM writes it.
                          + element(0x300C0002, "UN", item(nested, .implicitLittle), syntax)
                          // A private sequence of undefined length.
                          + element(0x44531001, "UN", item(nested, .implicitLittle) + delimiter, length: 0xFFFF_FFFF, syntax)
                          + element(0x44531002, "LO", Array("AFTER ".utf8), syntax), syntax)

        let dataSet = try DCMDecoder(data: file).dataSet
        for tag in [0x300C0002, 0x44531001] {
            let sequence = try XCTUnwrap(dataSet[tag])
            XCTAssertEqual(sequence.vr, .SQ, String(format: "%08X", tag))
            XCTAssertEqual(sequence.sequenceItems.first?.dataSet.string(for: 0x00081150), "1.2.840.10008.5.1.4.1.1.481.5",
                           String(format: "%08X", tag))
        }
        XCTAssertEqual(dataSet.string(for: 0x44531002), "AFTER")
    }

    // MARK: - 3. 8-bit samples in big-endian OW

    func test_bigEndianEightBitPixelDataDeclaredOW_isGivenInSampleOrder() throws {
        let syntax = Syntax.explicitBig
        // Samples 1, 2, 3: an OW value holds them as byte-swapped 16-bit words, the pad byte before the last one.
        let file = part10(imageHeader(rows: 1, columns: 3, bitsAllocated: 8, syntax)
                          + element(0x7FE00010, "OW", [2, 1, 0, 3], syntax), syntax)

        let decoder = try DCMDecoder(data: file)
        XCTAssertEqual(decoder.getPixels8(), [1, 2, 3])
        let pixelData = try XCTUnwrap(DicomPart10PixelDataPreserver.dataSet(from: decoder)[.pixelData])
        XCTAssertEqual(pixelData.vr, .OB)
        XCTAssertEqual(pixelData.value, .bytes(Data([1, 2, 3])))
    }

    // MARK: - 4. Pixel Data inside a Sequence Item

    func test_pixelDataOfAnIconImageSequenceItem_isKept() throws {
        let syntax = Syntax.explicitLittle
        let icon = unsigned(0x00280010, 1, syntax) + unsigned(0x00280011, 2, syntax)
            + element(0x7FE00010, "OW", [1, 0, 2, 0], syntax)
        let file = part10(report(syntax) + element(0x00100010, "PN", Array("Doe^Jane".utf8), syntax)
                          + element(0x00880200, "SQ", item(icon, syntax), syntax), syntax)

        let dataSet = try DCMDecoder(data: file).dataSet
        let iconItem = try XCTUnwrap(dataSet[0x00880200]?.sequenceItems.first?.dataSet)
        XCTAssertEqual(iconItem.int(for: .columns), 2)
        XCTAssertEqual(iconItem[.pixelData]?.vr, .OW)
        XCTAssertEqual(iconItem[.pixelData]?.value, .bytes(Data([1, 0, 2, 0])))
    }

    /// Issue #4367: the fragments of a compressed icon are kept with their items and their delimiter.
    func test_encapsulatedPixelDataOfAnIconImageSequenceItem_isKept() throws {
        let syntax = Syntax.explicitLittle
        let fragments = [UInt8](DicomInstanceSplitter.encapsulate(Data([1, 2, 3, 4])))
        for vr in ["OB", "UN"] {
            let icon = unsigned(0x00280010, 1, syntax) + unsigned(0x00280011, 2, syntax)
                + element(0x7FE00010, vr, fragments, length: 0xFFFF_FFFF, syntax)
            let file = part10(report(syntax) + element(0x00880200, "SQ", item(icon, syntax), syntax)
                              + element(0x00880904, "LO", Array("AFTER ".utf8), syntax), syntax)

            let dataSet = try DCMDecoder(data: file).dataSet
            let pixelData = try XCTUnwrap(dataSet[0x00880200]?.sequenceItems.first?.dataSet[.pixelData])
            XCTAssertEqual(pixelData.vr, .OB)
            XCTAssertEqual(pixelData.value, .bytes(Data(fragments)))
            XCTAssertTrue(pixelData.hasUndefinedLengthFragments)
            XCTAssertEqual(dataSet.string(for: 0x00880904), "AFTER")
        }
    }

    /// Issue #3438: between Big and Little Endian the Pixel Data of a Sequence Item is swapped by the item's own
    /// Bits Allocated, as the other word values of the item are.
    func test_bigEndianPixelDataOfAnIconImageSequenceItem_isSwappedForLittleEndian() throws {
        let syntax = Syntax.explicitBig
        let icon = unsigned(0x00280010, 1, syntax) + unsigned(0x00280011, 2, syntax) + unsigned(0x00280100, 16, syntax)
            + element(0x7FE00010, "OW", [0, 1, 0, 2], syntax)
        let eightBitIcon = unsigned(0x00280010, 1, syntax) + unsigned(0x00280011, 2, syntax) + unsigned(0x00280100, 8, syntax)
            + element(0x7FE00010, "OW", [2, 1], syntax)
        let file = part10(report(syntax) + element(0x00100010, "PN", Array("Doe^Jane".utf8), syntax)
                          + element(0x00880200, "SQ", item(icon, syntax) + item(eightBitIcon, syntax), syntax), syntax)

        let dataSet = try DCMDecoder(data: file).dataSet.littleEndianBinaryValues(from: .explicitVRBigEndian)
        let items = try XCTUnwrap(dataSet[0x00880200]?.sequenceItems)
        XCTAssertEqual(items.first?.dataSet[.pixelData]?.value, .bytes(Data([1, 0, 2, 0])))
        // 8-bit samples 1, 2 in an OW value: the words are swapped, so the Little Endian OW value is in sample order.
        XCTAssertEqual(items.last?.dataSet[.pixelData]?.value, .bytes(Data([1, 2])))
    }

    // MARK: - Private elements written as UN (issue #3438)

    /// A private element with explicit VR UN takes the VR its creator's definition gives, at the root and inside
    /// a Sequence Item; its value is read as Implicit VR Little Endian even in a Big Endian file.
    func test_privateElementWrittenAsUN_takesTheVROfItsCreatorsDefinition() throws {
        for syntax in [Syntax.explicitLittle, .explicitBig] {
            // AGFA (0019,xx13) Sensitometry Name is LO, (0019,xx60) Total number of series is US.
            let block = element(0x00190010, "LO", Array("AGFA".utf8), syntax)
                + element(0x00191013, "UN", Array("E25 ".utf8), syntax)
                + element(0x00191060, "UN", [1, 0], syntax)
                // No definition for this element of the creator: it stays UN.
                + element(0x001910FE, "UN", [1, 0], syntax)
            let file = part10(report(syntax) + element(0x00100010, "PN", Array("Doe^Jane".utf8), syntax) + block
                              + element(0x00400275, "SQ", item(block, syntax), syntax), syntax)

            let root = try DCMDecoder(data: file).dataSet
            let nested = try XCTUnwrap(root[0x00400275]?.sequenceItems.first?.dataSet)
            for dataSet in [root, nested] {
                XCTAssertEqual(dataSet[0x00191013]?.vr, .LO, "\(syntax)")
                XCTAssertEqual(dataSet[0x00191013]?.value, .strings(["E25"]), "\(syntax)")
                XCTAssertEqual(dataSet[0x00191060]?.vr, .US, "\(syntax)")
                XCTAssertEqual(dataSet[0x00191060]?.value, .unsignedIntegers([1]), "\(syntax)")
                XCTAssertEqual(dataSet[0x001910FE]?.vr, .UN, "\(syntax)")
                XCTAssertEqual(dataSet[0x001910FE]?.value, .bytes(Data([1, 0])), "\(syntax)")
            }
        }
    }

    /// Without the creator the definition cannot be found, and text outside the default repertoire has no
    /// character set to be read by: both stay UN with the bytes of the file.
    func test_privateElementWrittenAsUN_withoutCreatorOrWithNonASCIIText_staysUN() throws {
        let syntax = Syntax.explicitLittle
        let file = part10(report(syntax) + element(0x00100010, "PN", Array("Doe^Jane".utf8), syntax)
                          + element(0x00190010, "LO", Array("AGFA".utf8), syntax)
                          + element(0x00191013, "UN", [0xC9, 0x32], syntax)
                          + element(0x00211060, "UN", [1, 0], syntax), syntax)

        let dataSet = try DCMDecoder(data: file).dataSet
        XCTAssertEqual(dataSet[0x00191013]?.vr, .UN)
        XCTAssertEqual(dataSet[0x00191013]?.value, .bytes(Data([0xC9, 0x32])))
        XCTAssertEqual(dataSet[0x00211060]?.vr, .UN)
    }

    // MARK: - 5. A zero-length element that ends the file

    func test_zeroLengthElementAtTheEndOfTheFile_isKept() throws {
        let syntax = Syntax.explicitLittle
        let file = part10(report(syntax) + element(0x00100010, "PN", Array("Doe^Jane".utf8), syntax)
                          + element(0x00640009, "OF", [], syntax), syntax)

        let dataSet = try DCMDecoder(data: file).dataSet
        let last = try XCTUnwrap(dataSet[0x00640009])
        XCTAssertEqual(last.vr, .OF)
        XCTAssertEqual(last.value, .empty)
    }

    func test_elementDeclaringBytesTheFileDoesNotHold_isNotTakenForAnEmptyLastElement() throws {
        let syntax = Syntax.explicitLittle
        let file = part10(report(syntax) + element(0x00100010, "PN", Array("Doe^Jane".utf8), syntax)
                          + element(0x00640009, "OF", [], length: 8, syntax), syntax)

        XCTAssertNil(try DCMDecoder(data: file).dataSet[0x00640009])
    }

    // MARK: - 6. Pixel Data longer than its frames

    func test_pixelDataValueLongerThanItsFrames_isKeptWhole() throws {
        let syntax = Syntax.explicitLittle
        let value: [UInt8] = [1, 0, 2, 0, 0xAA, 0xBB, 0xCC, 0xDD]
        let file = part10(imageHeader(rows: 1, columns: 2, bitsAllocated: 16, syntax)
                          + element(0x7FE00010, "OW", value, syntax), syntax)

        let decoder = try DCMDecoder(data: file)
        XCTAssertEqual(decoder.getPixels16(), [1, 2])
        XCTAssertEqual(try DicomPart10PixelDataPreserver.dataSet(from: decoder)[.pixelData]?.value, .bytes(Data(value)))
    }

    func test_padByteOfAnOddPixelDataValue_isNotPartOfTheValue() throws {
        let syntax = Syntax.explicitLittle
        let file = part10(imageHeader(rows: 1, columns: 3, bitsAllocated: 8, syntax)
                          + element(0x7FE00010, "OB", [1, 2, 3, 0], syntax), syntax)

        let decoder = try DCMDecoder(data: file)
        XCTAssertEqual(try DicomPart10PixelDataPreserver.dataSet(from: decoder)[.pixelData]?.value, .bytes(Data([1, 2, 3])))
    }
}

extension DicomDataSet {
    /// The data set with the top-level sequences `tags` as the UN elements in which a system with an old dictionary
    /// writes them: their items are in Implicit VR Little Endian (PS3.5 6.2.2, issue #4388). Another `itemSyntax` is that
    /// of a file whose sequences were only renamed to UN.
    func givingSequencesAsUN(_ tags: Set<Int>, undefinedLength: Bool,
                             itemSyntax: DicomTransferSyntax = .implicitVRLittleEndian) throws -> DicomDataSet {
        DicomDataSet(elements: try elements.map { element in
            guard element.vr == .SQ, tags.contains(element.tag) else { return element }
            let encoded = try DicomDataSetWriter.dataSetData(from: DicomDataSet(elements: [element]),
                                                             transferSyntax: itemSyntax)
            var value = Data(encoded.dropFirst(itemSyntax.isExplicitVR ? 12 : 8))
            if undefinedLength { value.append(contentsOf: [0xFE, 0xFF, 0xDD, 0xE0, 0, 0, 0, 0]) }
            return DicomDataElement(tag: element.tag, vr: .UN, value: .bytes(value), hasUndefinedLengthFragments: undefinedLength)
        })
    }
}
