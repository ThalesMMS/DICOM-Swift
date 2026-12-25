//
//  LibjpegTurboOracle.swift
//  DicomCoreTests
//
//  libjpeg-turbo's `cjpeg` and `djpeg` as the independent JPEG encoder and decoder of the codec
//  tests: synthetic PGM/PPM samples in, codestreams and decoded samples out. Tests skip when the
//  tools are not installed.
//
//  Thales Matheus Mendonça Santos — December 2026
//

import Foundation
import XCTest

/// libjpeg-turbo's `cjpeg` and `djpeg` as the independent JPEG encoder and decoder of the codec tests.
enum LibjpegTurboOracle {
    /// The path of a libjpeg-turbo tool; throws `XCTSkip` when it is not installed.
    static func requireExecutable(_ name: String) throws -> String {
        let pathDirectories = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let candidates = (pathDirectories + ["/opt/homebrew/bin", "/usr/local/bin"])
            .map { URL(fileURLWithPath: $0).appendingPathComponent(name).path }
        guard let executable = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw XCTSkip("libjpeg-turbo \(name) is not installed; the independent JPEG evidence needs it")
        }
        return executable
    }

    /// Runs a tool with `input` on standard input and returns its standard output.
    static func run(_ executable: String, arguments: [String], input: Data) throws -> Data {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inputURL = directory.appendingPathComponent("input"), outputURL = directory.appendingPathComponent("output")
        try input.write(to: inputURL)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments + ["-outfile", outputURL.path, inputURL.path]
        let standardError = Pipe()
        process.standardError = standardError
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let diagnostic = String(data: standardError.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(domain: "LibjpegTurboOracle", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "\(executable) \(arguments) failed: \(diagnostic)"])
        }
        return try Data(contentsOf: outputURL)
    }

    /// Encodes interleaved samples with `cjpeg`; `precision` above 8 writes a 16-bit PNM.
    static func encode(_ samples: [UInt16], width: Int, height: Int, components: Int, precision: Int,
                       arguments: [String]) throws -> Data {
        let cjpeg = try requireExecutable("cjpeg")
        return try run(cjpeg, arguments: ["-precision", "\(precision)"] + arguments,
                       input: pnm(samples, width: width, height: height, components: components, precision: precision))
    }

    /// Decodes a codestream with `djpeg` (accurate integer IDCT, no fancy upsampling unless asked) to interleaved samples.
    static func decode(_ jpeg: Data, arguments: [String] = []) throws -> [UInt16] {
        let djpeg = try requireExecutable("djpeg")
        return try samples(fromPNM: run(djpeg, arguments: ["-pnm"] + arguments, input: jpeg))
    }

    static func pnm(_ samples: [UInt16], width: Int, height: Int, components: Int, precision: Int) -> Data {
        var data = Data("\(components == 3 ? "P6" : "P5")\n\(width) \(height)\n\((1 << precision) - 1)\n".utf8)
        for sample in samples {
            if precision > 8 { data.append(UInt8(sample >> 8)) }
            data.append(UInt8(sample & 0xFF))
        }
        return data
    }

    static func samples(fromPNM data: Data) throws -> [UInt16] {
        let bytes = [UInt8](data)
        var index = 0
        func token() -> String {
            while index < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[index]) { index += 1 }
            let start = index
            while index < bytes.count, ![0x20, 0x0A, 0x0D, 0x09].contains(bytes[index]) { index += 1 }
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }
        let magic = token()
        guard magic == "P5" || magic == "P6", Int(token()) != nil, Int(token()) != nil, let maximum = Int(token()) else {
            throw NSError(domain: "LibjpegTurboOracle", code: -1, userInfo: [NSLocalizedDescriptionKey: "djpeg did not emit a binary PGM/PPM"])
        }
        index += 1
        if maximum < 256 { return bytes[index...].map(UInt16.init) }
        return stride(from: index, to: bytes.count - 1, by: 2).map { UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]) }
    }
}
