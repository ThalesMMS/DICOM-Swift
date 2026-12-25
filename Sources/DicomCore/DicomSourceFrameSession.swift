//
//  DicomSourceFrameSession.swift
//  DicomCore
//
//  Shares one revision-bound index and in-flight raw or decoded frame results. Completed pixels are
//  owned by consumers, never accumulated in a session-wide all-frame cache.
//
//  Thales Matheus Mendonça Santos — September 2026
//

import Foundation

/// Shares one revision-bound index and in-flight raw or decoded frame results. Completed pixels
/// are owned by consumers, never accumulated in a session-wide all-frame cache.
public actor DicomSourceFrameSession {
    public struct Limits: Sendable {
        public let maximumFrameBytes: Int
        public let maximumInFlightBytes: Int
        public let maximumInFlightFrames: Int
        public let maximumConsumers: Int

        /// The in-flight budget admits one frame at the default `maximumFrameBytes`
        /// with the conservative decoded reservation (input ×4, decoded ×8 through
        /// a codec and ×2 for a native frame, metadata copies): 256 MiB refused every 16-bit frame above about
        /// 28 MiB (a 3328 × 4096 mammogram, a 4096² CR) although the
        /// per-frame limit accepted it (issue #2338).
        public init(maximumFrameBytes: Int = 64 * 1024 * 1024,
                    maximumInFlightBytes: Int = 1024 * 1024 * 1024,
                    maximumInFlightFrames: Int = 4, maximumConsumers: Int = 256) {
            self.maximumFrameBytes = max(0, maximumFrameBytes)
            self.maximumInFlightBytes = max(0, maximumInFlightBytes)
            self.maximumInFlightFrames = max(0, maximumInFlightFrames)
            self.maximumConsumers = max(0, maximumConsumers)
        }
    }

    public struct Metrics: Sendable {
        public let source: DicomByteSource.Metrics
        public let materializedBytes: Int
        public let inFlightReservedBytes: Int
        public let inFlightFrames: Int
        public let waitingConsumers: Int
        public let sharedRequests: Int
        /// No completed-frame cache; consumer-owned results are outside session ownership.
        public let retainedCompletedBytes = 0
    }

    private enum Representation: Hashable {
        case raw, part10, decoded, arrayDecoded, storedSamples, capabilities, qualityIndexedCapabilities
        case partial(DicomPartialFrameDecodeRequest)

        var decodesPixels: Bool {
            switch self {
            case .decoded, .arrayDecoded, .storedSamples, .partial: true
            case .raw, .part10, .capabilities, .qualityIndexedCapabilities: false
            }
        }
    }

    private struct Key: Hashable {
        let frame: Int
        let representation: Representation
    }

    private enum Output: Sendable {
        case bytes(Data)
        case decoded(DicomDataBackedDecodedFrame)
        case arrayDecoded(DicomDecodedFrame)
        case stored(DicomStoredSampleFrame)
        case partial(DicomPartialFrameDecodeResult)
        case capabilities(DicomPartialFrameDecodeCapabilities)
        case qualityIndexedCapabilities(DicomPartialFrameDecodeCapabilities)

        var byteCount: Int {
            switch self {
            case .bytes(let data): data.count
            case .decoded(let frame): frame.pixels.data.count
            case .stored(let frame): frame.data.count
            case .capabilities, .qualityIndexedCapabilities: 0
            case .partial(let result): Self.arrayByteCount(result.frame)
            case .arrayDecoded(let frame): Self.arrayByteCount(frame)
            }
        }

        private static func arrayByteCount(_ frame: DicomDecodedFrame) -> Int {
            switch frame.pixels {
            case .gray8(let pixels): pixels.count
            case .gray16(let pixels): pixels.count * 2
            case .rgb8(let pixels): pixels.count
            case .rgb16(let pixels): pixels.count * 2
            }
        }

        func retaining(_ owner: any DicomFrameMemoryOwner) -> Output {
            switch self {
            case .decoded(let frame):
                return .decoded(DicomDataBackedDecodedFrame(index: frame.index, pixels: frame.pixels,
                                                           metadata: frame.metadata, memoryOwner: owner))
            case .arrayDecoded(let frame):
                return .arrayDecoded(DicomDecodedFrame(index: frame.index, pixels: frame.pixels,
                                                       metadata: frame.metadata, memoryOwner: owner))
            case .stored(let frame):
                return .stored(DicomStoredSampleFrame(index: frame.index, data: frame.data,
                                                      metadata: frame.metadata, memoryOwner: owner))
            case .partial(let result):
                let frame = DicomDecodedFrame(index: result.frame.index, pixels: result.frame.pixels,
                                              metadata: result.frame.metadata, memoryOwner: owner)
                return .partial(DicomPartialFrameDecodeResult(
                    frame: frame, decodedSourceRegion: result.decodedSourceRegion,
                    coordinateTransform: result.coordinateTransform, deliveredQualityLayer: result.deliveredQualityLayer,
                    qualityState: result.qualityState, execution: result.execution,
                    codecBytesAvoided: result.codecBytesAvoided
                ))
            case .bytes, .capabilities, .qualityIndexedCapabilities: return self
            }
        }
    }

    private struct Job {
        let task: Task<Void, Never>
        let reservedBytes: Int
        var waiters: [UUID: CheckedContinuation<Output, Error>]
    }

    public nonisolated let index: DicomSourceFrameIndex
    public nonisolated let limits: Limits
    private let source: DicomByteSource
    private let memoryAdmission: DicomFrameMemoryAdmission?
    private let shadowSession = DicomShadowSession()
    private var jobs: [Key: Job] = [:]
    /// Requests that wait for a cancelled job to end, because it still holds the room they need.
    private var roomWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var reservedBytes = 0
    private var materializedBytes = 0
    private var sharedRequests = 0
    private var closed = false
    /// What the codec inputs of the frames have in common, made for the first one that is decoded (issue #4420).
    private var codecInput: DicomSourceFrameIndex.CodecInput?
    /// How many times it was made.
    private(set) var codecInputCount = 0
    /// JPEG 2000 Part 2 (`.92/.93`, issue #3256): readers over the most recent component collections, each
    /// holding its decoded collection, so the frames of a collection decode it once and concurrent requests share
    /// the decode. Bounded to `maximumCollectionReaders` collections.
    private var collectionReaders: [Int: Task<DicomDecodedFrameReader, Error>] = [:]
    private var collectionReaderUse: [Int] = []
    static let maximumCollectionReaders = 2

    deinit {
        let session = shadowSession
        session.close()
        Task { await DicomShadowExecutor.shared.cancel(session: session) }
    }

    public init(source: DicomByteSource, index: DicomSourceFrameIndex, limits: Limits = Limits(),
                memoryAdmission: DicomFrameMemoryAdmission? = nil) throws {
        guard source.revision == index.metadata.sourceRevision else { throw DicomByteSource.Failure.changed }
        self.source = source
        self.index = index
        self.limits = limits
        self.memoryAdmission = memoryAdmission
    }

    public static func open(source: DicomByteSource, limits: Limits = Limits(),
                            maximumIndexBytes: Int = 32 * 1024 * 1024,
                            maximumBoundaryScanBytes: Int = 64 * 1024 * 1024,
                            memoryAdmission: DicomFrameMemoryAdmission? = nil) async throws -> DicomSourceFrameSession {
        let metadata = try await DicomSourceMetadata.readPart10ForDisplay(from: source)
        let index = try await DicomSourceFrameIndex.build(from: source, metadata: metadata,
                                                         maximumIndexBytes: maximumIndexBytes,
                                                         maximumBoundaryScanBytes: maximumBoundaryScanBytes)
        return try DicomSourceFrameSession(source: source, index: index, limits: limits, memoryAdmission: memoryAdmission)
    }

    public var metrics: Metrics {
        get async {
            let sourceMetrics = await source.metrics
            return Metrics(source: sourceMetrics, materializedBytes: materializedBytes,
                           inFlightReservedBytes: reservedBytes, inFlightFrames: jobs.count,
                           waitingConsumers: consumerCount, sharedRequests: sharedRequests)
        }
    }

    private var consumerCount: Int { jobs.values.reduce(roomWaiters.count) { $0 + $1.waiters.count } }

    public func frameData(at frame: Int) async throws -> Data {
        guard case .bytes(let data) = try await request(Key(frame: frame, representation: .raw)) else {
            throw DicomSourceFrameIndex.Failure.invalidLayout
        }
        return data
    }

    /// A single-frame Part 10 compatibility artifact for existing import/export APIs.
    /// It preserves stored pixels; original source identity/count remain on `index`.
    /// This internal-consumption artifact retains the source SOP UID. Publishing a
    /// derived clinical instance requires separate SOP identity and provenance handling, and the values that
    /// `index.metadata.omittedElements` lists as left in the source.
    public func part10Data(at frame: Int) async throws -> Data {
        guard case .bytes(let data) = try await request(Key(frame: frame, representation: .part10)) else {
            throw DicomSourceFrameIndex.Failure.invalidLayout
        }
        return data
    }

    public func dataBackedFrame(at frame: Int) async throws -> DicomDataBackedDecodedFrame {
        guard case .decoded(let frame) = try await request(Key(frame: frame, representation: .decoded)) else {
            throw DicomSourceFrameIndex.Failure.invalidLayout
        }
        return frame
    }

    public func frame(at frame: Int) async throws -> DicomDecodedFrame {
        guard case .arrayDecoded(let frame) = try await request(Key(frame: frame, representation: .arrayDecoded)) else {
            throw DicomSourceFrameIndex.Failure.invalidLayout
        }
        return frame
    }

    /// One frame in the stored-sample convention, read at its offset without a Part 10 copy of its pixels (issue
    /// #3111): byte-identical to `frame(at:)` followed by `storedSampleData()`, with the same metadata. Only layouts
    /// for which `index.readsStoredSamplesDirectly` holds; any other throws `DicomSourceFrameIndex.Failure.unsupportedLayout`.
    /// The reader of the collection that carries `fragment`: built once from the collection's codestream, primed
    /// with a first decode so later frames read the decoded collection, and shared by concurrent requests.
    private func collectionReader(fragment: Int, frames: Range<Int>) async throws -> DicomDecodedFrameReader {
        collectionReaderUse.removeAll { $0 == fragment }
        collectionReaderUse.append(fragment)
        let task: Task<DicomDecodedFrameReader, Error>
        if let existing = collectionReaders[fragment] {
            task = existing
        } else {
            let index = self.index
            let source = self.source
            let maximumFrameBytes = limits.maximumFrameBytes
            task = Task.detached {
                let raw = try await index.frameData(at: frames.lowerBound, from: source, maximumFrameBytes: maximumFrameBytes)
                let part10 = try index.collectionPart10Data(frames: frames, rawCollection: raw)
                await source.recordCompatibilityCopy(part10.count)
                let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: part10))
                _ = try await reader.dataBackedFrame(at: 0)
                return reader
            }
            collectionReaders[fragment] = task
            while collectionReaderUse.count > Self.maximumCollectionReaders {
                collectionReaders[collectionReaderUse.removeFirst()] = nil
            }
        }
        do {
            return try await task.value
        } catch {
            if collectionReaders[fragment] == task { collectionReaders[fragment] = nil }
            throw error
        }
    }

    /// One frame of a component collection, carrying its position and the object's frame count.
    private func collectionFrame(_ frame: Int, array: Bool) async throws -> Output {
        let collection = try index.componentCollection(forFrame: frame)
        let reader = try await collectionReader(fragment: collection.fragment, frames: collection.frames)
        let component = frame - collection.frames.lowerBound
        let frameCount = index.frameCount
        if array {
            let decoded = try await reader.frame(at: component)
            return .arrayDecoded(DicomDecodedFrame(index: frame, pixels: decoded.pixels,
                metadata: reader.makeMetadata(width: decoded.metadata.width, height: decoded.metadata.height,
                                              frameCount: frameCount, frameIndex: component,
                                              codestreamPrecision: decoded.metadata.bitsStored,
                                              decodedSampleBits: decoded.metadata.bitsAllocated)))
        }
        let decoded = try await reader.dataBackedFrame(at: component)
        guard decoded.pixels.data.count <= limits.maximumFrameBytes else { throw DicomSourceFrameIndex.Failure.frameLimit }
        return .decoded(DicomDataBackedDecodedFrame(index: frame, pixels: decoded.pixels,
            metadata: reader.makeMetadata(width: decoded.metadata.width, height: decoded.metadata.height,
                                          frameCount: frameCount, frameIndex: component,
                                          codestreamPrecision: decoded.metadata.bitsStored,
                                          decodedSampleBits: decoded.metadata.bitsAllocated)))
    }

    public func storedSampleFrame(at frame: Int) async throws -> DicomStoredSampleFrame {
        guard index.readsStoredSamplesDirectly else {
            throw DicomSourceFrameIndex.Failure.unsupportedLayout("Stored samples are read directly only from native monochrome 8/16-bit frames.")
        }
        guard case .stored(let frame) = try await request(Key(frame: frame, representation: .storedSamples)) else {
            throw DicomSourceFrameIndex.Failure.invalidLayout
        }
        return frame
    }

    public func partialDecodeCapabilities(at frame: Int) async throws -> DicomPartialFrameDecodeCapabilities {
        try Task.checkCancellation()
        guard !closed else { throw DicomByteSource.Failure.closed }
        _ = try index.ranges(forFrame: frame)
        guard DicomJ2KSwiftBackend.qualifiedTransferSyntaxes.contains(index.metadata.transferSyntax.rawValue),
              DicomJ2KSwiftRolloutMode() != .disabled else { return .unavailable }
        guard case .capabilities(let value) = try await request(Key(frame: frame, representation: .capabilities)) else {
            throw DicomSourceFrameIndex.Failure.invalidLayout
        }
        return value
    }

    /// Capabilities plus the tier-2 packet index (bytes per quality layer, issue #2382) of one frame.
    public func partialDecodeCapabilitiesWithQualityIndex(at frame: Int) async throws -> DicomPartialFrameDecodeCapabilities {
        try Task.checkCancellation()
        guard !closed else { throw DicomByteSource.Failure.closed }
        _ = try index.ranges(forFrame: frame)
        guard DicomJ2KSwiftBackend.qualifiedTransferSyntaxes.contains(index.metadata.transferSyntax.rawValue),
              DicomJ2KSwiftRolloutMode() != .disabled else { return .unavailable }
        guard case .qualityIndexedCapabilities(let value) = try await request(Key(frame: frame, representation: .qualityIndexedCapabilities)) else {
            throw DicomSourceFrameIndex.Failure.invalidLayout
        }
        return value
    }

    public func frame(at frame: Int, partial request: DicomPartialFrameDecodeRequest) async throws -> DicomPartialFrameDecodeResult {
        try Task.checkCancellation()
        guard !closed else { throw DicomByteSource.Failure.closed }
        _ = try index.ranges(forFrame: frame)
        guard DicomJ2KSwiftBackend.qualifiedTransferSyntaxes.contains(index.metadata.transferSyntax.rawValue) else {
            throw DicomPartialFrameDecodeError.unsupportedTransferSyntax(index.metadata.transferSyntax.rawValue)
        }
        guard case .partial(let result) = try await self.request(Key(frame: frame, representation: .partial(request))) else {
            throw DicomSourceFrameIndex.Failure.invalidLayout
        }
        return result
    }

    /// Serves one frame representation, sharing a job between concurrent requests for the same key; refuses once
    /// closed or when active requests leave no room within the frame, in-flight byte or consumer limits. Room held
    /// by a cancelled job, whose codec may run to its end all the same, is waited for.
    private func request(_ key: Key) async throws -> Output {
        let frame = key.frame
        try Task.checkCancellation()
        guard !closed else { throw DicomByteSource.Failure.closed }
        guard consumerCount < limits.maximumConsumers else { throw DicomByteSource.Failure.concurrentReadLimit }
        let ranges = try index.ranges(forFrame: frame)
        var bytes = 0
        for range in ranges {
            guard range.count <= limits.maximumFrameBytes - bytes else { throw DicomSourceFrameIndex.Failure.frameLimit }
            bytes += range.count
        }
        let reservation: Int
        let decoded = key.representation.decodesPixels ? try index.decodedByteCount() : 0
        let codecInput = try sharedCodecInput(for: key.representation)
        if key.representation == .raw {
            guard bytes <= limits.maximumInFlightBytes / 2 else { throw DicomSourceFrameIndex.Failure.frameLimit }
            reservation = bytes * 2
        } else {
            guard decoded <= limits.maximumFrameBytes else { throw DicomSourceFrameIndex.Failure.frameLimit }
            // Conservative reservations for owned input, assembly/writer buffers, decoded
            // output and codec scratch. Codec-specific limits remain enforced by the reader.
            // A native frame has no codec: its samples are copied or converted once (issue #4176).
            let decodedCopies = index.nativeLayout == nil ? 8 : 2
            let metadataBytes = codecInput.map(index.codecMetadataBytes) ?? index.frameMetadataBytes
            var remaining = limits.maximumInFlightBytes
            for (size, factor) in [(bytes, 4), (metadataBytes, 4), (decoded, decodedCopies), (8192, 1)] {
                guard size <= remaining / factor else { throw DicomSourceFrameIndex.Failure.frameLimit }
                remaining -= size * factor
            }
            reservation = limits.maximumInFlightBytes - remaining
        }
        while try !admits(key, reservation: reservation) {
            try await waitForRoom()
            try Task.checkCancellation()
            guard !closed else { throw DicomByteSource.Failure.closed }
            guard consumerCount < limits.maximumConsumers else { throw DicomByteSource.Failure.concurrentReadLimit }
        }
        let waiter = UUID()
        return try await withTaskCancellationHandler {
            let result: Output = try await withPriorityEscalation {
                try await withCheckedThrowingContinuation { continuation in
                    if var job = jobs[key] {
                        job.waiters[waiter] = continuation
                        jobs[key] = job
                        sharedRequests += 1
                        job.task.raisePriority(to: Task.currentPriority)
                    } else {
                        let index = self.index
                        let source = self.source
                        let maximumFrameBytes = limits.maximumFrameBytes
                        let admission = memoryAdmission
                        let compressedCapacity = bytes * (key.representation == .raw ? 2 : 4)
                        let memoryRequest = DicomFrameMemoryAdmission.Request(
                            compressedCapacity: compressedCapacity, pixelCapacity: decoded,
                            scratchCapacity: reservation - compressedCapacity - decoded
                        )
                        let task = Task {
                            var result: Result<Output, Error>
                            do {
                                let memory = try await admission?.reserve(memoryRequest)
                                let context = DicomDecodeWorkContext(memory: memory, shadowSession: shadowSession)
                                result = await DicomDecodeWorkContext.$current.withValue(context) {
                                    var result: Result<Output, Error>
                                    do {
                                        try Task.checkCancellation()
                                        if key.representation == .storedSamples {
                                            result = .success(.stored(try await index.storedSampleFrame(
                                                frame: frame, from: source, maximumFrameBytes: maximumFrameBytes)))
                                        } else if index.holdsComponentCollections,
                                                  key.representation == .decoded || key.representation == .arrayDecoded {
                                            result = .success(try await self.collectionFrame(frame, array: key.representation == .arrayDecoded))
                                        } else if index.holdsComponentCollections, key.representation != .raw {
                                            // A collection frame has no single-frame codestream to rewrap or decode partially.
                                            throw DicomSourceFrameIndex.Failure.unsupportedLayout(index.metadata.transferSyntax.rawValue)
                                        } else {
                                            let raw = try await index.frameData(at: frame, from: source, maximumFrameBytes: maximumFrameBytes)
                                            if key.representation == .raw {
                                                if let layout = index.nativeLayout, layout.eightBitSamplesAreWordSwapped {
                                                    var ordered = raw
                                                    for offset in stride(from: 0, to: ordered.count - 1, by: 2) {
                                                        ordered.swapAt(offset, offset + 1)
                                                    }
                                                    let leading = try index.wordSwapLeadingBytes(forFrame: frame)
                                                    result = .success(.bytes(Data(ordered.dropFirst(leading).prefix(layout.bitsPerFrame / 8))))
                                                } else {
                                                    result = .success(.bytes(raw))
                                                }
                                            } else {
                                                let part10: Data
                                                if let codecInput {
                                                    part10 = try index.codecPart10Data(frame: frame, rawFrame: raw, input: codecInput)
                                                } else {
                                                    part10 = try index.part10Data(frame: frame, rawFrame: raw)
                                                }
                                                await source.recordCompatibilityCopy(part10.count)
                                                if key.representation == .decoded {
                                                    let decoded = try await index.decode(frame: frame, part10: part10)
                                                    guard decoded.pixels.data.count <= maximumFrameBytes else { throw DicomSourceFrameIndex.Failure.frameLimit }
                                                    result = .success(.decoded(decoded))
                                                } else if key.representation == .arrayDecoded {
                                                    result = .success(.arrayDecoded(try await index.decodeArray(frame: frame, part10: part10)))
                                                } else if case .partial(let request) = key.representation {
                                                    result = .success(.partial(try await index.decodePartial(frame: frame, part10: part10, request: request)))
                                                } else if key.representation == .capabilities {
                                                    let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: part10))
                                                    result = .success(.capabilities(try await reader.partialDecodeCapabilities(at: 0)))
                                                } else if key.representation == .qualityIndexedCapabilities {
                                                    let reader = try DicomDecodedFrameReader(decoder: DCMDecoder(data: part10))
                                                    result = .success(.qualityIndexedCapabilities(try await reader.partialDecodeCapabilitiesWithQualityIndex(at: 0)))
                                                } else { result = .success(.bytes(part10)) }
                                            }
                                        }
                                        if key.representation.decodesPixels, let memory, case .success(let output) = result {
                                            let owner = try memory.retainOutput(byteCount: output.byteCount)
                                            context.retainOutput(owner)
                                            result = .success(output.retaining(owner))
                                        }
                                        try await source.checkOpen()
                                    } catch { result = .failure(error) }
                                    await context.waitForWorkers()
                                    memory?.finishOperation()
                                    return result
                                }
                            } catch { result = .failure(error) }
                            complete(key: key, result: result)
                        }
                        jobs[key] = Job(task: task, reservedBytes: reservation, waiters: [waiter: continuation])
                        reservedBytes += reservation
                    }
                }
            } onRaise: { raised in
                Task(priority: raised) { await self.raisePriority(ofJob: key, to: raised) }
            }
            try Task.checkCancellation()
            guard !closed else { throw DicomByteSource.Failure.closed }
            return result
        } onCancel: {
            Task { await self.cancel(key: key, waiter: waiter) }
        }
    }

    /// The shared part of the codec inputs for a representation that goes through a codec reader; nil for the source
    /// bytes, the Part 10 artifact, which keeps every element, and the frames read directly or by collection.
    private func sharedCodecInput(for representation: Representation) throws -> DicomSourceFrameIndex.CodecInput? {
        switch representation {
        case .raw, .part10, .storedSamples: return nil
        case .decoded, .arrayDecoded, .partial, .capabilities, .qualityIndexedCapabilities: break
        }
        guard !index.holdsComponentCollections else { return nil }
        if let codecInput { return codecInput }
        let input = try index.makeCodecInput()
        codecInput = input
        codecInputCount += 1
        return input
    }

    /// Whether a request can join a job for `key` or start one now; false when it can once cancelled jobs end.
    /// Throws when the active jobs alone leave no room for it.
    private func admits(_ key: Key, reservation: Int) throws -> Bool {
        if let job = jobs[key], !job.task.isCancelled { return true }
        if jobs[key] == nil, jobs.count < limits.maximumInFlightFrames,
           reservation <= limits.maximumInFlightBytes - reservedBytes { return true }
        let active = jobs.values.filter { !$0.task.isCancelled }
        guard active.count < limits.maximumInFlightFrames,
              reservation <= limits.maximumInFlightBytes - active.reduce(0, { $0 + $1.reservedBytes }) else {
            throw DicomByteSource.Failure.concurrentReadLimit
        }
        return false
    }

    /// Suspends until a job ends, the caller is cancelled or the session closes.
    private func waitForRoom() async throws {
        let waiter = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { roomWaiters[waiter] = $0 }
        } onCancel: {
            Task { await self.cancelRoomWaiter(waiter) }
        }
    }

    private func cancelRoomWaiter(_ waiter: UUID) {
        roomWaiters.removeValue(forKey: waiter)?.resume(throwing: CancellationError())
    }

    /// Lets every request waiting for room look again, or ends them all with `error`.
    private func resumeRoomWaiters(throwing error: Error? = nil) {
        let waiters = roomWaiters.values
        roomWaiters.removeAll()
        for waiter in waiters {
            if let error { waiter.resume(throwing: error) } else { waiter.resume() }
        }
    }

    /// A waiting request rose in priority: the decode it waits for is a task of its own, which would stay behind.
    private func raisePriority(ofJob key: Key, to priority: TaskPriority) {
        jobs[key]?.task.raisePriority(to: priority)
    }

    private func cancel(key: Key, waiter: UUID) {
        guard var job = jobs[key], let continuation = job.waiters.removeValue(forKey: waiter) else { return }
        continuation.resume(throwing: CancellationError())
        if job.waiters.isEmpty { job.task.cancel() }
        // Keep the reservation until the worker actually finishes, even when its
        // transport delays cancellation. New requests cannot overbook those bytes.
        jobs[key] = job
    }

    private func complete(key: Key, result: Result<Output, Error>) {
        guard let job = jobs.removeValue(forKey: key) else { return }
        reservedBytes -= job.reservedBytes
        if case .success(let data) = result {
            let total = materializedBytes.addingReportingOverflow(data.byteCount)
            materializedBytes = total.overflow ? Int.max : total.partialValue
        }
        for waiter in job.waiters.values {
            if closed { waiter.resume(throwing: DicomByteSource.Failure.closed) }
            else { waiter.resume(with: result) }
        }
        resumeRoomWaiters()
    }

    public nonisolated func frames(in range: Range<Int>? = nil) throws -> DicomSourceFrameSequence {
        let selection = range ?? 0..<index.frameCount
        guard selection.lowerBound >= 0, selection.upperBound <= index.frameCount else {
            throw DicomSourceFrameIndex.Failure.invalidLayout
        }
        return DicomSourceFrameSequence(session: self, range: selection)
    }

    /// Closes the session: cancels in-flight jobs and collection readers, fails every waiter with `closed`, then
    /// closes the shadow session and the byte source.
    public func close() async {
        closed = true
        shadowSession.close()
        for (key, var job) in jobs {
            job.task.cancel()
            for waiter in job.waiters.values { waiter.resume(throwing: DicomByteSource.Failure.closed) }
            job.waiters.removeAll()
            jobs[key] = job
        }
        resumeRoomWaiters(throwing: DicomByteSource.Failure.closed)
        for task in collectionReaders.values { task.cancel() }
        collectionReaders.removeAll()
        await DicomShadowExecutor.shared.cancel(session: shadowSession)
        await source.close()
    }
}
