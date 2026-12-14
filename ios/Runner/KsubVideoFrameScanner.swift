import AVFoundation
import CoreImage
import CoreVideo
import Flutter
import Foundation
import UIKit

final class KsubVideoFrameScanner {
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let cancelLock = NSLock()
    private var _isCancelled = false

    func cancel() {
        cancelLock.lock()
        _isCancelled = true
        cancelLock.unlock()
    }

    func resetCancel() {
        cancelLock.lock()
        _isCancelled = false
        cancelLock.unlock()
    }

    var isCancelled: Bool {
        cancelLock.lock()
        defer { cancelLock.unlock() }
        return _isCancelled
    }

    static func probeAndExtractFrame(videoPath: String, timeMs: Int) throws -> [String: Any] {
        let url = URL(fileURLWithPath: videoPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw KsubOcrEngineError.invalidArgument("Không tìm thấy file video tại \(videoPath)")
        }

        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let durationSec = CMTimeGetSeconds(asset.duration)
        let durationMs = durationSec.isFinite && durationSec > 0 ? Int((durationSec * 1000.0).rounded()) : 0

        guard let videoTrack = asset.tracks(withMediaType: .video).first else {
            throw KsubOcrEngineError.invalidArgument("Video không có video track")
        }

        let naturalSize = videoTrack.naturalSize
        let transformedRect = CGRect(origin: .zero, size: naturalSize).applying(videoTrack.preferredTransform)
        let displayW = Int(abs(transformedRect.width).rounded())
        let displayH = Int(abs(transformedRect.height).rounded())
        let nominalFps = Double(videoTrack.nominalFrameRate)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(value: 80, timescale: 1000)
        generator.requestedTimeToleranceAfter = CMTime(value: 80, timescale: 1000)
        generator.maximumSize = CGSize(width: 960, height: 960)

        let safeTimeMs = max(0, min(max(0, durationMs - 40), timeMs))
        let targetTime = CMTime(value: Int64(safeTimeMs), timescale: 1000)
        let cgImage = try generator.copyCGImage(at: targetTime, actualTime: nil)
        let uiImage = UIImage(cgImage: cgImage)
        guard let jpegData = uiImage.jpegData(compressionQuality: 0.85) else {
            throw KsubOcrEngineError.inferenceFailed("Không thể nén ảnh preview JPEG")
        }

        return [
            "durationMs": durationMs,
            "width": displayW,
            "height": displayH,
            "fps": nominalFps > 0 ? nominalFps : 30.0,
            "timeMs": safeTimeMs,
            "jpegBytes": FlutterStandardTypedData(bytes: jpegData),
        ]
    }

