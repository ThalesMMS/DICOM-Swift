# 5.0.0

This major release brings every reviewed change of the canonical sources since
4.2.0, on top of the sign-in fixes of 4.2.1. Swift tools 6.2, Swift 6 language
mode, the platform minimums (iOS and visionOS 26.0, macOS 15.0) and the
products are unchanged. `CHANGELOG.md` lists each change.

## Source compatibility

This is a major version because source that compiled with 4.2.1 may need
changes:

- **Types that changed.** `DicomDateTime.date` and the four reference pixel
  properties of `DicomUltrasoundRegion` are optional: a value the file does not
  have is nil instead of a default. `DicomNetworkError.dimseStatusFailure` has a
  second value, `comment`. `DicomPrintManagementError.limitExceeded` carries a
  `DicomPrintLimitViolation`, `DicomDigitalSignatureVerification.Status.unverifiable`
  a `DicomDigitalSignatureUnverifiableReason`, and
  `DicomDeliverySettlement.complete` takes the derived item too.
- **New enum cases.** A `switch` without a `default` over these needs them:
  `DicomTransferSyntax`, `DicomTransferSyntaxCodec`,
  `DicomJPEGFrameInspector.Process`, `DicomNetworkError`,
  `DicomStorageSCPProgress`, `DicomPart10RewriteError`,
  `DicomPart10PreservationFailure`, `DicomRepresentationRefusal`,
  `DicomTranscoder.TranscodeError`, `DicomVideoRemuxError`,
  `DicomDeidentificationProfile.Override`, `DicomWebhookSignatureError`,
  `DicomWholeSlideMicroscopyBuilder.BuildError` (no longer `Hashable`) and the
  diagnostic codes of the readers and validators.
- **New parameters with defaults.** Many initializers and functions gained one.
  Calls compile unchanged; a reference to the function itself, such as
  `server.stop` passed as a value, may not.
- **Other signatures.** `DicomDeliveryOutboxStoring` requires
  `renewLease(deliveryID:leaseOwner:until:)`, and
  `DicomTranscoder.applyDestinationPixelMetadata` throws.

## Behaviour to review

- Objects whose data set, sequence or overlay cannot be read whole are refused
  with a typed error by the rewriter, the anonymizer, the merger, the splitter
  and the pixel editor, instead of being written back incomplete.
- `DicomRewritePolicy.defaultAnonymization` removes or empties every standard
  attribute of the Basic Profile column of PS3.15 Table E.1-1.
- The BCP 195 TLS profile negotiates only AEAD cipher suites with ECDHE. A
  TLS 1.2 peer that offers only static RSA, DHE or CBC suites is refused.
- `DicomDataSetParseLimits.default` admits 4,000,000 elements and 2,000,000
  sequence items, and Part 10 metadata is read up to 128 MiB.
- Rewritten and anonymized files carry the writer's Implementation Class UID
  and Version Name.

## Added

- **Codecs.** The retired JPEG syntaxes `.52` to `.56` and `.58` are decoded,
  arithmetic coding included. Lossy JPEG equals libjpeg-turbo sample for sample
  at full resolution. JPEG 2000 honours per-component COC and QCC segments, and
  Part 2 decodes wavelet-based component collections. HTJ2K decodes code-blocks
  with a side above 64 samples.
- **Validation and terminology.** IOD and module tables generated from
  PS3.3 2026e, the PS3.16 2026e context groups and body part table, Digital
  Signature verification, and `dicomtool diff --bytes`.
- **Documents.** Radiation Dose SR reports, TID 2000 reports converted to CDA
  and back, and external images as Secondary Capture or VL Photographic Image.
- **Network.** PDU and DICOMweb traces, a conformance kit for query and
  retrieve providers, an application's own implementation identity, a separate
  ARTIM timeout, syslog over UDP, and the reason an association was refused.
- **De-identification.** Keyed pseudonyms, per-attribute date shifting and UID
  replacement, and overrides for private attributes.
- **Reading.** A caller's character set for files whose own is absent or wrong,
  the elements before one that cannot be read, a generic DICOMDIR record tree,
  and the Parametric Map one frame at a time.

## Fixed

- Malformed or hostile input: many cases that ended the process, or took memory
  for frames the file does not hold, are refused with a typed error, in JPEG,
  JPEG-LS, JPEG 2000, RLE, DICOMDIR, structured reports, segmentation, whole
  slide and waveform.
- Lossy HTJ2K at high qualities, odd tile origins with the 9-7 wavelet and
  subsampled progressive colour are decoded or encoded correctly.
- Volumes: stacks whose positions were rounded, tilted Enhanced CT, signed
  compressed slices and more precise codestreams are built with the right
  spacing and values.
- Display and print: MONOCHROME1 with an inverse presentation LUT, palette
  colour, VOI LUT Function and the per-frame window of Enhanced objects.
- Transcoding keeps overlays, icons, private raw data after Pixel Data, private
  creators and values it cannot rewrite, and Explicit VR Big Endian words are
  put in the right order.
- DIMSE: long C-MOVE and C-FIND operations no longer meet the idle timeout,
  cancelling ends at once, and refusals and failures carry the right status.

## Tested

Focused tests, the target boundaries and the minimal consumer of the export in
Debug and Release. The complete test suite was not run for this release. Tests
that need an external codec or server were skipped where it is not installed.

# 4.2.1

This patch release of 4.2.0 changes only `DicomWebOIDC` among the products:
the OpenID Connect sign-in of a DICOMweb client. Swift tools 6.2, Swift 6
language mode, the platform minimums (iOS and visionOS 26.0, macOS 15.0) and
the products are unchanged. No public declaration is removed or renamed.

## Source compatibility

`DicomWebOIDCError` has two new cases, `tokenRenewalFailed` and
`providerUnavailable(statusCode:)`. A `switch` over it without a `default`
stops compiling until it handles them. A host that caught
`tokenExchangeFailed` from `accessToken` or `renewAccessToken` now gets one of
the errors below. A network failure is still thrown as the `URLError` it is,
and a discovery document that cannot be used as `discoveryFailed`.

## Fixed

- Sign-in at a provider that publishes its issuer with a trailing slash. The
  address may be typed with or without it, stored settings and tokens stay
  valid, and the ID token must carry the issuer exactly as published.
- Sign-in at a provider that leaves `code_challenge_methods_supported` out of
  its discovery document. PKCE with S256 is used all the same.
- A token response without `expires_in`, or with it written as a string.
- An expired or revoked session: when the provider refuses the refresh token
  with `invalid_grant`, the tokens are deleted and the caller gets
  `signInRequired`. It got `tokenExchangeFailed` on every request.
- A provider that is busy or down during a renewal (HTTP 408, 429 or 5xx)
  gives `providerUnavailable(statusCode:)`; any other answer of the token
  endpoint without tokens gives `tokenRenewalFailed`. The tokens are kept in
  both.
- A refresh in flight no longer restores the tokens of a key that was signed
  out, or replaces those of a new sign-in.
