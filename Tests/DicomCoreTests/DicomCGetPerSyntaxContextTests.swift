//
//  DicomCGetPerSyntaxContextTests.swift
//  DicomCoreTests
//
//  Issue #3383: a C-GET proposes one context per encapsulated syntax for the classes the study holds, so a peer
//  that keeps one class in two compressed syntaxes and does not transcode returns both.
//

import Foundation
@testable import DicomCore
import XCTest

final class DicomCGetPerSyntaxContextTests: XCTestCase {
    private let ct = DicomStorageSOPClassUIDs.ctImageStorage
    private let syntaxes: [DicomTransferSyntax] = [.explicitVRLittleEndian, .implicitVRLittleEndian,
                                                   .jpeg2000Lossless, .jpegLSLossless]

    func test_studyClass_getsOneContextPerEncapsulatedSyntaxAfterTheFirstContexts() {
        let service = makeService()
        let mr = DicomStorageSOPClassUIDs.mrImageStorage
        let pdf = "1.2.840.10008.5.1.4.1.1.104.1"

        let contexts = service.presentationContexts(for: [ct, mr, pdf], transferSyntaxes: syntaxes,
                                                    encapsulatedContextSOPClassUIDs: [ct, mr],
                                                    perSyntaxContextSOPClassUIDs: [ct])

        let native = [DicomTransferSyntax.explicitVRLittleEndian.rawValue,
                      DicomTransferSyntax.implicitVRLittleEndian.rawValue]
        XCTAssertEqual(contexts.map(\.abstractSyntaxUID), [ct, mr, pdf, ct, ct, mr])
        XCTAssertEqual(contexts.map(\.transferSyntaxUIDs), [
            native, native, syntaxes.map(\.rawValue),
            [DicomTransferSyntax.jpeg2000Lossless.rawValue], [DicomTransferSyntax.jpegLSLossless.rawValue],
            [DicomTransferSyntax.jpeg2000Lossless.rawValue, DicomTransferSyntax.jpegLSLossless.rawValue]
        ])
        XCTAssertEqual(contexts.map(\.id), [1, 3, 5, 7, 9, 11])
    }

    func test_limitOf128_cutsTheSingleEncapsulatedContextsFirstThenTheLaterSyntaxes() {
        let service = makeService()
        let classes = (1...100).map { "1.2.840.10008.5.1.4.1.1.999.\($0)" }
        let study = Set(classes.prefix(20))

        let contexts = service.presentationContexts(for: classes, transferSyntaxes: syntaxes,
                                                    encapsulatedContextSOPClassUIDs: Set(classes),
                                                    perSyntaxContextSOPClassUIDs: study)

        XCTAssertEqual(contexts.count, 128)
        XCTAssertEqual(Array(contexts.prefix(100)).map(\.abstractSyntaxUID), classes)
        let extra = Array(contexts.dropFirst(100))
        XCTAssertEqual(extra.prefix(20).map(\.transferSyntaxUIDs),
                       Array(repeating: [DicomTransferSyntax.jpeg2000Lossless.rawValue], count: 20))
        XCTAssertEqual(extra.dropFirst(20).map(\.transferSyntaxUIDs),
                       Array(repeating: [DicomTransferSyntax.jpegLSLossless.rawValue], count: 8))
        XCTAssertTrue(extra.allSatisfy { study.contains($0.abstractSyntaxUID) },
                      "classes outside the study lose their encapsulated context first")
    }

    /// Issue #3443: when the limit cuts single encapsulated contexts, the common clinical classes keep theirs.
    func test_limitOf128_keepsTheEncapsulatedContextOfCommonClinicalClasses() {
        let service = makeService()
        let rare = (1...125).map { "1.2.840.10008.5.1.4.1.1.999.\($0)" }
        let mr = DicomStorageSOPClassUIDs.mrImageStorage
        let classes = rare + [ct, mr]

        let contexts = service.presentationContexts(for: classes, transferSyntaxes: syntaxes,
                                                    encapsulatedContextSOPClassUIDs: Set(classes))

        XCTAssertEqual(contexts.count, 128)
        XCTAssertEqual(contexts.suffix(3).map(\.abstractSyntaxUID), [ct, mr, ct],
                       "127 first contexts leave one, and a common class takes it before the 125 others")
        XCTAssertEqual(contexts.last?.transferSyntaxUIDs,
                       [DicomTransferSyntax.jpeg2000Lossless.rawValue, DicomTransferSyntax.jpegLSLossless.rawValue])
    }

    func test_peerHoldingOneClassInTwoCompressedSyntaxes_returnsBothAsStored() throws {
        let service = makeService()
        let peer = NonTranscodingGetPeer(sopClassUID: ct, held: [("2.25.33830001", .jpeg2000Lossless),
                                                                 ("2.25.33830002", .jpegLSLossless)])
        var received: [(String?, DicomTransferSyntax)] = []

        let result = try service.get(identifier: identifier(), storageSOPClassUIDs: [ct],
                                     encapsulatedStorageSOPClassUIDs: [ct], perSyntaxStorageSOPClassUIDs: [ct],
                                     using: peer, onInstance: { received.append(($0.sopInstanceUID, $0.transferSyntax)) })

        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(received.map(\.0), ["2.25.33830001", "2.25.33830002"])
        XCTAssertEqual(received.map(\.1), [.jpeg2000Lossless, .jpegLSLossless])
    }

