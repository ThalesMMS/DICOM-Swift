# Changelog

All notable changes to the DICOM-Swift project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [5.0.0] - 2026-12-25

Major release of the reviewed canonical sources since 4.2.0. Swift tools 6.2, Swift 6 language mode, the platform
minimums (iOS and visionOS 26.0, macOS 15.0) and the announced products are unchanged. `RELEASE_NOTES.md` lists the
source changes a caller may need.

### Changed

- `DicomPrintManagementError.limitExceeded` carries a `DicomPrintLimitViolation`, which says what the print job asks for and what the limit admits, instead of the name of a property; `DicomPrintLimits.validate` refuses a job without films with `emptyImageList` (#4831)
- `DicomSourceMetadata.readPart10`, and with it `DicomIngestMetadata.read`, reads 128 MiB of metadata by default instead of 32 MiB, and counts elements and sequence items as `DicomDataSetParser` does: a sparse whole-slide level of more than about 140,000 tiles is read (#4752)
- `DicomWebMultipartCompatibility.missingOpeningBoundaryFraming` accepts data sets of as many elements and sequence items as `DicomDataSetParseLimits.default`, instead of 1,000,000 element and item headers (#4751)
- `DicomReformattedImage.photometricInterpretation` says which polarity the image was written with (#4745)
- `DicomSourceFrameSession` and the bounded codec workers follow the priority of the requests that wait for them: one that joins a decode under way, or whose task is raised meanwhile, raises the decode, on macOS 26 and the systems of the same year (#3885)
- `DicomReformattedImageBuilder.image` refuses with `invalidGeometry` rows and columns that are not unit vectors at right angles, which Image Orientation (0020,0037) does not allow (#4359)
- `DicomReformattedImageBuilder.image` writes a series description that the source's Specific Character Set does not hold: a source without one gets the set its text needs, and any other object goes in ISO_IR 192, instead of the write being refused. `template(fromPart10:)` takes a `fallbackCharacterSet` (#3934)
- `DicomJPIPRequest.includesRemainingLayers` asks a JPIP server for every layer after the ones requested, when the codestream has more than them, and `DicomJPIPReconstructionInfo.codestreamLayers` says how many it has (#4313)
- `DicomJPIPSession` knows the channel of a response from its header, also when the request is cancelled or refused right after, so that `end()` can close it; `DicomJPIPRequestScheduler.waitForCancelledWork()` tells when a cancelled request has ended (#4252)
- `DicomVideoRemuxer` and `DicomVideoFrameDecoder` give the decoder every distinct VPS, SPS and PPS of an H.264 or HEVC stream instead of the first of each, and refuse one that changes the content of an identifier midway with the new `DicomVideoRemuxError.parameterSetRedefined` (#4343)
- `DicomDataSetParseLimits.default` admits 4,000,000 elements and 2,000,000 sequence items instead of 1,000,000 and 500,000, which a sparse whole-slide level of about 100,000 tiles passes (#4686)
- `DICOMClinicalMapper.worklistItem` writes the DICOM Coding Scheme Designator of a procedure whose code system is a FHIR URI, such as SCT for `http://snomed.info/sct`; an SRT code keeps SRT, in `structuredReport` too (#4705)
- `DicomRestoreRehearsal` accepts an inventory whose Series Instance UID is another UID with the suffix `#localizers` or `#projections`, the catalog ID of the images gathered in a study that was merged later (#4704)
- `DicomRestoreRehearsal` reads each object once at the destination; only one whose bytes are not the ones of the inventory is read again, to say whether it is another object (#4703)
- `FHIRClinicalMapper` writes the URI of the code system for the designators SCT, LN, UCUM and DCM that a worklist item or an HL7 v2 message gives; an SRT code keeps SRT, also when `DICOMClinicalMapper.result` reads it; `HL7v2ClinicalMapper` writes the designator of those URIs (#4779)
- `DicomRestoreRehearsal.rehearse` throws `.unreachable`, `.io` or `.capacity` when an object cannot be read at the destination or written to the folder, instead of reporting the object as failed (#4776)
- `DicomBackupVerifier.verify` throws `.io` when an object cannot be read or the scratch folder has no space for it, instead of reporting the object as changed (#4700)
- `DicomRoutingDestination` takes `phiAuthorized:`, true by default: `DicomRoutingEvaluator` refuses a rule that requires PHI authorization when its destination is not authorized, even if the subject is (#3978)
- `DicomRoutingSubject.subject(from:)` calls an object derived by its Image Type alone; Lossy Image Compression 01 made an ORIGINAL image match the rules for derived data (#4579)
- `DicomDIMSEServer.resourceResolver` may throw: a Storage Commitment request whose instances cannot be looked up is answered with 0x0110, and a report waits for its next attempt, instead of reporting them as not stored (#4574)
- `DicomDIMSEServer` accepts the request a peer sends right after the final response to the one before, with the same Message ID too, instead of ending the association while the task that wrote the response had still to end (#3735)
- A data set sent to a peer whose Maximum Length is 0 or above 256 KiB goes in P-DATA-TF PDUs of at most 256 KiB, instead of in a single one of the size of the object (#4165)
- The AE Titles of an A-ASSOCIATE-RQ and -AC are read without NUL padding as well as without spaces, so a listener admits a peer that fills the 16 bytes with NUL (#4167)
- A C-ECHO, C-FIND or C-STORE whose idle pooled association the peer had already ended runs once more on a new one, without using an attempt of the retry policy or counting as a failure in the circuit breaker (#4166)
- Cancelling an operation of a `DicomDIMSEAssociationPool` ends the wait for its connection and for the answer to its association, instead of leaving both to their timeouts (#4172)
- `DicomSegmentationBuilder` writes Referenced Segment Number in a source reference to a segmentation that names segments and no frames (#4415)
- `DicomSegmentationBuilder` leaves the segmentation that the frames derive from out of the images it lists for the source series, and the parser no longer reports that segmentation as absent from the referenced series (#4414)
- `DicomRTROIContour.unreadableContourCount` counts the contours that `DCMDecoder.rtStructureSet` leaves out because their points cannot be read or are not as many as Number of Contour Points (#4130)
- `DicomRTStructureSet` has the Approval Status, the review date and time and the reviewer name of the optional Approval Module, read by `DCMDecoder.rtStructureSet` and written by `DicomRTStructureSetBuilder` (#4474)
- `DicomValidationReport.PathComponent` is `Hashable`, so that the errors of two reports can be compared (#4190)
- `DicomSourceFrameSession` reserves twice the decoded size of a native frame, which no codec works on, instead of eight times, so frames above 89 MB fit the default budget when `maximumFrameBytes` admits them (#4176)
- With the `spool` policy `DicomAuditRecorder.record(_:)` returns once the local sinks and the durable queue have the event, and never waits for a sink whose `isRemote` is true; `startDraining()` sends the queue in one background task with a growing wait, `drainSpool()` rewrites the file once for each batch instead of once for each event, and a retry no longer repeats an event in the local sinks. `deliverImmediately(_:)` checks a destination whatever the policy (#3977)
- `DicomStudyPackageReader` refuses an archive whose first entry is not `manifest.json` before it reads the others, takes `isCancelled:` while it reads the entries, and finds colliding paths at a cost that no longer grows with the square of their number (#4015)
- `DicomModalityWorklistQuery.identifier` asks for Study Instance UID, Patient’s Birth Date and Patient’s Sex, and `DicomMPPSCreateRequest.dataSet` carries the modality, the patient and the Study Instance UID of the worklist item and, empty, the other attributes of type 2 of an N-CREATE (PS3.4 Table F.7.2-1) (#3973)
- `DicomFileSetExporter` and `DicomFileSet` give the PATIENT record of a study without any Patient ID its Study Instance UID as Patient ID, instead of refusing it or writing an empty value. The files are not changed (#3870)
- `DicomFileSet.build` and `add` write one PATIENT record per study, with the values of its images, as `DicomFileSetExporter` does, and `build` refuses a study whose images contradict one another; a structure set without Patient ID or a report with another form of the name split the study (#4563)
- `DicomFileSet` lists every standard image Storage SOP Class as an IMAGE record, ultrasound, DX, mammography, XA, RF, NM and PET among them, and gives a record a number free in its series when the object has no Instance Number. `DicomFileSet.leafRecord` returns a record without one instead of refusing it (#3872)
- `DicomWholeSlideMicroscopyBuilder` reads the frames it copies one at a time, only those of the region in `tileAlignedRegion`, and takes `maximumWorkingBytes:`, above which it throws `BuildError.workingMemoryLimit` before reading any. `DCMDecoder.dataSetWithoutPixelData` is the data set without the copy of Pixel Data; the closure of `rewrappedContainer` receives that one (#4157)
- `DicomDataSetParser.dataSet(from:startingAt:)`, `dataSetLocatingPixelData`, `DicomSourceMetadata.readPart10(from:)`, `DicomIngestMetadata.read(at:)` and `DicomDIMSEServiceSCU` take a `fallbackCharacterSet` for text without a declared Specific Character Set or not valid in it: it is tried after UTF-8 and before Latin-1, and nil changes nothing (#4206)
- `DicomGrayscalePresentationState.diagnostics` has `overlay-plane-not-rendered` for the overlay planes of a presentation state that name an activation layer and are not its bitmap shutter (#4125)
- `DCMDecoder.grayscalePresentationState` reads VOI LUT Function (0028,1056) of each Softcopy VOI LUT item, Blending items included, into `displayTransformProfile.voiLUTFunction`, and `DicomGrayscalePresentationStateBuilder` writes LINEAR_EXACT and SIGMOID with the windows of the item (#4124)
- The reference pixel and its physical value in `DicomUltrasoundRegion` are optional: an attribute the file does not have is nil instead of 0, which placed the baseline of a Doppler spectrum on its first row (#4431)
- `DicomDIMSEOperationHandle.setActivityHandler(_:)` is told of every PDU an operation reads, and a Storage SCP reports `.metrics` once a second while an object arrives, so a caller can tell a large object on a slow network from a silent peer (#4164)
- `DicomDIMSEAssociationPool` releases the idle associations of a host and port before it opens a new one there, whatever operation left them, so a peer that serves one association at a time accepts a C-GET right after a C-FIND or a C-ECHO; the wait for each release is at most 5 seconds. `DicomTCPAssociationTransport.isOpenFailure(_:)` tells a connection that did not open from a request that failed (#4515)
- `URLError.isDicomWebBodyUnsent` and `DicomWebStoreFileResult.wasNeverSent` tell a STOW-RS request whose connection failed before any byte of its body left, such as a connection timeout, from one that may have been stored (#4576)
- `DicomDIMSEServer` and `DicomStorageSCPService` compare the Calling AE Title with the allowed ones without regard to letter case, so a list in capitals admits a peer that calls itself `CT_Sala1` (#4085)
- `DicomBackupVerifier` and `DicomLocalDiskProvider.list(prefix:)` skip, without reading them, the files an operating system adds to a folder: `.DS_Store`, `._*`, `.localized`, `Thumbs.db`, `desktop.ini`, `.Spotlight-V100`, `.fseventsd`, `.Trashes` and `@eaDir`. Any other unexpected file still fails a verification (#4018)
- `DicomObjectStore.checkAccess()` answers `DicomObjectStoreProvider.reachability()`; `DicomDirectoryObjectStore` only confirms that its root can be listed, instead of listing every object with its checksum. A store without it is still listed (#4016)
- `DicomInheritedIdentification` gives patient and study identification of another object in a form a new one can hold: an identifier whole or empty, a description shortened to a whole character, and an older date or time (`1998.01.02`) converted. `DicomMediaAttachmentType2Attributes(from:manufacturer:)` and the `preservingClinicalContext` of encapsulated documents and Secondary Captures use it, so a long Accession Number or Study ID no longer has the new object refused (#4188)
- A code in Long Code Value (0008,0119) or URN Code Value (0008,0120) is read as a `DicomCodedConcept` instead of as absent, with the scheme `DicomCodedConcept.urnCodingSchemeDesignator` for a URN that states none, and the builders write it to the attribute of its form (#4127)
- The builders of presentation states, encapsulated documents, Secondary Captures, videos and waveforms date a new object in local time when the options give no date, as `DicomSegmentationBuilder` does, instead of in UTC without a Timezone Offset From UTC (#4152)
- `DicomVideoRemuxer` reads the pictures of a stream in ranges instead of copying it whole three times, and `DCMDecoder.video(payloadMode: .streamOnly)` leaves a stream of one fragment in the mapping of its file, so a video of hundreds of megabytes can be prepared on a device (#4184)
- `DCMDecoder.enhancedMultiframeFunctionalGroups` reads the functional groups once for each loaded file instead of at every access, so decoding or converting an Enhanced object frame by frame no longer grows with the square of its frame count (#3736)
- `DCMDecoder.encapsulatedPixelDataDescriptor`, `makeEncapsulatedPixelFrameReader()` and `getEncapsulatedFrame(_:)` parse the fragments of the Pixel Data once for each loaded file instead of at every access, so loading the volume of a compressed multiframe object no longer grows with the square of its frame count (#3737)
- `DicomEnhancedMultiframeConverter` writes the acquisition functional groups of each frame (MR timing, echo, diffusion and the other single-item ones, CT exposure and acquisition details, laterality, acquisition time, Real World Value Mapping, VOI LUT) as attributes of the classic instance, with the classic Echo Time, Exposure and similar beside the Enhanced ones. `ConversionSummary` and `Result` name in `unmappedFunctionalGroupTags` the groups the instances do not hold (#3871)
- `DCMDecoder.loadRTDose()` reads an RT Dose grid with compressed Pixel Data, 16 bits through the frame decoders and 32 bits from RLE Lossless, with the stored values of the object, and throws the reason when a frame cannot be decoded; `rtDose` stays nil for one. A grid that went through lossy compression carries the `lossyPixelData` diagnostic. `DicomTranscoder` refuses a lossy intent for an RT Dose, whose samples are doses (#3809)
- `DicomInstanceValidator.validate` and `DicomEncodedDataSetValidator.validate` take `inheritedUIDs:`, the UIDs of the objects a new one was made from: a leading zero in one of them is a warning, recorded once for each tag, instead of an error. Any other UID, and every UID of a file validated without them, stays strict (#4191)
- `DicomMediaAttachmentType2Attributes(from:manufacturer:)` and `DicomEncapsulatedDocumentBuildOptions.preservingClinicalContext` leave Patient's Sex empty when the source holds a value other than M, F and O, which had the new object refused by its validation; `PatientSex.writableValue(from:)` gives the value (#4169)
- A `DicomRetrievableInstance` with no transfer syntax is an instance that cannot be read: `DicomDIMSEServer` counts it as a failed sub-operation and lists its UID, and a C-MOVE does not propose its SOP class (#4229)
- `DicomDIMSEServer.deliverPendingCommitmentReport` throws when the server has no commitment provider or no pending report for the transaction, instead of returning as if it had been delivered (#3952)
- `DicomDIMSEServer` accepts a Storage Commitment request that names an instance the host does not have and reports it with Failure Reason `0112`, instead of refusing the whole request; an instance the requester may not read still refuses it. `DicomStorageCommitmentProviding.awaitsImport(transactionUID:)` holds the report while the host imports what it just received, and the association of a requester with no destination does not time out meanwhile (#3972)
- `DicomMoveDestination.userIdentity` is sent in the associations of a C-MOVE, a Storage Commitment report and a UPS event to the destination (#3802)
- The idle timeout of an association served by `DicomDIMSEServer` no longer runs while a request of the peer is being answered, so a C-MOVE or C-FIND longer than the timeout ends with its final response; it restarts whole when the last operation ends, and still bounds a PDU that began to arrive and a C-STORE sub-operation the peer does not answer (#4249)
- `DicomFileStoragePreflight` measures the volume again instead of answering from the first reading, so a Storage SCP that refused an object for lack of space accepts again once space is freed, and one that started with space keeps its reserve; between measurements it counts the bytes every association was admitted (#4250)
- `DicomDeliveryEngine` fills free slots while a long send is in progress, so a slow destination no longer holds the others, and renews the leases of its sends. `admit(now:)` and `finish(_:)` split `runOnce(now:)`, engines over one outbox can share a `DicomDeliveriesInProgress`, and `DicomDeliveryOutboxStoring` requires `renewLease(deliveryID:leaseOwner:until:)` (#4251)
- `DicomAssociationReject.isBusy` and `reasonDescription` read the result, source and reason of an A-ASSOCIATE-RJ together (PS3.8 Table 9-21). A busy peer is a transient delivery failure, and `DicomDIMSEServer` answers its own connection limit with the presentation source instead of ACSE (#4168)
- `DicomNetworkError.associationNotOpened` carries `peerAborted`, true when the peer answered the association request with an A-ABORT and so can be reached (#3953)
- A C-STORE of `DicomDIMSEServiceSCU` that opened no association throws `DicomNetworkError.associationNotOpened` instead of the timeout or the raw `NWError` behind it, and `DicomDIMSEStoreDestination` makes it transient: a refused connection was permanent. `DicomDeliveryRetryPolicy.nextAttempt` takes the `previousClass`, so the attempts of an outage do not end a delivery at its first uncertain outcome (#3947)
- A webhook whose host name does not resolve is a `transient` outcome of `DicomWebhookDeliveryClient`, also after a redirect, instead of a thrown error that `DicomWebhookDestination` made permanent. `DicomWebhookKeyProviding.signingKey(id:)` lets a provider tell a key it cannot read now (`DicomWebhookSignatureError.keyUnavailable`, retried) from one that does not exist (#3975)
- `DicomStoredInstance` carries the Calling and Called AE Titles of the association an acceptor received the object on, also in `DicomStorageSCPProgress.instanceStored` (#3951)
- `DicomFilmCompositor` averages the image pixels under each film pixel when an image is reduced, in previews and in the Print SCP's films, instead of keeping one of them (#4279)
- `DicomCoreTextPrintRasterizer.rows(of:width:height:)` breaks a text into rows and `fitsOneRow` tells whether one is enough; `DicomFilmCompositionError` has descriptions (#4278)
- `DicomImagePreprocessor` renders PALETTE COLOR and supplemental palettes in their colors instead of the grays of their stored values (#4257)
- `DCMDecoder.displayTransformProfile(forFrame:)` gives the rescale and the VOI of an Enhanced frame; `DicomImagePreprocessor` and the image exporter use it, and the automatic window reads only the frame it is for (#4255)
- `DicomDisplayTransformProfile` applies VOI LUT Function (0028,1056) of the image, LINEAR_EXACT and SIGMOID included, to its windows and to the ones set by hand (#4258)
- `DicomImagePreprocessor` derives the automatic window of an image without one from the printed frame, in the units of the display profile in use (#3707)
- `DicomDisplayTransformProfile` inverts a MONOCHROME1 image with Presentation LUT Shape INVERSE once instead of not at all; `presentationStateApplied` marks a profile where only the presentation state's shape inverts (#4254)
- `DicomPrintAnnotation` declares ISO_IR 100 or ISO_IR 192 for text outside ASCII and refuses a backslash or a control character; the Print SCP takes Specific Character Set in a Basic Annotation Box (#3803)
- An operation cancelled while its connection opens ends at once, without an association pool: `DicomTCPAssociationTransport.close()` wakes `open()`, which throws `operationCancelled`, and the operation handle reaches the transport before it opens (#4312)
- `DicomPrinterConfiguration` reads every value of SOP Classes Supported and Printer Pixel Spacing, not only the first; `supportedSOPClassUIDs`, `printerPixelSpacing(filmBox:metaSOPClassUID:)` and `imageBoxSize(filmBox:metaSOPClassUID:)` give them. Requested Image Size is written as a DS of at most 16 bytes (#4310)
- `DicomReformattedImageBuilder` writes the reformat of a MONOCHROME1 source as MONOCHROME1: its samples are the source's values, which MONOCHROME2 showed as a negative. `DicomReformattedImageRequest.keepsSourcePolarity` set to false keeps MONOCHROME2 (#4096)
- `DicomSeriesLoader` reads a compressed slice whose codestream is more precise than Bits Stored with the precision of the codestream, as the frame reader does, instead of cutting its samples to Bits Stored (#4440)
- `DicomSeriesLoader` takes the mean interval of an even stack as its slice spacing instead of the median, which was up to 1.5% off when the positions were written with two decimals (#4275)
- `DicomSeriesLoaderError.EnhancedMultiframeContext.geometryFault` tells an Enhanced object refused for the geometry of its frames, and why, from one refused for its pixels (#4317)
- `DicomSeriesLoader` builds the volume of an Enhanced object whose frame positions were written with one decimal, at the mean interval, as it builds the same stack in single-frame files, instead of refusing it as unevenly spaced; the frames of an oblique stack or a tilted gantry may leave their line by the same rounding (#4276)
- `DicomSeriesLoader` builds the volume of an Enhanced CT or MR object whose frame origins shift evenly within the plane, as a tilted gantry leaves them, instead of refusing it: the third column of `DicomSeriesVolume.orientation` is the direction from one slice to the next and `spacing.z` the distance along it (#3710)
- `DicomIngestCoordinator.ingestConflict(part10Data:)` keeps an object in `.conflicts` when the host's catalog, not a receipt, names the other object of its UID, and a registrar with `retainsConflicts` keeps its conflicts out of `DicomConflictRetention` (#3800)
- `DicomSourceFrameSession` makes a request wait for room that only cancelled decodes still hold, the same frame's included, instead of refusing it with `concurrentReadLimit`; the wait ends with the request's cancellation or the session's close, and limits filled by active requests still refuse at once (#4248)
- `DicomStorageSCPConfiguration.maximumBytesPerObject` bounds one C-STORE data set apart from `maximumBytesPerAssociation`, so an acceptor can receive a study of any size over one association. `DicomDIMSEServer` bounds the data set of its other requests, which it holds in memory, by `maximumStagedBytes` (#4163)
- `DicomLifecyclePublisher` accepts a `subjectsProvider`: rules are evaluated for each group of objects that share their routing attributes, and a destination receives one obligation with the objects of the groups routed to it. `DicomLifecyclePublication.plans` carries every plan (#3948)
- `DicomDeliveryEngine` derives a dead-letter item with only the definitively refused objects of a partial receipt, next to the retry of its transient ones; `DicomDeliverySettlement.complete` takes `derived:` items instead of one `retry:` (#3970)
- `DicomRepresentationGenerator` converts an object without Pixel Data, such as Raw Data or MR Spectroscopy, between the native transfer syntaxes instead of refusing it (#4205)
- JPEG 2000 Part 1 decoder: main-header COC and QCC segments are applied per component (decomposition levels, code-block size and style, wavelet, precinct sizes; no quantization, scalar derived and scalar expounded step sizes), and irreversible step sizes follow the coded depth of the component itself (T.800 Equation E-3). Scalar derived quantization in a QCD is read. COC/QCC may precede COD/QCD. Before, a 9-7 codestream whose components differ in depth decoded to wrong samples with no error (#3444)
- A tile-part COC or QCC is accepted when it restates what the main header gives its component; one that changes it, and a tile-part COD or QCD over a main-header COC or QCC, are refused typed. A partial-resolution decode of components with different numbers of decomposition levels is refused typed. Truncated quantization segments, COC/QCC for a component outside the SIZ and reserved quantization styles are refused (#3444)
- A 12-bit grayscale DCT codestream under Bits Stored 9, 10 or 11 is decoded by the own JPEG backend in the IJG integer arithmetic instead of falling to the floating-point `JPEGExtendedDecoder`; the frame keeps the declared Bits Stored and equals libjpeg (GDCM, DCMTK) sample for sample (gdcmData `D_CLUNIE_RG2/RG3/XA1_JPLY`, #3442)
- When a C-GET needs more than 128 presentation contexts, the single encapsulated contexts of the classes in `DicomStorageSOPClassUIDs.commonClinicalStorage` are kept before those of the other image classes (#3443)
- `DicomTransferSyntaxRegistry` reports `.58` as `decoded` instead of `unsupported`. An SOF11 codestream under `.57`/`.70`, or SOF3 under `.58`, is refused (#3394)
- The hierarchical JPEG syntaxes `.59`–`.66` stay registered and refused with their own diagnostic, now by a recorded cost/risk decision (`DISTRIBUTION.md`) (#3394)
- `DicomJ2KPart2Profile.unsupportedReason` no longer refuses wavelet-based collections; the validator stops reporting them as a limitation (#3396)
- The MCC reader takes the Omcc field of wavelet-based collections and refuses the reserved transformation type 2; the inspector reads their reversibility from the kernel rather than from bit 16 of Tmcc (#3396)
- `DicomInstanceValidator` validates the SOP Classes outside `DicomQualifiedProfileCatalog` by the Type 1 and Type 2 attributes of the mandatory modules of the generated tables, instead of only reporting `moduleRuleUnavailable`. The attribute layer of those instances can now be `failed`. Conditions, C/U modules and Types 1C/2C are not evaluated. `Diagnostic.detail` names the generated table (#3392)
- `DicomSRTemplateValidator` checks the value of every row that names a CID against the generated tables: a code outside the group is reported as the informational `contextGroupValueNotListed`, and `contextGroupNotChecked` remains only for groups PS3.16 defines by a rule. Errors and `isValid` are unchanged (#3407)
- `dicomtool convert` exits 65 when a sequence of the source cannot be read whole, instead of writing it empty (#3438)
- A private element written as explicit UN takes the VR its creator's definition gives it in `DicomPrivateDictionary` (#3438)
- Pixel Data inside a Sequence Item of an Explicit VR Big Endian object is byte-swapped by its item's Bits Allocated in the little endian binary values (#3438)
- `DicomDigitalSignatureVerification.Status.unverifiable` carries a `DicomDigitalSignatureUnverifiableReason` instead of a `String` (#3438)
- The JPEG XL backend decodes a reconstructed progressive (SOF2) frame of `.111` under JPEG Full Progression (#3438)
- `image dicomize --kind photograph` decodes a color JPEG without chrominance subsampling to RGB instead of writing a YBR_FULL VL Photographic Image (#3438)
- `DicomIngestMetadata.attributes` carries Study ID (0020,0010) (#3438)
- README: JPEG Baseline and Extended 8-bit are decoded by the own DicomJPEG backend; ImageIO is the fallback (#3438)
- `DicomPart10Rewriter` and `DicomAnonymizer` write the writer's Implementation Class UID and Implementation Version Name (`DicomDataSetWriter.fileMetaImplementation`) in the File Meta Information of their output instead of copying the source file's (PS3.10 7.1) (#3437).
- `DicomWebClient.searchWorkitems(_:accept:)` takes the `Accept` media type, as `retrieveWorkitem` does (#3437).
- The synthetic certificates of `DicomTLSTestMaterial.swift` were regenerated and `Scripts/make_tls_test_material.sh` reproduces them offline: twenty-year CAs and an 825-day server certificate (expires 2029-03-11) (#3437).
- `dicomtool convert`, `inspect` and `uid list` read a Part 10 object without Pixel Data whatever its SOP Class (CT/CR without pixels, Color Palette, DICOMDIR, data sets without SOP Class), through the new `DCMDecoder(data:requiresImage:)`; the image loads are unchanged (#3436).
- The data set a decoder rebuilds keeps the items of a sequence the file encodes with VR UN or, in Implicit VR, under a tag outside the dictionary (PS3.5 6.2.2), the Pixel Data of a Sequence Item such as an Icon Image Sequence, and a zero-length element that ends the file; the Private Creator of an Implicit VR file is LO (#3436).
- `DicomPart10PixelDataPreserver` gives 8-bit samples of an Explicit VR Big Endian OW Pixel Data in sample order and keeps a Pixel Data value that is longer than its frames (#3436).
- Fixed: `DicomJPEGFrameValidator` verifies SOF1 frames through the own DCT backend; a valid colour frame under JPEG Extended (.51) is no longer reported as `invalidCodestream`, and the .51 rules accept three samples with RGB or YBR_FULL_422 (#3434).
- The retired progressive JPEG syntaxes Spectral Selection (.53) and Full Progression (.55) are sources of JPEG XL JPEG Recompression (.111), byte-exact per frame; arithmetic-coded sources stay refused (#3434).
- UPS-RS: a workitem decoded from Native DICOM Model XML with text outside ASCII and no Specific Character Set (0008,0005) is declared `ISO_IR 192`, by `DicomWebServer` on Create, Update and action payloads and by `DicomWebClient` on responses, as DICOM JSON already was (#3432).
- `DicomDataSetWriter.fileMetaImplementation` sets the Implementation Class UID and Version Name written in the File Meta Information when `DicomPart10WriterOptions` names none; the default stays the toolkit's identity. `DicomAnonymizer` and `DicomPart10Rewriter` fall back to it when the source file has none. `DicomDataSetWriter.defaultImplementationVersionName` is public (#3432).
- Added the pydicom DICOM JSON differential `Scripts/conformance/run_pydicom_json_differential.sh` with its exception list (#3400).
- `DicomJPEGFrameValidator` and `DicomInstanceValidator` validate the retired JPEG syntaxes .52–.56 (expected SOF, Spectral Selection without successive approximation, entropy verification of SOF9/SOF10) (#3429).
- DICOMweb media type tables map .52–.56 to `image/jpeg`; frames stored in them are served as stored (#3429).
- Ultrasound module validation imposes no colour Photometric Interpretation on the retired JPEG processes (#3429).
- Registry diagnostics for JPEG Baseline, Extended and Lossless describe the own DicomJPEG backend and the current lossless shapes (#3429).
- Fixed: progressive JPEG DC scans that code a single component (non-interleaved first pass and refinement) are decoded; they failed with "missing Huffman table" (#3429).
- Fixed: the Cornell reading of SSSS 16 is retried on JPEG Lossless frames coded in one scan per component (#3429).
- `DicomWebCapabilities` reads `emptyValueMatching` and `multipleValueMatching` from the Retrieve Capabilities document (#3425).
- UPS-RS: a workitem whose DICOM JSON has text outside ASCII and no Specific Character Set (0008,0005) is declared `ISO_IR 192`, by `DicomWebServer` on Create, Update and action payloads and by `DicomWebClient` on Retrieve and Search responses. Before, such a workitem could not be persisted or written by the caller (#3425).
- QIDO-RS server: decision recorded in the conformance statement — the Warning 299 carries the count of further results only when the scan reached the end of the provider's results; no further provider page is read to count (#3425).
- Numeric values of FL/OF, FD/OD and UL/OL are decoded straight into the array the data set keeps, so reading a large OF or OL value costs twice its size instead of four and three times, and an OD value once instead of twice; the decoded values are unchanged, and the decision not to add a file-referenced value type is recorded on `DicomDataValue` (#3422).
- `DicomDataSetParser.read` and `readPartial` accept `skippingFloatingPointPixelData`, leaving the root Float and Double Float Pixel Data elements in the data set with no value, as `dataSet(from:startingAt:)` already did (#3422).
- Overlay planes without Overlay Origin are placed at 1\1 and Overlay Data shorter than the plane is completed
  with unset bits when the plane fits the image; `DicomOverlayPlane.repairs` records each repair (#3404).
- DICOMweb server: QIDO-RS study, series and instance searches apply `emptyvaluematching` and
  `multiplevaluematching` through `DicomQueryMatcher` (a key whose value is `""` matches an empty or absent
  attribute; a comma-separated or repeated AE, AS, AT, CS, LO, PN, SH or UC key matches the attribute that holds
  every listed value), Warning 299 gives the count of further results when the scan reached the end of the
  provider's results, Retrieve Capabilities reports both parameters, the UPS-RS worklist search answers them with
  the "not supported" Warning 299 instead of 400, and `dicomtool web qido` gains `--empty-value-matching` and
  `--multiple-value-matching` (#3419).
- DICOM JSON: decoding with `declaresUnicodeCharacterSet` reports the added declaration as the
  `unicodeCharacterSetDeclared` diagnostic; `dicomtool convert --to dicom` and the workitem file of
  `dicomtool net ups create` / `dicomtool web ups` use the option, so JSON with non-ASCII text and no Specific
  Character Set is written declaring `ISO_IR 192`; the option is documented as DICOM JSON only (#3421).
- DA and TM values in the retired ACR-NEMA forms (`1990.01.31`, `12:30:00`) are read by `DicomDate` and `DicomTime`,
  whose `rawValue` is always the current form. `DicomDateTime` reads DT at any precision; it gains `year` and
  `month`, and `date` is optional (nil below day precision). Written values are still validated strictly (#3391).
- An ISO 2022 value that reaches a delimiter or its end without returning to the initial repertoire is decoded with
  the repertoire reset there, instead of falling back to a whole-string encoding that produced wrong text. Strict
  reads still refuse it; recovery keeps the text and reports `textNotReturnedToInitialRepertoire` (#3389).
- The DIMSE server serves a C-MOVE whose objects need more than 128 presentation contexts over one sub-association
  after another, each with the SOP Classes that fit; before, the move failed with `missingPresentationContext`
  (#3386).
- The DIMSE server never answers fuzzy semantic matching of person names or timezone query adjustment as supported
  in SOP Class Extended Negotiation, even when its configuration lists them: neither is implemented (#3386).
- An A-ASSOCIATE-RQ received with even presentation context identifiers is decoded and answered with the
  identifiers it proposed; before, decoding threw and the listener closed the connection. Zero and duplicate
  identifiers are still refused, and a request this library encodes still needs odd identifiers (#3379).
- The SCU keeps the peer's Error Comment (0000,0902) of a failed final response:
  `DicomNetworkError.dimseStatusFailure` gains a second associated value, `comment` (a pattern that binds the status
  needs `(let status, _)`), and `DicomDIMSEOperationResult.errorComment` carries it for C-MOVE and C-GET
  (`DicomRetrieveFailure`). Both error descriptions end with the comment when there is one (#3377).
- `DicomSeriesLoader` treats a stack whose gaps differ only by the rounding of positions written with one decimal
  (every slice within 0.1 mm, and a quarter of the spacing, of an even grid) as regular: it builds at the mean
  interval with source `imagePositionPatient` and no irregular-spacing warning. A missing slice or a second stack
  still builds at the median with the warning (#3380).
- De-identification with the Clean Descriptors option replaces, inside descriptor text, the identifiers the data set
  carries about its own patient (names and their components, patient IDs, accession number, birth date in its
  written forms) as whole words. A descriptor of unknown VR is still kept and reported, and then the option is not
  recorded in (0012,0063) and (0012,0064). Before, descriptors were kept untouched while the option was recorded
  (#3408).

### Added

- `DicomPrintFilmResult.cause` keeps the error that ended the job of a film of `sendPrintBatch`, whatever its kind, so a lost connection can be told from a failure of the printer (#4767)
- `DicomPrintFilmResult.failure` keeps the `DicomPrintManagementError` of a film of `sendPrintBatch`, which had only its description (#4585)
- `DCMDecoder.forEachParametricMapFrame(_:)` and `decodeParametricMapFrame(at:)` read the frames of a Parametric Map one at a time, with the values and the refusals of `decodeParametricMap()`, in the memory of one frame (#4316)
- `DicomIngestMetadata.read(at:fallbackCharacterSet:readingTextIn:)` reads the text of a file whose Specific Character Set is absent or wrong in the set the caller gives (#4690)
- `DicomBackupEvidence.recordCopied(at:verifiedBy:)` records the copy of a backup from a verification that found it complete, for a host that has the date of the copy and lost its report (#3806)
- `DicomPart10Rewriter.rewrite(decoder:replacing:removing:uidValueReplacements:textValueReplacements:)` replaces whole Unlimited Text values, inside sequences too, so that a text which names objects by UID can change with them (#4652)
- `DCMDecoder.overlayPlanes(forFrame:in:)` and `ultrasoundRegions(forFrame:in:)` read a frame from a `dataSet` the caller already has, so asking for every frame of a long object does not parse its elements again each time (#3811)
- `updateMPPS` throws `DicomPerformedProcedureStepClosedError` when the peer answers 0x0110 with Error ID 0xA710, the answer to an N-SET of a step already completed or discontinued, so a caller can tell it from any other failure (#3974)
- `DCMDecoder.init(contentsOf:requiresImage:readingTextIn:)` reads the text of a file whose Specific Character Set is absent or wrong in the set the caller gives, and `DCMDecoder.characterSets(validForTextAmong:)` tells the sets its text is valid in (IsiX issue #4122)
- `DCMDecoder.textIsValid(in:except:)` tells whether the bytes of a file's text are valid in a character set, before the file is written back in another one; `dataSet` gives the guess that replaces the bytes the set does not have (IsiX issue #4452)
- `DicomSecondaryCaptureBuildOptions.patientOrientation` writes Patient Orientation (0020,0020), which `DicomSecondaryCaptureBuilder` left empty (#4233)
- `DCMDecoder.readsWholeDataSet` tells whether the header walk read every element up to Pixel Data or the end of the file, so that a caller can refuse to write back a file read only in part (#3642)
- `Scripts/conformance/jpeg2000_component_override_corpus.py` and twelve stored codestreams with OpenJPEG 2.5.4 references under `Tests/DicomCoreTests/Fixtures/Codestreams/ComponentOverrides` (`DicomJ2KComponentOverrideTests`) (#3444)
- Decode of the retired JPEG Lossless, Non-Hierarchical (Process 15) transfer syntax `1.2.840.10008.1.2.4.58`: SOF11 frames (lossless predictive, arithmetic coding) through the new `JLILosslessArithmeticDecoder` in `DicomJPEG`, 2- to 16-bit grayscale and RGB, predictors 1–7, restart intervals of whole lines; exact against the ISO/IEC 10918-1 reference codec on committed fixtures; decoded, never written (#3394)
- `DicomJPEGFrameInspector.Process.losslessArithmetic`; `DicomJPEGFrameValidator`, the frame boundary scanner and the DICOMweb `image/jpeg` media type cover `.58` (#3394)
- JPEG 2000 Part 2 (.92/.93): wavelet-based component collections (T.801 J.3.2) are decoded with the reversible 5-3 and the irreversible 9-7 kernels, at any origin and level count (`J2KPart2ComponentWavelet`, ported from DcmSwift, MIT). Checked against an analysis written in the tests, hand-assembled codestreams and six stored Kakadu 8.4.1 codestreams; the tests that run Kakadu are written and have not been executed (#3396)
- `DicomJ2KCodestreamInspector.AnnexJ.arbitraryKernelCollections`; a wavelet-based collection with an ATK kernel is a `.92/.93` profile violation (#3396)
- `DicomIODTable` and `DicomGeneratedIODRules`: IOD and module tables of the 182 storage SOP Classes, generated from PS3.3/PS3.4 2026e by `Scripts/IOD/generate_iod_tables.py` (SHA-256 of the inputs and of the output in `Scripts/IOD/manifest.json`); new diagnostic code `generatedModuleRule` (#3392)
- `DicomTerminology.standard` now holds the PS3.16 2026e context groups (1,472 groups, 16,680 code rows) and Table L-1 (318 Body Part Examined values), generated by `Scripts/Dictionary/generate_terminology.py` from the DocBook whose SHA-256 `Scripts/Dictionary/manifest.json` records (#3407)
- `DicomDigitalSignatureUnverifiableReason`: the reason of an unverifiable Digital Signature as an enum whose `description` keeps the English wording (#3438)
- `DCMDecoder(contentsOf:requiresImage:)` and `DicomUnreadableSequence`; `dicomtool edit`, `DicomDataSetEditor`, `DicomAnonymizer` and `DicomPart10Rewriter` accept objects without an image, DICOMDIR included, relinking its directory record offsets (#3438)
- `Scripts/make_tls_test_material.sh` regenerates the MLLP and HL7 v3 TLS test material (`mllp`, `hl7v3`) besides the DICOM one (#3438)
- Radiation dose SR Storage classes in the DocC conformance table (#3438)
- `DicomVLPhotographicImageModules`: VL Image (C.8.12.1) and Acquisition Context (C.7.6.14) rules with the C.8.12.1.1 value constraints; `DicomInstanceValidator` applies them to VL Photographic Image Storage (#3435).
- Radiopharmaceutical (88.68), Patient (88.73) and Enhanced X-Ray (88.76) Radiation Dose SR in `DicomSRDocument.structuredReportSOPClassUIDs` and the readable / common clinical storage lists (#3435).
- Basic Text SR with TID 2000 in `DicomSRSemanticValidator.standard`; Enhanced, Comprehensive and Comprehensive 3D SR accept TID 2000 (#3435).
- `dicomtool dcmdir list --tree` prints the generic DICOMDIR record tree with diagnostics and exits 1 when inconsistent; the help of `dicomtool image to-dicom` and `image dicomize` says when to use each (#3435).
- `ThirdPartyNotices.txt` attributes DcmSwift (MIT); licence under `ThirdPartyLicenses/DcmSwift/` (#3435).
- `DicomDecodedFrameReader.metadata(forFrame:)` gives one frame's header metadata without decoding it, with the Enhanced functional groups (rescale, Frame VOI, Pixel Measures) applied as in the decoded frame (#3433).
- `DicomSupplementalPaletteColor.isDeclared(in:frameIndex:)` says whether one frame is shown through the supplemental palette: the object declares one and the frame's own Pixel Presentation (0008,9205), in its frame type functional group (per frame, else shared), is not MONOCHROME; `DCMDecoder.displayRGB8(decodedFrame:)` no longer applies the palette to a MONOCHROME frame of a MIXED object (#3433).
- `DicomDirectoryReader.readRecordTree` reads the DICOMDIR as a generic tree of records of any Directory Record Type at any level, and `DicomDirectoryWriter` writes a `DicomDirectoryRecordTree`, patching the root, next-record and lower-level offsets; cycles, dangling offsets and nesting deeper than 32 are diagnostics (#3414).
- `dicomtool diff --bytes` compares two files byte by byte aligned by element (`DicomBinaryComparison`): preamble, File Meta, elements, Sequence and Item headers, delimiters and Pixel Data fragments, telling header changes from value changes and reporting inserted, removed and moved blocks; block model and alignment ported from DcmSwift (MIT) (#3414).
- `CDAStructuredReportTransformer` converts a report SR in the shape of PS3.16 TID 2000 to an HL7 CDA R2 document and back (title, language, observer, sections, TEXT/CODE/NUM items, DICOM Object Catalog), with the `CDATransformReport` of what was mapped, changed and lost and a strict mode; mapping ported from DcmSwift (MIT) (#3414).
- `DicomProviderConformance`: a conformance kit a host runs against its `DicomQueryProviding` and `DicomRetrieveProviding` back ends (C-FIND matching, levels, return keys and response encoding; C-MOVE/C-GET instance sets, Transfer Syntaxes and data set bytes), with synthetic standard data sets and named failures (#3414).
- `dicomtool image dicomize` wraps an image file as Secondary Capture or VL Photographic instances through `DicomDicomizedImage` (#3430).
- `DicomDeidentificationProfile.privateOverrides` addresses a private attribute by group, Private Creator and element low byte (#3430).
- `DicomSRDocument.xRayRadiationDoseSRStorageSOPClassUID`; X-Ray Radiation Dose SR Storage joins `structuredReportSOPClassUIDs` and therefore `DicomStorageSOPClassUIDs.commonClinicalStorage` and `readableStorage` (#3430).
- Fixed: a `.replaceUID` override under Retain UIDs no longer fails with "replaced UID still present" when the option keeps the same UID in another attribute (#3430).
- `DicomSupplementalPaletteColor.isDeclared(in:)` and `DCMDecoder.supplementalPaletteColorLookupTable`; `displayRGB8(decodedFrame:)` applies a Supplemental Palette Color LUT (PS3.3 C.7.6.19) to MONOCHROME2 frames with Pixel Presentation COLOR or MIXED: palette colours from the first mapped stored value up, the gray of the frame's own window below it (#3427).
- DIMSE associations announce an Implementation Class UID and Version Name the application chooses: `DicomImplementationIdentity` on `DicomDIMSEConnectionConfiguration.implementationIdentity` and `DicomStorageSCPConfiguration.implementationIdentity`; the default stays the toolkit's own identity (#3414).
- `DicomNetworkAuditEvent.duration` reports the seconds a DIMSE operation took, on the outcome events of the SCU and of the SCP; it is nil on events that start an operation (#3414).
- The BCP 195 TLS profile negotiates only AEAD cipher suites with ECDHE key exchange (`DicomTLSSecurityProfile.cipherSuites`); a TLS 1.2 peer offering only static RSA, DHE or CBC suites is now refused. `DicomTLSSession` reports the negotiated version, cipher suite and peer certificate chain through `DicomTCPAssociationTransport.tlsSession` and `DicomAccessContext.tlsSession` (#3414).
- `DicomStorageSCPConfiguration.artimTimeout` sets how long a DIMSE listener waits for the A-ASSOCIATE-RQ of a new connection (PS3.8 9.1.5), apart from the idle `timeout` of an established association; nil keeps one value for both (#3414).
- Audit messages can be sent over syslog UDP (RFC 5426): `DicomAuditSyslogTransport.datagram` on `DicomAuditSyslogSink` and the loopback receiver, and `dicomtool audit emit|receive --udp`; clear text only, one message per datagram, at most 65,507 bytes (#3414).
- De-identifier overrides gain keyed HMAC-SHA-256 pseudonyms (`{hash}`, `{hash:N}` in `.replace`), per-attribute date shifting (`.shiftDate`) and UID replacement (`.replaceUID`), and `plannedAction(forTag:vr:)` reports the action an attribute will receive and why (#3409).
- Add the PS3.16 terminology generator (`Scripts/Dictionary/generate_terminology.py`), the `DicomTerminology` context group and body part lookup, and context group membership checks in the SR template validator (#3407).
- Read Radiation Dose SR (CT TID 10011, projection X-ray TID 10001) accumulated totals and irradiation events with `DicomRadiationDoseReport` (#3406).
- Add `DicomDicomizedImage`: external images become Secondary Capture (single-frame, multi-frame, 8/16-bit) or VL Photographic Image instances, and a baseline/extended JPEG file is kept as the encapsulated Pixel Data fragment without recompression (#3413).
- Verify Digital Signatures: `DicomDigitalSignatureVerifier.verify(part10:)` checks each Digital Signatures Sequence item (RSA, SHA-1/SHA-2 MAC) against its signed elements and reports match, mismatch or unverifiable with the signer and signed tags; certificate trust is not evaluated (#3412).
- Registered the retired progressive JPEG transfer syntaxes 1.2.840.10008.1.2.4.53 and .55 and routed them to the own DicomJPEG backend (SOF2 Huffman, 8/12-bit, decode only), qualified against libjpeg-turbo (#3393).
- The retired arithmetic-coded DCT JPEG syntaxes 1.2.840.10008.1.2.4.52, .54 and .56 (SOF9 sequential, SOF10 progressive) are decoded by the own DicomJPEG backend, exact against libjpeg-turbo, never written; .58 and the hierarchical syntaxes .59–.66 are registered and refused with a diagnostic naming the process (#3394).
- JPEG Lossless (Process 14) colour frames coded as one scan per component now decode, alongside the interleaved-scan form (#3395).
- Lossy JPEG is reconstructed in the IJG integer arithmetic and equals libjpeg-turbo sample for sample at full resolution; 12-bit DCT colour is decoded as 16-bit RGB, never written (#3397).

- The well-known DICOM color palettes of PS3.6 Annex B (Hot Iron, PET, Hot Metal Blue, PET 20 Step, Spring, Summer,
  Fall, Winter) are resolved from Palette Color Lookup Table UID when an object carries no table data
  (`DicomWellKnownColorPalette`) (#3403).
- `DicomDecodedFrameMetadata` carries Pixel Aspect Ratio (0028,0034) and Estimated Radiographic Magnification Factor
  (0018,1114) (#3402, #3401).
- `DicomDataSetParser.readPartial` and `DicomSourceMetadata.readPart10(mode:keepsPartialDataSet:)` keep the root
  elements that precede an element that cannot be read and report its tag and offset (`unreadableElement`,
  `unreadableElementSourceOffset`). `dicomtool inspect --bounded --read-mode recover` prints the readable part and
  where reading stopped. `read` in strict and recovery modes is unchanged (#3390).
- `DicomDataSetParser.dataSet(from:startingAt:…skippingFloatingPointPixelData:)` lets a metadata read leave the
  values of Float Pixel Data (7FE0,0008) and Double Float Pixel Data (7FE0,0009) unread; each element stays with no
  value. Reading them cost 4× (OF) and 2× (OD) the value's size (#3388).
- `DicomDIMSEServer(allowedCallingAETitles:)` takes a closure asked at every association request in place of the
  fixed `allowedCallingAETitles` of the configuration, so a host changes who may connect without restarting the
  listener or cutting the associations already open (#3386).
- C-GET: `DicomDIMSEServiceSCU.get` takes `perSyntaxStorageSOPClassUIDs`. A class named there (and in
  `encapsulatedStorageSOPClassUIDs`) is proposed with one presentation context per encapsulated transfer syntax
  instead of one context holding them all, so a peer that keeps the class in two compressed syntaxes and does not
  transcode returns both as stored. At the limit of 128 contexts every class keeps its first context, the
  per-syntax contexts follow one syntax at a time across the classes, and the single encapsulated contexts of the
  other classes are cut first (#3383).
- DIMSE: `DicomPDUTracingTransport` wraps a `DicomAssociationTransport` and hands every PDU sent and received to an
  observer as a `DicomPDUTraceRecord` (direction, time, PDU type, size, bytes). The bytes of a P-DATA-TF are left
  out unless `includesPDataContent` is set, because they carry the patient's data. `DicomDIMSEServiceSCU` gains
  `pduTraceObserver`; with no observer no decorator is installed (#3381).
- `DicomNetworkError.tlsRecordInPlaceOfPDU` names a TLS record read where a PDU was expected (the peer uses TLS and
  this side does not), in place of an invalid PDU type or length, and `.tlsHandshakeAnsweredInClear` names a TLS
  handshake that the peer answered without TLS (Secure Transport status -9836, which a peer offering only a refused
  TLS version also produces). `DicomPDUCodec.isTLSRecordHeader` is the test both use (#3381).
- DICOMweb client: `DicomWebTracingTransport` wraps a `DicomWebHTTPTransport` and hands each HTTP exchange to an
  observer as `DicomWebHTTPTraceRecord`s (method, path, query, header fields, status, body sizes, end of the
  exchange). By default the trace carries no credential, no identifier and no body: UIDs in the path, matching-key
  query values and header values outside a fixed list are replaced by `[redacted]`. `DicomWebHTTPTraceDetail` opts in
  to identifiers and bodies; credential headers are never traced. Without an observer the decorator adds nothing
  (#3382).
- QIDO-RS: `DicomWebSearchParameters` sends `emptyvaluematching` and `multiplevaluematching` when
  `emptyValueMatching` / `multipleValueMatching` are set, and `DicomWebSearchPage.remainingCount` gives the number of
  further results a server announces in its 299 warning ("There are N additional results…"), nil when it gives none
  (#3410).
- DICOM JSON: `DecodingOptions.declaresUnicodeCharacterSet` (false by default) makes `DicomJSONCodec` and
  `DicomJSONStreamDecoder` declare Specific Character Set (0008,0005) as ISO_IR 192 on a decoded data set that has
  non-ASCII text and no declaration, so it can be written as Part 10. The default stays strict (#3411).
- `DicomDIMSEServer` reports why it refused an association: `DicomStorageSCPProgress.associationRefused` with a
  `DicomAssociationRefusal` (Called AE Title not recognized, Calling AE Title not allowed, user identity missing or
  rejected, first PDU not an A-ASSOCIATE-RQ, acceptance not encodable) and the AE titles of the request, and
  `presentationContextsRefused` with the abstract syntax and result of each context it did not accept. An exhaustive
  `switch` over `DicomStorageSCPProgress` needs the two cases (#3378).
- `DicomDataSetParser.read` in recovery mode reads a data set declared Explicit VR Little Endian and encoded in
  Implicit VR as it is encoded, with the new diagnostic `implicitVRInExplicitTransferSyntax` (an exhaustive `switch`
  over `DicomDataSetReadResult.Diagnostic.Reason` needs the case). Strict reading still refuses it.
  `DicomDataSetParser.firstElementTagIfImplicitVR(in:at:)` is the detection (#3387).
- `DicomDataSet.declaringCharacterSetForText()` declares Specific Character Set (0008,0005) for a data set built in
  memory whose text is outside the default repertoire: `ISO_IR 100` when it is Latin-1, `ISO_IR 192` otherwise
  (#3385).

### Fixed

- `DicomFilmDescription` reads both values of the Pixel Spacing of an image box; with a data set of two values it read the first and composed an image whose pixels are not square in the wrong proportions (#4584)
- `DicomDIMSEServer` answers a normalized request that the authorizer refuses with 0x0124, Not authorized, and one whose authorization or audit cannot be done with 0x0110, instead of the 0xA702 of C-GET and C-MOVE (#4782)
- `DicomDIMSEServer` answers an N-CREATE, N-SET, N-ACTION or N-EVENT-REPORT that fails with an error of no status of its own with 0x0110, Processing failure, instead of the 0xC000 of the composite services (#4713)
- `DicomDIMSEStoreDestination` opens an association of its own when its factory supplies an SCU of a `DicomDIMSEAssociationPool`, instead of failing every delivery, and a cancelled delivery no longer waits for its connection to open (#4712)
- `DicomWebhookDeliveryClient` signs each request of a permitted redirect with its own nonce, instead of repeating the signature a receiver had already consumed (#4709)
- `DicomSeriesLoader` accepts as even an oblique stack whose three position coordinates were rounded to one decimal: the rounding adds up along the normal, to as much as 0.17 mm, and about 2% of such stacks were refused as unevenly spaced. A gap wider than the rounding makes it still counts as a missing slice (#4734)
- `DicomDecodedFrameMetadata.imagerPixelSpacing` has the Imager Pixel Spacing of the functional groups of an Enhanced XA or XRF frame, also in `DicomFrameFunctionalGroups.imagerPixelSpacing`, and `DCMDecoder.displayShutter(forFrame:in:)` gives the Display Shutter of a frame, from its Frame Display Shutter Sequence when it has one (#4486)
- `DicomMediaCatalogBuilder` stops before the next file and throws `CancellationError` when its task is cancelled (#3940)
- `DicomMediaCatalogBuilder` finds the files a DICOMDIR names on media copied with the names in another letter case, on a volume that tells the cases apart (#3939)
- `DicomDataSetParser.dataSetLocatingPixelData` gives `DicomPixelDataHeaderEvidence.fragmentCount` also for encapsulated Pixel Data written with a defined length (#4442)
- `DicomCDANarrativeExtractor` writes `sup` and `sub` with superscript and subscript characters, or as `^(...)` and `_(...)`, and marks the text of `content` revised as `delete` or `insert` with the words of the new `revisionLabels:`, so `10<sup>9</sup>` no longer reads 109 and deleted text no longer reads as current (#4348)
- `DicomStudyPackageWriter` writes one PATIENT record per study in its DICOMDIR, with Patient's Name and the values of the images, and the modality and number of each series, as the other File-sets do; the record had no name, and an object without Patient ID split its study in two (#4685)
- `DicomRecallCoordinator` saves the manifest of a transfer when it starts, at most once a second, and when it ends or is cancelled, instead of twice for each item, and orders its queue once for each request; `resume()` removes the partial file of any unfinished item, not only of one recorded as in flight, and `resume(isInterrupted: false)` starts new manifests without touching partial files (#4210)
- `DicomBackupVerifier` reads each object once at the destination instead of three or four times, and throws `.unreachable` when the provider is lost instead of reporting the objects as changed. `DicomStorageProvider.exists(_:)` and `listLocators(prefix:)`, and `DicomObjectStore.objectExists(key:)` and `listKeys(prefix:)`, read no content; without them `head` and `list` are used (#4019)
- `DicomRestoreRehearsal` accepts an inventory whose Series Instance UID has a suffix after `#`, the catalog ID of a series the host divided, or the Study Instance UID with one, that of images gathered from several series; study, SOP Instance UID, SOP Class and role still have to match (#4017)
- The JPEG-LS codec takes the limit of the escape codes from MAXVAL and not from the precision of the frame, so a stream with P = 16 and a MAXVAL of 4095 decodes, and the encoder writes it as other decoders read it (#3742)
- The clinical mapping reads and writes the procedure code of a worklist item in Long Code Value and URN Code Value, not only in Code Value (#4642)
- `DicomDicomizedImage`, and so `dicomtool image dicomize`, writes the local date and time of the conversion instead of the UTC ones, with Timezone Offset From UTC when no Study Date and Time is given (#4640)
- `J2KEncoder` refuses, with `J2KError.notImplemented`, a configuration with the variable DC offset of Part 2, which it announced in Rsiz without applying or writing it (#4531)
- A Rescale Slope of 0 in the Pixel Value Transformation of a functional group is read as 1, as that of a classic object is, instead of giving every pixel of an Enhanced frame the intercept (#4444)
- A file written from native Pixel Data under Bits Allocated 12 declares Bits Allocated 16, the size of the words that `DicomPart10PixelDataPreserver`, the rewriters and `DicomTranscoder` write (#4516)
- `DicomRepresentationGenerator` compares the stored samples of a lossless conversion instead of the whole words, whose bits above Bits Stored it does not repeat: a signed 12-bit RLE image was refused with `invalidOutput`. An overlay in those bits of an RLE or lossless JPEG frame, or of a deflated or uncompressed fragment, is written as Overlay Data when the conversion takes the samples only; one that cannot be read out is refused as `TranscodeError.unreadableOverlay` and `DicomRepresentationRefusal.unreadableOverlay` (#4491)
- `DicomTranscoder` writes High Bit (0028,0102) as Bits Stored - 1 when it writes decoded samples, which are at bit 0, so an RLE image with High Bit 15 and 12 stored bits decompresses, and a native one compresses to RLE, instead of failing the check of the pixels. The decoded image of a Sequence Item takes that High Bit too, and a lossless JPEG frame whose precision does not reach High Bit is read with its samples at bit 0 (#4492)
- `DicomTranscoder` compresses a native YBR_FULL or YBR_FULL_422 image to RLE with its Y, Cb and Cr, labelled YBR_FULL, instead of as RGB, which the check of the lossless copy refused; a lossless JPEG XL copy, which would be RGB, and a native image in a partial-range YBR are refused before encoding (#3851)
- `DicomTranscoder` leaves out the Group Length (gggg,0000) elements of the source, items included, whose values are the sizes of its groups in another encoding (#4422)
- `DicomPart10Rewriter` keeps the private information (0002,0100) and (0002,0102), the sending and receiving AE titles and the preamble of the source, unless the preamble is a TIFF header; `DicomPart10WriterOptions` takes a `preamble` and `additionalFileMetaElements` (#4370)
- A Private Creator with bytes outside the default repertoire is written back with them; it had `DicomPart10Rewriter`, `DicomAnonymizer` and the transcoder refuse the file (#4573)
- `DCMDecoder.decodeParametricMap()` decodes the frames of an integer Parametric Map with encapsulated Pixel Data; it was refused, or its items were read as samples and gave wrong physical values. A frame that cannot be decoded throws `unreadablePixelPayload` (#4315)
- `wholeSlideMicroscopyMetadata` positions the frames of a slide whose Optical Path Identification or Plane Position (Slide) is in the Shared Functional Groups, and the validator accepts it there (#4128)
- `DicomInstanceMerger`, `DicomInstanceSplitter` and `DicomPixelEditor` refuse, naming its tag, an object with a sequence that cannot be read whole; the objects made from it had the sequence empty (#4572)
- `DicomDeidentifier` cleans the items of a sequence it keeps, including one without a row in Table E.1-1, such as Contributing Equipment or the Functional Groups: names, dates, private elements and the UIDs of the object stayed in them (#3732)
- A YBR_FULL_422 frame of a deflated or uncompressed fragment is decoded to its Y, Cb and Cr, as the native frame is, instead of to RGB under a YBR label: `displayRGB8(decodedFrame:)` converted it twice, and the comparison of a lossless transcode refused the conversion to or from native. `DicomDecodedFrame.convertingYBRToRGB(encodedFrame:)` gives a decoded frame RGB samples only when its decoder did not (#4536)
- `DicomSeriesLoader` gives a multi-frame volume the stored bits of each sample, extended from the top one when it is signed, as the 2D reads them; a 12-bit frame with other bits in its words, or with High Bit 15, had other values (#3733)
- `DicomSourceFrameSession` encodes the header that the frames of a compressed object share once, without private data and the elements after Pixel Data, instead of writing and parsing every element of the object again for each frame (#4420)
- `DicomCodecWorkflowEngine.transcode` checks a conversion one frame of each object at a time and stops at the first difference, instead of holding the decoded frames of both whole (#4342)
- `DicomTranscoder.plan`, `preflight` and `transcode` refuse to decompress an object whose native Pixel Data would be 4 GiB or longer, such as the base level of a slide, before a frame is decoded (#4339)
- HTJ2K code-blocks with a side above 64 samples, such as 128x32 or 256x16, are decoded; a code-block with refinement passes is refused with `J2KError.notImplemented` instead of being read with one length for two (#3741)
- A progressive JPEG whose scans have different restart intervals, as libjpeg writes subsampled colour with restart markers, is decoded with the interval of each scan instead of being refused (#3740)
- `DicomInheritedIdentification.personName` shortens a Patient's or Referring Physician's Name that its attribute cannot hold, and the attachments, documents and captures made from a source instance use it instead of being refused (IsiX issue #4643).
- `DicomModalityWorklistQuery.identifier` and the data sets of `DicomMPPSCreateRequest` and `DicomMPPSUpdateRequest` declare Specific Character Set (0008,0005) when their text is not ASCII, instead of failing to be encoded (#3956)
- `DCMDecoder.waveform` reads the samples of an Explicit VR Big Endian object in its byte order, instead of swapping the two bytes of each; `waveformSampleCount` tells from the header how many samples it would decode (#3808)
- `DicomVideoRemuxer`, `DicomVideoFrameDecoder` and `DicomVideoTranscoder` read a video whose bit stream is an MPEG transport stream of 188-, 192- or 204-byte packets, instead of taking the packet headers for pictures; one that cannot be read whole throws `DicomVideoRemuxError.malformedTransportStream(codec:)` (#4340)
- `DicomSeriesLoader.loadClassicMultiframeVolume(at:frameIndices:)` no longer stacks a multi-frame Nuclear Medicine object whose Image Type says it is not a reconstruction, nor the phases of a gated one as neighbouring slices; `DicomNuclearMedicineFrames` gives the frames of each phase in slice order, to be loaded one phase at a time (#4083)
- `DicomSeriesLoader` gives the signed samples of a compressed slice whose codestream has 8 bits or fewer the values they were written with; the volume held them 128 above, or 128 below with Bits Stored 8 (#4489)
- `DicomImagePreprocessor` renders compressed Pixel Data, decoding the requested frame, instead of failing with `missingPixelData`; `DicomPrintJob(decoder:)` and `dicomtool` print it too (#4253)
- `DicomReformattedImageBuilder` no longer keeps the source's Real World Value Mapping (0040,9096), which scaled the reformat's values a second time, and `quantitativeValueProfile` does not read the one in a reformat it wrote before (#3925)
- `DicomGrayscalePresentationStateBuilder` rounds a rescale, a window or another DS value with more digits than the 16 characters of the VR; the writer refused the state (#4186)
- `DicomDataSetWriter.part10Data(fromNewObject:options:)` declares the character set that the text of an object built in memory needs. The encapsulated document, video, waveform and presentation state builders write through it; a name or title with an accent was refused (#3786)
- `part10Data(fromNewObject:options:)` moves ideographs or hangul in the first component group of a Person Name to the ideographic group when the object is in UTF-8, where PS3.5 6.2.1.2 does not allow them in the first; the Secondary Capture builder writes through it too (#4189)
- `DicomDirectoryWriter` declares the character set in each PATIENT, STUDY and SERIES record whose text needs one; a file-set of a patient or study named with an accent was refused (#3866)
- `DicomFileSetExporter` compares the patient's name and the study time of a study's images without trailing delimiters and fractions, and writes the images' values in the PATIENT and STUDY records when a report, key object, structure set or another document of the study states them otherwise or omits them, Patient ID included; it refused the study (#3921)
- Compressing a native file writes an overlay kept in spare bits of Pixel Data as Overlay Data (60xx,3000), frame by frame, instead of dropping it; one that cannot be read out refuses the destination (#3849)
- `DCMDecoder.valueBytes(for:)` gives the bytes a file has for a private element, which an Implicit VR file and its Explicit VR copy show with different VRs (#4385)
- Compressing or decompressing an Explicit VR Big Endian file puts its palette tables, overlays, LUTs and other word values in little-endian order. The words of a UN value, which are little endian already, are read in the order of the file, so no copy has them swapped. `DicomTranscoder.dataSet(of:for:)` gives the data set every route writes (#4387)
- `DicomAnonymizer` and `DicomPart10Rewriter` refuse with `DicomPart10RewriteError.dataSetNotReadWhole` a file whose damaged header ended the parse before Pixel Data, and the anonymizer refuses an image whose Pixel Data is not there; the copy was written without the image and without an error (IsiX issue #4368)
- `DicomPart10Rewriter` keeps the bytes of a sequence whose items cannot be parsed instead of writing it empty. New UIDs, another transfer syntax and de-identification refuse the file with `DicomPart10RewriteError.unreadableSequence` (#4341)
- The compressed image of a Sequence Item, such as an icon, is kept when a file is rewritten. For another transfer syntax it is decoded; an icon that cannot be is left out and reported, and any other sequence refuses the conversion (#4367)
- A standard sequence that an Explicit VR file writes as UN is read with its items by the readers of RT objects, functional groups, structured reports, waveforms, presentation states, LUTs, segmentations, parametric maps, videos and documents, which took it for an empty one, and by `DicomDataSetParser` also when its length is defined. A sequence those readers cannot parse is logged. The items of a UN value are little endian in a Big Endian file too; those that only parse in the Explicit VR of the file are read in it (#4388)
- Palette Color tables that give each 8-bit entry a 16-bit word (PS3.3 C.7.6.3.1.5) are read as such, by the low byte or, when it is empty in every word, the high one; an image with them, or a Pseudo-Color presentation state, was shown with false colours (#3812)
- `DicomSourceFrameIndex` counts one frame for a Number of Frames that is present but empty or only spaces, so the frame of such an image opens; `DicomDataSet.declaredNumberOfFrames` is the rule, for importers to count by it too (#4419)
- `DCMDecoder` reads an image whose Planar Configuration, or another US element of its pixel description, is empty or longer than one value: the next element starts where the value ends, instead of 2 bytes after its header, and the empty element has no number. Empty Rows or Columns still refuse the image (#4386)
- A Private Creator is read in the default repertoire whatever Specific Character Set the file declares; under ISO_IR 13 a tilde in it became an overline, which no rewrite could encode (#4365)
- The JPEG 2000 and HTJ2K encoder refuses with a typed error a dependency, adaptive or per-tile multiple component transformation, and an array-based one over several tiles or at a strict bit rate: it applied them without writing the marker segments that undo them (#4526)
- HTJ2K encoding at constant quality keeps every code-block and lets the quantization step of the quality set the error; the rate control dropped whole blocks, which cannot be truncated, and left holes in the image (#4525)
- Referenced Sample Positions and Referenced DateTime of a report's temporal coordinate, and the sample positions of a waveform annotation, are left out whole when one value cannot be read; dropping that value alone moved the ones after it (#4529)
- `DicomDirectoryWriter` writes the next-record and lower-level offsets of a directory record to its own elements when the record holds a Directory Record Sequence whose items have the same offsets; they went to the first nested record (#4528)
- The progressive JPEG decoder refuses Ss, Se, Ah and Al outside T.81 Table B.3 with an error; a scan whose spectral selection ended above 63 stopped the process (#4527)
- `DicomRewritePolicy.defaultAnonymization` removes or empties every standard attribute that the Basic Profile column of PS3.15 Table E.1-1 does (Other Patient IDs, birth names, telecom information, comments, requesting physician, admission data and others), instead of a hand-written part of them. Sequences are entered as before, except those the table removes, which are removed whole, and the two that hold the code of a person, which are emptied (`.replace("")` now empties a sequence); Content Sequence and Encapsulated Document are kept. Copies anonymized before this have to be made again from the original (#3731)
- Transcoding RLE, lossless JPEG or JPEG 2000 frames that decode to Y, Cb and Cr writes them as YBR_FULL instead of RGB, so the colours of the output are those of the source; JPEG XL and JPEG encoders, which take RGB samples, refuse them. The lossless verification compares the samples with the Photometric Interpretation that describes them (`DCMDecoder.decodedColourPhotometricInterpretation()`) (#3846)
- `DicomSourceFrameSession` opens an object with more than 32 MiB outside its pixels, such as an ultrasound clip with the raw data of the equipment. `DicomSourceMetadata.readPart10ForDisplay(from:)` leaves the large values no frame needs in the source, listed in `omittedElements`, and reads up to 128 MiB of the others, so large functional groups open too; a frame reserves memory for its own functional groups only (#4418)
- An NM multi-frame object with a negative Spacing Between Slices takes its absolute value as the frame step and stacks against the row × column normal (PS3.3 C.8.4.15): `DicomSOPClassGeometry.stacksAgainstNormal`, and the third orientation column of the volume. Before, the value counted as absent and the volume was mirrored (#4080)
- A DS the writer refuses, such as a number longer than 16 characters, keeps its source bytes and is written back unchanged (`DicomVerbatimText`), so a frame is decoded with the Rescale Slope, Rescale Intercept and spacings of its file instead of 1, 0 and none, and an edit or an anonymization no longer fails on it. A frame whose header cannot carry one of the elements its pixels or measures depend on is refused instead of decoded without it (#4417)
- `DCMDecoder.dataSet` gives the bytes of the Palette Color tables, whole and segmented, whatever VR the file has for them; in Implicit VR, US and UN it gave their entry count, and a rewrite wrote that number in place of the table. `DicomPart10Rewriter` compares every element it was not asked to change with the bytes of the source and refuses the rewrite when one is lost or changed (`DicomPart10PreservationFailure.element(tag:)`). The data set also keeps the value of an element whose VR code is unknown, and LUT Data (0028,3006) longer than its descriptor (#4364)
- The elements after Pixel Data (private raw data, Digital Signatures, Data Set Trailing Padding) are kept by `DicomPart10PixelDataPreserver`, `DicomPart10Rewriter` and every route of `DicomTranscoder`; they were dropped without a word. `DCMDecoder.elementsAfterPixelData()` and `dataSetForWriting()` give them, zeros and junk that end a file are still ignored, and an element whose value cannot be read, or that starts before the declared frames end, is refused with `DicomPart10RewriteError.elementAfterPixelDataUnreadable`. The default anonymization policy removes the signatures and the trailing padding (#4338)
- The one-dimensional inverse wavelets that take no origin (`J2KDWT1D.inverseTransform`, `inverseTransformCustom` and `J2KArbitraryWaveletTransform.inverseTransform1D`) refuse a highpass band longer than the lowpass one with a typed error instead of indexing past the end
- The JPEG 2000 decoder finds the tile of each tile-part through an index instead of a search over the tiles read so far, and honours cancellation between tile-parts: a codestream of 65,025 tiles in 64 tile-parts each is parsed in 0.4 s instead of 53 s
- The JPEG 2000 encoder refuses an arbitrary Part 2 wavelet kernel with a typed error; the codestream it wrote named a Part 1 filter, so no decoder could reconstruct it.
- The JPEG 2000 and HTJ2K encoder writes a QCC for every component whose bit depth differs from the first, and leaves the colour transform out when the first three depths differ; such images did not decode, or decoded to wrong samples.
- Lossy JPEG 2000 and HTJ2K encoding divides each sub-band by exactly the step the QCD marker states, 11-bit mantissa included; before, the quantizer used the unrounded step and 16-bit images came back up to 15 grey levels away, sometimes further at a higher quality. Lossless output is unchanged (#3850).
- An RT contour without Number of Contour Points is left out when one value of its Contour Data is not a number; dropping that value alone moved the ones after it into other points
- A sequential DCT JPEG frame is reconstructed in bands of MCU rows instead of holding the coefficients and scratch buffers of the whole declared frame; an 8192×8192 8-bit grayscale frame peaks at 83 MB instead of 833 MB, and a frame whose data ends early no longer takes the memory of its declared size. The decoded samples are unchanged.
- `DicomStructuredReportRenderer` gives the tables of one document a shared limit of 500,000 texts (`maximumTableTextCountPerDocument`): a table that does not fit in what is left is reduced to the rows and columns with a cell or a definition, or to its notice. `tableRows(_:remainingTexts:reductionNotice:)` lets a caller share the limit among the tables it renders
- The continuation segments of a JPEG-LS mapping table (LSE type 3) are appended in place instead of copying and checking the whole table at each one; a few megabytes of them took minutes to parse.
- Delivery: a `Retry-After` of more than seven days, in seconds or as an HTTP date, no longer postpones an item for good; `DicomSTOWDestination`, `DicomWebhookDestination` and `DicomWebhookDeliveryClient` read the header with the rule of `DicomWebError`, and `DicomDeliveryRetryPolicy` counts a longer wait as none given
- Graphic Data and Referenced Time Offsets stored as text are left out whole when one value is not a number, in structured reports, presentation states and waveform annotations; dropping that value alone moved the ones after it into other points
- `DicomDirectoryReader` pairs directory records with their offsets when a record holds a Directory Record Sequence of its own; the items of the nested sequence shifted every later record
- Lossy HTJ2K of 14- to 16-bit images at high qualities no longer ends the process, and lossy JPEG 2000 (Part 1 and Part 2) of the same images decodes to the source instead of drifting by hundreds of grey levels: the quantizer, the code-block bit-planes and the QCD marker share one step per sub-band, limited to 30 bit-planes, and an HT block beyond that throws `J2KError.encodingError`. Lossy images without decomposition levels are quantized by the step they signal, JPEG 2000 tiles off the code-block grid decode, and samples above 16 bits are refused by the encoder (#3847)
- A region of a JPEG 2000 frame whose SIZ declares more than 16 bits per sample is refused typed before decoding instead of being copied from past the end of the decoded samples; the region copy checks that each component covers the image (#4066)
- The JPEG 2000 decoder reads the packets of a tile one at a time instead of listing them first, so a tiny codestream that declares 1x1 precincts and 65,535 layers no longer exhausts the memory; cancellation is honoured while packets are produced. Precinct size exponents of 0 above the lowest resolution level, more than 32 decomposition levels, tile indices outside the grid and JP2 box lengths past the end of the data are refused typed (#3739)
- JPEG 2000 and HTJ2K 9-7 tiles and images that start at an odd coordinate of some resolution level (tiles of 300x300 or 33x47, odd image offsets) no longer end the process or decode to wrong samples; the lifting follows the parity of the origin in both directions, at every level and at reduced resolution. Reduced images with an image offset, misaligned tiles of halved chroma, reversible tiles of one sample without samples at the deepest levels, and the reduced decode of an image with no coded block are fixed as well (#3848)
- DICOMweb client: `DicomWebError.retryAfter` drops a `Retry-After` of more than seven days, in seconds or as an HTTP date, instead of handing the caller a number no wait can follow; `DicomWebRetryPolicy` then treats the answer as one without the header (#3859)
- DICOMweb client: a multipart response that fails, for example on a part above the limit, still hands over the whole parts that arrived in the same block (#4181)
- `DCMDecoder.waveform` is nil when Number of Waveform Channels or Samples is beyond what its VR holds, instead of overflowing
- `DicomStructuredReportRenderer.jsonData` writes a NUM value that is NaN or infinite as the text "nan", "inf" or "-inf" instead of failing the whole report (#3706)
- `DicomStructuredReportRenderer.tableRows` no longer creates every row and column a TABLE item declares: above 100,000 cells it renders the rows and columns that have a cell or a definition, within that limit, after a row that states the reduction (`reductionNotice` supplies its text). Cells are indexed, so a dense table no longer costs the square of its size (#3992)
- A TABLE cell whose Referenced Content Item Identifier (0040,DB73) is NaN, infinite or out of range (FD, FL, DS, SV, UV) no longer traps; the cell keeps an empty reference and the rest of the table is read (#4373)
- `DicomMediaCatalogBuilder` removes the folder extracted from a ZIP when its catalog cannot be built
- `DicomDirectoryReader.read` and `readWithDiagnostics` place each directory record once; a list named by several patients, studies or series stays with the first of them and the others report `cycleDetected`, instead of being expanded once per parent (#4065)
- `DicomDirectoryReader`, `DicomMediaCatalogBuilder` and the DICOMDIR rewrite read a Directory Record Sequence, its items and the sequences of a record encoded with undefined length; one without its delimitation item is refused with `invalidDICOMDIR` (#3868)
- A DICOMDIR that nests sequences deeper than the 64 levels of `DicomDataSetParseLimits.default` is refused with `invalidDICOMDIR` by `DicomDirectoryReader.read`, `readRecordTree` and the DICOMDIR rewrite, instead of exhausting the stack (#4064)
- `wholeSlideMicroscopyMetadata` is nil for a TILED_FULL object that declares more frames than its native or encapsulated Pixel Data can hold, instead of making a tile for each one (#4129)
- An RLE segment that cannot fill its declared plane is refused with `decodedLengthMismatch` before the plane is allocated
- A Segmentation that declares more frames than its Pixel Data holds is refused before memory is taken for them, for BINARY, FRACTIONAL, LABELMAP and unknown types, native or compressed. Rows and Columns whose product overflows are refused too (#3935)
- `DicomInstanceSplitter.split` throws `pixelDataSizeMismatch` for an object that declares more frames than its Pixel Data holds, before a UID is made per frame
- A Number of Frames larger than the Pixel Data can hold no longer takes memory per declared frame: `DicomPixelDataDescriptor.frameOffsets` and `frameBitOffsets` are computed on demand, and `enhancedMultiframeFunctionalGroups`, `DicomDecodedFrameReader.frameCount` and the transcode plan count only the frames the file can store (#3734)
- An arithmetic-coded progressive JPEG that repeats refinement scans no longer ends the process, and a lossless arithmetic JPEG (SOF11) has the size limit of the other processes before its planes are allocated
- A line-interleaved JPEG-LS frame whose sampling factors are outside 1 to 4 is refused typed; a horizontal factor of zero ended the process; a frame that repeats a component identifier with a sampling factor other than 1 is decoded or refused typed as well (#4063)
- A DCT JPEG scan that codes DC category 16 is refused typed, and a DC predictor that passes 2^31 no longer ends the process, in sequential and progressive frames (#3738)
- A color JPEG whose first component has a smaller sampling factor than another one no longer ends the process: the component is upsampled as the others are and equals libjpeg sample for sample; a subsampled XYB component is refused typed (#4062)
- `WindowSettings.isValid` is false for a center or width that is not finite, so rendering such an object for print falls back like a zero width instead of ending the process (#3651)
- A line-interleaved JPEG-LS frame that repeats a component identifier no longer ends the process: it is decoded when the scan follows the frame order and refused typed otherwise (#3648)
- The JPEG 2000 decoder applies the exponents of a main-header QCC segment without quantization to its component; codestreams whose components differ in coded depth failed with "Corrupted entropy data" (#3396)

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