    func scan(
        config: KsubOcrScanConfig,
        engine: KsubPaddleOcrEngine,
        onProgress: @escaping ([String: Any]) -> Void
    ) throws -> KsubOcrResult {
        let totalStart = DispatchTime.now().uptimeNanoseconds

        let loadMs = try engine.loadModelIfNeeded()
        if isCancelled { throw KsubOcrEngineError.cancelled }

        let url = URL(fileURLWithPath: config.videoPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw KsubOcrEngineError.invalidArgument("File video không tồn tại")
        }

        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let videoTrack = asset.tracks(withMediaType: .video).first else {
            throw KsubOcrEngineError.invalidArgument("Video không có video track")
        }

        let durationSec = CMTimeGetSeconds(asset.duration)
        let durationMs = durationSec.isFinite && durationSec > 0 ? Int((durationSec * 1000.0).rounded()) : 0
        let stepMs = max(100, Int((1000.0 / config.fps).rounded()))
        let estimatedTotalFrames = max(1, durationMs / stepMs)

        let reader = try AVAssetReader(asset: asset)
        let outputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ]
        let trackOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: outputSettings)
        trackOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(trackOutput) else {
            throw KsubOcrEngineError.inferenceFailed("Không thể gắn AVAssetReaderTrackOutput")
        }
        reader.add(trackOutput)

        guard reader.startReading() else {
            throw reader.error ?? KsubOcrEngineError.inferenceFailed("Không thể bắt đầu đọc video")
        }

        let preferredTransform = videoTrack.preferredTransform

        var nextSampleMs = 0
        var totalFramesSampled = 0
        var ocrCallCount = 0
        var framesSkippedByDiff = 0

        var confSum: Double = 0
        var lastThumb: [UInt8]?
        var lastOcrCallMs = -10_000
        var lastText = ""
        var lastConfidence: Float = 0
        var samples: [KsubOcrFrameSample] = []

        while reader.status == .reading {
            if isCancelled {
                reader.cancelReading()
                throw KsubOcrEngineError.cancelled
            }

            var loopReachedEnd = false
            var loopError: Error?

            autoreleasepool {
                guard let sampleBuffer = trackOutput.copyNextSampleBuffer() else {
                    loopReachedEnd = true
                    return
                }
                let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
                let ptsMs = Int((CMTimeGetSeconds(pts) * 1000.0).rounded())
                if ptsMs < nextSampleMs {
                    return
                }

                guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                    return
                }

                guard let roiCgImage = cropRoiCGImage(
                    from: pixelBuffer,
                    preferredTransform: preferredTransform,
                    roi: config.roi
                ) else {
                    return
                }

                while nextSampleMs <= ptsMs {
                    nextSampleMs += stepMs
                }

                totalFramesSampled += 1

                let forceIntervalMs = 1200
                let currentThumb = config.enableFrameDiff ? makeGrayThumb96x32(from: roiCgImage) : nil
                var shouldRunOcr = true

                if config.enableFrameDiff,
                   let prevThumb = lastThumb,
                   let currThumb = currentThumb,
                   (ptsMs - lastOcrCallMs) < forceIntervalMs {
                    let (mad, maxBlockMad) = computeThumbDiff(prev: prevThumb, curr: currThumb)
                    if mad < config.diffThreshold && maxBlockMad < config.diffThreshold * 2.4 {
                        shouldRunOcr = false
                    }
                }

                let text: String
                let conf: Float
                if shouldRunOcr {
                    do {
                        let result = try engine.recognize(cgImage: roiCgImage)
                        text = result.text
                        conf = result.confidence
                    } catch {
                        loopError = error
                        return
                    }

                    ocrCallCount += 1
                    lastOcrCallMs = ptsMs
                    lastText = text
                    lastConfidence = conf
                    lastThumb = currentThumb
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        confSum += Double(conf)
                    }
                } else {
                    framesSkippedByDiff += 1
                    text = lastText
                    conf = lastConfidence
                }

                samples.append(KsubOcrFrameSample(
                    timeMs: ptsMs,
                    text: text,
                    confidence: conf,
                    ocrCalled: shouldRunOcr
                ))

                let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds - totalStart) / 1_000_000)
                if totalFramesSampled % 2 == 1 || shouldRunOcr {
                    onProgress([
                        "engineId": config.engineId,
                        "displayName": "\(engine.displayName) (\(engine.activeBackend))",
                        "currentFrame": totalFramesSampled,
                        "totalFrames": max(totalFramesSampled, estimatedTotalFrames),
                        "ocrCalls": ocrCallCount,
                        "skipped": framesSkippedByDiff,
                        "elapsedMs": elapsedMs,
                        "liveText": KsubSrtAssembler.normalizeDisplayText(text),
                    ])
                }
            }

            if let loopError = loopError {
                reader.cancelReading()
                throw loopError
            }
            if loopReachedEnd {
                break
            }
        }

        if isCancelled {
            throw KsubOcrEngineError.cancelled
        }

        let assembled = KsubSrtAssembler.assemble(
            samples: samples,
            stepMs: stepMs,
            videoDurationMs: durationMs
        )

        let totalEnd = DispatchTime.now().uptimeNanoseconds
        let totalTimeMs = Int((totalEnd - totalStart) / 1_000_000)
        let nonEmptyOcrCalls = samples.filter { $0.ocrCalled && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
        let avgConfidence = nonEmptyOcrCalls > 0 ? confSum / Double(nonEmptyOcrCalls) : 0.0

        return KsubOcrResult(
            engineId: config.engineId,
            displayName: engine.displayName,
            activeBackend: engine.activeBackend,
            videoDurationMs: durationMs,
            totalTimeMs: totalTimeMs,
            modelLoadMs: loadMs,
            totalFramesSampled: totalFramesSampled,
            ocrCallCount: ocrCallCount,
            framesSkippedByDiff: framesSkippedByDiff,
            cueCount: assembled.cues.count,
            avgConfidence: avgConfidence,
            srtText: assembled.srtText,
            cues: assembled.cues
        )
    }

    private func cropRoiCGImage(
        from pixelBuffer: CVPixelBuffer,
        preferredTransform: CGAffineTransform,
        roi: KsubOcrRoiRect
    ) -> CGImage? {
        var ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        if !preferredTransform.isIdentity {
            ciImage = ciImage.transformed(by: preferredTransform)
        }
        let extent = ciImage.extent
        guard extent.width > 16, extent.height > 16 else { return nil }

        if extent.origin.x != 0 || extent.origin.y != 0 {
            ciImage = ciImage.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
        }

        let fullW = extent.width
        let fullH = extent.height

        let cropX = (fullW * roi.x).rounded(.down)
        let cropY = (fullH * (1.0 - roi.y - roi.height)).rounded(.down)
        let cropW = max(16.0, (fullW * roi.width).rounded())
        let cropH = max(16.0, (fullH * roi.height).rounded())

        let cropRect = CGRect(x: cropX, y: cropY, width: cropW, height: cropH)
            .intersection(CGRect(x: 0, y: 0, width: fullW, height: fullH))
        guard !cropRect.isEmpty, cropRect.width >= 16, cropRect.height >= 16 else {
            return nil
        }

        let cropped = ciImage.cropped(to: cropRect)
        return ciContext.createCGImage(cropped, from: cropRect)
    }

    private func makeGrayThumb96x32(from image: CGImage) -> [UInt8]? {
        let w = 96
        let h = 32
        var buf = [UInt8](repeating: 0, count: w * h)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &buf,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return buf
    }

    private func computeThumbDiff(prev: [UInt8], curr: [UInt8]) -> (mad: Double, maxBlockMad: Double) {
        let count = min(prev.count, curr.count)
        guard count == 96 * 32 else { return (999.0, 999.0) }

        var totalDiff = 0
        var blockDiffs = [Int](repeating: 0, count: 12)
        for y in 0..<32 {
            let rowOffset = y * 96
            for x in 0..<96 {
                let idx = rowOffset + x
                let d = abs(Int(curr[idx]) - Int(prev[idx]))
                totalDiff += d
                blockDiffs[x / 8] += d
            }
        }

        let mad = Double(totalDiff) / Double(count)
        let pixelsPerBlock = 8 * 32
        let maxBlock = Double(blockDiffs.max() ?? totalDiff) / Double(pixelsPerBlock)
        return (mad, maxBlock)
    }
}
