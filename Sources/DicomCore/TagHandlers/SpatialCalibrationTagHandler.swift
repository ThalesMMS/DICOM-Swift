//
//  SpatialCalibrationTagHandler.swift
//  DicomCore
//
//  Handler for DICOM spatial calibration tags: Pixel Spacing (0028,0030), Slice Thickness
//  (0018,0050), and Spacing Between Slices (0018,0088).  These tags define the physical dimensions
//  of voxels, enabling accurate measurement and 3D reconstruction.
//
//  Supported Tags:
//
//  - Pixel Spacing (0028,0030): Physical spacing between pixel centers in millimeters (row
//  spacing\column spacing) - Slice Thickness (0018,0050): Nominal reconstructed slice thickness in
//  millimeters - Spacing Between Slices (0018,0088): Spacing between centers of adjacent slices in
//  millimeters
//
//  Physical Dimensions:
//
//  DICOM spatial calibration tags define the voxel dimensions: - pixelHeight: physical height of
//  each pixel (row spacing) - pixelWidth: physical width of each pixel (column spacing) -
//  pixelDepth: physical depth of each slice (slice thickness or spacing between slices)
//
//  Pixel Spacing format is "row\column" (backslash-separated), where row spacing corresponds to
//  pixel height and column spacing corresponds to pixel width.  This follows the DICOM standard
//  convention where rows run vertically (y-axis) and columns run horizontally (x-axis).
//
//  Slice Thickness vs Spacing Between Slices:
//
//  Slice Thickness defines the nominal slice thickness during acquisition, while Spacing Between
//  Slices defines the actual distance between slice centers.  For contiguous slices these are
//  equal, but for gapped acquisitions spacing is larger than thickness.  This handler uses
//  whichever tag is present, preferring Spacing Between Slices if both are available.
//
//  Thread Safety:
//
//  This handler is thread-safe when used as intended: each DCMDecoder instance processes one file
//  on a single thread.  No internal state is maintained between handle() calls.
//
//  Usage:
//
//  The handler is invoked automatically by TagHandlerRegistry when any of the spatial calibration
//  tags are encountered during file parsing.  Client code does not interact with this class
//  directly.
//
//  Thales Matheus Mendonça Santos — June 2026
//

import Foundation

/// Backward compatibility alias to centralized DICOM tag constants.
private typealias Tag = DicomTag

/// Handler for DICOM spatial calibration tags (Pixel Spacing,
/// Slice Thickness, Spacing Between Slices).  Extracts physical
/// voxel dimensions from the DICOM stream and updates the decoder
/// context with calibration values.
///
/// **Processing Steps:**
///
/// **Pixel Spacing (0028,0030):**
///
/// 1. Reads the string value containing 2 backslash-separated values
///    (format: "row\column")
/// 2. Splits the string by backslash separator
/// 3. Parses first value (row spacing) as pixelHeight
/// 4. Parses second value (column spacing) as pixelWidth
/// 5. Updates `context.pixelHeight` and `context.pixelWidth`
/// 6. Adds the original string to the metadata dictionary
///
/// **Slice Thickness (0018,0050) / Spacing Between Slices (0018,0088):**
///
/// 1. Reads the string value containing a single numeric value
/// 2. Parses the value as a Double
/// 3. Updates `context.pixelDepth` (defaults to existing value if
///    parsing fails)
/// 4. Adds the original string to the metadata dictionary
///
/// **Example DICOM Data:**
///
///     (0028,0030) DS [0.5\0.5]         # Pixel Spacing
///
/// This represents pixels with:
/// - Row spacing: 0.5 mm (pixelHeight)
/// - Column spacing: 0.5 mm (pixelWidth)
///
///     (0018,0050) DS [5.0]             # Slice Thickness
///
/// This represents slices with:
/// - Thickness: 5.0 mm (pixelDepth)
///
///     (0018,0088) DS [5.0]             # Spacing Between Slices
///
/// This represents slices with:
/// - Spacing: 5.0 mm (pixelDepth)
///
/// **Error Handling:**
///
/// If Pixel Spacing parsing fails (wrong format, non-numeric values),
/// the handler silently preserves the existing pixelWidth and
/// pixelHeight values (both default to 1.0).  This ensures graceful
/// degradation for malformed files.
internal final class SpatialCalibrationTagHandler: TagHandler {