- An answer of the key endpoint that is no key set is not kept for the next
  sign-ins.
- The FHIR interoperability test server, a test tool that no product uses, no
  longer allows HTTP response splitting.

## Tested

Focused `DicomWebOIDCProviderTests`, against a simulated identity provider,
and the minimal consumer of the export. No real identity provider was used.

# 4.2.0

This minor release of 4.1.1 adds the `DicomJPEGXLCodec` product and the JPEG XL
fixes made since 4.1.1. Swift tools 6.2, Swift 6 language mode and the platform
minimums (iOS and visionOS 26.0, macOS 15.0) are unchanged. No public
declaration is removed or renamed.

## Added

- `DicomJPEGXLCodec`, a library product that depends only on the vendored
  JPEG XL core. `DicomJPEGXLFrameCodec` decodes one frame of JPEG XL Lossless
  (1.2.840.10008.1.2.4.110), JPEG XL JPEG Recompression (.111) or JPEG XL
  (.112) to native little-endian samples in the Bits Allocated container, or
  returns the byte-identical JPEG of a recompressed frame; it encodes a frame
  losslessly as .110. Every refusal is a typed `Failure` (unsupported,
  mismatch, malformed, cancelled) with a reason. An application that decodes
  pixel data with another toolkit can add JPEG XL without linking `DicomCore`;
  the product's release object is about 150 KB on top of the 4.4 MB core.

## Changed

- RGB JPEG XL of 9 to 16 bits is decoded to 16-bit RGB under .110 and .112;
  it was refused. It is not written.
- The codestream header is checked against the frame descriptor before a
  frame is decoded or its JPEG rebuilt, so a frame that disagrees is refused
  without decoding it.

## Fixed

- A recompressed JPEG XL frame could carry a Brotli payload that expanded to
  any size before the frame was refused. The payload is now decompressed no
  further than the length the frame declares.
- Three inputs found by fuzzing the own decoders (a JPEG 2000 code-block size
  of zero, a JPEG XL ICC size the stream cannot hold, an unbounded JPEG XL
  Modular tree in the frame probe) are refused with a typed error.

## Tested

Focused `DicomJPEGXLCodecTests` and the DicomCore JPEG XL classes (backend,
Modular, VarDCT, recompression, deep colour, Brotli regressions, codec fuzz
campaign, codec resolution), and a consumer that links only
`DicomJPEGXLCodec`.

# 4.1.1

This patch release of 4.1.0 changes only `DicomSEG`. Swift tools 6.2, Swift 6
language mode, the platform minimums (iOS and visionOS 26.0, macOS 15.0) and
the products are unchanged. No public declaration is removed or renamed.

## Fixed

- Reading a binary or fractional segmentation that declares no segment
  overlap checks the overlap in one pass over its frames, keeping per plane
  which segment set each pixel. Each frame was compared with every earlier
  frame of its plane: an object with a hundred segments on each of a hundred
  planes did not finish. Frames and diagnostics are unchanged.
- `DicomSegmentationBuilder` writes the default Content Date and Content Time
  in local time, as a DA and a TM without a Timezone Offset From UTC are read;
  they were written in UTC.

## Added

- `DicomSegmentationReadProgress`, and the reader overloads
  `DicomSegmentationReader.segmentation(contentsOf:limits:progress:)` and
  `segmentation(fromPart10:limits:progress:)`: the read reports the fraction
  of frames decoded and checked, and stops with `CancellationError` when
  asked. The existing signatures are unchanged.

## Tested

Focused `DicomSegmentationTests` and `DicomSegmentationParametricMapCorpusTests`
(overlap per frame, many segments on each plane, read progress and
cancellation, local content time) and the minimal consumer of the export.

# 4.1.0

This minor release synchronizes the reviewed canonical sources since 4.0.0.
Swift tools 6.2, Swift 6 language mode and the platform minimums (iOS and
visionOS 26.0, macOS 15.0) are unchanged. The library products are those of
4.0.0 plus one, `DicomSEG`. No public declaration is removed or renamed.

## Highlights

- `DicomSEG` is a product of its own: the Segmentation and Label Map
  Segmentation model, `DicomSegmentationBuilder` and the new
  `DicomSegmentationReader` (native, RLE Lossless and deflated frames),
  without `DicomCore` or the image codecs. `description(contentsOf:)` gives
  the segments, grid, references and per-frame planes without reading the
  Pixel Data, and `DicomSegmentation.labelVolume()` assembles one
  `DicomLabelVolume` of labels on sorted planes.
- Encapsulated Uncompressed Explicit VR Little Endian
  (1.2.840.10008.1.2.1.98) is read, written, transcoded to and from native,
  served by the DICOMweb frame retrieval service and validated.
- JPEG 2000 frames under YBR_FULL_422 with horizontally halved chroma are
  decoded by the own decoder; `DicomDecodedFrameMetadata.isLossy`.
- High Bit 0 and native Bits Allocated 12 are read, and the correction is
  recorded (`pixelDataCorrections`, `dataCorrections`).
- The tag dictionary follows DICOM 2026e (5,354 definitions), and the default
  storage roster includes the three CT For Processing classes.
- DIMSE: `DicomDIMSEStatusClass` classifies a Status; the Storage SCP ties a
  C-STORE to its presentation context and bounds command sets and N-service
  data sets.
- De-identification that keeps private elements scrubs Siemens CSA headers
  (`SiemensCSAScrubber`).
- Series volumes compare orientation by angle, so direction cosines rounded
  to three decimals load, and single-valued Pixel Spacing is read as
  isotropic.
- Hardening: several inputs that trapped or failed a whole data set are
  refused typed or read (C-FIND response without Status, non-finite LUT
  input, undefined-length OB after Pixel Data, unknown explicit VR codes,
  nested private sequences in the header walk).

## Source compatibility

There is no breaking change. Three points for a caller to know:

- Segmentation, encapsulated Pixel Data and frame geometry declarations moved
  from `DicomCore` to `DicomSEG`, `DicomData` and `DicomObjects`. `DicomCore`
  reexports the three modules, so code that imports `DicomCore` compiles
  unchanged.
- `DicomDataElement`, `DicomRealWorldValueMap`, `DicomKeyObjectReference` and
  `DicomStorageSCPConfiguration` take one more initializer parameter each,
  last and with a default. Three enums gain cases, so an exhaustive `switch`
  without `default` needs them:
  `DicomTransferSyntax.encapsulatedUncompressedExplicitVRLittleEndian`,
  `DicomDataSetReadResult.Diagnostic.Reason.unknownVR`, and
  `csaHeaderScrubbed` and `csaHeaderRemoved` of
  `DicomDeidentificationReport.Finding.Kind`.
- Behaviour: a DIMSE warning status (0001H, 0107H, 0116H, Bxxx) is returned
  as a result instead of thrown, for C-STORE, MPPS, N-EVENT-REPORT and the
  storage commitment N-ACTION. A Storage SCP answers 0122H to a C-STORE sent
  outside the presentation context of its SOP class.

