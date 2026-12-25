# Changelog

All notable changes to the DICOM-Swift project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [4.2.1] - 2026-12-25

Patch release of 4.2.0. Among the products it changes only `DicomWebOIDC`, the OpenID Connect sign-in.

### Added

- `DicomWebOIDCError.tokenRenewalFailed` and `DicomWebOIDCError.providerUnavailable(statusCode:)`, for a renewal of the access token that failed. A `switch` over `DicomWebOIDCError` without a `default` needs the two cases

### Changed

- A renewal of the access token no longer throws `tokenExchangeFailed`, which is left to the exchange of the authorization code:
  - `signInRequired` when the provider refuses the refresh token with `invalid_grant` (HTTP 400, 401 or 403); its tokens are deleted
  - `providerUnavailable(statusCode:)` when the provider answers the renewal, or its discovery, with 408, 429 or 5xx; the tokens are kept, and a later attempt may pass
  - `tokenRenewalFailed` for any other answer of the token endpoint without tokens; the tokens are kept

### Fixed

- `DicomWebOIDCProvider` signs in at a provider that publishes its issuer with a trailing slash, typed with or without it; the ID token must carry the issuer exactly as published
- `DicomWebOIDCProvider` signs in at a provider whose discovery document omits the optional `code_challenge_methods_supported`, still with PKCE S256; one that publishes the methods without S256 is refused with `providerDoesNotSupportPKCE`
- A token response without `expires_in`, which is only recommended, is valid for 5 minutes, and one that writes it as a string is read
- A token refresh in flight no longer undoes a sign-out or a new sign-in, whether made through `DicomWebOIDCProvider` or at its token store: the refreshed tokens are not stored, and the callers waiting on the refresh get the tokens of the new sign-in or `signInRequired`. A cancelled `completeLogin` stores no tokens
- A `jwks_uri` that answers something other than a key set fails that sign-in alone; the answer was kept, and every later sign-in failed until the provider was created again
- The FHIR interoperability test server (`Scripts/interop/fhir_oracle.py`) no longer allows HTTP response splitting. It is a test tool that no product uses

## [4.2.0] - 2026-12-10

Minor release of 4.1.1 that adds the `DicomJPEGXLCodec` product and the JPEG XL fixes made since.

### Added

- Product `DicomJPEGXLCodec`: `DicomJPEGXLFrameCodec` decodes one JPEG XL frame (`.110`, `.111`, `.112`) to native little-endian pixels, or to the rebuilt JPEG of a JPEG recompression frame, and encodes lossless frames, synchronously and without `DicomCore`. Refusals are typed `Failure`s of kind unsupported, mismatch or malformed, or cancelled when the calling task is cancelled. It depends only on the vendored `DicomJPEGXL` core. The DICOM frame contract (descriptor rules, padding byte, routing, signed level shift) moved there from the `DicomCore` JPEG XL backend, which forwards to it with unchanged public errors. `DicomCore` does not reexport it

### Changed

- JPEG XL RGB of 9–16 bits is decoded to 16-bit RGB in the DICOM frame path under `.110` and `.112` instead of being refused; it is never written. Lossless frames are exact against cjxl/djxl (libjxl 0.13) both ways, and VarDCT RGB16 under `.112` stays within two codes (of 65535) of djxl
- The JPEG XL backend checks the codestream header against the frame descriptor before decoding: a frame of another size, channel count or integer bit depth is refused at once instead of after a full decode, and a `.111` frame (or a `.112` frame with JPEG reconstruction data) of another size is refused before its JPEG is rebuilt. When a frame both disagrees with its descriptor and is damaged, the disagreement is reported
- A `.111` decode cancelled while its JPEG is rebuilt throws `CancellationError` instead of a JPEG recompression failure

### Fixed

- The JPEG recompression rebuild decompresses the `jbrd` Brotli payload no further than the length its markers declare, and an Exif or XMP `brob` box no further than its markers can hold; `BrotliDecoder` takes a `maxOutputSize` and refuses the meta-block that would pass it. An 809-byte payload in a 1,337-byte `.111` frame expanded to 1 GiB before the frame was refused
- Seeded mutation fuzzing of the own codec decoders found three inputs that brought a decoder down; each is now refused with a typed error:
  - JPEG 2000/HTJ2K: a COD or COC code-block exponent outside Table A.18 made the block size zero and the packet walk divide by zero
  - JPEG XL: an ICC profile size the stream cannot hold made the ICC decoder read for up to 2^28 bytes
  - JPEG XL: the frame probe decoded the global Modular tree without the frame decoder's size bound
- Package tests: `swift build -c release` of the whole package builds `DicomTestSupport` again (it imported `DicomCore` with `@testable`), and the runtime preflight test finds the package root from its own path, so a checkout under another folder name no longer stops the `xctest` process

## [4.1.1] - 2026-12-07

Patch release of 4.1.0 that changes only `DicomSEG`.

### Added

- `DicomSegmentationReadProgress` and `DicomSegmentationReader.segmentation(contentsOf:limits:progress:)` / `segmentation(fromPart10:limits:progress:)`: the read reports the fraction of frames decoded and checked, and stops with `CancellationError` when asked; the existing signatures are unchanged

### Fixed

