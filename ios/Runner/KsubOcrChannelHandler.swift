import Flutter
import Foundation

final class KsubOcrChannelHandler: NSObject, FlutterStreamHandler {
    private let workerQueue = DispatchQueue(label: "com.ksub.app.ocr", qos: .userInitiated)
    private let previewQueue = DispatchQueue(label: "com.ksub.app.ocr.preview", qos: .utility)
    private let methodChannel: FlutterMethodChannel
    private let progressChannel: FlutterEventChannel

    private var cachedEngines: [String: KsubPaddleOcrEngine] = [:]
    private let stateLock = NSLock()
    private var activeScanner: KsubVideoFrameScanner?
    private var isScanning = false
    private var progressSink: FlutterEventSink?

    init(messenger: FlutterBinaryMessenger) {
        self.methodChannel = FlutterMethodChannel(
            name: "com.ksub.app/ocr",
            binaryMessenger: messenger
        )
        self.progressChannel = FlutterEventChannel(
            name: "com.ksub.app/ocr_progress",
            binaryMessenger: messenger
        )
        super.init()
        methodChannel.setMethodCallHandler { [weak self] call, result in
            self?.handleMethodCall(call, result: result)
        }
        progressChannel.setStreamHandler(self)
    }

    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        DispatchQueue.main.async {
            self.progressSink = events
        }
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        DispatchQueue.main.async {
            self.progressSink = nil
        }
        return nil
    }

    private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "scanVideo":
            guard let args = call.arguments as? [String: Any] else {
                result(FlutterError(code: "INVALID_ARGS", message: "Thiếu cấu hình OCR", details: nil))
                return
            }
            let config: KsubOcrScanConfig
            do {
                config = try KsubOcrScanConfig(from: args)
            } catch {
                result(FlutterError(code: "INVALID_ARGS", message: error.localizedDescription, details: nil))
                return
            }

            stateLock.lock()
            let alreadyRunning = isScanning
            if !alreadyRunning {
                isScanning = true
            }
            stateLock.unlock()

            if alreadyRunning {
                result(FlutterError(code: "BUSY", message: "Đang có tác vụ OCR chạy", details: nil))
                return
            }

            let scanner = KsubVideoFrameScanner()
            stateLock.lock()
            activeScanner = scanner
            stateLock.unlock()

            workerQueue.async { [weak self] in
                guard let self = self else { return }
                defer {
                    self.stateLock.lock()
                    self.isScanning = false
                    self.activeScanner = nil
                    self.stateLock.unlock()
                }
                do {
                    let engine = self.resolveEngine(engineId: config.engineId, ep: config.onnxEp)
                    let ocrResult = try scanner.scan(config: config, engine: engine) { progressMap in
                        DispatchQueue.main.async {
                            self.progressSink?(progressMap)
                        }
                    }
                    let map = ocrResult.toMap()
                    DispatchQueue.main.async { result(map) }
                } catch KsubOcrEngineError.cancelled {
                    DispatchQueue.main.async {
                        result(FlutterError(code: "CANCELLED", message: "Đã huỷ quét OCR", details: nil))
                    }
                } catch {
                    DispatchQueue.main.async {
                        result(FlutterError(code: "OCR_FAILED", message: error.localizedDescription, details: nil))
                    }
                }
            }

        case "cancelScan":
            stateLock.lock()
            let scanner = activeScanner
            stateLock.unlock()
            scanner?.cancel()
            result(true)

        case "extractFrame":
            guard let args = call.arguments as? [String: Any],
                  let videoPath = args["videoPath"] as? String else {
                result(FlutterError(code: "INVALID_ARGS", message: "Thiếu videoPath", details: nil))
                return
            }
            let timeMs = (args["timeMs"] as? NSNumber)?.intValue ?? 3000
            previewQueue.async {
                do {
                    let payload = try KsubVideoFrameScanner.probeAndExtractFrame(videoPath: videoPath, timeMs: timeMs)
                    DispatchQueue.main.async { result(payload) }
                } catch {
                    DispatchQueue.main.async {
                        result(FlutterError(code: "EXTRACT_FAILED", message: error.localizedDescription, details: nil))
                    }
                }
            }

        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func resolveEngine(engineId: String, ep: String) -> KsubPaddleOcrEngine {
        let variant = KsubPaddleOcrEngine.Variant(engineId: engineId)
        let normalizedEp = ["xnnpack", "coreml", "cpu"].contains(ep.lowercased()) ? ep.lowercased() : "xnnpack"
        let cacheKey = "\(variant.engineId)|\(normalizedEp)"
        if let existing = cachedEngines[cacheKey] {
            return existing
        }
        let created = KsubPaddleOcrEngine(variant: variant, epName: normalizedEp)
        cachedEngines[cacheKey] = created
        return created
    }
}
