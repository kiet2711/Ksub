import CoreGraphics
import Flutter
import Foundation

struct KsubOcrRoiRect {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    static let defaultSubtitle = KsubOcrRoiRect(x: 0.05, y: 0.62, width: 0.90, height: 0.24)

    init(x: Double, y: Double, width: Double, height: Double) {
        let cx = max(0.0, min(0.95, x))
        let cy = max(0.0, min(0.95, y))
        let cw = max(0.05, min(1.0 - cx, width))
        let ch = max(0.05, min(1.0 - cy, height))
        self.x = cx
        self.y = cy
        self.width = cw
        self.height = ch
    }

    init(from map: [String: Any]?) {
        guard let map = map else {
            self = .defaultSubtitle
            return
        }
        self.init(
            x: (map["x"] as? NSNumber)?.doubleValue ?? 0.05,
            y: (map["y"] as? NSNumber)?.doubleValue ?? 0.62,
            width: (map["width"] as? NSNumber)?.doubleValue ?? 0.90,
            height: (map["height"] as? NSNumber)?.doubleValue ?? 0.24
        )
    }

    func toMap() -> [String: Any] {
        return [
            "x": x,
            "y": y,
            "width": width,
            "height": height,
        ]
    }
}

struct KsubOcrScanConfig {
    let videoPath: String
    let engineId: String
    let fps: Double
    let roi: KsubOcrRoiRect
    let enableFrameDiff: Bool
    let diffThreshold: Double
    let languageMode: String
    let onnxEp: String

    init(from args: [String: Any]) throws {
        guard let videoPath = args["videoPath"] as? String, !videoPath.isEmpty else {
            throw KsubOcrEngineError.invalidArgument("Thiếu đường dẫn video")
        }
        let rawEngineId = (args["engineId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "paddle_v6_tiny"
        self.videoPath = videoPath
        self.engineId = rawEngineId.isEmpty ? "paddle_v6_tiny" : rawEngineId
        let rawFps = (args["fps"] as? NSNumber)?.doubleValue ?? 3.0
        self.fps = max(1.0, min(10.0, rawFps))
        self.roi = KsubOcrRoiRect(from: args["roi"] as? [String: Any])
        self.enableFrameDiff = (args["enableFrameDiff"] as? Bool) ?? true
        let rawDiff = (args["diffThreshold"] as? NSNumber)?.doubleValue ?? 2.5
        self.diffThreshold = max(0.2, min(30.0, rawDiff))
        self.languageMode = (args["languageMode"] as? String) ?? "zh-Hans"
        self.onnxEp = ((args["onnxEp"] as? String) ?? "xnnpack").lowercased()
    }
}

struct KsubOcrFrameSample {
    let timeMs: Int
    let text: String
    let confidence: Float
    let ocrCalled: Bool
}

struct KsubSrtCue {
    let index: Int
    let startMs: Int
    let endMs: Int
    let text: String
    let confidence: Float
    let sampleCount: Int

    func toMap() -> [String: Any] {
        return [
            "index": index,
            "startMs": startMs,
            "endMs": endMs,
            "text": text,
            "confidence": Double(confidence),
            "sampleCount": sampleCount,
        ]
    }
}

struct KsubOcrResult {
    let engineId: String
    let displayName: String
    let activeBackend: String
    let videoDurationMs: Int
    let totalTimeMs: Int
    let modelLoadMs: Int
    let totalFramesSampled: Int
    let ocrCallCount: Int
    let framesSkippedByDiff: Int
    let cueCount: Int
    let avgConfidence: Double
    let srtText: String
    let cues: [KsubSrtCue]

    func toMap() -> [String: Any] {
        return [
            "engineId": engineId,
            "displayName": displayName,
            "activeBackend": activeBackend,
            "videoDurationMs": videoDurationMs,
            "totalTimeMs": totalTimeMs,
            "modelLoadMs": modelLoadMs,
            "totalFramesSampled": totalFramesSampled,
            "ocrCallCount": ocrCallCount,
            "framesSkippedByDiff": framesSkippedByDiff,
            "cueCount": cueCount,
            "avgConfidence": avgConfidence,
            "srtText": srtText,
            "cues": cues.map { $0.toMap() },
        ]
    }
}

enum KsubOcrEngineError: LocalizedError {
    case invalidArgument(String)
    case unsupported(String)
    case modelNotFound(String)
    case inferenceFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidArgument(let msg): return msg
        case .unsupported(let msg): return msg
        case .modelNotFound(let msg): return "Không tìm thấy model OCR: \(msg)"
        case .inferenceFailed(let msg): return msg
        case .cancelled: return "Đã huỷ quét OCR"
        }
    }
}

enum KsubAssetLocator {
    static func resolve(_ flutterAssetPath: String) -> String? {
        let key = FlutterDartProject.lookupKey(forAsset: flutterAssetPath)
        if let path = Bundle.main.path(forResource: key, ofType: nil),
           FileManager.default.fileExists(atPath: path) {
            return path
        }
        let directUrl = Bundle.main.bundleURL.appendingPathComponent(key)
        if FileManager.default.fileExists(atPath: directUrl.path) {
            return directUrl.path
        }
        let appFrameworkAssetUrl = Bundle.main.bundleURL
            .appendingPathComponent("Frameworks/App.framework/flutter_assets")
            .appendingPathComponent(flutterAssetPath)
        if FileManager.default.fileExists(atPath: appFrameworkAssetUrl.path) {
            return appFrameworkAssetUrl.path
        }
        let filename = (flutterAssetPath as NSString).lastPathComponent
        if let fallback = Bundle.main.path(forResource: filename, ofType: nil),
           FileManager.default.fileExists(atPath: fallback) {
            return fallback
        }
        return nil
    }
}
