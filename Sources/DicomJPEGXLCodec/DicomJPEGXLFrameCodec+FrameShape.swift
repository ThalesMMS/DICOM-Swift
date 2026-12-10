//
//  DicomJPEGXLFrameCodec+FrameShape.swift
//  DicomJPEGXLCodec
//
//  The pixel description of a frame, taken from its data set.
//
//  Thales Matheus Mendonça Santos — December 2026
//

extension DicomJPEGXLFrameCodec {
    /// The pixel description of a frame, taken from its data set. High Bit is Bits Stored − 1.
    ///
    /// Supported under `.110` and `.112`: one sample of 1...8 bits in an 8-bit container or 1...16 bits in a 16-bit
    /// container, signed or unsigned; three unsigned samples of 8 bits, or of 9...16 bits in a 16-bit container
    /// (decoded only). Under `.111`: one or three unsigned 8-bit samples. Any other value is refused when used, not
    /// here.
    public struct FrameShape: Sendable, Hashable {
        /// Rows (0028,0010).
        public let rows: Int
        /// Columns (0028,0011).
        public let columns: Int
        /// Bits Allocated (0028,0100): 8 or 16.
        public let bitsAllocated: Int
        /// Bits Stored (0028,0101): the depth the codestream codes.
        public let bitsStored: Int
        /// Samples per Pixel (0028,0002): 1 or 3.
        public let samplesPerPixel: Int
        /// Pixel Representation (0028,0103) is 1.
        public let isSigned: Bool

        /// Creates a frame shape from the data set's values.
        public init(rows: Int, columns: Int, bitsAllocated: Int, bitsStored: Int, samplesPerPixel: Int, isSigned: Bool) {
            self.rows = rows
            self.columns = columns
            self.bitsAllocated = bitsAllocated
            self.bitsStored = bitsStored
            self.samplesPerPixel = samplesPerPixel
            self.isSigned = isSigned
        }
    }
}