## Tested scope

Checked on the exported tree with Xcode 27.2 (Swift 6.4.2) on macOS 27.2,
arm64: the target-boundary validator; builds of `DicomSEG`, `DicomWebClient`
and `DicomCore`; `DicomSEGTests` (15 passed); `DicomWebClientTests` (192
run, 2 skipped: the opt-in STOW benchmark and the case that needs a local
Orthanc); a minimal consumer of `DicomWebClient` and one of `DicomSEG`, each
in Debug and Release, with build outputs free of `DicomCore` and the image
codecs; and the API comparison against 4.0.0 for the seventeen library
products of that release. Each change was checked with its focused tests in
the canonical source.

Not run for this release: the complete test suite, the optional codec and
runtime matrix, interoperability peers, and builds for iOS and visionOS.

## Limits

- `DicomSegmentationReader` decodes native, RLE Lossless and deflated
  frames. A segmentation with JPEG-LS or JPEG 2000 family frames needs the
  file decoder of `DicomCore`.
- JPEG 2000 with subsampled chroma is decoded for 8-bit YBR_FULL_422 with
  horizontally halved chroma only.
- Optional runtime limits are stated in DISTRIBUTION.md; external codec,
  oracle and peer tests skip when their environments are absent.

See the changelog for the complete list.

# 4.0.0

This major release synchronizes the reviewed canonical sources since 3.3.0.
Swift tools 6.2, Swift 6 language mode, the platform minimums and the
announced products are unchanged.

## Changed

- The two recovery cases of `DicomWebMultipartCompatibility` are named after
  the framing they accept. `missingOpeningBoundaryFraming` is the mode
  configured for a known node; `identifiedMissingOpeningBoundaryFraming`
  enables it only for a response whose `Server` header starts with
  `DicomWebServices `. This is a source break for a caller that sets
  `multipartCompatibility` or passes `compatibility:` to the multipart parser.
  Behaviour and the `.strict` default are unchanged.

# 3.3.0

This minor release synchronizes the reviewed canonical sources since 3.2.0.
Swift tools 6.2, Swift 6 language mode, the platform minimums (iOS and
visionOS 26.0, macOS 15.0) and the announced products are unchanged. The one
API change is a parameter with a default value.

## Added

- `DicomDataSetParser.dataSet(from:startingAt:...)` takes an optional
  `throughTag`: the root data set is read through that tag and the rest is
  neither read nor validated, for a caller that needs a few leading
  attributes of each file.

## Changed

- Source headers are standardized across sources, tests, examples, benchmarks
  and scripts (file and module name, purpose summary, author and creation
  month). Upstream copyright and license notices are retained. Comments only;
  no behaviour change.

See the changelog for details. Tested scope and optional runtime limits are
stated in DISTRIBUTION.md; external codec, oracle and peer tests skip when
their environments are absent.

# 3.2.0

This minor release synchronizes the reviewed canonical sources since 3.1.1.
Swift tools 6.2, Swift 6 language mode, the platform minimums (iOS and
visionOS 26.0, macOS 15.0) and the announced products are unchanged. New
parameters have defaults. One source-compatibility note:
`DicomRepresentationRefusal` gains `workspaceExhausted`, so an exhaustive
`switch` over it without `default` needs that case.

## Highlights

- JPEG XL (.110, .111, .112) is decoded and encoded by the own codec by
  default, qualified against libjxl 0.12; `DICOM_JXLSWIFT_MODE=disabled`
  rolls it back.
- JPEG 2000 Part 2 Multi-component (.92/.93) follows T.801 marker codes and
  Rsiz bits, interoperates with Kakadu 8.4.1, and opens frame by frame
  through `DicomSourceFrameSession`.
- The listener side accepts every Storage SOP Class on request
  (`acceptsAnyStorageSOPClass`), and C-GET reads each object in the syntax of
  the context it arrived on.
- `DicomSeriesLoader` takes `shouldCancel` and `maxWorkers`.
- Text the declared character set cannot carry is kept as read
  (`DicomVerbatimText`) instead of blocking a rewrite.
- Derived-volume slices are HTJ2K by default (`DicomDerivedVolumeBlockCoder`).
- Representation generation has explicit limits. A verified result the
  persistent budget cannot hold is delivered once as a temporary
  representation; a generation that would exceed the working-set limit is
  refused with `workspaceExhausted`.
- Print: local failures are thrown with their cause, and text bands print
  upright.

See the changelog for the complete list. Tested scope and optional runtime
limits are stated in DISTRIBUTION.md; external codec, oracle and peer tests
skip when their environments are absent.

# 3.1.1

Documentation-only patch release: source comments, test descriptions and the
changelog describe the slice-gap and signed-palette behaviour by what the
package does and by GDCM. No code, API, product, Swift tools, language mode or
platform changes from 3.1.0.

# 3.1.0

This minor release synchronizes the reviewed canonical sources since 3.0.1.
Swift tools 6.2, Swift 6 language mode, the platform minimums (iOS and
visionOS 26.0, macOS 15.0) and the announced products are unchanged. The one
API change is an addition with a default value.

## Added

- `DicomSeriesLoader(allocateVoxelData:sliceDecodeObserver:)` reports the
  slices decoded so far after each slice, in the parallel build too, without
  making the decode sequential as `progress` does.

## Fixed

- `DicomSeriesLoader` builds a series whose files are symbolic links to
  regular files instead of failing with `noDicomFiles`.
- `DicomWebClient`: a STOW-RS refusal whose body is no store response stays
  the HTTP refusal (`DicomWebError`) instead of becoming a decode error; echoed
  credentials in that body are still redacted.
- `DicomFileSetExporter` exports studies in which one Patient ID carries
  different Patient Names, with one PATIENT record per ID and name, and keeps
  a study whose files omit the name in some of them in one PATIENT record.
  Conflicting names inside one study are still refused.

## Validation

- `swift build --build-tests` for the whole package (arm64, Swift 6.4.2 with
  the macOS 27.2 SDK).
- `Scripts/validate_target_boundaries.py`: passed.
- `swift test` for `DicomFileSetExporterTests`, `DicomSeriesLoaderHelpersTests`,
  `DicomSeriesLoaderDecoderReleaseTests`, `DicomWebStoreBatchTests`,
  `DicomWebClientTests` and `DicomWebOIDCTests`: 249 tests, 3 skipped because
  their external fixture, server or benchmark budget was not configured, no
  failures.
- Codec runtimes and the other suites were not rerun: their sources are
  unchanged since 3.0.1.

# 3.0.1

This patch release lowers the macOS minimum from 26.0 to 15.0. iOS and
visionOS stay at 26.0. Swift tools 6.2, Swift 6 language mode, the announced
products and their APIs are unchanged.

## Changed

