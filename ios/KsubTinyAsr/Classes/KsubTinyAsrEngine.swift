import AVFoundation
import CoreMedia
import Foundation

public enum KsubTinyAsrError: LocalizedError {
    case unavailable(String)
    case invalidArguments(String)
    case cancelled
    case audioReadFailed(String)
    case engineFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let msg): return msg
        case .invalidArguments(let msg): return msg
        case .cancelled: return "Đã huỷ tác vụ TinyASR"
        case .audioReadFailed(let msg): return msg
        case .engineFailed(let msg): return msg
        }
    }
}

public final class KsubTinyAsrEngine {
    private static let sampleRate: Double = 16000.0
    private static let pcmOutputSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: 16000,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ]

    private let modelLock = NSLock()
    private var cachedModelsPtr: UnsafeMutableRawPointer?
    private var cachedAsrPath: String = ""
    private var cachedVadPath: String = ""

    private var cachedLidPtr: UnsafeMutableRawPointer?
    private var cachedLidPath: String = ""
    private var cachedLidVadPath: String = ""

    private let cancelLock = NSLock()
    private var isCancelRequested: Bool = false

    public init() {}

    deinit {
        unloadModels()
    }

    public var isLinked: Bool {
        ksub_tinyasr_is_linked() == 1
    }

    public var version: Int {
        Int(ksub_tinyasr_version())
    }

    public var perfCores: Int {
        Int(ksub_tinyasr_perf_cores())
    }

    public func requestCancel() {
        cancelLock.lock()
        isCancelRequested = true
        cancelLock.unlock()
    }

    private func resetCancel() {
        cancelLock.lock()
        isCancelRequested = false
        cancelLock.unlock()
    }

    private func checkCancelled() throws {
        cancelLock.lock()
        let cancelled = isCancelRequested
        cancelLock.unlock()
        if cancelled {
            throw KsubTinyAsrError.cancelled
        }
    }

    public func unloadModels() {
        modelLock.lock()
        defer { modelLock.unlock() }
        if let ptr = cachedModelsPtr {
            ksub_tinyasr_free(ptr)
            cachedModelsPtr = nil
            cachedAsrPath = ""
            cachedVadPath = ""
        }
        if let lid = cachedLidPtr {
            ksub_tinylid_free(lid)
            cachedLidPtr = nil
            cachedLidPath = ""
            cachedLidVadPath = ""
        }
    }

    private func resolveModels(asrPath: String, vadPath: String) throws -> UnsafeMutableRawPointer {
        modelLock.lock()
        defer { modelLock.unlock() }

        if let existing = cachedModelsPtr, cachedAsrPath == asrPath, cachedVadPath == vadPath {
            return existing
        }
        if let old = cachedModelsPtr {
            ksub_tinyasr_free(old)
            cachedModelsPtr = nil
            cachedAsrPath = ""
            cachedVadPath = ""
        }

        var errBuf = [CChar](repeating: 0, count: 512)
        let errLen = errBuf.count
        let loaded = asrPath.withCString { asrC in
            vadPath.withCString { vadC in
                ksub_tinyasr_load_file(asrC, vadC, &errBuf, errLen)
            }
        }
        guard let ptr = loaded else {
            let reason = String(cString: errBuf)
            throw KsubTinyAsrError.engineFailed(
                reason.isEmpty ? "Không nạp được model TinyASR" : reason
            )
        }
        cachedModelsPtr = ptr
        cachedAsrPath = asrPath
        cachedVadPath = vadPath
        return ptr
    }

    private func resolveLid(lidPath: String, vadPath: String) throws -> UnsafeMutableRawPointer {
        modelLock.lock()
        defer { modelLock.unlock() }

        if let existing = cachedLidPtr, cachedLidPath == lidPath, cachedLidVadPath == vadPath {
            return existing
        }
        if let old = cachedLidPtr {
            ksub_tinylid_free(old)
            cachedLidPtr = nil
            cachedLidPath = ""
            cachedLidVadPath = ""
        }

        var errBuf = [CChar](repeating: 0, count: 512)
        let errLen = errBuf.count
        let loaded = lidPath.withCString { lidC in
            vadPath.withCString { vadC in
                ksub_tinylid_load_file(lidC, vadC, &errBuf, errLen)
            }
        }
        guard let ptr = loaded else {
            let reason = String(cString: errBuf)
            throw KsubTinyAsrError.engineFailed(
                reason.isEmpty ? "Không nạp được model tinylid" : reason
            )
        }
        cachedLidPtr = ptr
        cachedLidPath = lidPath
        cachedLidVadPath = vadPath
        return ptr
    }

    public func detectLanguage(
        mediaPath: String,
        lidPath: String,
        vadPath: String,
        candidates: String,
        maxSeconds: Double = 60.0
    ) throws -> [String: Any] {
        guard isLinked else {
            throw KsubTinyAsrError.unavailable(
                "libtinyasr.a chưa được gắn trong bản build iOS hiện tại."
            )
        }
        resetCancel()

        let lidPtr = try resolveLid(lidPath: lidPath, vadPath: vadPath)
        let maxSamples = max(16000, Int(maxSeconds * Self.sampleRate))
        var samples = [Float]()
        samples.reserveCapacity(min(maxSamples, 480_000))

        let _ = try streamFloat32Pcm(mediaPath: mediaPath) { chunkPtr, count, _ in
            try self.checkCancelled()
            let remain = maxSamples - samples.count
            if remain <= 0 {
                return false
            }
            let take = min(remain, count)
            samples.append(contentsOf: UnsafeBufferPointer(start: chunkPtr, count: take))
            return samples.count < maxSamples
        }

        try checkCancelled()
        if samples.isEmpty {
            return [
                "detected": false,
                "language": "",
                "confidence": 0.0,
            ]
        }

        var langOut = [CChar](repeating: 0, count: 64)
        let langLen = langOut.count
        var prob: Float = 0.0
        let status: Int32 = samples.withUnsafeBufferPointer { buf in
            candidates.withCString { candC in
                ksub_tinylid_detect(
                    lidPtr,
                    buf.baseAddress,
                    buf.count,
                    candC,
                    &langOut,
                    langLen,
                    &prob
                )
            }
        }

        if status == 1 {
            return [
                "detected": true,
                "language": String(cString: langOut),
                "confidence": Double(prob),
            ]
        }
        return [
            "detected": false,
            "language": "",
            "confidence": 0.0,
        ]
    }

    public func transcribeFile(
        mediaPath: String,
        asrPath: String,
        vadPath: String,
        language: String,
        beam: Int,
        contextTitle: String?,
        contextDescription: String?,
        contextCaption: String?,
        onProgress: @escaping ([String: Any]) -> Void
    ) throws -> [String: Any] {
        guard isLinked else {
            throw KsubTinyAsrError.unavailable(
                "libtinyasr.a chưa được gắn trong bản build iOS hiện tại."
            )
        }
        resetCancel()
        let startWall = Date()

        onProgress([
            "stage": "loading_model",
            "progress": 0.02,
            "positionSec": 0.0,
            "durationSec": 0.0,
            "wordCount": 0,
            "language": language,
        ])

        let modelsPtr = try resolveModels(asrPath: asrPath, vadPath: vadPath)
        try checkCancelled()

        var errBuf = [CChar](repeating: 0, count: 512)
        let errLen = errBuf.count
        let safeBeam = UInt32(max(1, min(8, beam)))
        let filePtrOpt = language.withCString { langC in
            ksub_tinyasr_file_new(modelsPtr, langC, safeBeam, &errBuf, errLen)
        }
        guard let filePtr = filePtrOpt else {
            let reason = String(cString: errBuf)
            throw KsubTinyAsrError.engineFailed(
                reason.isEmpty ? "Không khởi tạo được phiên nhận diện TinyASR" : reason
            )
        }
        defer { ksub_tinyasr_file_free(filePtr) }

        let resolvedLang = ksub_tinyasr_file_lang(filePtr).map { String(cString: $0) } ?? language

        let cleanTitle = contextTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanDesc = contextDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanCap = contextCaption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !cleanTitle.isEmpty || !cleanDesc.isEmpty || !cleanCap.isEmpty {
            cleanTitle.withCString { tC in
                cleanDesc.withCString { dC in
                    cleanCap.withCString { cC in
                        ksub_tinyasr_file_set_context(filePtr, tC, dC, cC, 0.0)
                    }
                }
            }
        }

        var words = [[String: Any]]()
        var lastEmitAt = Date.distantPast
        var totalSamplesPushed: Int64 = 0
        var knownDurationSec: Double = 0.0

        func drainPieces(forceProgress: Bool = false) throws {
            while let rawC = ksub_tinyasr_file_next(filePtr) {
                try checkCancelled()
                let jsonStr = String(cString: rawC)
                if let data = jsonStr.data(using: .utf8),
                   let parsed = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                    words.append(contentsOf: parsed)
                }
                let now = Date()
                if forceProgress || now.timeIntervalSince(lastEmitAt) >= 0.15 {
                    lastEmitAt = now
                    let posSec = max(0.0, Double(ksub_tinyasr_file_position(filePtr)))
                    let estDur = max(knownDurationSec, Double(totalSamplesPushed) / Self.sampleRate)
                    let frac: Double
                    if estDur > 0.05 {
                        frac = min(0.98, max(0.04, posSec / estDur))
                    } else {
                        let p = Double(ksub_tinyasr_file_progress(filePtr))
                        frac = p >= 0 ? min(0.98, max(0.04, p)) : 0.05
                    }
                    onProgress([
                        "stage": "transcribing",
                        "progress": frac,
                        "positionSec": posSec,
                        "durationSec": estDur,
                        "wordCount": words.count,
                        "language": resolvedLang,
                    ])
                }
            }
        }

        let pushBatchTarget = 16_000 // 1 giây audio mỗi lần push để giữ vòng phản hồi mượt
        var batchBuffer = [Float]()
        batchBuffer.reserveCapacity(pushBatchTarget * 2)

        let detectedDur = try streamFloat32Pcm(mediaPath: mediaPath) { chunkPtr, count, totalDur in
            try self.checkCancelled()
            if totalDur > 0 {
                knownDurationSec = totalDur
            }
            batchBuffer.append(contentsOf: UnsafeBufferPointer(start: chunkPtr, count: count))
            if batchBuffer.count >= pushBatchTarget {
                batchBuffer.withUnsafeBufferPointer { buf in
                    if let base = buf.baseAddress, buf.count > 0 {
                        ksub_tinyasr_file_push(filePtr, base, buf.count)
                        totalSamplesPushed += Int64(buf.count)
                    }
                }
                batchBuffer.removeAll(keepingCapacity: true)
                try drainPieces()
            }
            return true
        }
        if detectedDur > 0 {
            knownDurationSec = detectedDur
        }

        try checkCancelled()
        if !batchBuffer.isEmpty {
            batchBuffer.withUnsafeBufferPointer { buf in
                if let base = buf.baseAddress, buf.count > 0 {
                    ksub_tinyasr_file_push(filePtr, base, buf.count)
                    totalSamplesPushed += Int64(buf.count)
                }
            }
            batchBuffer.removeAll(keepingCapacity: false)
        }

        ksub_tinyasr_file_finish(filePtr)
        try drainPieces(forceProgress: true)

        let finalDuration = max(knownDurationSec, Double(totalSamplesPushed) / Self.sampleRate)
        let elapsedMs = Int(Date().timeIntervalSince(startWall) * 1000.0)
        onProgress([
            "stage": "done",
            "progress": 1.0,
            "positionSec": finalDuration,
            "durationSec": finalDuration,
            "wordCount": words.count,
            "language": resolvedLang,
        ])

        return [
            "words": words,
            "language": resolvedLang,
            "durationSec": finalDuration,
            "elapsedMs": elapsedMs,
            "perfCores": perfCores,
        ]
    }

    @discardableResult
    private func streamFloat32Pcm(
        mediaPath: String,
        onChunk: (UnsafePointer<Float>, Int, Double) throws -> Bool
    ) throws -> Double {
        let url = URL(fileURLWithPath: mediaPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw KsubTinyAsrError.audioReadFailed("Không tìm thấy tệp media cục bộ: \(mediaPath)")
        }

        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }

        let asset = AVURLAsset(url: url)
        let durationSecRaw = CMTimeGetSeconds(asset.duration)
        let durationSec = durationSecRaw.isFinite && durationSecRaw > 0 ? durationSecRaw : 0.0

        let audioTracks = asset.tracks(withMediaType: .audio)
        guard let audioTrack = audioTracks.first else {
            throw KsubTinyAsrError.audioReadFailed("Tệp không có track âm thanh để nhận diện.")
        }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw KsubTinyAsrError.audioReadFailed("Không tạo được AVAssetReader: \(error.localizedDescription)")
        }

        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: Self.pcmOutputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw KsubTinyAsrError.audioReadFailed("Không thể cấu hình giải mã PCM 16kHz Float32.")
        }
        reader.add(output)

        guard reader.startReading() else {
            let msg = reader.error?.localizedDescription ?? "AVAssetReader startReading thất bại"
            throw KsubTinyAsrError.audioReadFailed(msg)
        }
        defer {
            if reader.status == .reading {
                reader.cancelReading()
            }
        }

        var scratch = [Float]()

        while reader.status == .reading {
            try checkCancelled()
            guard let sampleBuffer = output.copyNextSampleBuffer() else {
                break
            }
            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else {
                continue
            }
            let byteLength = CMBlockBufferGetDataLength(blockBuffer)
            let floatCount = byteLength / MemoryLayout<Float>.size
            if floatCount <= 0 {
                continue
            }

            var lengthAtOffset: Int = 0
            var totalLength: Int = 0
            var dataPointer: UnsafeMutablePointer<Int8>?
            let status = CMBlockBufferGetDataPointer(
                blockBuffer,
                atOffset: 0,
                lengthAtOffsetOut: &lengthAtOffset,
                totalLengthOut: &totalLength,
                dataPointerOut: &dataPointer
            )

            var shouldContinue = true
            if status == kCMBlockBufferNoErr,
               lengthAtOffset == totalLength,
               let rawPtr = dataPointer,
               Int(bitPattern: rawPtr) % MemoryLayout<Float>.alignment == 0 {
                let floatPtr = UnsafeRawPointer(rawPtr).assumingMemoryBound(to: Float.self)
                shouldContinue = try onChunk(floatPtr, floatCount, durationSec)
            } else {
                if scratch.count < floatCount {
                    scratch = [Float](repeating: 0.0, count: floatCount)
                }
                let copyStatus: OSStatus = scratch.withUnsafeMutableBytes { rawBuf in
                    guard let base = rawBuf.baseAddress else { return -1 }
                    return CMBlockBufferCopyDataBytes(
                        blockBuffer,
                        atOffset: 0,
                        dataLength: floatCount * MemoryLayout<Float>.size,
                        destination: base
                    )
                }
                if copyStatus == kCMBlockBufferNoErr {
                    shouldContinue = try scratch.withUnsafeBufferPointer { buf in
                        guard let base = buf.baseAddress else { return true }
                        return try onChunk(base, floatCount, durationSec)
                    }
                }
            }

            if !shouldContinue {
                reader.cancelReading()
                break
            }
        }

        if reader.status == .failed, let err = reader.error {
            throw KsubTinyAsrError.audioReadFailed("Lỗi giải mã âm thanh: \(err.localizedDescription)")
        }

        return durationSec
    }
}