- `DicomSegmentationParser`: the check of a binary or fractional segmentation that declares no overlap reads each frame once, keeping per plane which segment set each pixel, instead of comparing every pair of frames on a plane; an object with a hundred segments on each of a hundred planes no longer takes hours. Frames and diagnostics are unchanged
- `DicomSegmentationBuilder` writes the default Content Date and Content Time in local time, as a DA and a TM without a Timezone Offset From UTC are read; they were written in UTC

## [4.1.0] - 2026-12-07

Minor release of the reviewed canonical sources since 4.0.0. Swift tools 6.2, Swift 6 language mode and the platform
minimums (iOS and visionOS 26.0, macOS 15.0) are unchanged. One product is added, `DicomSEG`. No public declaration
is removed or renamed. Source-compatibility notes:

- Segmentation, encapsulated Pixel Data and frame geometry declarations moved from `DicomCore` to `DicomSEG`,
  `DicomData` and `DicomObjects`. `DicomCore` reexports the three modules, so code that imports `DicomCore` compiles
  unchanged.
- `DicomDataElement`, `DicomRealWorldValueMap`, `DicomKeyObjectReference` and `DicomStorageSCPConfiguration` take one
  more initializer parameter each, last and with a default, so existing calls compile unchanged.
- Three enums gain cases, so an exhaustive `switch` over one of them without `default` needs the new case:
  `DicomTransferSyntax.encapsulatedUncompressedExplicitVRLittleEndian`,
  `DicomDataSetReadResult.Diagnostic.Reason.unknownVR`, and `csaHeaderScrubbed` and `csaHeaderRemoved` of
  `DicomDeidentificationReport.Finding.Kind`.
- A DIMSE warning status is returned as a result and no longer thrown (see Changed).

### Added

- Product `DicomSEG`: the Segmentation and Label Map Segmentation model, `DicomSegmentationBuilder` and the new
  `DicomSegmentationReader`, which reads a Part 10 object (native, RLE Lossless or deflated frames) without the file
  decoder. A consumer that selects only this product does not compile `DicomCore` or the image codecs. `DicomCore`
  reexports it, so existing code compiles unchanged.