- `Package.swift` declares macOS 15.0.
- `J2KThermalStateMonitor` removes its thermal-state observer from a plain
  `deinit`; the isolated `deinit` it used needs macOS 15.4. Behaviour is the
  same.

## Validation

- `swift build` and `swift build --build-tests` for the whole package with the
  macOS 15.0 target (arm64, Xcode 26 toolchain with the macOS 27 SDK).
- `swift test` for `DicomWebClientTests` and `DicomWebOIDCTests`: 199 tests,
  2 skipped because their external servers or budgets were not configured,
  no failures.
- Not run on a Mac with macOS 15: the build only shows that the package
  compiles for that target.

# 3.0.0

This major release synchronizes the reviewed canonical sources since 2.0.4,
from the IsiX migration of decoding to DICOM-Swift. Swift tools 6.2, Swift 6
language mode, Apple-platform 26.0 minimums and the announced products remain
unchanged. The `DicomWebClient` and `DicomWebOIDC` sources are identical to
2.0.4; `DicomData` changes are additive or internal.

## Breaking

- `DicomSeriesLoader` builds a single-frame series with unevenly spaced slice
  positions at the median interval instead of throwing `variableSliceSpacing`,
  and reports the new `SliceSpacingSource.irregularImagePositionPatient`.
- `DicomSeriesLoader` builds a series whose Bits Stored and High Bit vary
  between slices instead of throwing `unsupportedPixelFormat`.
- `DCMDecoder.displayRGB8(decodedFrame:)` displays signed PALETTE COLOR
  indices; a negative index takes the first entry.
- `DicomIngestJournalEntry.Disposition` gains `lost`.

Exhaustive switches over `SliceSpacingSource` or `Disposition` need the new
cases. Callers that relied on the refusals above now receive a volume or an
image.

## Added

- `DicomSourceFrameSession.storedSampleFrame(at:)` and `DicomStoredSampleFrame`
  read native monochrome 8/16-bit frames in place, byte-identical to the
  decoded path.
- `DicomByteSource.fileIdentity` (`DicomFileIdentity`) and
  `DicomIngestJournalEntry.expectedChecksum`.
- `DicomJ2KFallbackLedger` counts OpenJPEG and CharLS fallbacks in `preferred`
  mode.

## Changed and fixed

- Faster JPEG 2000 (C code-block decoder), JPEG lossless, header scanning and
  series builds, with lower peak memory; lossless output stays bit-exact.
- The standard dictionary is a compiled table, and the generated `DicomData`
  tables compile in about 0.5 GB per frontend instead of exhausting memory.
- JPEG 2000 tile-part headers that restate the main header, dropped all-ones
  segment tails and rate-control-truncated last passes are decoded.
- Seven structures GDCM tolerates (odd fragments, unaddressed offset tables,
  overrunning File Meta length, defined-length encapsulated Pixel Data,
  JPEG Lossless Se and SSSS 16, compressed 12-bit) are read; Rescale Slope 0 is
  read as 1 with a warning.
- ASCII text survives an undefined Specific Character Set in the single-frame
  codec input, and ingest replay no longer republishes bytes that failed their
  checksum or replays ingests it cannot advance.

See CHANGELOG.md for details.

## Validation and limits

The isolated export was validated on macOS 27 (arm64) with Xcode's Swift 6.4
(swiftlang-6.4.0.34.1): the target-boundary validator passed; the minimal
`DicomWebClient`/`DicomWebOIDC`/`DicomData` consumer built and passed in Debug
and Release; `DicomCore` built in Release; focused XCTest passed for 85 tests
in `DicomStandardDictionaryTableTests`, `DicomColorPixelDataTests`,
`DicomSeriesLoaderBitsStoredTests`, `DicomSeriesLoaderDecoderReleaseTests`,
`DicomSeriesLoaderIrregularSpacingTests`, `DicomSourceMetadataBlockScanTests`,
`DicomStoredSampleFrameTests`, `GDCMToleratedStructureTests`,
`J2KBitPlaneNativeDecodingTests`, `DicomWebContractCorpusTests`,
`DicomWebLegacyMultipartTests`, `DicomWebSearchParametersTests` and
`DicomWebOIDCProviderTests`.

The codec changes reuse their canonical qualification in the consuming
application, run without external codec runtimes. The full suite and the
optional codec runtime matrix were not repeated. Unsupported profiles and known
codec/volume readiness gaps remain; this is not a universal codec claim.
Publication verifies the exported tree and remote version resolution;
application integration is checked separately.

# 2.0.4

This patch synchronizes the remaining reviewed canonical codec and frame-input
fixes. It includes the legacy WADO-RS compatibility introduced in 2.0.3, whose
published tag remains unchanged. Swift tools 6.2, Swift 6 language mode,
Apple-platform 26.0 minimums and the announced products remain unchanged.

## Fixed

- Native Pixel Data longer than the declared frames is addressed from its start;
  the excess is reported and short values are still rejected.
- RGB-labelled 8-bit JPEG uses the own DCT decoder. Colour conversion follows
  JFIF/Adobe markers and the DICOM label, with integer-plane rounding before
  YCbCr conversion. `JLIDecoderConfiguration.appliesColorTransform` is additive
  and defaults to the previous behaviour.
- Single-frame codec input validates text under its declared character set and
  uses placeholder File Meta UIDs when the input UID cannot be encoded.
- Lossless JPEG 2000 and HTJ2K accept codestream precision below Bits Stored,
  preserving the decoded samples.

## Validation and limits

The existing canonical corpus qualification is reused for these unchanged
fixes: 3,199 frame rows had no mismatch or own failure in required supported
cells, with independent pydicom comparisons. Unsupported profiles and known
codec/volume readiness gaps remain; this is not a universal codec claim.

The DicomData, DicomWebClient and DicomWebOIDC source graph is identical to
2.0.3. Its focused parser, AddressSanitizer, Debug/Release consumer and synthetic
GUI retrieval evidence remains valid. Publication verifies the exported tree
and remote version resolution. Application integration is checked separately.
The full suite and optional codec runtime matrix were not repeated. Earlier
app-level iOS simulator qualification retains three findings in codec-selection
and Metal-accounting tests; hardware Metal lifecycle and visionOS validation
remain outside this patch's evidence.

# 2.0.3

This patch adds opt-in recovery of legacy WADO-RS multipart framing to
`DicomWebClient`. Swift tools 6.2, Swift 6 language mode, Apple-platform 26.0
minimums and the announced products remain unchanged. Existing callers retain
strict parsing by default.

## Added

- `DicomWebMultipartCompatibility` offers explicit `missingOpeningBoundaryFraming` and
  response-identified `identifiedMissingOpeningBoundaryFraming` modes. The latter requires
  the `DicomWebServices ` Server header before enabling recovery.
- The compatibility decoder handles an omitted opening boundary and boundaries
  attached directly to Part 10 objects. It follows DICOM element and item
  lengths, including encapsulated Pixel Data, instead of replacing byte patterns
  inside payloads. Extracted files preserve their bytes exactly.
