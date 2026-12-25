//
//  DicomPrintPreview.swift
//  DicomCore
//
//  Composes print previews with the configured layout and image pixel spacing.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation

public enum DicomPrintPreview {
    /// A preview before association requires an explicit mode. Automatic mode
    /// needs the negotiated mode supplied by the caller. Peer-dependent image
    /// size/crop requests are represented only when `peerConfiguration` permits them.
    public static func compose(job: DicomPrintJob, outputWidth: Int = 1024,
                               resolvedMode: DicomPrintMode? = nil,
                               peerConfiguration: DicomPrinterConfiguration? = nil,
                               annotationFormats: [String: Int] = [:],
                               printerDefinedGrids: [String: DicomImageDisplayFormat] = [:],
                               identify: Bool = false,
                               textRasterizer: any DicomPrintTextRasterizing = DicomCoreTextPrintRasterizer()) throws -> [DicomComposedFilm] {
        try job.limits.validate(films: job.effectiveFilms)
        let mode: DicomResolvedPrintMode
        switch job.printMode {
        case .grayscale: mode = .grayscale
        case .color: mode = .color
        case .automatic:
            guard let resolvedMode, resolvedMode != .automatic else {
                throw DicomFilmCompositionError.invalidParameter("Preview requires negotiated print mode")
            }
            mode = resolvedMode == .color ? .color : .grayscale
        }
        let meta = mode == .color ? DicomNetworkUID.basicColorPrintManagementMetaSOPClass
            : DicomNetworkUID.basicGrayscalePrintManagementMetaSOPClass
        return try job.effectiveFilms.map { input in
            var film = input
            for index in film.imageBoxes.indices {
                let allowedSize = peerConfiguration?.requestedImageSizeAllowed(filmBox: film.filmBox, metaSOPClassUID: meta)
                if allowedSize != true && !(allowedSize == nil && film.imageBoxes[index].forceRequestedImageSize) {
                    film.imageBoxes[index].requestedImageSize = nil
                }
                if peerConfiguration?.configuration(for: meta)?.string(for: 0x2020_00A2)?.hasPrefix("DEF ") != true {
                    film.imageBoxes[index].requestedDecimateCropBehavior = nil
                }
            }
            var description = try DicomFilmDescription(film: film)
            description.outputWidth = outputWidth
            description.printerPixelSpacing = try printConfiguredPixelSpacing(film.filmBox, meta: meta, configuration: peerConfiguration)
            description.color = mode == .color
            description.presentationLUT = job.presentationLUT
            description.annotationRows = film.filmBox.annotationDisplayFormatID.flatMap { annotationFormats[$0] } ?? 0
            description.printerDefinedGrid = printerDefinedGrids[description.displayFormat.wireValue]
            description.identify = identify
            return try DicomFilmCompositor(textRasterizer: textRasterizer).compose(description)
        }
    }
}

func printConfiguredPixelSpacing(_ film: DicomFilmBox, meta: String,
                                 configuration: DicomPrinterConfiguration?) throws -> (row: Double, column: Double)? {
    guard let configuration,
          let item = configuration.displayFormat(filmBox: film, metaSOPClassUID: meta),
          !item.strings(for: DicomPrintTag.printerPixelSpacing).isEmpty else { return nil }
    guard let spacing = configuration.printerPixelSpacing(filmBox: film, metaSOPClassUID: meta) else {
        throw DicomFilmCompositionError.invalidParameter("Configured Printer Pixel Spacing")
    }
    return (spacing[0], spacing[1])
}
