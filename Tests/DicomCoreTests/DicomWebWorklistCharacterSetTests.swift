//
//  DicomWebWorklistCharacterSetTests.swift
//  DicomCoreTests
//
//  Checks that a UPS-RS workitem whose DICOM JSON has text outside ASCII and no Specific Character Set
//  can be persisted by the server and written by the client's caller.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation
import XCTest
@testable import DicomCore

final class DicomWebWorklistCharacterSetTests: XCTestCase {
    private let base = "https://example.test/dicom-web"
    private let uid = "2.25.3425"

    private func send(_ server: DicomWebServer, _ path: String, _ data: DicomDataSet) async throws -> DicomWebHTTPResponse {
        try await server.send(.init(method: .post, url: URL(string: base + path)!,
            headers: ["Content-Type": "application/dicom+json"], body: try DicomJSONCodec.encode([data])))
    }

    private func labelled(_ label: String) -> DicomDataSet {
        var data = webWorkitemFixture()
        data.set(upsString(0x00741204, label, .LO))
        return data
    }

    func test_create_nonASCIITextWithoutCharacterSet_storesAPersistableWorkitem() async throws {
        let store = DicomInMemoryUnifiedProcedureStepStore()
        let server = DicomWebServer(unifiedProcedureSteps: .init(store: store), notifications: .init())
        let created = try await send(server, "/workitems?workitem=\(uid)", labelled("Tórax 胸部"))
        XCTAssertEqual(created.statusCode, 201)
        let record = try XCTUnwrap(store.transaction(sopInstanceUID: uid) { $0 })
        XCTAssertEqual(record.attributes.string(for: 0x00080005), "ISO_IR 192")
        let restored = try DicomUnifiedProcedureStepRecord(persisted: record.persisted)
        XCTAssertEqual(restored.attributes.string(for: 0x00741204), "Tórax 胸部")
    }

    func test_update_nonASCIITextWithoutCharacterSet_keepsTheWorkitemPersistable() async throws {
        let store = DicomInMemoryUnifiedProcedureStepStore()
        let server = DicomWebServer(unifiedProcedureSteps: .init(store: store), notifications: .init())
        let created = try await send(server, "/workitems?workitem=\(uid)", labelled("CHEST"))
        XCTAssertEqual(created.statusCode, 201)
        let updated = try await send(server, "/workitems/\(uid)", .init(elements: [upsString(0x00741204, "Tórax", .LO)]))
        XCTAssertEqual(updated.statusCode, 200)
        XCTAssertNil(updated.headers["Warning"])
        let record = try XCTUnwrap(store.transaction(sopInstanceUID: uid) { $0 })
        XCTAssertEqual(record.attributes.string(for: 0x00080005), "ISO_IR 192")
        XCTAssertEqual(try DicomUnifiedProcedureStepRecord(persisted: record.persisted).attributes.string(for: 0x00741204), "Tórax")
    }

    func test_create_asciiText_addsNoCharacterSet() async throws {
        let store = DicomInMemoryUnifiedProcedureStepStore()
        let server = DicomWebServer(unifiedProcedureSteps: .init(store: store), notifications: .init())
        let created = try await send(server, "/workitems?workitem=\(uid)", labelled("CHEST"))
        XCTAssertEqual(created.statusCode, 201)
        XCTAssertNil(try XCTUnwrap(store.transaction(sopInstanceUID: uid) { $0 }).attributes[0x00080005])
    }

    private func sendXML(_ server: DicomWebServer, _ path: String, _ data: DicomDataSet) async throws -> DicomWebHTTPResponse {
        var multipart = Data("--ups\r\nContent-Type: application/dicom+xml\r\n\r\n".utf8)
        multipart.append(try DicomNativeXMLCodec.encode(data)); multipart.append(Data("\r\n--ups--\r\n".utf8))
        return try await server.send(.init(method: .post, url: URL(string: base + path)!,
            headers: ["Content-Type": "multipart/related; type=\"application/dicom+xml\"; boundary=ups"], body: multipart))
    }