- Resource budgets, cancellation, malformed headers, truncation and ambiguous
  framing remain enforced. Ordinary valid multipart responses use the strict
  parser even when compatibility is selected.

## Canonical source synchronization

This release also includes previously committed fixes since 2.0.2: JPEG,
JPEG-LS, JPEG 2000/HTJ2K and JPEG XL decoding corrections; fragmented JPEG 2000
frame indexing; typed deep-colour and residual YBR handling; stored-sample,
VOI, units and volume-geometry preservation; ISO 2022 metadata and explicit
trailing-data recovery; structured-report TABLE support; de-identification
clean options; MPEG-2 Program Stream demuxing; relational DIMSE retrieval and
priority; and DICOMweb entity tags. These changes retain their earlier focused
canonical qualification. Optional codec runtimes and volume performance limits
remain specific to their documented paths; this patch does not claim universal
runtime support or production readiness of every volume path.

## Validation and limits

Focused parser validation covered 18 XCTest cases, with 17 functional cases
under AddressSanitizer and in Release plus the existing adversarial parser
performance case in Debug and Release. Captured two-instance and single-instance
responses preserved SHA-256 hashes and SOP Instance UIDs across chunk sizes.
The minimal public client consumer was checked in Debug and Release.

Recovery requires recognizable Part 10 data and supported Explicit VR transfer
syntaxes. Implicit VR and whole-dataset deflate are deliberately rejected in
legacy framing mode. Strict, standards-compliant retrieval remains unchanged.
Earlier source changes reuse their recorded focused qualification; they were
not all re-executed during publication. The full suite, broad release gate and
optional codec runtime matrix were not run for this patch. This change does not resolve intermittent server timeouts.

# 2.0.2

This patch release fixes DICOMweb behaviour found by an edge-case cross test of
two client applications against Orthanc, dcm4chee and the package's own
server. Swift tools 6.2, Swift 6 language mode, iOS, visionOS or macOS 26.0+
and the announced products are those of 2.0.0, and no public declaration
changed. Two defaults of the `DicomWebClient` product changed, as described
below. A `from: "2.0.0"` requirement selects 2.0.2.

## Fixed in DicomWebClient

- QIDO-RS searches keep the comma between the values of one key literal, for
  UID lists and for multiple values of any other VR; a comma inside a value is
  still percent-encoded. dcm4chee read `CT%2CMR` as a single value and found
  nothing. `DicomWebSearchParameters` now accepts several values for a key of
  any VR, not only UI, and `dicomtool web qido --key` splits values on commas.
  `queryItems()` still returns one item per key with its values joined by
  commas.
- A retrieve with a `DicomWebAcceptList` also moves to the next range after a
  500, at most once per retrieve and only when the refused first range names a
  transfer syntax. Orthanc and dcm4chee answer 500, not 406, to a syntax they
  cannot convert to. The default `fallbackStatuses` of `DicomWebAcceptList`
  and of `DicomWebMediaTypeNegotiator.instanceAccept(transferSyntaxUIDs:
  fallbackStatuses:)` is now `[406, 500]`. A 500 after `transfer-syntax=*`, a
  range without a syntax, or a second 500 still ends the retrieve, and a
  caller that passes its own `fallbackStatuses` keeps them.

## Fixed in the DICOMweb server and listener

- A QIDO-RS code string key with several values, such as
  `ModalitiesInStudy=CT,MR`, matches any listed value, and a repeated code
  string or UID key is read as the same list. Repeating any other key answers
  400 with a message.
- A WADO-RS retrieve of a study, series or instance streams past 1 GiB to the
  closing boundary. It is written one part at a time with no limit on the
  total response size.
- `rendered` and `thumbnail` of an instance stored in a compressed transfer
  syntax decode it first, with the transcoder the retrieve already uses, and
  no longer answer 406 when a decoder is available.
- The HTTP listener no longer cuts a response that is still being written when
  `connectionLifetime` (120 s) runs out. The limit now covers waiting for and
  reading a request, and a response with no completed write for that long.

## Executed validation

Apple Swift 6.4, the macOS 27.0 SDK and an arm64 host were used. The release
tree was exported from the canonical package; it matched the public mirror
apart from the refreshed `DistributionContents.json`, and the export tool's
`verify` operation matched all recorded distribution files.

- `DicomWebSearchParametersTests`, `DicomWebAcceptFallbackTests`,
  `DicomWebAcceptListTests`, `DicomWebRetryPolicyTests`,
  `DicomWebModalitiesInStudySearchTests`, `DicomWebLargeRetrieveTests`,
  `DicomWebCompressedRenderedTests`, `DicomWebHTTPConnectionDeadlineTests`,
  `DicomWebHTTPListenerTests` and `WebCommandTests` executed 53 cases: 51
  passed and 2 were skipped, the `WebCommandTests` cases that need the
  optional Python witnesses.
- The existing public-API consumer passed in Debug and Release against the
  exported tree, and its build outputs again excluded Core, codecs, DIMSE, the
  listener, ZIP, SwiftUI, Metal and Network framework dependencies.
- `swift package diagnose-api-breaking-changes 2.0.1 --products
  DicomWebClient` reported no breaking change.
- Each fix was checked when it was made against local servers: the QIDO-RS
  comma against dcm4chee 5.35.2 and Orthanc, the 500 fallback against Orthanc,
  and the server fixes against `dicomtool web serve` with curl.

## Known limits

- Other 5xx statuses do not move a retrieve to the next range.
- `dicomtool web serve` has no option for `connectionLifetime`; a server-side
  producer that delivers no chunk for that long is still cut.
- The interop smoke, the full suite, the `release` gate and optional runtimes
  were not run for this release. The other limits of 2.0.0 still apply.

# 2.0.1

This patch release of the `DicomWebClient` product changes how the built-in
URLSession transport uses the URL cache, found while running the interop smoke
against dcm4chee. Swift tools 6.2, Swift 6 language mode, iOS, visionOS or
macOS 26.0+ and the announced products are those of 2.0.0, and no public API
changed. A `from: "2.0.0"` requirement selects 2.0.1.

## Fixed

- `URLSessionDicomWebHTTPTransport` sends every request to the server, and the
  response reader that it and other transports share through
  `URLSession.dicomWebResponse(for:delegate:)` stores no response in the URL
  cache. dcm4chee 5.35 gives all representations of an instance one `ETag`,
  sends no `Vary: Accept` and answers a conditional request with 304 whatever
  the Accept. With a session that had a URL cache, as `URLSession.shared` has,
  a retrieve asking for another transfer syntax could be answered with the
  representation retrieved earlier without reaching the server, and DICOM
  response bodies could be written to that cache.

## Interoperability

- The interop compose file now uses dcm4chee tags that exist,
  `slapd-dcm4chee:2.6.14-35.2`, `postgres-dcm4chee:18.3-35` and
  `dcm4chee-arc-psql:5.35.2`, points the archive at its LDAP and PostgreSQL
  services and keeps PostgreSQL 18's data where the dcm4chee init scripts
  expect it. `run_interop_smoke.sh` falls back to the standalone
  `docker-compose` and waits for the archive's AE list with a deadline.