- `DicomSegmentationReader.description(contentsOf:)` and `description(fromPart10:)` return a
  `DicomSegmentationDescription` (segments, type, size, Frame of Reference, referenced series and instances, each
  frame's segment and plane) without reading the Pixel Data.
- `DicomLabelVolume`: `DicomSegmentation.labelVolume()` assembles the frames of a LABELMAP, BINARY or FRACTIONAL
  object into one volume of labels on sorted planes, with its geometry and diagnostics, and
  `DicomLabelVolume.labelMapSegmentation(segments:frameOfReferenceUID:referencedSeriesInstanceUID:pixelPaddingValue:contentLabel:contentDescription:contentCreatorName:)`
  gives the Label Map Segmentation that stores a volume.
- Encapsulated Uncompressed Explicit VR Little Endian (1.2.840.10008.1.2.1.98) is read, written and transcoded to and
  from native: `DicomTransferSyntax.encapsulatedUncompressedExplicitVRLittleEndian` and
  `DicomEncapsulatedUncompressedFrameCodec`, with one fragment per frame holding the native frame padded to even. The
  frame index reads it frame by frame, the DICOMweb frame retrieval service serves its frames as the uncompressed bulk
  data of the native object, and `DicomInstanceValidator` checks each fragment against the native frame length. The
  syntax was unknown before and its Pixel Data was read as contiguous native bytes.
- JPEG 2000 frames under Photometric Interpretation YBR_FULL_422 with horizontally halved chroma (8 bits) are decoded
  by the own decoder, for the five progression orders. Other subsampled shapes (4:2:0, or 4:2:2 under RGB or YBR_FULL)
  keep their refusal.
- `DicomDecodedFrameMetadata.isLossy`: a lossy transfer syntax, or a Photometric Interpretation with subsampled or
  irreversibly transformed chroma.
- Two pixel layouts that were refused are read, and the correction is recorded in `DCMDecoder.pixelDataCorrections`
  and `DicomDecodedFrameMetadata.dataCorrections` (`DicomPixelDataCorrection`): High Bit 0 with Bits Stored above 1 is
  read as Bits Stored - 1 (`DicomHighBit`), and native Pixel Data under Bits Allocated 12 is read as 16-bit words or
  as packed 12-bit samples, told apart by the length of the value, by the file decoder and frame by frame through
  `DicomSourceFrameIndex`. The stored attribute values stay readable.
- The standard tag dictionary follows DICOM 2026e: 5,354 definitions, from the pinned 2024d source and an own PS3.6
  2026e supplement of 80 new data elements and 4 changed ones. `Scripts/Dictionary/extract_docbook_dictionary.py`
  derives the supplement from the DocBook of an edition.
- `DicomStorageSOPClassUIDs` names CT Image Storage - For Processing, Enhanced CT Image Storage - For Processing and
  Legacy Converted Enhanced CT Image Storage - For Processing, and `commonClinicalStorage`, the default of a Storage
  SCP and of the C-GET roster, includes them.
- `DicomDIMSEStatusClass` (`DicomNetwork`) classifies a DIMSE Status as success, warning (0001H, 0107H, 0116H and
  Bxxx), pending, cancel or failure.
- `DicomStorageSCPConfiguration.maximumNormalizedDataSetBytes` (16 MiB by default) bounds the data sets of N-ACTION and
  N-EVENT-REPORT, and a command set is bounded at 4 MiB. A peer that exceeds either gets A-ABORT; before, it could
  keep sending fragments without the last-fragment bit.
- `SiemensCSAScrubber` zeroes the uninitialised bytes a Siemens CSA header carries after its names, VRs and values.
  A de-identification with `keepsUnlistedPrivateElements` writes the scrubbed CSA Image and Series Header Info and
  reports `csaHeaderScrubbed`; a header that cannot be walked is removed and reported as `csaHeaderRemoved`. The
  default profile still removes private elements.
- `DicomRealWorldValueMap.doubleFloatMappedRange`: Double Float Real World Value First and Last Value Mapped are read
  when the integer pair is absent, and `contains(storedValue:)` for a `Double` and
  `physicalValue(forStoredValue:)` use the range.
- `DicomKeyObjectReference.retrieveURL`: Retrieve URL (0008,1190) of the series item is read from the evidence
  sequences and written back.
- DICOMDIR: the `WF PRESENTATION` directory record is read and written, for Waveform Presentation State Storage and
  Waveform Acquisition Presentation State Storage. Such leaves were dropped by the reader before.
- `DicomDataElement.hasUndefinedLengthFragments`: an OB or OW element of undefined length outside Pixel Data, such as
  a private element written after it, is read as its run of fragment items, kept opaque and written back byte for
  byte. Before, it failed the whole data set with `unsupportedUndefinedLengthElement`.
- `DicomVR.unknownExplicitLayout(first:second:following:)` and `DicomVR.explicitHeaderUses32BitLength(code:)` give
  the header layout of an explicit VR code, for code that walks an encoded data set by hand.
- Regression tests for malformed input (`UpstreamHostileInputRegressionTests`): value lengths beyond the bytes that
  remain, a wildcard pattern with many stars, a data set that ends in the middle of a value, 3 x 3 frames through
  RLE and JPEG, malformed JPEG-LS headers and scans, and single-bit frames declared over too few bytes.

### Changed

- The encapsulated Pixel Data parser and frame reader are declared in `DicomData`, and the frame geometry values
  (`DicomFrameGeometry`, `DicomPlaneOrientation`, `DicomPlanePosition`, `DicomPixelMeasures`, `DicomFrameContent`,
  `DicomDerivationImage`, `DicomSourceImageReference`) in `DicomObjects`. `DicomCore` reexports both modules.
- DIMSE SCU: a warning status is a result, not an error. `store(request:)` returns the result that carries the warning
  status (B000H, B006H, B007H), and MPPS N-CREATE and N-SET, N-EVENT-REPORT and the storage commitment N-ACTION
  return on 0001H, 0107H, 0116H and Bxxx. Before, these threw `dimseStatusFailure`. A failure status still throws.
  `DicomUnifiedProcedureStepResponse.warning` is true for 0107H and 0116H too.
- Storage SCP: a C-STORE-RQ whose Affected SOP Class UID differs from the abstract syntax of its presentation
  context, or whose data set arrives on another context than its command, is answered with 0122H and its data set is
  drained. Before, the request was handled with the SOP class the command named. A data set that does not parse fails
  that C-STORE with C000H and the association goes on; before, it ended the association.
- Pixel Spacing with one value applies to both axes. A spacing value that is not positive and finite is rejected and
  the 1 mm default stays, with the provenance the series loader reports; an invalid Spacing Between Slices no longer
  replaces a valid Slice Thickness.
- `DicomSeriesLoader` judges orientation consistency by the angle between the direction cosines (`1 - cos` at most
  2e-6, about 0.11 degrees), so a series whose cosines are rounded to three or four decimals per slice loads. Every
  slice is projected with the normal of the series; slices order by position only when every slice has one, else by
  Instance Number; and an object without Rows, Columns or Pixel Data is skipped. The enhanced multi-frame volume
  loader and the enhanced-to-classic converter apply the same orientation rules.
- DICOM JSON and the Native DICOM Model: InlineBinary is little endian for a data set read from Explicit VR Big
  Endian, as PS3.18 F.2.7 and PS3.19 A.1.5 require, and a document that declares Explicit VR Big Endian is decoded
  back to that order. `dicomtool convert` writes little-endian values from a Big Endian input.
- An explicit VR field that names no known VR is read by its layout: two uppercase letters followed by two zero
  bytes have a 32-bit length (PS3.5 7.1.2), other printable pairs a 16-bit length. `DicomDataSetParser` keeps the
  element as UN with an `unknownVR` diagnostic when recovering and refuses it when strict; before, it threw
  `unsupportedVR`. `DCMDecoder` logs a warning that names the tag and the code.
- `DCMDecoder`: content of a private undefined-length sequence the header walk cannot name as a sequence is no longer
  returned as top-level values. A nested sequence that ended inside an item let the rest of the item reach the
  top-level attributes (dimensions, rescale, window, position, spacing, Pixel Data offset), and nested elements
  appeared in `info(for:)` and `dataSet`.
- `DicomQueryMatcher` accepts a DT offset from -1200 to +1400 (PS3.5 6.2); it accepted 14 hours for both signs. A
  single DT key with a negative offset is no longer refused as a malformed range.

### Fixed

- A multiplexed C-FIND trapped on a response without Status, or on a request-shaped command with a pending Message ID
  Being Responded To. It throws `malformedCommandSet`.
- The VOI LUT and Modality LUT lookups trapped on a non-finite or out-of-range modality value, which a non-finite
  Rescale Slope is enough to produce. They yield no result.
- `DicomDataSetWriter` and `DicomEncapsulatedDocumentBuilder` accepted a defined length of 0xFFFFFFFF, the
  undefined-length marker. Both refuse it (`elementLengthTooLarge`, `invalidDocumentLength`).
- The Print SCP streaming scanner read an explicit VR SV or UV element with an 8-byte header and lost its place. It
  and the legacy multipart decoder use the shared predicate.

## [4.0.0] - 2026-11-18

Major release of the reviewed canonical sources. Swift tools 6.2, Swift 6 language mode, the platform minimums (iOS and
visionOS 26.0, macOS 15.0) and the announced products are unchanged.

### Changed

- **Source break.** The two recovery cases of `DicomWebMultipartCompatibility` are named after the framing they
  accept: `missingOpeningBoundaryFraming` (configured for a known node) and
  `identifiedMissingOpeningBoundaryFraming` (only for a response whose `Server` header starts with
  `DicomWebServices `). A caller sets one of them in `DicomWebClientConfiguration.multipartCompatibility` or passes it
  as `compatibility:` to the multipart parser. Behaviour, the default (`.strict`) and the `Server` prefix are unchanged.

## [3.3.0] - 2026-11-12

Minor release of the reviewed canonical sources since 3.2.0. Swift tools 6.2, Swift 6 language mode, the platform
minimums (iOS and visionOS 26.0, macOS 15.0) and the announced products are unchanged. The one API change is a
parameter with a default, so existing calls compile unchanged.

### Added

- `DicomDataSetParser.dataSet(from:startingAt:...)` takes an optional `throughTag`: the root data set is read through
  that tag and the parse ends at the first element past it, so the rest is neither read nor validated. For a caller
  that needs a few leading attributes of each file, such as the Study Instance UID (IsiX issue #3277).

### Changed

- Source headers are standardized across sources, tests, examples, benchmarks and scripts: file and module name,
  purpose summary, author and creation month. Upstream copyright and license notices are retained, and ported
  sources name their origin. The dictionary and enhanced-table generators reproduce the headers of the files they
  generate. Comments only; no behaviour change.

---

## [3.2.0] - 2026-11-07

Minor release of the reviewed canonical sources since 3.1.1. Swift tools 6.2, Swift 6 language mode, the platform
minimums (iOS and visionOS 26.0, macOS 15.0) and the announced products are unchanged. New parameters have
defaults, so existing calls compile unchanged. One source-compatibility note: `DicomRepresentationRefusal` gains
`workspaceExhausted`, so an exhaustive `switch` over it without `default` needs that case.

### Added

- `DicomSeriesLoader` takes an optional `shouldCancel`, asked before each file of the concurrent parse, each slice of
  `loadSeries(in:)` (parallel or sequential) and each frame of the Enhanced and classic multi-frame loaders. True ends
  the load with `CancellationError` once each worker finishes the slice it holds, and the volume buffer is released. A
  host that builds on a thread outside any task can now stop a load, which `Task.isCancelled` could not reach; the
  task check still applies (IsiX issue #3220).
- `DicomSeriesLoader` takes an optional `maxWorkers`, the most files parsed and slices decoded at once by
  `loadSeries(in:)`. It lowers the defaults, never raises them (IsiX issue #3220).
- `DicomStorageSCPConfiguration.acceptsAnyStorageSOPClass` (default `false`) accepts every Storage SOP Class, any
  abstract syntax under `1.2.840.10008.5.1.4.1.1`, and stores the object as received. `DicomAssociationNegotiator.accept`
  takes the matching `acceptsAnyStorageSOPClass` and `sendsAnyStorageSOPClass` options, both defaulting to `false`, and
  `DicomDIMSEServer` honours the setting for storage and, with a retrieve provider, for C-GET sub-operations
  (IsiX issue #3218).
- `DicomStorageSOPClassUIDs.readableStorage`: every Storage SOP Class the toolkit reads, the roster a C-GET proposes
  for returned storage; `projectionAndVisibleLightImageStorage` and `isStorageSOPClass(_:)`, also as
  `DicomNetworkUID.isStorageSOPClass(_:)` (IsiX issue #3218).
- `DicomDIMSEServiceSCU.get` takes `encapsulatedStorageSOPClassUIDs` (default empty): each of those classes is
  proposed once in the configuration's native syntaxes and once, after every other context, in its encapsulated
  ones, so a peer that picks one syntax per context can return native and compressed objects as stored.
  `DicomStorageSOPClassUIDs.readableImageStorage` names the classes of `readableStorage` that carry Pixel Data
  (IsiX issue #3218).
- JPEG 2000 Part 2 Multi-component (.92/.93) objects open frame by frame: `DicomEncapsulatedPixelDataParser` maps each
  frame to its component collection (each fragment's SIZ component count), and `DicomSourceFrameSession` decodes a
  frame together with its collection, once for concurrent requests (IsiX issue #3256).
- `DicomDerivedVolumeBlockCoder` (`.highThroughput`, the default, or `.part1`), passed as
  `DicomDerivedVolumeEncodingOptions(blockCoder:)` to `DicomDerivedVolumeCodec.encode(..., options:)`: derived-volume
  slices are Part 15 HTJ2K by default, 2.3-4.9x faster to decode than Part 1 EBCOT; the decoder reads either (IsiX
  issue #3244).
- `DicomVerbatimText` and `DicomDataElement.verbatimText`: text that the declared Specific Character Set cannot carry
  (an undefined or unsupported declaration, or characters outside its repertoire) keeps the bytes it was read with,
  and `DicomDataSetWriter` writes them back unchanged while the value is the one read. The transcode report warns
  with `codec.transcode.verbatimText`, naming the tags (IsiX issue #3255).
- `DicomRepresentationGenerationLimits` (persistent budget, working-set and concurrency limits, `.standard`) for
  `DicomRepresentationGenerator(..., limits:)`. `Output.persisted` tells a temporary delivery from a published one
  (IsiX issue #3230).

### Changed

- The synchronous JPEG 2000 and HTJ2K volume decode (`DicomDecodedFrameReader.volumeFrame(at:)`) and the synchronous
  Part 2 collection decode run their task at the calling thread's QoS instead of `.userInitiated`, so a load on a
  `.utility` thread no longer decodes at the viewer's priority (IsiX issue #3220).
- The own JPEG XL codec is qualified against libjxl 0.12 and preferred by default: `DICOM_JXLSWIFT_MODE` unset means
  `preferred`, `disabled` rolls it back, and an unrecognized value is logged once. Streams that libjxl renders with
  information outside the DICOM frame contract (embedded-ICC XYB, EXIF orientation, layered images) are refused
  typed before decoding; a .112 frame carrying JPEG reconstruction data decodes as the JPEG it rebuilds (IsiX issue
  #3245).
- `DicomRepresentationGenerator` delivers a verified generation the persistent budget cannot hold once, as a
  temporary representation (`persisted == false`), instead of refusing it with `limitReached`. It confirms the
  source revision first, refuses with `workspaceExhausted` before the codec runs when the working set would exceed
  `maximumWorkingSetBytes`, and runs at most `maximumConcurrentGenerations` at once (two with `.standard`) (IsiX
  issue #3230).
- `dicomtool dcmdir list` prints a diagnostic without an offset as `-` instead of `Optional(...)` (IsiX issue #3268).

### Fixed

- A C-GET reads each returned object in the syntax of the presentation context its C-STORE-RQ arrived on, not the
  first context accepted for its class (IsiX issue #3218).
- Proposing exactly 128 presentation contexts no longer overflows the context ID (IsiX issue #3218).
- A failure raised on this side during a resilient operation (a `DicomDataSetWriterError`, or any
  `DicomPrintManagementError`, now including `emptyImageList`, `invalidImagePosition`, `unsupportedSnapshotData`,
  `imageCountExceedsLayout` and `invalidAnnotation`) is thrown with its cause and never replayed, instead of becoming
  `DicomNetworkError.outcomeUncertain`; that error is kept for a peer or network failure after a request left. Print
  Management encodes each data set before sending its command (IsiX issue #3261).
- `DicomCoreTextPrintRasterizer` returns text upright. It reversed the rows of a bitmap context that is already stored
  top-down, so film identification bands, annotation bands and burned-in captions printed upside down (IsiX issue
  #3248).
- JPEG 2000 Part 2 signalling follows T.801 Table A.2: `J2KMarker` codes (MCT 0xFF74, MCC 0xFF75, MCO 0xFF77,
  DCO 0xFF70) and the `J2KPart2Capabilities` Rsiz bits (MCT is 0x0100) were the J2KSwift-inherited values, so no
  other decoder read the .92/.93 objects the codec wrote. Reversible collections are now signalled as dependency
  transforms and lossy ones as irreversible matrices; dependency, SERM, matrix and pass-through kernels decode, and
  objects written before the fix are still read and flagged for rewrite. Checked against Kakadu 8.4.1 both ways
  (IsiX issue #3246). The Part 2 parser reads each main header in one bounded chunk.
- JPEG XL: lossy non-XYB Modular frames that signal Gaborish or EPF are filtered as libjxl does, and samples are
  clamped to the coded range; the EPF stages follow libjxl's arithmetic (IsiX issue #3254). Images with their own
  opsin inverse matrix decode within one code of djxl instead of being refused (IsiX issue #3259).
- Builds report no compiler warnings outside third-party checkouts; the fixes in sources are unused values, `try` and
  `await` that covered no throwing or async call, and a deprecated `flatMap` (IsiX issue #3268).

---

## [3.1.1] - 2026-11-02

Documentation-only patch release. Source comments, test descriptions and this changelog now describe the slice-gap
and signed-palette behaviour by what the package does and by GDCM, the open toolkit it is checked against. No code,
API, product, toolchain or platform changes.

---

## [3.1.0] - 2026-11-02

Minor release of the reviewed canonical sources since 3.0.1. Swift tools 6.2, Swift 6 language mode, the platform
minimums (iOS and visionOS 26.0, macOS 15.0) and the announced products are unchanged. The one API change is an
addition with a default value; existing callers compile unchanged.

### Added

- `DicomSeriesLoader` takes an optional `sliceDecodeObserver`, called with the slices decoded so far and the total
  after each slice of `loadSeries(in:)`, in the parallel build too. Unlike `progress`, whose order is part of its
  contract, it does not make the decode sequential (IsiX issue #3165).

### Fixed

- `DicomSeriesLoader` lists a symbolic link that resolves to a regular file as a candidate. A series staged as links
  across volumes was skipped and its build failed with `noDicomFiles`; a dangling link is still skipped (IsiX issue
  #3188).
- `DicomWebClient`: a STOW-RS refusal (non-2xx) whose body is no store response stays the HTTP refusal
  (`DicomWebError`) instead of becoming a decode error that implied instances may have been accepted. The error built
  from that body still redacts the credential headers the client sent if the server echoes them (IsiX issue #3188).
- `DicomFileSetExporter` scopes the Patient Name check to the study. A selection in which one Patient ID carries
  different names across studies is exported with one PATIENT record per ID and name, as `DicomFileSet.build`
  builds it, instead of being refused; conflicting names inside one study are still refused. A study whose files omit
  the Patient Name in some of them stays in one PATIENT record instead of failing with `generatedDirectoryInvalid`
  (IsiX issue #3212).

---

## [3.0.1] - 2026-10-23

The macOS minimum drops from 26.0 to 15.0; iOS and visionOS stay at 26.0. Swift tools 6.2, Swift 6 language
mode, the announced products and their APIs are unchanged.

### Changed

- `Package.swift` declares macOS 15.0.
- `J2KThermalStateMonitor` removes its observer from a plain `deinit` instead of an isolated one, which needs
  macOS 15.4.

---

## [3.0.0] - 2026-10-16

Major release of the reviewed canonical sources since 2.0.4. Swift tools 6.2, Swift 6 language mode,
Apple-platform 26.0 minimums and the announced products are unchanged; the major version is for the public
enumerations that gained cases and for series and palette inputs that used to throw and now load. The
`DicomWebClient` and `DicomWebOIDC` sources are unchanged; the executed validation and the known limits are in
RELEASE_NOTES.md.

### Breaking

- `DicomSeriesLoader` builds a single-frame series whose slice positions are unevenly spaced (a missing slice, two
  stacks in one series) at the median interval, as GDCM builds one, instead of throwing
  `variableSliceSpacing` (IsiX issue #3116). The volume reports it in the new
  `DicomSeriesVolumeGeometryProvenance.SliceSpacingSource.irregularImagePositionPatient`; its out-of-plane geometry
  is approximate. Exhaustive switches over `SliceSpacingSource` need the new case.
- `DicomSeriesLoader` builds a series whose Bits Stored and High Bit vary between slices instead of throwing
  `unsupportedPixelFormat` (IsiX issue #3113). Bits Allocated, Pixel Representation, samples, photometric
  interpretation and planar configuration must still match.
- `DCMDecoder.displayRGB8(decodedFrame:)` displays signed PALETTE COLOR indices (Pixel Representation 1) like
  unsigned ones instead of refusing them, a negative index taking the first entry (IsiX issue #3117).
- `DicomIngestJournalEntry.Disposition` gains `lost`: replay closes once an ingest whose temporary and final files
  are both gone instead of retrying it at every launch (IsiX issue #3070). Exhaustive switches need the new case.

### Added

- `DicomSourceFrameSession.storedSampleFrame(at:)` returns a `DicomStoredSampleFrame` for native monochrome 8- and
  16-bit frames (`DicomSourceFrameIndex.readsStoredSamplesDirectly`), read at their offset in the stored-sample
  convention without a Part 10 copy or a second parse, byte-identical to `frame(at:)` followed by
  `storedSampleData()`. Frame metadata of a series whose headers differ only in per-instance identity, time and
  position is parsed once (IsiX issue #3111).
- `DicomByteSource.fileIdentity` (`DicomFileIdentity`) exposes the status a local file had when it was opened, which
  every validating read of the source checks (IsiX issue #3111).
- `DicomIngestJournalEntry.expectedChecksum` records the SHA-256 of validated batch bytes. A read-back mismatch closes
  the item as discarded, and replay never publishes staged bytes that do not hash to it (IsiX issue #3080).
- The public `DicomJ2KFallbackLedger` also counts the JPEG-LS frames that CharLS decodes because the own decoder
  declined them in `preferred` mode (IsiX issue #3086).

### Changed

- `DicomSourceMetadata.readPart10` parses memory and buffered-file headers out of 16 KiB blocks instead of awaiting
  one read per element; the read ranges, budget and parsed result are unchanged (IsiX issue #3111).
- The JPEG 2000 EBCOT code-block decoder runs in plain C in `DicomJPEG2000NEON`, output bit-exact (IsiX issue #3078).
- Faster JPEG lossless decode and series build (IsiX issue #3079). `DicomSeriesLoader` maps slice files and releases
  each slice's decoder once its samples are copied, lowering the peak memory of a full build (IsiX issue #3092), and
  parses the series in parallel (IsiX issue #3041).
- `DicomDecodedFrameReader` no longer probes every optional codec runtime on each frame, and the standard dictionary
  indexes load lazily (IsiX issues #3082 and #3041).
- Ingest replay pins only the studies of open ingests against eviction, and a catalog intent without a receipt closes
  as rejected once (IsiX issues #3080 and #3070).
- Faster JPEG 2000 decode and per-file open, output bit-exact (IsiX issue #3051): the code-block decoders take the
  next block from a shared cursor instead of fixed buckets; the significance-propagation pass skips stripe columns
  with nothing to code; the inverse 5/3 transform lifts columns row by row without transposes and rows from their
  halves; `DicomDecodedFrame.storedSampleData()` converts 16-bit samples without per-sample branches; the Part 10
  metadata scan reads one block per refill on buffered local files with one revision check at the end of the scan
  (requested ranges and received bytes unchanged), and the single-frame Part 10 bridge encodes its metadata once.
- The standard VR/VM definitions are read from a compiled table instead of decoding `DCMDictionary-Definitions.json`
  on the first parse of a process (IsiX issue #3041). `Scripts/Dictionary/generate_dictionary.py` emits the table
  from the same data as the JSON, which stays the reviewed source and the bundled resource; `--check` covers both,
  and `DicomStandardDictionaryTableTests` checks that they are equal. Lookups are unchanged.

### Fixed

- The generated tables of `DicomData` compile in about 0.5 GB per frontend instead of exhausting memory (more than
  12 GB for the dictionary table and more than 30 GB for the enhanced IOD tables per frontend on every platform; IsiX
  issue #3094). `DicomStandardDictionaryTable` is one string literal decoded once per process, and
  `DicomEnhancedImageTables` builds each IOD and table in its own statement instead of one dictionary literal.
- The JPEG 2000 decoder no longer refuses a tile-part header that only restates the main header (IsiX issue #3076).
  The GDCM/OpenJPEG 2.0 encoder writes a COC and a QCC for every component in each tile-part; a tile-part COD, COC,
  QCD or QCC whose parameters equal the main header's COD/QCD is now skipped. Real per-tile overrides, and any
  tile-part override when the main header carries its own COC/QCC, are still refused typed.
- The JPEG 2000 entropy-integrity check no longer refuses a valid code-block whose encoder dropped the trailing
  0xFF 0x7F run of its segment (IsiX issue #3077). The MQ decoder reads that all-ones tail past the declared bytes, so
  the over-read limit is now 64 bytes instead of 16. A MELANIX CT slice read 21 bytes past and was refused. In
  `preferred` mode, a JPEG 2000 frame that OpenJPEG decodes in place of the own decoder now logs a warning and is
  counted by the new public `DicomJ2KFallbackLedger`.
- The JPEG 2000 entropy-integrity check no longer refuses a code-block cut by rate control whose last pass was also
  cut short (IsiX issue #3095). Such a block declares fewer passes than its bit-planes hold, and Annex C decodes the
  rest of its last pass from the 0xFF fill, as OpenJPEG does. For such a block, the reads past the end during its last
  pass no longer count toward the over-read limit; a block with every pass declared is checked as before. A
  Gruselambix XA frame (lossy 5/3, ratio 4) read 202 bytes past a 134-byte block and was refused.
- Seven structures that GDCM reads are no longer refused; conformant objects take the same path and lossless output
  stays bit-exact (IsiX issue #3053). The encapsulated parser keeps an odd fragment length as declared and ignores a
  Basic Offset Table that addresses no item start only when the JPEG markers or J2K codestream ends delimit every
  frame, with a warning diagnostic. Compatibility reads walk group 0002 to its end when the File Meta Group Length
  ends inside an element or overruns the group; strict and recover modes still refuse it. Encapsulated Pixel Data
  under a defined length is read as items when its value starts with an item tag. JPEG Lossless ignores Se in a
  lossless scan and retries a failing 16-bit stream with the libjpeg reading of SSSS 16. Compressed Bits Allocated 12
  decodes into 16-bit words.
- `DCMDecoder` reads Rescale Slope 0 as 1, as GDCM does, and logs that the data was corrected; `info(for:)` keeps
  the stored value (IsiX issue #3053).
- The single-frame codec input keeps ASCII text, such as Rescale Type, when the declared Specific Character Set is
  not a defined term; text outside ASCII is still left out (IsiX issue #3097).

---

## [2.0.2] - 2026-10-04

Patch release of DICOMweb client and server fixes; the executed validation and
the known limits are in RELEASE_NOTES.md.

### Fixed

- QIDO-RS searches keep the comma between the values of one key literal, for
  UID lists and for multiple values of any other VR; a comma inside a value is
  still percent-encoded. dcm4chee read `%2C` as part of a single value and
  found nothing. `DicomWebSearchParameters` now accepts several values for a
  key of any VR, and `dicomtool web qido --key` splits values on commas.
- A retrieve with a `DicomWebAcceptList` also moves to the next range after a
  500, once per retrieve and only when the refused first range names a
  transfer syntax. Orthanc and dcm4chee answer 500, not 406, to a syntax they
  cannot convert to. The default `fallbackStatuses` is now `[406, 500]`.
- The DICOMweb HTTP listener no longer cuts a response that is still being
  written when `connectionLifetime` (120 s) runs out. A large retrieve to a slow
  client ended without its final boundary. The limit now covers waiting for
  and reading a request, and a response with no completed write for that long.
- A QIDO-RS code string key with several values, such as
  `ModalitiesInStudy=CT,MR`, matches any listed value in the DICOMweb server,
  and a repeated code string or UID key is read as the same list.
- The DICOMweb server streams a WADO-RS retrieve past 1 GiB to the closing
  boundary, and renders `rendered` and `thumbnail` of compressed instances
  after decoding them instead of answering 406.

---

## [2.0.1] - 2026-10-04

Patch release of the `DicomWebClient` product; the executed validation and
the known limits are in RELEASE_NOTES.md.

### Fixed

- `URLSessionDicomWebHTTPTransport` sends every request to the server, and
  DICOMweb responses are no longer stored in the URL cache. dcm4chee gives all
  representations of an instance one `ETag` without `Vary: Accept`, so a cached
  answer could be another representation than the one asked for.

### Changed

- The interop compose file uses existing dcm4chee 5.35.2 tags, and
  `run_interop_smoke.sh` falls back to the standalone `docker-compose`.

---

## [2.0.0] - 2026-10-04

First stable 2.x release. It consolidates 2.0.0-rc.1 to 2.0.0-rc.3; the
summary since 1.5.0, the executed validation and the known limits are in
RELEASE_NOTES.md.

### Changed

- The package compiles in Swift 6 language mode. Swift tools 6.2 and iOS,
  visionOS or macOS 26.0+ are unchanged from 1.5.0.
- Module and API ownership are split into separate library products. The
  DICOMweb client is the independent `DicomWebClient` product, and DICOM
  datasets, Part 10, UIDs and DICOM JSON/XML live in `DicomData`.
- The JPEG 2000, JPEG-LS and JPEG XL codecs are incorporated sources; the
  J2KSwift, JLSwift and JXLSwift package dependencies are gone.
- DICOMweb HTTP failures of the legacy study search, metadata and UPS calls
  are reported as `DicomWebError`.

### Added

- DICOMweb client: file-backed and streamed STOW-RS, ordered transfer syntax
  fallback after 406, opt-in retries, QIDO paging, bulk-data ranges, rendered
  and thumbnail options, streamed metadata decoding, per-request
  authorization, server trust anchors or a pinned leaf, and client
  certificates.
- `DicomWebOIDC`: OpenID Connect sign-in for a public client.
- DICOMweb server in `DicomCore`: provider-backed QIDO paging, 405 and 204
  answers, dictionary keyword matching, Warning 299 for ignored parameters,
  and URLs from a public base URL or forwarded headers.

---

## [1.0.1] - DICOM Streaming & Security

### Added

- **Native JPEG Lossless Decoder** (Process 14, Selection Value 1):
  - Support for transfer syntaxes 1.2.840.10008.1.2.4.57 and 1.2.840.10008.1.2.4.70
  - Full JPEG marker parsing, Huffman table decoding, first-order prediction
  - Support for 8-bit, 12-bit, and 16-bit precision

- **Range-based pixel access** for streaming without loading entire files into memory

- **Protocol-based dependency injection**:
  - `DicomDecoderProtocol`, `StudyDataServiceProtocol`, `DicomDictionaryProtocol`
  - `DicomSeriesLoaderProtocol`, `FileImportServiceProtocol`
  - Decoder factory pattern for thread-safe concurrent processing
  - `MockDicomDecoder` for testing

- **Validation methods**: `validateDICOMFile(_:)`, `isValid()`, `getValidationStatus()`

- **Async/await support** (iOS 13+, macOS 10.15+):
  - `loadDICOMFileAsync(_:)`, `getPixels16Async()`, `getPixels8Async()`
  - `getPixels24Async()`, `getDownsampledPixels16Async(maxDimension:)`

- **Convenience methods**: `intValue(for:)`, `doubleValue(for:)`, `getAllTags()`
  - `getPatientInfo()`, `getStudyInfo()`, `getSeriesInfo()`
  - `isGrayscale`, `isColorImage`, `isMultiFrame`, `imageDimensions`
  - `applyRescale(to:)`, `calculateOptimalWindow()`, `getQualityMetrics()`

- **Extended medical presets** (13 total):
  - CT: mediastinum, abdomen, spine, pelvis
  - Angiography: angiography, pulmonaryEmbolism
  - Other: mammography, petScan
  - `suggestPresets(for:bodyPart:)` for context-aware recommendations

- **Comprehensive test suite**: validation, convenience methods, windowing, presets, security

- **Documentation**: USAGE_EXAMPLES.md, CHANGELOG.md, Getting Started guide, Glossary, Troubleshooting guide

### Improved

- Refactored decoder with modular reader architecture (DCMBinaryReader, DCMPixelReader, DCMTagParser)
- Optimized range-based reading for memory-mapped file access
- Enhanced lung preset window width (1200 -> 1500 HU)
- Replaced print statements with structured logging

### Fixed

- Comprehensive security validation: bounds checking, sequence depth tracking, pixel buffer allocation validation, malicious length detection
- Platform-specific test compatibility (macOS-only reference decoder tests)
- Improved error messages and recovery suggestions

---

## [1.0.0] - Initial Release

### Added

- Core DICOM decoder (`DCMDecoder`):
  - Little/big endian, explicit/implicit VR
  - 8-bit and 16-bit grayscale, 24-bit RGB
  - Uncompressed transfer syntaxes
  - Memory-mapped file I/O for large files (>10MB)
  - Downsampled pixel reading for thumbnails

- Window/level processor (`DCMWindowingProcessor`):
  - Medical imaging window/level transformations
  - Basic medical presets (lung, bone, soft tissue, brain, liver)
  - Image enhancement (global histogram equalization, noise reduction)
  - Statistical analysis and quality metrics
  - Batch processing and Hounsfield unit conversion

- Error handling system (`DICOMError`)
- Study data service (`StudyDataService`)
- DICOM tag dictionary (`DCMDictionary`)

### Technical Details

- Swift 5.9+, iOS 13+, macOS 12+
- Pure Swift, zero external dependencies
- SwiftPM package structure

---

[Unreleased]: https://github.com/ThalesMMS/DICOM-Swift/compare/2.0.1...HEAD
[1.0.1]: https://github.com/ThalesMMS/DICOM-Swift/compare/1.0.0...1.0.1
[1.0.0]: https://github.com/ThalesMMS/DICOM-Swift/releases/tag/1.0.0