    /// Issue #3432: a Native DICOM Model document is Unicode too.
    func test_createAndUpdateInNativeXML_nonASCIITextWithoutCharacterSet_keepTheWorkitemPersistable() async throws {
        let store = DicomInMemoryUnifiedProcedureStepStore()
        let server = DicomWebServer(unifiedProcedureSteps: .init(store: store), notifications: .init())
        let created = try await sendXML(server, "/workitems?workitem=\(uid)", labelled("Tórax 胸部"))
        XCTAssertEqual(created.statusCode, 201)
        var record = try XCTUnwrap(store.transaction(sopInstanceUID: uid) { $0 })
        XCTAssertEqual(record.attributes.string(for: 0x00080005), "ISO_IR 192")
        XCTAssertEqual(try DicomUnifiedProcedureStepRecord(persisted: record.persisted).attributes.string(for: 0x00741204), "Tórax 胸部")
        let updated = try await sendXML(server, "/workitems/\(uid)", .init(elements: [upsString(0x00741204, "Tórax", .LO)]))
        XCTAssertEqual(updated.statusCode, 200)
        record = try XCTUnwrap(store.transaction(sopInstanceUID: uid) { $0 })
        XCTAssertEqual(record.attributes.string(for: 0x00080005), "ISO_IR 192")
        XCTAssertEqual(try DicomUnifiedProcedureStepRecord(persisted: record.persisted).attributes.string(for: 0x00741204), "Tórax")
    }

    func test_createInNativeXML_asciiText_addsNoCharacterSet() async throws {
        let store = DicomInMemoryUnifiedProcedureStepStore()
        let server = DicomWebServer(unifiedProcedureSteps: .init(store: store), notifications: .init())
        let created = try await sendXML(server, "/workitems?workitem=\(uid)", labelled("CHEST"))
        XCTAssertEqual(created.statusCode, 201)
        XCTAssertNil(try XCTUnwrap(store.transaction(sopInstanceUID: uid) { $0 }).attributes[0x00080005])
    }

    func test_client_nativeXMLNonASCIIWorkitemWithoutCharacterSet_isWritable() async throws {
        let store = DicomInMemoryUnifiedProcedureStepStore()
        try store.transaction(sopInstanceUID: uid) { $0 = .init(sopInstanceUID: uid, attributes: labelled("Tórax")) }
        let server = DicomWebServer(unifiedProcedureSteps: .init(store: store), notifications: .init())
        let client = DicomWebClient(configuration: .init(baseURL: URL(string: base)!), transport: server)
        let xml = "multipart/related; type=\"application/dicom+xml\""
        let response = try await client.retrieveWorkitem(uid, accept: xml)
        let workitem = try XCTUnwrap(response.workitems.first)
        XCTAssertEqual(workitem.string(for: 0x00741204), "Tórax")
        XCTAssertEqual(workitem.string(for: 0x00080005), "ISO_IR 192")
        XCTAssertNoThrow(try DicomDataSetWriter.dataSetData(from: workitem))
    }

    /// Issue #3437: the search asks for Native DICOM Model XML through the public API, as the retrieve does.
    func test_client_searchAcceptingXML_decodesTheWorkitemsOfTheMultipartResponse() async throws {
        let store = DicomInMemoryUnifiedProcedureStepStore()
        try store.transaction(sopInstanceUID: uid) { $0 = .init(sopInstanceUID: uid, attributes: labelled("Tórax")) }
        let server = DicomWebServer(unifiedProcedureSteps: .init(store: store), notifications: .init())
        let client = DicomWebClient(configuration: .init(baseURL: URL(string: base)!), transport: server)

        let response = try await client.searchWorkitems(accept: "multipart/related; type=\"application/dicom+xml\"")

        XCTAssertEqual(response.headers.dicomWebHeaderValue("Content-Type")?.hasPrefix("multipart/related"), true)
        let workitem = try XCTUnwrap(response.workitems.first)
        XCTAssertEqual(workitem.string(for: 0x00741204), "Tórax")
        XCTAssertEqual(workitem.string(for: 0x00080005), "ISO_IR 192")
    }

    func test_client_retrievedNonASCIIWorkitemWithoutCharacterSet_isWritable() async throws {
        let store = DicomInMemoryUnifiedProcedureStepStore()
        // The origin server holds text outside ASCII and declares no character set, as its DICOM JSON may.
        try store.transaction(sopInstanceUID: uid) { $0 = .init(sopInstanceUID: uid, attributes: labelled("Tórax")) }
        let server = DicomWebServer(unifiedProcedureSteps: .init(store: store), notifications: .init())
        let client = DicomWebClient(configuration: .init(baseURL: URL(string: base)!), transport: server)
        for response in [try await client.retrieveWorkitem(uid), try await client.searchWorkitems()] {
            let workitem = try XCTUnwrap(response.workitems.first)
            XCTAssertEqual(workitem.string(for: 0x00741204), "Tórax")
            XCTAssertEqual(workitem.string(for: 0x00080005), "ISO_IR 192")
            XCTAssertNoThrow(try DicomDataSetWriter.dataSetData(from: workitem))
        }
    }
}