- dcm4chee refuses an Accept it cannot transcode with 500, not 406. A caller
  that wants the as-stored fallback from such a server adds 500 to the
  `fallbackStatuses` of its `DicomWebAcceptList`, as the smoke does for
  dcm4chee. It refuses an instance of another study with 409 and Failure
  Reason 0xC409.

## Executed validation

Apple Swift 6.4, the macOS 27.0 SDK and an arm64 host were used. The release
tree was exported from the canonical package; it matched the public mirror
apart from the refreshed `DistributionContents.json`, and the export tool's
`verify` operation matched all recorded distribution files.

- `Scripts/interop/run_interop_smoke.sh`, with Docker through Colima, against
  dcm4chee 5.35.2 and Orthanc 1.13.0: all 11 `DicomInteropSmokeTests` passed,
  none skipped, in two consecutive runs, with the dcm4chee smoke study
  rejected (`113039^DCM`) after each run.
- `DicomWebIndependentClientTests` (dicomweb-client 0.61.2) and
  `DicomWebUPSRSIndependentTests` (`requests`, `websockets` 17.1) passed with
  `DICOM_REQUIRE_PYNETDICOM=1`, none skipped.
- The `DicomWebClientTests` suites that run through the URLSession transport,
  including the new URL-cache case, and `DicomInteropScriptTests` executed 89
  cases: all passed, none skipped.
- The existing public-API consumer passed in Debug and Release against the
  exported tree, and its build outputs again excluded Core, codecs, DIMSE, the
  listener, ZIP, SwiftUI, Metal and Network framework dependencies.
- `swift package diagnose-api-breaking-changes 2.0.0 --products
  DicomWebClient` reported no breaking change.

## Known limits

- dcm4chee was run with the unsecured `dcm4chee-arc-psql` image and its
  default configuration; Keycloak-secured archives were not exercised.
- The full suite, the `release` gate and optional runtimes were not run for
  this release. The other limits of 2.0.0 still apply.

# 2.0.0

This is the first stable 2.x source-package release. It consolidates
2.0.0-rc.1, rc.2 and rc.3, whose sections below keep the detail, and adds the
documentation corrections made after rc.3. Since rc.3 only the text of the
DICOMweb server's conformance matrix, its test and the documentation changed;
the `DicomWebClient` and `DicomWebOIDC` sources are those of rc.3.

## Requirements and products

Swift tools 6.2 and iOS, visionOS or macOS 26.0+ remain the minimums of 1.5.0.
The package now compiles in Swift 6 language mode instead of Swift 5.

1.5.0 announced `DicomCore` and `dicomtool`. 2.0.0 announces the libraries
`DicomData`, `DicomCore`, `DicomCodecs`, `DicomObjects`, `DicomNetwork`,
`DicomWebClient`, `DicomWebOIDC`, `DicomWebHTTP`, `DicomDocumentContent`,
`DicomAppleMedia`, `DicomSwiftUI`, `HL7v2`, `HL7MLLP`, `HL7v3CDA`,
`HL7v3Transport`, `FHIR` and `ClinicalMapping`, and the executables
`dicomtool`, `hl7tool` and `DicomSwiftUIExample`. The JPEG 2000, JPEG-LS and
JPEG XL codecs are incorporated sources with their original notices; the
J2KSwift, JLSwift and JXLSwift package dependencies are gone. The remaining
package dependencies are swift-argument-parser, ZIPFoundation and
swift-docc-plugin. No binary framework or binary release asset is required.

Use `.package(url: "https://github.com/ThalesMMS/DICOM-Swift.git", from:
"2.0.0")` and commit the consumer's own resolved lockfile. A `from: "1.0.0"`
requirement cannot select 2.x.

## Breaking changes since 1.5.0

- The Swift 6 language mode and the reorganized module and API ownership
  break source compatibility. `DicomData` owns typed datasets, Part 10, UIDs
  and DICOM JSON/XML; `DicomWebClient` owns QIDO-RS, WADO-RS, STOW-RS,
  multipart, authentication and the client transport and error types, which
  `DicomCore` reexports. Review imports, concurrency diagnostics and public
  API usage.
- The legacy study search, metadata and UPS calls report HTTP failures as
  `DicomWebError` instead of `DicomWebClientError.httpStatus`; read
  `DicomWebError.statusCode`.
- Header values send RFC 9110 token parameters, such as a transfer syntax UID
  or `*`, unquoted. `type` remains quoted.
- The default rendered and thumbnail `Accept` asks for one image type, and a
  4xx answer that carries a DICOM store response is returned as store results
  instead of thrown.
- Between candidates, `swift package diagnose-api-breaking-changes` on the
  `DicomWebClient` product reported two initializers that gained a defaulted
  parameter in rc.2, `DicomWebStoreFileResult.init(...transportErrorCode:)`
  and `DicomWebRedirectDelegate.init(...bodyFileURL:)`, and no break in rc.3.
  Existing calls still compile.

## DICOMweb client

- Selecting only `DicomWebClient` keeps Core, codecs, DIMSE, the HTTP
  listener, UI and ZIP out of the compiled client graph. `searchResponse`
  gives bounded wire bytes without dataset normalization.
- STOW-RS is file-backed and validates File Meta Information within its own
  bound. Through a `DicomWebStreamedBodyTransport`, as the built-in transport
  is, each instance is read straight from its file. `storeFiles` results keep
  the answer's `Warning` header and the `DicomWebError` that failed a batch.
- Retrieval checks response metadata against the Part 10 File Meta
  Information, asks again with the next transfer syntax of an ordered
  `DicomWebAcceptList` after a 406, keeps every bulk-data part, resolves
  bulk-data URIs against the metadata and accepts range responses.
- Response bodies are read in blocks, unconsumed bodies spill to a file and
  requests to the same host share connections. `retryPolicy`, off by default,
  retries transient failures within a bounded Retry-After.
- QIDO paging removes duplicate results and stops on a repeated page or at its
  paging limits. Study, series and instance metadata are decoded as their
  DICOM JSON arrives, and invalid elements are read tolerantly within the
  same limits.
- Rendered and thumbnail retrieves of studies, series, instances and frames
  take window, viewport and quality options. A multi-frame rendered request
  refused with 400, 406 or 415 is asked again one frame at a time.
- A `DicomWebAuthorizationProvider` supplies credentials for each request and
  renews them once after a 401. `serverTrust` adds trust anchors or a pinned
  leaf certificate hash, keeping host name and date checks, and
  `clientIdentity` answers a client-certificate request. The `DicomWebOIDC`
  product signs a public client in with OpenID Connect (authorization code
  with PKCE S256, ID-token verification, shared refresh), with no UI or token
  store of its own.

## DICOMweb server in DicomCore