    // MARK: - TagHandler Protocol

    /// Processes a spatial calibration tag and updates decoder context.
    ///
    /// - Parameters:
    ///   - tag: The DICOM tag ID (Pixel Spacing, Slice Thickness, or
    ///          Spacing Between Slices)
    ///   - reader: Binary reader for extracting the tag value
    ///   - location: Current read position (advanced by read operations)
    ///   - parser: Tag parser providing element length information
    ///   - context: Decoder context to update with spatial calibration
    ///   - addInfo: Callback to add string metadata to the dictionary
    ///   - addInfoInt: Callback to add integer metadata to the dictionary
    ///
    /// - Returns: Always returns `true` to continue processing subsequent tags.
    func handle(
        tag: Int,
        reader: DCMBinaryReader,
        location: inout Int,
        parser: DCMTagParser,
        context: DecoderContext,
        addInfo: (Int, String?) -> Void,
        addInfoInt: (Int, Int) -> Void
    ) -> Bool {
        // Get element length from parser
        let elementLength = parser.currentElementLength

        // Read raw string value from DICOM stream
        let valueString = reader.readString(length: elementLength, location: &location)

        // Process based on specific tag type
        switch tag {
        case Tag.pixelSpacing.rawValue:
            // Pixel Spacing (0028,0030) - format: "row\column"
            applySpatialScale(valueString, context: context)
            addInfo(tag, valueString)

        case Tag.sliceThickness.rawValue, Tag.sliceSpacing.rawValue:
            // Slice Thickness (0018,0050) or Spacing Between Slices (0018,0088)
            if let depth = Self.sliceInterval(from: valueString) {
                context.pixelDepth = depth
            }
            // Note: If parsing fails or the value is not positive, preserve existing pixelDepth value
            addInfo(tag, valueString)

        default:
            // Should not reach here if registry is configured correctly
            break
        }

        // Continue processing subsequent tags
        return true
    }

    // MARK: - Helper Methods

    /// Parses the Pixel Spacing string into separate x and y scales
    /// and stores them in the decoder context.  The expected format
    /// is "row\column" (note the use of backslash); a single value
    /// applies to both axes, as ITK, DICOM-go and DICOM-Rust read it
    /// (issue #3325).  If the parsing fails or a value is not positive
    /// and finite, the existing pixel dimensions are left unchanged
    /// and the spacing stays uncalibrated.
    ///
    /// **DICOM Standard Convention:**
    ///
    /// - Row spacing (first value) → physical distance between row
    ///   centers → pixelHeight (y-axis)
    /// - Column spacing (second value) → physical distance between
    ///   column centers → pixelWidth (x-axis)
    private func applySpatialScale(_ scale: String, context: DecoderContext) {
        guard let spacing = Self.pixelSpacing(from: scale) else { return }
        context.pixelHeight = spacing.row
        context.pixelWidth = spacing.column
    }

    /// Pixel Spacing as positive, finite row and column distances; one value (`0.5` or `0.5\`) is isotropic.
    /// Nil for anything else, zero and negative values included.
    static func pixelSpacing(from value: String) -> (row: Double, column: Double)? {
        var texts = value.split(separator: "\\", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if texts.count == 2, texts[1].isEmpty { texts.removeLast() }
        let components = texts.map { Double($0) }
        guard (1...2).contains(components.count), let row = components[0],
              let column = components.count == 2 ? components[1] : row,
              row.isFinite, column.isFinite, row > 0, column > 0 else { return nil }
        return (row, column)
    }

    /// Slice Thickness or Spacing Between Slices as a positive, finite distance; nil otherwise (issue #3325).
    static func sliceInterval(from value: String) -> Double? {
        guard let interval = Double(value.trimmingCharacters(in: .whitespaces)), interval.isFinite, interval > 0 else {
            return nil
        }
        return interval
    }
}
