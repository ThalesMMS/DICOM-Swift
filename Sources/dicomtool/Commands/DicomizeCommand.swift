//
//  DicomizeCommand.swift
//  dicomtool
//
//  `dicomtool image dicomize`: an image file as Secondary Capture or VL Photographic instances through
//  DicomDicomizedImage (issue #3430). A JPEG is kept as it is; the pages of a file become frames.
//

import ArgumentParser
import DicomCore
import Foundation

struct DicomizeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "dicomize",
        abstract: "Wrap an image file as Secondary Capture or VL Photographic instances, keeping a JPEG as it is",
        discussion: """
            Use this for a JPEG that must not be recompressed, a grayscale or 16-bit image that must stay so, a \
            multi-page file (its pages become frames or instances) or a VL Photographic Image. `image to-dicom` is the \
            simpler command: it decodes the first page only and always writes one 8-bit RGB Secondary Capture.
            """)

    enum Kind: String, ExpressibleByArgument, CaseIterable {
        case secondaryCapture = "secondary-capture"
        case photograph
    }

    @Argument(help: "Image file (PNG, TIFF, JPEG, HEIC, BMP, GIF…)", completion: .file()) var input: String
    @Option(name: [.short, .long], help: "Output Part 10 file; further instances of the same input are numbered -2, -3…") var output: String
    @Option(name: .long, help: "IOD of the instances: secondary-capture or photograph") var kind: Kind = .secondaryCapture
    @Flag(name: .long, help: "One instance per page instead of one multi-frame Secondary Capture") var separatePages = false
    @Option(name: .long, help: "Patient Name") var patientName: String = ""
    @Option(name: .long, help: "Patient ID") var patientId: String = ""
    @Option(name: .long, help: "Study Instance UID (generated when omitted)") var studyUid: String?
    @Option(name: .long, help: "Series Instance UID (generated when omitted)") var seriesUid: String?
    @Flag(name: .long, help: "Overwrite the output") var force = false

    mutating func run() throws {
        let name = URL(fileURLWithPath: input).lastPathComponent
        let files: [Data]
        do {
            let images = try DicomDicomizedImage.images(from: ParityIO.readInput(input), kind: kind == .photograph ? .photograph : .secondaryCapture,
                                                        origin: "Converted from \(name) by dicomtool image dicomize",
                                                        pagesAsFrames: !separatePages)
            // Every instance of one input goes to the same study and series.
            let study = studyUid ?? DicomDataSetWriter.makeUID(), series = seriesUid ?? DicomDataSetWriter.makeUID()
            files = try images.enumerated().map { index, image in
                try image.part10Data(type2Attributes: .init(patientName: patientName, patientID: patientId, manufacturer: "DICOM-Swift"),
                                     studyInstanceUID: study, seriesInstanceUID: series, instanceNumber: index + 1)
            }
        } catch let error as CLIError {
            throw error
        } catch {
            throw CLIError.validationFailed(file: input, errors: [error.localizedDescription])
        }
        let url = URL(fileURLWithPath: output)
        for (index, data) in files.enumerated() {
            let path = index == 0 ? output : url.deletingPathExtension().path + "-\(index + 1)"
                + (url.pathExtension.isEmpty ? "" : "." + url.pathExtension)
            try ParityIO.writeOutput(data, to: path, force: force)
        }
        FileHandle.standardError.write(Data("\(files.count) instance(s) written from \(name)\n".utf8))
    }
}
