import Flutter
import Foundation

@objc public final class KsubTinyAsrChannelHandler: NSObject, FlutterStreamHandler {
    private let workerQueue = DispatchQueue(label: "com.ksub.app.tinyasr", qos: .userInitiated)
    private let methodChannel: FlutterMethodChannel
    private let progressChannel: FlutterEventChannel
    private let engine = KsubTinyAsrEngine()

    private let stateLock = NSLock()
    private var isBusy = false
    private var progressSink: FlutterEventSink?

    @objc public init(messenger: FlutterBinaryMessenger) {
        self.methodChannel = FlutterMethodChannel(
            name: "com.ksub.app/tinyasr",
            binaryMessenger: messenger
        )
        self.progressChannel = FlutterEventChannel(
            name: "com.ksub.app/tinyasr_progress",
            binaryMessenger: messenger
        )
        super.init()
        methodChannel.setMethodCallHandler { [weak self] call, result in
            self?.handleMethodCall(call, result: result)
        }
        progressChannel.setStreamHandler(self)
    }

    public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        DispatchQueue.main.async {
            self.progressSink = events
        }
        return nil
    }

    public func onCancel(withArguments arguments: Any?) -> FlutterError? {
        DispatchQueue.main.async {
            self.progressSink = nil
        }
        return nil
    }

    private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "isAvailable":
            result([
                "available": engine.isLinked,
                "version": engine.version,
                "perfCores": engine.perfCores,
            ])

        case "cancel":
            engine.requestCancel()
            result(true)

        case "unloadModels":
            workerQueue.async { [weak self] in
                self?.engine.unloadModels()
                DispatchQueue.main.async { result(true) }
            }

        case "detectLanguage":
            guard let args = call.arguments as? [String: Any],
                  let mediaPath = args["mediaPath"] as? String,
                  let lidPath = args["lidPath"] as? String else {
                result(FlutterError(code: "INVALID_ARGS", message: "Thiếu mediaPath hoặc lidPath", details: nil))
                return
            }
            let vadPath = args["vadPath"] as? String ?? ""
            let candidates = args["candidates"] as? String ?? ""
            let maxSeconds = (args["maxSeconds"] as? NSNumber)?.doubleValue ?? 60.0

            workerQueue.async { [weak self] in
                guard let self = self else { return }
                do {
                    let res = try self.engine.detectLanguage(
                        mediaPath: mediaPath,
                        lidPath: lidPath,
                        vadPath: vadPath,
                        candidates: candidates,
                        maxSeconds: maxSeconds
                    )
                    DispatchQueue.main.async { result(res) }
                } catch KsubTinyAsrError.cancelled {
                    DispatchQueue.main.async {
                        result(FlutterError(code: "CANCELLED", message: "Đã huỷ nhận diện ngôn ngữ", details: nil))
                    }
                } catch KsubTinyAsrError.unavailable(let msg) {
                    DispatchQueue.main.async {
                        result(FlutterError(code: "UNAVAILABLE", message: msg, details: nil))
                    }
                } catch {
                    DispatchQueue.main.async {
                        result(FlutterError(code: "LID_FAILED", message: error.localizedDescription, details: nil))
                    }
                }
            }

        case "transcribeFile":
            guard let args = call.arguments as? [String: Any],
                  let mediaPath = args["mediaPath"] as? String,
                  let asrPath = args["asrPath"] as? String,
                  let vadPath = args["vadPath"] as? String,
                  let language = args["language"] as? String else {
                result(FlutterError(code: "INVALID_ARGS", message: "Thiếu tham số transcribeFile", details: nil))
                return
            }
            let beam = (args["beam"] as? NSNumber)?.intValue ?? 4
            let contextTitle = args["contextTitle"] as? String
            let contextDescription = args["contextDescription"] as? String
            let contextCaption = args["contextCaption"] as? String

            stateLock.lock()
            let alreadyBusy = isBusy
            if !alreadyBusy { isBusy = true }
            stateLock.unlock()

            if alreadyBusy {
                result(FlutterError(code: "BUSY", message: "Đang có một tác vụ TinyASR chạy", details: nil))
                return
            }

            workerQueue.async { [weak self] in
                guard let self = self else { return }
                defer {
                    self.stateLock.lock()
                    self.isBusy = false
                    self.stateLock.unlock()
                }
                do {
                    let res = try self.engine.transcribeFile(
                        mediaPath: mediaPath,
                        asrPath: asrPath,
                        vadPath: vadPath,
                        language: language,
                        beam: beam,
                        contextTitle: contextTitle,
                        contextDescription: contextDescription,
                        contextCaption: contextCaption
                    ) { progressMap in
                        DispatchQueue.main.async {
                            self.progressSink?(progressMap)
                        }
                    }
                    DispatchQueue.main.async { result(res) }
                } catch KsubTinyAsrError.cancelled {
                    DispatchQueue.main.async {
                        result(FlutterError(code: "CANCELLED", message: "Đã huỷ tác vụ TinyASR", details: nil))
                    }
                } catch KsubTinyAsrError.unavailable(let msg) {
                    DispatchQueue.main.async {
                        result(FlutterError(code: "UNAVAILABLE", message: msg, details: nil))
                    }
                } catch {
                    DispatchQueue.main.async {
                        result(FlutterError(code: "ASR_FAILED", message: error.localizedDescription, details: nil))
                    }
                }
            }

        default:
            result(FlutterMethodNotImplemented)
        }
    }
}