The server pages study, series and instance searches through injected
providers, answers 405 to a method a resource does not serve and 204 to a
search without matches, matches any dictionary keyword or tag, reports ignored
parameters with Warning 299 and can build its URLs from a public base URL or
forwarded headers. It serves stored syntaxes it cannot send as Explicit VR
Little Endian and can start on a fixed port and bind address. After rc.3, the
rows of `DicomWebConformanceMatrix` for bulk data, multipart, authentication,
pagination and error semantics, the README summary and the conformance
statement describe this current behaviour.

## Executed validation

The release tree was exported from the canonical package and compared with the
public mirror. Sources, tests and the manifest were identical, apart from the
declared documentation adaptations. The export tool's `verify` operation matched
all recorded distribution files. Apple Swift 6.4, the macOS 27.0 SDK and an
arm64 host were used:

- The existing public-API consumer passed in Debug and Release against the
  exported tree: QIDO, bounded wire bytes, retrieve to a file sink, STOW files
  and batches. Its build outputs and linked frameworks again excluded Core,
  codecs, DIMSE, listener, ZIP, SwiftUI, Metal and Network framework
  dependencies.
- Fourteen client XCTest suites, the `DicomWebOIDC` and DICOM JSON stream
  decoder suites, the documentation reconciliation suite and the server's
  conformance matrix documentation case executed 140 cases: 139 passed, no
  failures, and one optional external Orthanc case skipped because its
  endpoint was not configured. That skipped case is not a pass.

## Known limits

- Interoperability was checked against a local Orthanc during the candidates.
  The interop run against dcm4chee and the probe with the Python
  dicomweb-client have not been run for this release.
- The full suite, the `release` gate and optional runtimes were not run for
  this release. Apple media, Metal, optional codec runtimes and external
  corpus, oracle and service cases keep their documented conditions, and no
  claim covers every supported platform or architecture.
- Some v1 APIs that the migration guide planned to remove in 2.0.0, such as
  `setDicomFilename(_:)`, `loadDICOMFileAsync(_:)`, the tuple
  `windowSettings` property and the async pixel wrappers, are still present in
  this release.
- The performance limits stated for 2.0.0-rc.1 still apply.

# 2.0.0-rc.3

This source-package release candidate adds DICOMweb client, server and
authentication work on top of 2.0.0-rc.2. It does not represent a stable
application release. Swift tools 6.2, Swift 6 language mode and iOS, visionOS
or macOS 26.0+ are unchanged. One product is added, `DicomWebOIDC`; the other
announced products are unchanged.

## DICOMweb client changes

- STOW-RS through a `DicomWebStreamedBodyTransport`, as the built-in transport
  is, reads each instance straight from its file, with no copy of the batch on
  disk. Any other transport still receives the body staged in a temporary
  file. A 4xx answer that carries a DICOM JSON or XML store response, such as a
  400 with a Failed SOP Sequence, is returned as a result with each instance's
  Failure Reason, like a 409; 401, 403, 404 and 429 still throw.
- `storeFiles` results keep the answer's `Warning` header and, in the new
  `error` property, the `DicomWebError` that failed the file's batch or stopped
  the store before it, with what the server said about it.
- A `DicomWebAuthorizationProvider` set as the client's `authorizationProvider`
  supplies credential headers for each request and renews them once after a
  401, which repeats the request once. The new `DicomWebOIDC` product signs a
  public client in with OpenID Connect (discovery, authorization code with PKCE
  S256, ID-token verification, shared refresh), without UI or a token store of
  its own.
- `DicomWebClientConfiguration.serverTrust` can add trust anchors or a leaf
  certificate hash, keeping the host name and date checks, and `clientIdentity`
  answers a server that requires a client certificate.
- Rendered and thumbnail retrieves of studies, series, instances and frames
  take window, viewport and quality options (`DicomWebRenderedOptions`). Their
  default `Accept` now asks for one image type, because some servers refuse a
  list. A multi-frame rendered request refused with 400, 406 or 415 is asked
  again one frame at a time.
- Study, series and instance metadata are decoded as their DICOM JSON arrives
  (`DicomJSONStreamDecoder`), and invalid elements are read tolerantly within
  the same limits.
- Multipart parts inherit the outer `type` parameter, and delimiter candidates
  are checked in one pass over the raw bytes.

## Behaviour changes

`swift package diagnose-api-breaking-changes 2.0.0-rc.2 --products
DicomWebClient` reports no breaking change. The default rendered and thumbnail
`Accept` headers and the store results of 4xx answers changed as described
above.

The DICOMweb server in `DicomCore` answers 405 to a method a resource does not
serve and 204 to any search without matches. It matches any dictionary keyword
or tag, reports the parameters it ignored with Warning 299, and can build its
URLs from a configured public base URL or forwarded headers.

Use the exact `2.0.0-rc.3` version and the consumer's own resolved lockfile.

## Executed validation

The release tree was exported from the canonical package and compared with the
public mirror. Sources, tests and the manifest were identical, apart from the
declared documentation adaptations. The export tool's `verify` operation matched
all recorded distribution files. Apple Swift 6.4, the macOS 27.0 SDK and an
arm64 host were used:

- The existing public-API consumer passed in Debug and Release against the
  exported tree: QIDO, bounded wire bytes, retrieve to a file sink, STOW files
  and batches. Its build outputs and linked frameworks again excluded Core,
  codecs, DIMSE, listener, ZIP, SwiftUI, Metal and Network framework
  dependencies.
- Twelve client XCTest suites, the ones changed since rc.2 plus media type,
  and the `DicomWebOIDC` and DICOM JSON stream decoder suites, executed 113
  cases. All 113 passed, with no failures and no skips.

The full suite, the `release` gate and optional runtimes were not run for this
candidate. The limits stated for 2.0.0-rc.1 still apply.

# 2.0.0-rc.2

This source-package release candidate adds DICOMweb client robustness work on
top of 2.0.0-rc.1. It does not represent a stable application release. Swift
tools 6.2, Swift 6 language mode and iOS, visionOS or macOS 26.0+ are
unchanged, and so are the announced products.

## DICOMweb client changes

- Response bodies are read in blocks rather than byte by byte. Bodies that are
  not consumed spill to a file. Requests to the same host share connections.
  Body blocks that arrived before a dropped connection are still delivered.
- `DicomWebClientConfiguration.retryPolicy` retries transient failures: GET on
  408, 429, 502, 503, 504 and connection failures, STOW-RS only on 429, 503 or
  when no answer arrived, honouring a bounded Retry-After. The default is
  `DicomWebRetryPolicy.none`: a request is sent once unless the application
  opts in. Errors keep the server's diagnostic text.
- `instanceAccept(transferSyntaxUIDs:fallbackStatuses:)` returns an ordered
  `DicomWebAcceptList`, and a retrieve asks again with the next syntax after a 406.
- QIDO paging removes duplicate results and stops on a page that repeats
  earlier results without adding a UID, or on its paging limits.