    /// The case the per-syntax contexts exist for: with one encapsulated context the peer picks one syntax and
    /// has no context for the object it holds in the other.
    func test_singleEncapsulatedContext_leavesTheSecondCompressedFormBehind() throws {
        let service = makeService()
        let peer = NonTranscodingGetPeer(sopClassUID: ct, held: [("2.25.33830001", .jpeg2000Lossless),
                                                                 ("2.25.33830002", .jpegLSLossless)])
        var received: [String?] = []

        let result = try service.get(identifier: identifier(), storageSOPClassUIDs: [ct],
                                     encapsulatedStorageSOPClassUIDs: [ct],
                                     using: peer, onInstance: { received.append($0.sopInstanceUID) })

        XCTAssertEqual(result.status, 0xB000)
        XCTAssertEqual(received, ["2.25.33830001"])
        XCTAssertEqual(result.failedSuboperations, 1)
    }

    private func makeService() -> DicomDIMSEServiceSCU {
        DicomDIMSEServiceSCU(configuration: .init(host: "127.0.0.1", port: 104, calledAETitle: "PACS",
                                                  callingAETitle: "VIEWER", transferSyntaxes: syntaxes))
    }

    private func identifier() -> DicomDataSet {
        DicomDataSet(elements: [
            DicomDataElement(tag: 0x00080052, vr: .CS, value: .strings(["STUDY"])),
            DicomDataElement(tag: DicomTag.studyInstanceUID.rawValue, vr: .UI, value: .strings(["2.25.3383"]))
        ])
    }
}

/// A C-GET SCP that sends each object only on a context accepted in the syntax it holds the object in.
private final class NonTranscodingGetPeer: DicomAssociationTransport {
    private let sopClassUID: String
    private let held: [(sopInstanceUID: String, transferSyntax: DicomTransferSyntax)]
    private var responses: [Data] = []
    private var accepted: [DicomAcceptedPresentationContext] = []

    init(sopClassUID: String, held: [(String, DicomTransferSyntax)]) {
        self.sopClassUID = sopClassUID
        self.held = held.map { (sopInstanceUID: $0.0, transferSyntax: $0.1) }
    }

    func writePDU(_ data: Data) throws {
        switch try DicomPDUCodec.decode(data) {
        case .associationRequest(let request):
            let supported = Set([sopClassUID] + DicomQueryRetrieveModelPreference.get)
            let accept = DicomAssociationNegotiator.accept(
                request, supportedAbstractSyntaxUIDs: supported,
                preferredTransferSyntaxes: [.explicitVRLittleEndian, .jpeg2000Lossless, .jpegLSLossless],
                roleSelectionPolicy: .acceptProposed, supportedSCUAbstractSyntaxUIDs: supported)
            accepted = accept.presentationContexts.compactMap { context in
                guard context.result == .acceptance, let syntax = context.transferSyntaxUID,
                      let requested = request.presentationContexts.first(where: { $0.id == context.id }) else {
                    return nil
                }
                return DicomAcceptedPresentationContext(id: context.id, abstractSyntaxUID: requested.abstractSyntaxUID,
                                                        transferSyntaxUID: syntax)
            }
            responses.append(try DicomPDUCodec.encode(.associationAccept(accept)))
        case .pData(let pdvs):
            for pdv in pdvs where pdv.isCommand {
                let command = try DicomDIMSECommandSet.decode(pdv.data)
                guard command.commandField == DicomDIMSECommandField.cGetRQ else { continue }
                try answerGet(command, contextID: pdv.presentationContextID)
            }
        case .releaseRequest:
            responses.append(try DicomPDUCodec.encode(.releaseResponse))
        default:
            break
        }
    }

    func readPDU() throws -> Data {
        guard !responses.isEmpty else { throw DicomNetworkError.invalidPDULength(expected: 1, actual: 0) }
        return responses.removeFirst()
    }

    private func answerGet(_ command: DicomDIMSECommandSet, contextID: UInt8) throws {
        var completed: UInt16 = 0
        var failed: UInt16 = 0
        for (index, object) in held.enumerated() {
            guard let context = accepted.first(where: {
                $0.abstractSyntaxUID == sopClassUID && $0.transferSyntax == object.transferSyntax
            }) else {
                failed += 1
                continue
            }
            completed += 1
            try enqueue(command: DicomDIMSECommandSet(
                affectedSOPClassUID: sopClassUID, commandField: DicomDIMSECommandField.cStoreRQ,
                messageID: UInt16(40 + index), commandDataSetType: DicomDIMSECommandDataSetType.hasDataSet,
                priority: 0, affectedSOPInstanceUID: object.sopInstanceUID), contextID: context.id)
            let dataSet = DicomDataSet(elements: [
                DicomDataElement(tag: DicomTag.sopClassUID.rawValue, vr: .UI, value: .strings([sopClassUID])),
                DicomDataElement(tag: DicomTag.sopInstanceUID.rawValue, vr: .UI, value: .strings([object.sopInstanceUID]))
            ])
            responses.append(try DicomPDUCodec.encode(.pData([DicomPDV(
                presentationContextID: context.id, isCommand: false, isLastFragment: true,
                data: try DicomDataSetWriter.dataSetData(from: dataSet, transferSyntax: .explicitVRLittleEndian))])))
        }
        try enqueue(command: DicomDIMSECommandSet(
            affectedSOPClassUID: command.affectedSOPClassUID, commandField: DicomDIMSECommandField.cGetRSP,
            messageIDBeingRespondedTo: command.messageID, commandDataSetType: DicomDIMSECommandDataSetType.noDataSet,
            status: failed == 0 ? 0 : 0xB000, remainingSuboperations: 0, completedSuboperations: completed,
            failedSuboperations: failed, warningSuboperations: 0), contextID: contextID)
    }

    private func enqueue(command: DicomDIMSECommandSet, contextID: UInt8) throws {
        responses.append(try DicomPDUCodec.encode(.pData([DicomPDV(
            presentationContextID: contextID, isCommand: true, isLastFragment: true, data: try command.encoded())])))
    }
}