- Bulk-data retrieval keeps every part, resolves bulk-data URIs against the
  metadata and accepts range responses.
- A streamed request body is reopened when URLSession must send it again, and
  a failed STOW-RS batch keeps its URL error code.

## Behaviour changes

`swift package diagnose-api-breaking-changes 2.0.0-rc.1 --products
DicomWebClient` reports two changed initializers:
`DicomWebStoreFileResult.init(url:sopInstanceUID:state:reason:dicomStatus:httpStatus:)`
gained `transportErrorCode:` and `DicomWebRedirectDelegate.init(policy:credentialHeaderNames:followsRedirects:)`
gained `bodyFileURL:`. Both new parameters have defaults, so existing calls
still compile; only the binary signatures changed. Other additions also carry
defaults.

Header values now send RFC 9110 token parameters such as a transfer syntax UID
or `*` unquoted, as dcm4che and dicomweb-client do. `type` remains quoted.
The legacy study search, metadata and UPS calls report HTTP failures as
`DicomWebError`, like the other operations, instead of
`DicomWebClientError.httpStatus`. Applications that matched the old case should
read `DicomWebError.statusCode`.

The DICOMweb server in `DicomCore` serves stored syntaxes it cannot send as
Explicit VR Little Endian and can start on a fixed port and bind address. Byte
swapping during transcoding between byte orders was corrected.

Use the exact `2.0.0-rc.2` version and the consumer's own resolved lockfile.

## Executed validation

The release tree was exported from the canonical package and compared with the
public mirror. Sources, tests and the manifest were identical, apart from the
declared documentation adaptations. The export tool's `verify` operation matched
all recorded distribution files. Apple Swift 6.4, the macOS 27.0 SDK and an
arm64 host were used:

- The existing public-API consumer passed in Debug and Release against the
  mirror: QIDO, bounded wire bytes, retrieve to a file sink, STOW files and
  batches. Its build outputs and linked frameworks again excluded Core, codecs,
  DIMSE, listener, ZIP, SwiftUI, Metal and Network framework dependencies.
- Eleven client XCTest suites, the ones changed since rc.1 plus media type and
  streaming transport, executed 99 cases. All 99 passed, with no failures and
  no skips.

The full suite, the `release` gate and optional runtimes were not run for this
candidate. The limits stated for 2.0.0-rc.1 still apply.

# 2.0.0-rc.1

This is a source-package release candidate with the independent DICOMweb
client. It does not represent a stable application release.

## Requirements and breaking changes

The package compiles in Swift 6 language mode instead of the public 1.5.0
line's Swift 5 mode. Swift tools 6.2 and iOS, visionOS or macOS 26.0+ remain
the minimums already required by 1.5.0; this release does not raise them.
The language-mode change and reorganized module/API ownership support a new
major version. Review imports, concurrency diagnostics and public API usage
when moving to this line.

The independent `DicomWebClient` product owns QIDO-RS, WADO-RS retrieval into
sinks, file-backed STOW-RS/batches, multipart handling, authentication and
client transport/error types. Import `DicomWebClient` for these APIs and
`DicomData` for typed datasets, Part 10/UID utilities and DICOM JSON/XML.
`searchResponse` provides bounded wire bytes without dataset normalization.
`DicomCore` consumes/reexports the same implementation. Selecting only the
client product keeps Core, codecs, DIMSE, the HTTP listener, UI and ZIP out of
the compiled client graph; SwiftPM can still resolve dependencies used by other
products. Applications retain their own transport and destination policies.

Use the exact `2.0.0-rc.1` version and the consumer's own resolved lockfile.
A `from: "1.0.0"` requirement cannot select this 2.x candidate. Migration does
not require copying package sources or patching a resolved checkout.

## Networking changes

File-backed STOW validates File Meta Information within an independent bound
and preserves accepted instance bytes. Chunk reads/writes have bounded temporary
buffer lifetimes; cancellation and failures clean up owned staging files.
QIDO validates response MIME and keeps the documented JSON/204 behavior.
Strict DICOM retrieval checks response metadata against actual Part 10 File Meta
Information across chunks, rejects mismatches and preserves generic rendered/
bulk-data sinks. Credentials, destinations and HTTP policy remain application
responsibilities.

## Distribution and attribution

All announced package products, tests/resources, examples and pertinent recipes
remain present, with internally incorporated codec sources and original notices.
No binary framework or binary release asset is required. The public mirror
retains its prior Git history. DistributionContents.json records exact exported
hashes and declared documentation/material adaptations; DistributionProvenance.json
is derived from the existing component inventory. LICENSE, component notices
and source modification notices remain attached. An unknown original port
revision remains unknown.

## Executed validation

The independent export was tested using Apple Swift 6.4, the macOS 27.0 SDK
and an arm64 host, with its own scratch directories and caches:

- The existing public-API consumer passed in both Debug and Release: QIDO,
  bounded wire bytes, retrieve to a file sink, STOW files and batches. Its build
  outputs and linked frameworks excluded Core, codecs, DIMSE, listener, ZIP,
  SwiftUI, Metal and Network framework dependencies.
- Fourteen client XCTest suites executed 114 cases: 113 passed, no failures,
  and one optional external Orthanc case skipped because its endpoint was not
  configured. That skipped case is not a pass.
- The two Data fidelity/binary suites passed all 26 cases, including synthetic
  corpus export; this does not claim an independent external oracle run.
- Target boundaries, the exported manifest, source/material hashes and recipe
  identity passed. All 2,512 exported files matched the recorded content after
  execution. Documentation/material adaptations were declared; Swift production
  sources were not transformed by export.

Separate canonical integration evidence was reused for identical sources:
Core/HTTP/CLI builds and 122 unique cases approved in aggregate (117 initial
passes plus five focused retries), and 88 application-transport cases approved
in aggregate (73 initial passes, one corpus retry and 14 request-factory cases).
Those are distinct from new standalone export execution and are not presented
as fresh complete-suite runs. The combined canonical lint passed.

## Performance and remaining limits

One Debug comparative campaign used the existing synthetic file-backed STOW
workload with three 48 MiB instances and two samples per variant. Observed
process-footprint growth decreased from approximately 150–151 MiB to
7.63–9.19 MiB; wire bytes, UIDs, syntax, payload hashes and original files were
preserved. Mean elapsed time increased descriptively by 2.65%, with variation
greater than that delta. With two samples this is statistically inconclusive,
not a latency guarantee or speed claim.

The comparative Release test instrument could not compile a compatible test
module, so it produced zero samples. No Release memory/latency equivalence is
claimed. The independent production consumer's successful Release build/run is
separate functional evidence. No new performance instrument or repeated campaign
was added for export.

The application's shared full gate, UI smoke and main integration remain pending;
this package candidate does not establish stable app acceptance. Apple media,
Metal, optional codec runtimes and external corpus/oracle/service cases retain
their documented conditions. This release does not claim execution of the whole
optional-runtime matrix or validation on every supported platform/architecture.
