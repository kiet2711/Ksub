import Flutter
import UIKit
import AVFoundation
import UserNotifications
import VideoToolbox
import KsubTinyAsr

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let pcmQueue = DispatchQueue(label: "com.ksub.app.pcm")
  private var pcmSessions: [String: IosPcmStreamSession] = [:]
  private var livePcmPlayer: IosLivePcmPlayer?
  private var iosTtsPool: IosTtsAudioPool?
  private var ocrChannelHandler: KsubOcrChannelHandler?
  private var appleTranslationHandler: KsubAppleTranslationHandler?
  private var tinyAsrHandler: KsubTinyAsrChannelHandler?
  private let notificationDelegate = KsubNotificationDelegate()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    configurePlaybackAudioSession()
    UNUserNotificationCenter.current().delegate = notificationDelegate
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func applicationDidBecomeActive(_ application: UIApplication) {
    super.applicationDidBecomeActive(application)
    configurePlaybackAudioSession()
    livePcmPlayer?.resumeIfNeeded()
    iosTtsPool?.recoverAllIfNeeded()
  }

  private func configurePlaybackAudioSession() {
    let session = AVAudioSession.sharedInstance()
    do {
      // .allowBluetooth không hợp lệ với .playback (gây lỗi OSStatus -50 khiến cả session không active).
      // Dùng .playback + .mixWithOthers để tự phát qua loa/Bluetooth và hòa trộn ổn định với video.
      try session.setCategory(
        .playback,
        mode: .default,
        options: [.mixWithOthers]
      )
      try session.setActive(true)
    } catch {
      print("Failed to configure AVAudioSession: \(error)")
    }
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "KsubMediaPlugin") else {
      return
    }
    let mediaChannel = FlutterMethodChannel(name: "com.ksub.app/media",
                                            binaryMessenger: registrar.messenger())
    mediaChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "probeMedia":
        guard let args = call.arguments as? [String: Any],
              let mediaPath = args["mediaPath"] as? String,
              let mediaUrl = self.makeMediaUrl(mediaPath) else {
          result(FlutterError(code: "INVALID_ARGS", message: "Invalid media path", details: nil))
          return
        }
        self.probeDuration(url: mediaUrl, result: result)

      case "extractAudio":
        guard let args = call.arguments as? [String: Any],
              let videoPath = args["videoPath"] as? String,
              let outputPath = args["outputPath"] as? String,
              let videoUrl = self.makeMediaUrl(videoPath) else {
          result(FlutterError(code: "INVALID_ARGS", message: "Missing arguments", details: nil))
          return
        }
        let startMs = (args["startMs"] as? NSNumber)?.int64Value ?? 0
        let durationMs = (args["durationMs"] as? NSNumber)?.int64Value ?? -1
        self.extractAudio(
          sourceUrl: videoUrl,
          outputUrl: URL(fileURLWithPath: outputPath),
          startMs: startMs,
          requestedDurationMs: durationMs,
          result: result
        )

      case "openPcmStream":
        guard let args = call.arguments as? [String: Any],
              let mediaPath = args["mediaPath"] as? String,
              let mediaUrl = self.makeMediaUrl(mediaPath) else {
          result(FlutterError(code: "INVALID_ARGS", message: "Invalid media path", details: nil))
          return
        }
        let rawHeaders = args["headers"] as? [String: Any] ?? [:]
        var headers: [String: String] = [:]
        for (k, v) in rawHeaders {
          if let str = v as? String, !str.isEmpty {
            headers[k] = str
          }
        }
        let startMs = (args["startMs"] as? NSNumber)?.int64Value ?? 0
        self.openPcmStream(url: mediaUrl, headers: headers, startMs: startMs, result: result)

      case "readPcmChunk":
        guard let args = call.arguments as? [String: Any],
              let streamId = args["streamId"] as? String else {
          result(FlutterError(code: "INVALID_ARGS", message: "Missing streamId", details: nil))
          return
        }
        let durationMs = max(40, min(5000, (args["durationMs"] as? NSNumber)?.intValue ?? 250))
        self.readPcmChunk(streamId: streamId, durationMs: durationMs, result: result)

      case "seekPcmStream":
        guard let args = call.arguments as? [String: Any],
              let streamId = args["streamId"] as? String else {
          result(FlutterError(code: "INVALID_ARGS", message: "Missing streamId", details: nil))
          return
        }
        let posMs = (args["positionMs"] as? NSNumber)?.int64Value ?? 0
        self.seekPcmStream(streamId: streamId, positionMs: posMs, result: result)

      case "closePcmStream":
        let args = call.arguments as? [String: Any]
        let streamId = (args?["streamId"] as? String) ?? ""
        self.closePcmStream(streamId: streamId, result: result)

      case "checkVideoDecoderSupport":
        let hevcSupported: Bool
        if #available(iOS 11.0, *) {
          hevcSupported = VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
        } else {
          hevcSupported = false
        }
        result([
          "avc": VTIsHardwareDecodeSupported(kCMVideoCodecType_H264),
          "hevc": hevcSupported,
        ])

      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let serviceChannel = FlutterMethodChannel(name: "com.ksub.app/foreground_service",
                                              binaryMessenger: registrar.messenger())
    serviceChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "start", "update":
        guard let args = call.arguments as? [String: Any] else {
          result(nil)
          return
        }
        let title = args["title"] as? String ?? "Ksub"
        let message = args["message"] as? String ?? ""
        self.showOrUpdateNotification(title: title, body: message)
        result(nil)
      case "stop":
        self.clearNotifications()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let notificationsChannel = FlutterMethodChannel(
      name: "com.ksub.app/notifications",
      binaryMessenger: registrar.messenger()
    )
    self.notificationDelegate.channel = notificationsChannel
    notificationsChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      let center = UNUserNotificationCenter.current()
      let args = call.arguments as? [String: Any]
      switch call.method {
      case "checkPermission":
        center.getNotificationSettings { settings in
          let status: String
          switch settings.authorizationStatus {
          case .authorized, .provisional, .ephemeral:
            status = "granted"
          case .denied:
            status = "denied"
          default:
            status = "unknown"
          }
          DispatchQueue.main.async { result(status) }
        }

      case "requestPermission":
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
          DispatchQueue.main.async { result(granted) }
        }

      case "showNotification":
        let id = (args?["id"] as? NSNumber)?.stringValue ?? UUID().uuidString
        let title = args?["title"] as? String ?? "Ksub"
        let body = args?["body"] as? String ?? ""
        let payload = args?["payload"] as? String ?? ""
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if !payload.isEmpty {
          content.userInfo = ["payload": payload]
        }
        let req = UNNotificationRequest(identifier: "ksub_alert_\(id)", content: content, trigger: nil)
        center.add(req, withCompletionHandler: nil)
        result(true)

      case "scheduleNotification":
        let key = args?["key"] as? String ?? UUID().uuidString
        let title = args?["title"] as? String ?? "Ksub"
        let body = args?["body"] as? String ?? ""
        let payload = args?["payload"] as? String ?? ""
        let triggerAtMs = (args?["triggerAtMs"] as? NSNumber)?.doubleValue ?? 0
        let interval = (triggerAtMs / 1000.0) - Date().timeIntervalSince1970
        guard interval > 5 else {
          result(false)
          return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if !payload.isEmpty {
          content.userInfo = ["payload": payload]
        }
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        let req = UNNotificationRequest(identifier: "ksub_sched_\(key)", content: content, trigger: trigger)
        center.add(req, withCompletionHandler: nil)
        result(true)

      case "cancelNotification":
        if let key = args?["key"] as? String, !key.isEmpty {
          center.removePendingNotificationRequests(withIdentifiers: ["ksub_sched_\(key)"])
        }
        result(true)

      case "openNotificationSettings":
        DispatchQueue.main.async {
          if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
          }
          result(true)
        }

      case "getInitialNotificationPayload":
        let payload = self.notificationDelegate.consumePendingPayload()
        result(payload)

      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let liveAudioChannel = FlutterMethodChannel(
      name: "com.ksub.app/live_audio",
      binaryMessenger: registrar.messenger()
    )
    let player = IosLivePcmPlayer(channel: liveAudioChannel)
    self.livePcmPlayer = player
    liveAudioChannel.setMethodCallHandler { [weak player] call, result in
      guard let player = player else {
        result(nil)
        return
      }
      let args = call.arguments as? [String: Any]
      switch call.method {
      case "start":
        let sampleRate = (args?["sampleRate"] as? NSNumber)?.intValue ?? 24000
        let volume = (args?["volume"] as? NSNumber)?.floatValue ?? 1.0
        let rate = (args?["rate"] as? NSNumber)?.floatValue ?? 1.0
        player.configure(sampleRate: sampleRate, volume: volume, rate: rate)
        result(true)

      case "enqueuePcm":
        guard let typed = args?["pcm"] as? FlutterStandardTypedData else {
          result(false)
          return
        }
        let sampleRate = (args?["sampleRate"] as? NSNumber)?.intValue ?? 24000
        player.enqueuePcm(data: typed.data, sampleRate: sampleRate)
        result(true)

      case "setVolume":
        let volume = (args?["volume"] as? NSNumber)?.floatValue ?? 1.0
        player.setVolume(volume)
        result(true)

      case "setPlaybackRate":
        let rate = (args?["rate"] as? NSNumber)?.floatValue ?? 1.0
        player.setPlaybackRate(rate)
        result(true)

      case "setPaused":
        let paused = (args?["paused"] as? NSNumber)?.boolValue ?? false
        player.setPaused(paused)
        result(true)

      case "interrupt":
        player.interrupt()
        result(true)

      case "dispose":
        player.dispose()
        result(true)

      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let iosTtsChannel = FlutterMethodChannel(
      name: "com.ksub.app/ios_tts_player",
      binaryMessenger: registrar.messenger()
    )
    let ttsPool = IosTtsAudioPool(channel: iosTtsChannel)
    self.iosTtsPool = ttsPool
    iosTtsChannel.setMethodCallHandler { [weak ttsPool] call, result in
      guard let ttsPool = ttsPool else {
        result(nil)
        return
      }
      ttsPool.handleMethodCall(call, result: result)
    }

    self.ocrChannelHandler = KsubOcrChannelHandler(messenger: registrar.messenger())
    self.appleTranslationHandler = KsubAppleTranslationHandler(messenger: registrar.messenger())
    self.tinyAsrHandler = KsubTinyAsrChannelHandler(messenger: registrar.messenger())
  }

  private func showOrUpdateNotification(title: String, body: String) {
    let center = UNUserNotificationCenter.current()
    center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
      guard granted else { return }
      let content = UNMutableNotificationContent()
      content.title = title
      content.body = body
      content.sound = nil
      let request = UNNotificationRequest(identifier: "KsubForegroundTask", content: content, trigger: nil)
      center.add(request, withCompletionHandler: nil)
    }
  }

  private func clearNotifications() {
    let center = UNUserNotificationCenter.current()
    center.removeDeliveredNotifications(withIdentifiers: ["KsubForegroundTask"])
    center.removePendingNotificationRequests(withIdentifiers: ["KsubForegroundTask"])
  }

  private func makeMediaUrl(_ path: String) -> URL? {
    if path.lowercased().hasPrefix("http://") || path.lowercased().hasPrefix("https://") {
      return URL(string: path)
    }
    return URL(fileURLWithPath: path)
  }

  private func finish(_ result: @escaping FlutterResult, value: Any?) {
    DispatchQueue.main.async {
      result(value)
    }
  }

  private func probeDuration(url: URL, result: @escaping FlutterResult) {
    Task {
      let didAccess = url.isFileURL && url.startAccessingSecurityScopedResource()
      defer {
        if didAccess { url.stopAccessingSecurityScopedResource() }
      }
      do {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let durationMs = Int64((CMTimeGetSeconds(duration) * 1000).rounded())
        guard durationMs > 0 else {
          throw NSError(domain: "KsubMedia", code: 1, userInfo: [NSLocalizedDescriptionKey: "Media has no valid duration"])
        }
        self.finish(result, value: durationMs)
      } catch {
        self.finish(result, value: FlutterError(code: "PROBE_FAILED", message: error.localizedDescription, details: nil))
      }
    }
  }

  private func extractAudio(
    sourceUrl: URL,
    outputUrl: URL,
    startMs: Int64,
    requestedDurationMs: Int64,
    result: @escaping FlutterResult
  ) {
    Task {
      let didAccess = sourceUrl.isFileURL && sourceUrl.startAccessingSecurityScopedResource()
      defer {
        if didAccess { sourceUrl.stopAccessingSecurityScopedResource() }
      }

      do {
        let asset = AVURLAsset(url: sourceUrl)
        let assetDuration = try await asset.load(.duration)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let sourceTrack = audioTracks.first else {
          throw NSError(domain: "KsubMedia", code: 2, userInfo: [NSLocalizedDescriptionKey: "Không tìm thấy track âm thanh"])
        }

        let safeStart = max(0, startMs)
        let startTime = CMTime(value: safeStart, timescale: 1000)
        let remaining = CMTimeSubtract(assetDuration, startTime)
        guard CMTimeCompare(remaining, .zero) > 0 else {
          throw NSError(domain: "KsubMedia", code: 3, userInfo: [NSLocalizedDescriptionKey: "Mốc bắt đầu nằm ngoài thời lượng media"])
        }

        let requested = requestedDurationMs > 0
          ? CMTime(value: requestedDurationMs, timescale: 1000)
          : remaining
        let clipDuration = CMTimeCompare(remaining, requested) <= 0 ? remaining : requested

        let composition = AVMutableComposition()
        guard let compositionTrack = composition.addMutableTrack(
          withMediaType: .audio,
          preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
          throw NSError(domain: "KsubMedia", code: 4, userInfo: [NSLocalizedDescriptionKey: "Không thể tạo audio composition"])
        }
        try compositionTrack.insertTimeRange(
          CMTimeRange(start: startTime, duration: clipDuration),
          of: sourceTrack,
          at: .zero
        )

        try? FileManager.default.removeItem(at: outputUrl)
        try FileManager.default.createDirectory(
          at: outputUrl.deletingLastPathComponent(),
          withIntermediateDirectories: true,
          attributes: nil
        )

        let selectedSession: AVAssetExportSession?
        if let passthrough = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough),
           passthrough.supportedFileTypes.contains(.m4a) {
          selectedSession = passthrough
        } else {
          selectedSession = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A)
        }
        guard let exportSession = selectedSession else {
          throw NSError(domain: "KsubMedia", code: 5, userInfo: [NSLocalizedDescriptionKey: "Không thể tạo export session"])
        }
        guard exportSession.supportedFileTypes.contains(.m4a) else {
          throw NSError(domain: "KsubMedia", code: 6, userInfo: [NSLocalizedDescriptionKey: "Codec âm thanh không hỗ trợ xuất M4A"])
        }

        exportSession.outputURL = outputUrl
        exportSession.outputFileType = .m4a
        exportSession.shouldOptimizeForNetworkUse = true

        await withCheckedContinuation { continuation in
          exportSession.exportAsynchronously {
            continuation.resume()
          }
        }

        guard exportSession.status == .completed else {
          throw exportSession.error ?? NSError(
            domain: "KsubMedia",
            code: 7,
            userInfo: [NSLocalizedDescriptionKey: "Xuất audio thất bại"]
          )
        }
        let exportedMs = Int64((CMTimeGetSeconds(clipDuration) * 1000).rounded())
        let resultMap: [String: Any] = [
          "actualStartMs": safeStart,
          "durationMs": exportedMs
        ]
        self.finish(result, value: resultMap)
      } catch {
        try? FileManager.default.removeItem(at: outputUrl)
        self.finish(result, value: FlutterError(code: "EXPORT_FAILED", message: error.localizedDescription, details: nil))
      }
    }
  }

  private func openPcmStream(
    url: URL,
    headers: [String: String],
    startMs: Int64,
    result: @escaping FlutterResult
  ) {
    Task {
      do {
        let session = try await IosPcmStreamSession.open(url: url, headers: headers, startMs: startMs)
        let streamId = UUID().uuidString
        self.pcmQueue.sync {
          self.pcmSessions[streamId] = session
        }
        self.finish(result, value: [
          "streamId": streamId,
          "durationMs": session.durationMs
        ])
      } catch {
        self.finish(result, value: FlutterError(
          code: "PCM_OPEN_ERROR",
          message: error.localizedDescription,
          details: nil
        ))
      }
    }
  }

  private func readPcmChunk(
    streamId: String,
    durationMs: Int,
    result: @escaping FlutterResult
  ) {
    let session = self.pcmQueue.sync { self.pcmSessions[streamId] }
    guard let session = session else {
      self.finish(result, value: FlutterError(code: "PCM_NOT_FOUND", message: "PCM stream not found", details: nil))
      return
    }
    Task {
      do {
        let chunk = try await session.readChunk(requestedMs: durationMs)
        self.finish(result, value: [
          "pcm": FlutterStandardTypedData(bytes: chunk.data),
          "startMs": chunk.startMs,
          "endMs": chunk.endMs,
          "eof": chunk.eof
        ])
      } catch {
        self.finish(result, value: FlutterError(
          code: "PCM_READ_ERROR",
          message: error.localizedDescription,
          details: nil
        ))
      }
    }
  }

  private func seekPcmStream(
    streamId: String,
    positionMs: Int64,
    result: @escaping FlutterResult
  ) {
    let session = self.pcmQueue.sync { self.pcmSessions[streamId] }
    guard let session = session else {
      self.finish(result, value: positionMs)
      return
    }
    Task {
      let actual = await session.seek(toMs: positionMs)
      self.finish(result, value: actual)
    }
  }

  private func closePcmStream(streamId: String, result: @escaping FlutterResult) {
    let session = self.pcmQueue.sync { self.pcmSessions.removeValue(forKey: streamId) }
    session?.close()
    self.finish(result, value: true)
  }
}

private final class IosPcmStreamSession: @unchecked Sendable {
  private static let pcmSettings: [String: Any] = [
    AVFormatIDKey: kAudioFormatLinearPCM,
    AVSampleRateKey: 16000,
    AVNumberOfChannelsKey: 1,
    AVLinearPCMBitDepthKey: 16,
    AVLinearPCMIsBigEndianKey: false,
    AVLinearPCMIsFloatKey: false,
    AVLinearPCMIsNonInterleaved: false
  ]

  private let url: URL
  private let asset: AVURLAsset
  private let audioTrack: AVAssetTrack
  private let didAccessSecurityScope: Bool
  let durationMs: Int64

  private let lock = NSLock()
  private var closed = false
  private var fileReader: AVAssetReader?
  private var fileOutput: AVAssetReaderTrackOutput?
  private var cursorMs: Int64 = 0
  private var emittedSamples: Int64 = 0
  private var bufferData = Data()
  private var remoteNextFetchMs: Int64 = 0
  private var reachEof = false

  private init(
    url: URL,
    asset: AVURLAsset,
    audioTrack: AVAssetTrack,
    durationMs: Int64,
    startMs: Int64,
    didAccessSecurityScope: Bool
  ) {
    self.url = url
    self.asset = asset
    self.audioTrack = audioTrack
    self.durationMs = durationMs
    self.cursorMs = max(0, startMs)
    self.remoteNextFetchMs = max(0, startMs)
    self.didAccessSecurityScope = didAccessSecurityScope
  }

  static func open(url: URL, headers: [String: String], startMs: Int64) async throws -> IosPcmStreamSession {
    let didAccess = url.isFileURL && url.startAccessingSecurityScopedResource()
    do {
      let options: [String: Any]? = headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers]
      let asset = AVURLAsset(url: url, options: options)
      let duration = try await asset.load(.duration)
      let tracks = try await asset.loadTracks(withMediaType: .audio)
      guard let track = tracks.first else {
        throw NSError(domain: "KsubMedia", code: 2, userInfo: [NSLocalizedDescriptionKey: "Không tìm thấy track âm thanh"])
      }
      let secs = CMTimeGetSeconds(duration)
      let durMs = secs.isFinite && secs > 0 ? Int64((secs * 1000).rounded()) : 0
      return IosPcmStreamSession(
        url: url,
        asset: asset,
        audioTrack: track,
        durationMs: durMs,
        startMs: startMs,
        didAccessSecurityScope: didAccess
      )
    } catch {
      if didAccess {
        url.stopAccessingSecurityScopedResource()
      }
      throw error
    }
  }

  private func withLock<T>(_ body: () throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try body()
  }

  func seek(toMs posMs: Int64) async -> Int64 {
    let safePos = max(0, posMs)
    return withLock {
      fileReader?.cancelReading()
      fileReader = nil
      fileOutput = nil
      bufferData.removeAll(keepingCapacity: false)
      cursorMs = safePos
      remoteNextFetchMs = safePos
      emittedSamples = 0
      reachEof = false
      return safePos
    }
  }

  func readChunk(requestedMs: Int) async throws -> (data: Data, startMs: Int64, endMs: Int64, eof: Bool) {
    let targetBytes = max(160, requestedMs * 16000 / 1000) * 2
    let startMs = snapshotStartMs()

    if url.isFileURL {
      try fillBufferFromLocalReader(targetBytes: targetBytes)
    } else {
      while currentBufferedBytes() < targetBytes && !isReachEof() && !isClosed() {
        try await fillBufferFromRemoteWindow(windowMs: 4000)
      }
    }

    return drainChunk(targetBytes: targetBytes, chunkStartMs: startMs)
  }

  private func isClosed() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return closed
  }

  private func isReachEof() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return reachEof
  }

  private func currentBufferedBytes() -> Int {
    lock.lock()
    defer { lock.unlock() }
    return bufferData.count
  }

  private func snapshotStartMs() -> Int64 {
    lock.lock()
    defer { lock.unlock() }
    return cursorMs + (emittedSamples * 1000 / 16000)
  }

  private func drainChunk(targetBytes: Int, chunkStartMs: Int64) -> (data: Data, startMs: Int64, endMs: Int64, eof: Bool) {
    lock.lock()
    defer { lock.unlock() }
    let take = min(targetBytes, bufferData.count)
    let out: Data
    if take > 0 {
      out = bufferData.prefix(take)
      bufferData.removeFirst(take)
      emittedSamples += Int64(take / 2)
    } else {
      out = Data()
    }
    let chunkEndMs = cursorMs + (emittedSamples * 1000 / 16000)
    let eof = reachEof && bufferData.isEmpty
    return (out, chunkStartMs, chunkEndMs, eof)
  }

  private func fillBufferFromLocalReader(targetBytes: Int) throws {
    let setup: (reader: AVAssetReader, output: AVAssetReaderTrackOutput)? = try withLock {
      if closed || reachEof {
        return nil
      }
      if fileReader == nil {
        let reader = try AVAssetReader(asset: asset)
        let startTime = CMTime(value: cursorMs, timescale: 1000)
        reader.timeRange = CMTimeRange(start: startTime, duration: .positiveInfinity)
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: Self.pcmSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
          throw NSError(domain: "KsubMedia", code: 8, userInfo: [NSLocalizedDescriptionKey: "Không thể đọc track âm thanh"])
        }
        reader.add(output)
        guard reader.startReading() else {
          throw reader.error ?? NSError(domain: "KsubMedia", code: 9, userInfo: [NSLocalizedDescriptionKey: "AVAssetReader startReading thất bại"])
        }
        fileReader = reader
        fileOutput = output
      }
      return (fileReader!, fileOutput!)
    }

    guard let pair = setup else { return }

    while currentBufferedBytes() < targetBytes && !isClosed() {
      guard let sample = pair.output.copyNextSampleBuffer() else {
        try withLock {
          if pair.reader.status == .failed, let err = pair.reader.error {
            throw err
          }
          reachEof = true
        }
        break
      }
      if let pcm = Self.extractPcmData(from: sample), !pcm.isEmpty {
        withLock {
          bufferData.append(pcm)
        }
      }
    }
  }

  private func nextRemoteWindow(windowMs: Int64) -> (startMs: Int64, sliceMs: Int64)? {
    return withLock {
      if closed || reachEof {
        return nil
      }
      let winStart = remoteNextFetchMs
      if durationMs > 0 && winStart >= durationMs {
        reachEof = true
        return nil
      }
      let remaining = durationMs > 0 ? max(0, durationMs - winStart) : windowMs
      let sliceMs = min(windowMs, remaining > 0 ? remaining : windowMs)
      if sliceMs <= 0 {
        reachEof = true
        return nil
      }
      return (winStart, sliceMs)
    }
  }

  private func markRemoteEof() {
    withLock { reachEof = true }
  }

  private func appendRemoteWindow(winStart: Int64, sliceMs: Int64, data: Data) {
    withLock {
      if !closed && remoteNextFetchMs == winStart {
        bufferData.append(data)
        remoteNextFetchMs = winStart + sliceMs
        if (durationMs > 0 && remoteNextFetchMs >= durationMs) || data.isEmpty {
          reachEof = true
        }
      }
    }
  }

  private func fillBufferFromRemoteWindow(windowMs: Int64) async throws {
    guard let window = nextRemoteWindow(windowMs: windowMs) else { return }
    let winStart = window.startMs
    let sliceMs = window.sliceMs

    let composition = AVMutableComposition()
    guard let compTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
      throw NSError(domain: "KsubMedia", code: 4, userInfo: [NSLocalizedDescriptionKey: "Không thể tạo audio composition"])
    }
    let timeRange = CMTimeRange(
      start: CMTime(value: winStart, timescale: 1000),
      duration: CMTime(value: sliceMs, timescale: 1000)
    )
    try compTrack.insertTimeRange(timeRange, of: audioTrack, at: .zero)

    let tmpUrl = FileManager.default.temporaryDirectory
      .appendingPathComponent("ksub_pcm_\(UUID().uuidString).m4a")
    defer { try? FileManager.default.removeItem(at: tmpUrl) }

    guard let exportSession = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
      throw NSError(domain: "KsubMedia", code: 5, userInfo: [NSLocalizedDescriptionKey: "Không thể tạo export session"])
    }
    exportSession.outputURL = tmpUrl
    exportSession.outputFileType = .m4a
    exportSession.shouldOptimizeForNetworkUse = false

    await withCheckedContinuation { continuation in
      exportSession.exportAsynchronously {
        continuation.resume()
      }
    }
    guard exportSession.status == .completed else {
      throw exportSession.error ?? NSError(domain: "KsubMedia", code: 7, userInfo: [NSLocalizedDescriptionKey: "Xuất đoạn PCM thất bại"])
    }

    let localAsset = AVURLAsset(url: tmpUrl)
    let localTracks = try await localAsset.loadTracks(withMediaType: .audio)
    guard let localTrack = localTracks.first else {
      markRemoteEof()
      return
    }
    let reader = try AVAssetReader(asset: localAsset)
    let output = AVAssetReaderTrackOutput(track: localTrack, outputSettings: Self.pcmSettings)
    guard reader.canAdd(output) else {
      throw NSError(domain: "KsubMedia", code: 8, userInfo: [NSLocalizedDescriptionKey: "Không đọc được M4A tạm"])
    }
    reader.add(output)
    reader.startReading()

    var collected = Data()
    while let sample = output.copyNextSampleBuffer() {
      if let pcm = Self.extractPcmData(from: sample) {
        collected.append(pcm)
      }
    }

    let expectedBytes = Int(max(0, sliceMs) * 16000 / 1000) * 2
    if expectedBytes > 0 && collected.count > expectedBytes {
      collected = Data(collected.prefix(expectedBytes))
    }

    appendRemoteWindow(winStart: winStart, sliceMs: sliceMs, data: collected)
  }

  private static func extractPcmData(from sampleBuffer: CMSampleBuffer) -> Data? {
    guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
    let length = CMBlockBufferGetDataLength(blockBuffer)
    guard length > 0 else { return nil }
    var data = Data(count: length)
    let status = data.withUnsafeMutableBytes { rawBuf -> OSStatus in
      guard let base = rawBuf.baseAddress else { return -1 }
      return CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: length, destination: base)
    }
    return status == kCMBlockBufferNoErr ? data : nil
  }

  func close() {
    lock.lock()
    closed = true
    fileReader?.cancelReading()
    fileReader = nil
    fileOutput = nil
    bufferData.removeAll(keepingCapacity: false)
    lock.unlock()
    if didAccessSecurityScope {
      url.stopAccessingSecurityScopedResource()
    }
  }
}

private final class IosLivePcmPlayer: @unchecked Sendable {
  private let queue = DispatchQueue(label: "com.ksub.app.live_audio")
  private let channel: FlutterMethodChannel
  private var engine: AVAudioEngine?
  private var playerNode: AVAudioPlayerNode?
  private var timePitch: AVAudioUnitTimePitch?
  private var pcmFormat: AVAudioFormat?
  private var configObserver: NSObjectProtocol?
  private var interruptionObserver: NSObjectProtocol?
  private var routeObserver: NSObjectProtocol?
  private var mediaResetObserver: NSObjectProtocol?

  private var currentSampleRate: Double = 24000
  private var volume: Float = 1.0
  private var playbackRate: Float = 1.0
  private var isPaused: Bool = false
  private var isActive: Bool = false
  private var disposed: Bool = false
  private var generation: Int = 0
  private var queuedBuffers: Int = 0
  private var reportedPlaying: Bool = false

  init(channel: FlutterMethodChannel) {
    self.channel = channel
    registerSessionObservers()
  }

  deinit {
    unregisterSessionObservers()
  }

  func configure(sampleRate: Int, volume: Float, rate: Float) {
    queue.async { [weak self] in
      guard let self = self, !self.disposed else { return }
      self.isActive = true
      self.isPaused = false
      self.volume = max(0.0, min(1.0, volume))
      self.playbackRate = max(0.5, min(2.5, rate))
      let safeRate = Double(max(8000, min(48000, sampleRate)))
      if let (eng, _, pitch, _) = self.setupEngineIfNeeded(sampleRate: safeRate) {
        eng.mainMixerNode.outputVolume = self.volume
        self.applyRateLocked(pitch)
        _ = self.ensureEngineRunningLocked()
      }
      self.updatePlayingStateLocked()
    }
  }

  func resumeIfNeeded() {
    queue.async { [weak self] in
      guard let self = self, !self.disposed, self.isActive else { return }
      self.configureSessionLocked()
      if !self.isPaused && self.ensureEngineRunningLocked() && self.queuedBuffers > 0 {
        if let node = self.playerNode, !node.isPlaying {
          node.play()
        }
      }
    }
  }

  func enqueuePcm(data: Data, sampleRate: Int) {
    guard !data.isEmpty else { return }
    queue.async { [weak self] in
      guard let self = self, !self.disposed else { return }
      self.isActive = true
      let safeRate = Double(max(8000, min(48000, sampleRate)))
      guard var graph = self.setupEngineIfNeeded(sampleRate: safeRate) else {
        return
      }

      if !self.ensureEngineRunningLocked() {
        // Thử dựng lại engine 1 lần nếu vừa gặp xung đột audio session/route từ video player.
        self.teardownEngineLocked()
        self.queuedBuffers = 0
        guard let rebuilt = self.setupEngineIfNeeded(sampleRate: safeRate),
              self.ensureEngineRunningLocked() else {
          return
        }
        graph = rebuilt
      }

      let eng = graph.0
      let node = graph.1
      let format = graph.3

      let sampleCount = data.count / 2
      guard sampleCount > 0,
            let pcmBuffer = AVAudioPCMBuffer(
              pcmFormat: format,
              frameCapacity: AVAudioFrameCount(sampleCount)
            ) else {
        return
      }
      pcmBuffer.frameLength = AVAudioFrameCount(sampleCount)

      guard let floatChannel = pcmBuffer.floatChannelData?[0] else { return }
      data.withUnsafeBytes { rawBuf in
        guard let bytes = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
        for i in 0..<sampleCount {
          let lo = Int16(bytes[i * 2])
          let hi = Int16(Int8(bitPattern: bytes[i * 2 + 1]))
          let sample = (hi << 8) | lo
          floatChannel[i] = Float(sample) / 32768.0
        }
      }

      let gen = self.generation
      self.queuedBuffers += 1
      self.updatePlayingStateLocked()

      node.scheduleBuffer(pcmBuffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
        self?.queue.async {
          guard let self = self, self.generation == gen else { return }
          if self.queuedBuffers > 0 {
            self.queuedBuffers -= 1
          }
          self.updatePlayingStateLocked()
        }
      }

      if eng.isRunning && !self.isPaused && !node.isPlaying {
        node.play()
      }
    }
  }

  func setVolume(_ volume: Float) {
    let clamped = max(0.0, min(1.0, volume))
    queue.async { [weak self] in
      guard let self = self, !self.disposed else { return }
      self.volume = clamped
      self.engine?.mainMixerNode.outputVolume = clamped
    }
  }

  func setPlaybackRate(_ rate: Float) {
    let clamped = max(0.5, min(2.5, rate))
    queue.async { [weak self] in
      guard let self = self, !self.disposed else { return }
      self.playbackRate = clamped
      if let pitch = self.timePitch {
        self.applyRateLocked(pitch)
      }
    }
  }

  func setPaused(_ paused: Bool) {
    queue.async { [weak self] in
      guard let self = self, !self.disposed else { return }
      self.isPaused = paused
      if paused {
        self.playerNode?.pause()
      } else if self.isActive {
        if self.ensureEngineRunningLocked(),
           self.queuedBuffers > 0,
           let node = self.playerNode,
           !node.isPlaying {
          node.play()
        }
      }
      self.updatePlayingStateLocked()
    }
  }

  func interrupt() {
    queue.async { [weak self] in
      guard let self = self, !self.disposed else { return }
      self.generation &+= 1
      self.isPaused = false
      self.queuedBuffers = 0
      self.playerNode?.stop()
      self.timePitch?.reset()
      self.updatePlayingStateLocked()
    }
  }

  func dispose() {
    unregisterSessionObservers()
    queue.async { [weak self] in
      guard let self = self, !self.disposed else { return }
      self.disposed = true
      self.isActive = false
      self.isPaused = false
      self.generation &+= 1
      self.queuedBuffers = 0
      self.teardownEngineLocked()
      self.updatePlayingStateLocked()
    }
  }

  private func setupEngineIfNeeded(
    sampleRate: Double
  ) -> (AVAudioEngine, AVAudioPlayerNode, AVAudioUnitTimePitch, AVAudioFormat)? {
    if let eng = engine,
       let node = playerNode,
       let pitch = timePitch,
       let format = pcmFormat,
       abs(currentSampleRate - sampleRate) < 1.0 {
      return (eng, node, pitch, format)
    }

    teardownEngineLocked()
    guard let format = AVAudioFormat(
      commonFormat: .pcmFormatFloat32,
      sampleRate: sampleRate,
      channels: 1,
      interleaved: false
    ) else {
      return nil
    }

    let eng = AVAudioEngine()
    let node = AVAudioPlayerNode()
    let pitch = AVAudioUnitTimePitch()
    pitch.overlap = 8.0
    pitch.pitch = 0.0
    applyRateLocked(pitch)

    // Attach và kết nối node trước khi chỉnh mainMixerNode.outputVolume
    // để tránh khóa nhầm cấu trúc mixer mặc định trên iOS.
    eng.attach(node)
    eng.attach(pitch)
    eng.connect(node, to: pitch, format: format)
    eng.connect(pitch, to: eng.mainMixerNode, format: format)
    eng.mainMixerNode.outputVolume = volume

    configObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange,
      object: eng,
      queue: nil
    ) { [weak self] _ in
      self?.queue.async {
        guard let self = self, !self.disposed else { return }
        self.configureSessionLocked()
        if !self.isActive || self.isPaused {
          return
        }
        if self.ensureEngineRunningLocked() {
          if let n = self.playerNode, self.queuedBuffers > 0, !n.isPlaying {
            n.play()
          }
        } else {
          self.teardownEngineLocked()
          self.queuedBuffers = 0
          self.updatePlayingStateLocked()
        }
      }
    }

    self.engine = eng
    self.playerNode = node
    self.timePitch = pitch
    self.pcmFormat = format
    self.currentSampleRate = sampleRate
    return (eng, node, pitch, format)
  }

  private func registerSessionObservers() {
    let center = NotificationCenter.default
    let session = AVAudioSession.sharedInstance()

    interruptionObserver = center.addObserver(
      forName: AVAudioSession.interruptionNotification,
      object: session,
      queue: nil
    ) { [weak self] notification in
      let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
      let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
      self?.queue.async {
        guard let self = self, !self.disposed else { return }
        guard let rawType = rawType,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
          return
        }
        switch type {
        case .began:
          self.playerNode?.pause()
        case .ended:
          let shouldResume = rawOptions.map {
            AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume)
          } ?? true
          guard self.isActive, !self.isPaused, shouldResume else { return }
          self.configureSessionLocked()
          if self.ensureEngineRunningLocked(),
             self.queuedBuffers > 0,
             let n = self.playerNode,
             !n.isPlaying {
            n.play()
          }
        @unknown default:
          break
        }
      }
    }

    routeObserver = center.addObserver(
      forName: AVAudioSession.routeChangeNotification,
      object: session,
      queue: nil
    ) { [weak self] _ in
      self?.queue.async {
        guard let self = self, !self.disposed, self.isActive, !self.isPaused else { return }
        self.configureSessionLocked()
        if self.ensureEngineRunningLocked(),
           self.queuedBuffers > 0,
           let n = self.playerNode,
           !n.isPlaying {
          n.play()
        }
      }
    }

    mediaResetObserver = center.addObserver(
      forName: AVAudioSession.mediaServicesWereResetNotification,
      object: session,
      queue: nil
    ) { [weak self] _ in
      self?.queue.async {
        guard let self = self, !self.disposed else { return }
        self.generation &+= 1
        self.queuedBuffers = 0
        self.teardownEngineLocked()
        self.updatePlayingStateLocked()
      }
    }
  }

  private func unregisterSessionObservers() {
    let center = NotificationCenter.default
    if let observer = interruptionObserver {
      center.removeObserver(observer)
      interruptionObserver = nil
    }
    if let observer = routeObserver {
      center.removeObserver(observer)
      routeObserver = nil
    }
    if let observer = mediaResetObserver {
      center.removeObserver(observer)
      mediaResetObserver = nil
    }
  }

  private func teardownEngineLocked() {
    if let observer = configObserver {
      NotificationCenter.default.removeObserver(observer)
      configObserver = nil
    }
    playerNode?.stop()
    engine?.stop()
    engine = nil
    playerNode = nil
    timePitch = nil
    pcmFormat = nil
  }

  private func applyRateLocked(_ pitch: AVAudioUnitTimePitch) {
    if abs(playbackRate - 1.0) < 0.01 {
      pitch.rate = 1.0
      pitch.bypass = true
    } else {
      pitch.bypass = false
      pitch.rate = playbackRate
    }
  }

  private func configureSessionLocked() {
    let session = AVAudioSession.sharedInstance()
    do {
      if session.category != .playback || !session.categoryOptions.contains(.mixWithOthers) {
        try session.setCategory(
          .playback,
          mode: .default,
          options: [.mixWithOthers]
        )
      }
      try session.setActive(true)
    } catch {
      print("[IosLivePcmPlayer] AVAudioSession configure error: \(error)")
    }
  }

  @discardableResult
  private func ensureEngineRunningLocked() -> Bool {
    guard let eng = engine else { return false }
    configureSessionLocked()
    if !eng.isRunning {
      do {
        eng.prepare()
        try eng.start()
      } catch {
        print("[IosLivePcmPlayer] engine.start error: \(error)")
        return false
      }
    }
    return eng.isRunning
  }

  private func updatePlayingStateLocked() {
    let nowPlaying = !disposed && isActive && !isPaused && queuedBuffers > 0
    if nowPlaying != reportedPlaying {
      reportedPlaying = nowPlaying
      DispatchQueue.main.async { [weak self] in
        guard let self = self, !self.disposed else { return }
        self.channel.invokeMethod("onPlaybackStateChanged", arguments: nowPlaying)
      }
    }
  }
}

private final class IosTtsAudioPool {
  private let channel: FlutterMethodChannel
  fileprivate let queue = DispatchQueue(label: "com.ksub.app.ios_tts")
  private var players: [Int: IosTtsAudioPlayer] = [:]
  private var disposed = false

  init(channel: FlutterMethodChannel) {
    self.channel = channel
  }

  deinit {
    disposed = true
    for player in players.values {
      player.disposeLocked()
    }
    players.removeAll()
  }

  func recoverAllIfNeeded() {
    queue.async { [weak self] in
      guard let self = self, !self.disposed else { return }
      for player in self.players.values {
        player.recoverAfterSessionEventLocked(
          reason: "app_active",
          forceRebuild: false
        )
      }
    }
  }

  func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    guard let playerId = (args?["playerId"] as? NSNumber)?.intValue else {
      result(FlutterError(code: "INVALID_ARGS", message: "Missing playerId", details: nil))
      return
    }

    switch call.method {
    case "setFilePath":
      guard let path = args?["path"] as? String, !path.isEmpty else {
        result(nil)
        return
      }
      queue.async { [weak self] in
        guard let self = self, !self.disposed else {
          DispatchQueue.main.async { result(nil) }
          return
        }
        let player = self.getOrCreatePlayerLocked(playerId)
        let durMs = player.setFilePathLocked(path)
        DispatchQueue.main.async { result(durMs) }
      }

    case "play":
      queue.async { [weak self] in
        guard let self = self, !self.disposed else {
          DispatchQueue.main.async { result(false) }
          return
        }
        let ok = self.players[playerId]?.playLocked() ?? false
        DispatchQueue.main.async { result(ok) }
      }

    case "pause":
      queue.async { [weak self] in
        guard let self = self, !self.disposed else {
          DispatchQueue.main.async { result(false) }
          return
        }
        let ok = self.players[playerId]?.pauseLocked() ?? false
        DispatchQueue.main.async { result(ok) }
      }

    case "stop":
      queue.async { [weak self] in
        guard let self = self, !self.disposed else {
          DispatchQueue.main.async { result(true) }
          return
        }
        let ok = self.players[playerId]?.stopLocked() ?? true
        DispatchQueue.main.async { result(ok) }
      }

    case "seek":
      let posMs = (args?["positionMs"] as? NSNumber)?.intValue ?? 0
      queue.async { [weak self] in
        guard let self = self, !self.disposed else {
          DispatchQueue.main.async { result(false) }
          return
        }
        let ok = self.players[playerId]?.seekLocked(positionMs: posMs) ?? false
        DispatchQueue.main.async { result(ok) }
      }

    case "setSpeed":
      let speed = (args?["speed"] as? NSNumber)?.doubleValue ?? 1.0
      queue.async { [weak self] in
        guard let self = self, !self.disposed else {
          DispatchQueue.main.async { result(false) }
          return
        }
        let player = self.getOrCreatePlayerLocked(playerId)
        let ok = player.setSpeedLocked(speed)
        DispatchQueue.main.async { result(ok) }
      }

    case "setVolume":
      let volume = (args?["volume"] as? NSNumber)?.doubleValue ?? 1.0
      queue.async { [weak self] in
        guard let self = self, !self.disposed else {
          DispatchQueue.main.async { result(false) }
          return
        }
        let player = self.getOrCreatePlayerLocked(playerId)
        let ok = player.setVolumeLocked(volume)
        DispatchQueue.main.async { result(ok) }
      }

    case "setVoiceTone":
      let pitch = (args?["pitch"] as? NSNumber)?.doubleValue ?? 1.0
      let eqEnabled = (args?["eqEnabled"] as? NSNumber)?.boolValue ?? false
      let bandGains = (args?["bandGainsDb"] as? [NSNumber])?.map { $0.doubleValue } ?? [0, 0, 0, 0, 0]
      queue.async { [weak self] in
        guard let self = self, !self.disposed else {
          DispatchQueue.main.async { result(false) }
          return
        }
        let player = self.getOrCreatePlayerLocked(playerId)
        let ok = player.setVoiceToneLocked(
          pitch: pitch,
          bandGainsDb: bandGains,
          eqEnabled: eqEnabled
        )
        DispatchQueue.main.async { result(ok) }
      }

    case "getPositionMs":
      queue.async { [weak self] in
        guard let self = self, !self.disposed else {
          DispatchQueue.main.async { result(0) }
          return
        }
        let ms = self.players[playerId]?.getPositionMsLocked() ?? 0
        DispatchQueue.main.async { result(ms) }
      }

    case "recover":
      let forceRebuild = (args?["forceRebuild"] as? NSNumber)?.boolValue ?? true
      queue.async { [weak self] in
        guard let self = self, !self.disposed else {
          DispatchQueue.main.async { result(false) }
          return
        }
        let ok = self.players[playerId]?.recoverEngineLocked(forceRebuild: forceRebuild) ?? true
        DispatchQueue.main.async { result(ok) }
      }

    case "dispose":
      queue.async { [weak self] in
        guard let self = self else {
          DispatchQueue.main.async { result(true) }
          return
        }
        if let removed = self.players.removeValue(forKey: playerId) {
          removed.disposeLocked()
        }
        DispatchQueue.main.async { result(true) }
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func getOrCreatePlayerLocked(_ id: Int) -> IosTtsAudioPlayer {
    if let existing = players[id] {
      return existing
    }
    let created = IosTtsAudioPlayer(
      playerId: id,
      pool: self,
      onCompleted: { [weak self] completedId in
        DispatchQueue.main.async {
          self?.channel.invokeMethod("onCompleted", arguments: ["playerId": completedId])
        }
      },
      onStateChanged: { [weak self] changedId, playing, errorMessage in
        DispatchQueue.main.async {
          var payload: [String: Any] = [
            "playerId": changedId,
            "playing": playing,
          ]
          if let err = errorMessage, !err.isEmpty {
            payload["error"] = err
          }
          self?.channel.invokeMethod("onStateChanged", arguments: payload)
        }
      }
    )
    players[id] = created
    return created
  }
}

private final class IosTtsAudioPlayer {
  private static let eqFrequencies: [Float] = [60.0, 230.0, 910.0, 3600.0, 14000.0]
  private static let renderStallThresholdSec: TimeInterval = 1.5

  private let playerId: Int
  private weak var pool: IosTtsAudioPool?
  private let onCompleted: (Int) -> Void
  private let onStateChanged: (Int, Bool, String?) -> Void

  // Mỗi slot TTS giữ AVAudioEngine riêng để preload câu kế tiếp ở slot dự phòng
  // KHÔNG bao giờ gọi attach/disconnect/connect lên engine đang chạy của slot còn lại.
  private var engine: AVAudioEngine?
  private var playerNode: AVAudioPlayerNode?
  private var timePitch: AVAudioUnitTimePitch?
  private var equalizer: AVAudioUnitEQ?
  private var engineFormat: AVAudioFormat?
  private var configObserver: NSObjectProtocol?
  private var interruptionObserver: NSObjectProtocol?
  private var routeObserver: NSObjectProtocol?
  private var mediaResetObserver: NSObjectProtocol?

  private var audioFile: AVAudioFile?
  private var totalFrames: AVAudioFramePosition = 0
  private var leadingTrimFrame: AVAudioFramePosition = 0
  private var seekFrame: AVAudioFramePosition = 0
  private var hasScheduledSegment = false
  private var scheduleToken: UInt64 = 0

  private(set) var isPlaying = false
  private var isPaused = false
  private var isCompleted = false
  private var wasPlayingBeforeInterruption = false
  private var needsEngineRebuild = false
  private var pausedFrame: AVAudioFramePosition?
  private var disposed = false

  private var playStartedUptime: TimeInterval = 0
  private var lastObservedSampleTime: AVAudioFramePosition = -1
  private var lastRenderProgressUptime: TimeInterval = 0

  private var playbackRate: Float = 1.0
  private var pitchFactor: Float = 1.0
  private var volume: Float = 1.0
  private var eqEnabled = false
  private var bandGainsDb: [Float] = [0, 0, 0, 0, 0]

  private var appliedRate: Float = -1
  private var appliedPitch: Float = -1
  private var appliedEqEnabled: Bool?
  private var appliedBandGainsDb: [Float] = []

  init(
    playerId: Int,
    pool: IosTtsAudioPool,
    onCompleted: @escaping (Int) -> Void,
    onStateChanged: @escaping (Int, Bool, String?) -> Void
  ) {
    self.playerId = playerId
    self.pool = pool
    self.onCompleted = onCompleted
    self.onStateChanged = onStateChanged
    registerSessionObservers()
  }

  deinit {
    unregisterSessionObservers()
  }

  private func registerSessionObservers() {
    let center = NotificationCenter.default
    let session = AVAudioSession.sharedInstance()

    interruptionObserver = center.addObserver(
      forName: AVAudioSession.interruptionNotification,
      object: session,
      queue: nil
    ) { [weak self] notification in
      let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
      let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
      guard let self = self, let pool = self.pool else { return }
      pool.queue.async { [weak self] in
        guard let self = self, !self.disposed,
              let rawType = rawType,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
          return
        }
        switch type {
        case .began:
          if self.isPlaying {
            self.pausedFrame = self.currentFrameLocked()
            self.wasPlayingBeforeInterruption = true
            self.playerNode?.pause()
            self.isPlaying = false
            self.isPaused = true
            self.needsEngineRebuild = true
            self.resetRenderTrackingLocked()
            self.onStateChanged(self.playerId, false, nil)
          } else if self.engine != nil {
            self.needsEngineRebuild = true
          }
        case .ended:
          let shouldResume = rawOptions.map {
            AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume)
          } ?? true
          let autoResume = self.wasPlayingBeforeInterruption && shouldResume
          self.wasPlayingBeforeInterruption = false
          self.needsEngineRebuild = true
          guard autoResume, self.isPaused, self.audioFile != nil else { return }
          self.recoverAfterSessionEventLocked(
            reason: "interruption_ended",
            forceRebuild: true,
            forceResumePaused: true
          )
        @unknown default:
          break
        }
      }
    }

    routeObserver = center.addObserver(
      forName: AVAudioSession.routeChangeNotification,
      object: session,
      queue: nil
    ) { [weak self] notification in
      let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
      guard let self = self, let pool = self.pool else { return }
      pool.queue.async { [weak self] in
        guard let self = self, !self.disposed else { return }
        let reason = rawReason.flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
        let currentSession = AVAudioSession.sharedInstance()
        let categoryClobbered = self.isAudioSessionClobbered(currentSession)
        let relevant = reason == .newDeviceAvailable
          || reason == .oldDeviceUnavailable
          || reason == .override
          || reason == .wakeFromSleep
          || reason == .routeConfigurationChange
          || (reason == .categoryChange && categoryClobbered)
        guard relevant else { return }
        let forceRebuild = reason == .newDeviceAvailable
          || reason == .oldDeviceUnavailable
          || reason == .wakeFromSleep
          || reason == .routeConfigurationChange
        self.recoverAfterSessionEventLocked(
          reason: "route_change",
          forceRebuild: forceRebuild
        )
      }
    }

    mediaResetObserver = center.addObserver(
      forName: AVAudioSession.mediaServicesWereResetNotification,
      object: session,
      queue: nil
    ) { [weak self] _ in
      guard let self = self, let pool = self.pool else { return }
      pool.queue.async { [weak self] in
        guard let self = self, !self.disposed else { return }
        let wasPlaying = self.isPlaying
        if wasPlaying {
          self.seekFrame = self.currentFrameLocked()
        }
        self.scheduleToken &+= 1
        self.teardownEngineLocked()
        self.needsEngineRebuild = true
        self.isPlaying = false
        self.wasPlayingBeforeInterruption = false
        self.resetRenderTrackingLocked()
        guard wasPlaying else { return }
        self.recoverAfterSessionEventLocked(
          reason: "media_services_reset",
          forceRebuild: true,
          forceResumePaused: true
        )
      }
    }
  }

  private func unregisterSessionObservers() {
    let center = NotificationCenter.default
    if let observer = interruptionObserver {
      center.removeObserver(observer)
      interruptionObserver = nil
    }
    if let observer = routeObserver {
      center.removeObserver(observer)
      routeObserver = nil
    }
    if let observer = mediaResetObserver {
      center.removeObserver(observer)
      mediaResetObserver = nil
    }
  }

  private func isAudioSessionClobbered(_ session: AVAudioSession) -> Bool {
    return session.category != .playback
      || session.mode != .default
      || !session.categoryOptions.contains(.mixWithOthers)
  }

  private func markPlaybackStartedLocked() {
    let now = ProcessInfo.processInfo.systemUptime
    playStartedUptime = now
    lastObservedSampleTime = -1
    lastRenderProgressUptime = now
  }

  private func resetRenderTrackingLocked() {
    playStartedUptime = 0
    lastObservedSampleTime = -1
    lastRenderProgressUptime = 0
  }

  private func updateRenderProgressLocked(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> AVAudioFramePosition? {
    guard let node = playerNode,
          hasScheduledSegment,
          let renderTime = node.lastRenderTime,
          let playerTime = node.playerTime(forNodeTime: renderTime) else {
      return nil
    }
    let sampleTime = playerTime.sampleTime
    if sampleTime >= 0 && sampleTime != lastObservedSampleTime {
      lastObservedSampleTime = sampleTime
      lastRenderProgressUptime = now
    }
    return sampleTime
  }

  private func isRenderStalledLocked(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
    guard isPlaying, !isPaused, !isCompleted else { return false }
    _ = updateRenderProgressLocked(now: now)
    return playStartedUptime > 0
      && (now - lastRenderProgressUptime) >= Self.renderStallThresholdSec
  }

  private static func detectLeadingSilenceFrame(
    file: AVAudioFile,
    totalFrames: AVAudioFramePosition
  ) -> AVAudioFramePosition {
    let sampleRate = file.processingFormat.sampleRate
    let channelCount = Int(file.processingFormat.channelCount)
    guard sampleRate > 0, channelCount > 0 else { return 0 }
    let minRemainingFrames = AVAudioFramePosition(sampleRate * 0.12)
    let maxScanFrames = AVAudioFramePosition(sampleRate * 0.35)
    let scanLimit = min(maxScanFrames, max(0, totalFrames - minRemainingFrames))
    guard scanLimit > 0 else { return 0 }

    let prevPos = file.framePosition
    defer { file.framePosition = prevPos }
    file.framePosition = 0

    let chunkSize: AVAudioFrameCount = 2048
    guard let buffer = AVAudioPCMBuffer(
      pcmFormat: file.processingFormat,
      frameCapacity: chunkSize
    ) else {
      return 0
    }

    let threshold: Float = 0.004 // ~ -48 dBFS để không cắt âm đầu câu
    var scanned: AVAudioFramePosition = 0

    while scanned < scanLimit {
      let toRead = AVAudioFrameCount(min(AVAudioFramePosition(chunkSize), scanLimit - scanned))
      do {
        try file.read(into: buffer, frameCount: toRead)
      } catch {
        return 0
      }
      let readCount = Int(buffer.frameLength)
      if readCount == 0 { break }
      guard let channelData = buffer.floatChannelData else { return 0 }
      for frameIdx in 0..<readCount {
        for ch in 0..<channelCount {
          if abs(channelData[ch][frameIdx]) >= threshold {
            let firstActiveFrame = scanned + AVAudioFramePosition(frameIdx)
            let safetyMargin = AVAudioFramePosition(sampleRate * 0.012)
            return max(0, firstActiveFrame - safetyMargin)
          }
        }
      }
      scanned += AVAudioFramePosition(readCount)
    }
    return 0
  }

  func setFilePathLocked(_ path: String) -> Int? {
    guard !disposed else { return nil }
    do {
      let url = URL(fileURLWithPath: path)
      let file = try AVAudioFile(forReading: url)
      let format = file.processingFormat
      let frames = file.length
      guard format.sampleRate > 0, frames > 0 else {
        return nil
      }

      let trimFrame = Self.detectLeadingSilenceFrame(file: file, totalFrames: frames)

      scheduleToken &+= 1
      playerNode?.stop()
      timePitch?.reset()
      equalizer?.reset()
      hasScheduledSegment = false
      isPlaying = false
      isPaused = false
      isCompleted = false
      wasPlayingBeforeInterruption = false
      pausedFrame = nil
      resetRenderTrackingLocked()
      leadingTrimFrame = trimFrame
      seekFrame = trimFrame
      audioFile = file
      totalFrames = frames

      if setupEngineIfNeededLocked(format: format, forceRebuild: needsEngineRebuild) {
        needsEngineRebuild = false
        if let eng = engine, !eng.isRunning {
          eng.prepare()
        }
        scheduleFromCurrentFrameLocked()
      }
      let playableFrames = max(1, frames - trimFrame)
      return Int((Double(playableFrames) / format.sampleRate) * 1000.0)
    } catch {
      print("[IosTtsAudioPlayer] setFilePath error: \(error)")
      return nil
    }
  }

  func playLocked() -> Bool {
    guard !disposed, let file = audioFile else {
      return false
    }
    let stalled = isPlaying && isRenderStalledLocked()
    let forceRebuild = needsEngineRebuild || stalled
    let hadHealthyRunningEngine = !forceRebuild && (engine?.isRunning ?? false)
    guard setupEngineIfNeededLocked(format: file.processingFormat, forceRebuild: forceRebuild) else {
      needsEngineRebuild = true
      isPlaying = false
      onStateChanged(playerId, false, "engine_setup_failed")
      return false
    }
    needsEngineRebuild = false
    guard ensureEngineRunningLocked(forceSessionActivate: forceRebuild || !hadHealthyRunningEngine),
          let node = playerNode else {
      needsEngineRebuild = true
      isPlaying = false
      onStateChanged(playerId, false, "engine_start_failed")
      return false
    }

    // Nếu engine vừa dựng lại hoặc khởi động lại sau khi dừng/đổi cấu hình CoreAudio,
    // hủy, reset DSP và schedule lại segment để không bao giờ phát node rỗng (mất tiếng).
    if !hadHealthyRunningEngine {
      scheduleToken &+= 1
      node.stop()
      timePitch?.reset()
      equalizer?.reset()
      hasScheduledSegment = false
    }

    if isCompleted {
      seekFrame = leadingTrimFrame
      isCompleted = false
      hasScheduledSegment = false
    }

    if !hasScheduledSegment {
      scheduleFromCurrentFrameLocked()
    }
    if isCompleted {
      isPlaying = false
      onStateChanged(playerId, false, nil)
      return false
    }

    applyEffectsLocked()
    if let eng = engine, abs(eng.mainMixerNode.outputVolume - 1.0) > 0.001 {
      eng.mainMixerNode.outputVolume = 1.0
    }
    if abs(node.volume - volume) > 0.001 {
      node.volume = volume
    }
    node.play()
    isPlaying = true
    isPaused = false
    pausedFrame = nil
    wasPlayingBeforeInterruption = false
    markPlaybackStartedLocked()
    return true
  }

  func pauseLocked() -> Bool {
    guard !disposed else { return false }
    wasPlayingBeforeInterruption = false
    if isPlaying {
      pausedFrame = currentFrameLocked()
      playerNode?.pause()
    }
    isPlaying = false
    isPaused = true
    resetRenderTrackingLocked()
    return true
  }

  func stopLocked() -> Bool {
    guard !disposed else { return true }
    wasPlayingBeforeInterruption = false
    scheduleToken &+= 1
    playerNode?.stop()
    timePitch?.reset()
    equalizer?.reset()
    hasScheduledSegment = false
    seekFrame = leadingTrimFrame
    pausedFrame = nil
    isPlaying = false
    isPaused = false
    isCompleted = false
    resetRenderTrackingLocked()
    return true
  }

  func seekLocked(positionMs: Int) -> Bool {
    guard !disposed, let file = audioFile else { return false }
    let sampleRate = file.processingFormat.sampleRate
    let relativeFrame = AVAudioFramePosition((Double(max(0, positionMs)) / 1000.0) * sampleRate)
    let targetFrame = leadingTrimFrame + max(0, relativeFrame)
    let maxValidFrame = max(leadingTrimFrame, totalFrames - 1)
    seekFrame = min(max(leadingTrimFrame, targetFrame), maxValidFrame)
    pausedFrame = isPaused ? seekFrame : nil
    isCompleted = false

    let wasPlaying = isPlaying
    scheduleToken &+= 1
    playerNode?.stop()
    timePitch?.reset()
    equalizer?.reset()
    hasScheduledSegment = false
    scheduleFromCurrentFrameLocked()

    if wasPlaying {
      if ensureEngineRunningLocked(forceSessionActivate: needsEngineRebuild) {
        if !hasScheduledSegment {
          scheduleFromCurrentFrameLocked()
        }
        applyEffectsLocked()
        playerNode?.volume = volume
        playerNode?.play()
        isPlaying = true
        isPaused = false
        markPlaybackStartedLocked()
      } else {
        needsEngineRebuild = true
        isPlaying = false
        resetRenderTrackingLocked()
        onStateChanged(playerId, false, "seek_engine_start_failed")
        return false
      }
    }
    return true
  }

  func setSpeedLocked(_ speed: Double) -> Bool {
    guard !disposed else { return false }
    playbackRate = Float(max(0.25, min(4.5, speed)))
    applyEffectsLocked()
    return true
  }

  func setVolumeLocked(_ volume: Double) -> Bool {
    guard !disposed else { return false }
    self.volume = Float(max(0.0, min(1.0, volume)))
    playerNode?.volume = self.volume
    return true
  }

  func setVoiceToneLocked(
    pitch: Double,
    bandGainsDb: [Double],
    eqEnabled: Bool
  ) -> Bool {
    guard !disposed else { return false }
    pitchFactor = Float(max(0.5, min(2.0, pitch)))
    self.eqEnabled = eqEnabled
    var nextGains: [Float] = []
    for i in 0..<Self.eqFrequencies.count {
      let g = i < bandGainsDb.count ? bandGainsDb[i] : 0.0
      nextGains.append(Float(max(-15.0, min(15.0, g))))
    }
    self.bandGainsDb = nextGains
    applyEffectsLocked()
    return true
  }

  func getPositionMsLocked() -> Int {
    guard !disposed, let file = audioFile else { return 0 }
    return currentPositionMsLocked(sampleRate: file.processingFormat.sampleRate)
  }

  func recoverEngineLocked(forceRebuild: Bool) -> Bool {
    guard !disposed else { return false }
    wasPlayingBeforeInterruption = false
    let wasPlaying = isPlaying
    let stalled = wasPlaying && isRenderStalledLocked()
    let sessionClobbered = isAudioSessionClobbered(AVAudioSession.sharedInstance())
    let engineNotRunning = engine != nil && !(engine?.isRunning ?? false)
    let shouldRebuild = forceRebuild || needsEngineRebuild || stalled || engineNotRunning

    if !shouldRebuild {
      if wasPlaying && sessionClobbered {
        configureAudioSessionLocked(forceActivate: true)
      }
      if let eng = engine, abs(eng.mainMixerNode.outputVolume - 1.0) > 0.001 {
        eng.mainMixerNode.outputVolume = 1.0
      }
      return true
    }

    let resumeFrame = wasPlaying ? currentFrameLocked() : seekFrame
    scheduleToken &+= 1
    hasScheduledSegment = false
    isPlaying = false
    pausedFrame = nil
    resetRenderTrackingLocked()

    guard let file = audioFile else {
      teardownEngineLocked()
      needsEngineRebuild = false
      return true
    }

    seekFrame = min(max(leadingTrimFrame, resumeFrame), max(leadingTrimFrame, totalFrames))
    configureAudioSessionLocked(forceActivate: true)
    guard setupEngineIfNeededLocked(format: file.processingFormat, forceRebuild: true) else {
      needsEngineRebuild = true
      onStateChanged(playerId, false, "recover_setup_failed")
      return false
    }
    needsEngineRebuild = false
    guard ensureEngineRunningLocked(forceSessionActivate: true) else {
      needsEngineRebuild = true
      onStateChanged(playerId, false, "recover_start_failed")
      return false
    }
    if seekFrame < totalFrames {
      scheduleFromCurrentFrameLocked()
    }
    onStateChanged(playerId, false, nil)
    return engine?.isRunning ?? false
  }

  func recoverAfterSessionEventLocked(
    reason: String,
    forceRebuild: Bool,
    forceResumePaused: Bool = false
  ) {
    guard !disposed else { return }
    let shouldResume = isPlaying || forceResumePaused
    // Không tự chiếm lại AVAudioSession khi slot đang nghỉ/đã tắt (tránh tranh chấp micro trợ lý AI).
    guard shouldResume else {
      if forceRebuild || (engine != nil && !(engine?.isRunning ?? false)) {
        needsEngineRebuild = true
      }
      return
    }
    guard let file = audioFile else {
      isPlaying = false
      resetRenderTrackingLocked()
      onStateChanged(playerId, false, "\(reason)_no_audio_file")
      return
    }

    let resumeFrame = (isPaused ? pausedFrame : nil) ?? currentFrameLocked()
    if resumeFrame >= totalFrames {
      scheduleToken &+= 1
      hasScheduledSegment = false
      isPlaying = false
      isPaused = false
      isCompleted = true
      pausedFrame = nil
      seekFrame = totalFrames
      resetRenderTrackingLocked()
      onCompleted(playerId)
      return
    }

    let stalled = isPlaying && isRenderStalledLocked()
    let sessionClobbered = isAudioSessionClobbered(AVAudioSession.sharedInstance())
    let engineNotRunning = !(engine?.isRunning ?? false)
    if !forceRebuild && !needsEngineRebuild && !stalled && !sessionClobbered && !engineNotRunning && isPlaying && hasScheduledSegment {
      return
    }

    seekFrame = max(leadingTrimFrame, resumeFrame)
    pausedFrame = nil
    isCompleted = false
    scheduleToken &+= 1
    playerNode?.stop()
    timePitch?.reset()
    equalizer?.reset()
    hasScheduledSegment = false

    let doRebuild = forceRebuild || needsEngineRebuild || stalled || engine == nil
    configureAudioSessionLocked(forceActivate: true)
    guard setupEngineIfNeededLocked(format: file.processingFormat, forceRebuild: doRebuild) else {
      needsEngineRebuild = true
      isPlaying = false
      resetRenderTrackingLocked()
      onStateChanged(playerId, false, "\(reason)_setup_failed")
      return
    }
    needsEngineRebuild = false
    guard ensureEngineRunningLocked(forceSessionActivate: true), let node = playerNode else {
      needsEngineRebuild = true
      isPlaying = false
      resetRenderTrackingLocked()
      onStateChanged(playerId, false, "\(reason)_start_failed")
      return
    }

    if !hasScheduledSegment {
      scheduleFromCurrentFrameLocked()
    }
    if isCompleted {
      isPlaying = false
      resetRenderTrackingLocked()
      onCompleted(playerId)
      return
    }
    applyEffectsLocked()
    if abs(node.volume - volume) > 0.001 {
      node.volume = volume
    }
    node.play()
    isPlaying = true
    isPaused = false
    markPlaybackStartedLocked()
    onStateChanged(playerId, true, nil)
  }

  func disposeLocked() {
    guard !disposed else { return }
    disposed = true
    isPlaying = false
    isPaused = false
    wasPlayingBeforeInterruption = false
    scheduleToken &+= 1
    resetRenderTrackingLocked()
    unregisterSessionObservers()
    teardownEngineLocked()
    audioFile = nil
  }

  private func currentFrameLocked() -> AVAudioFramePosition {
    if isCompleted {
      return totalFrames
    }
    if isPaused, let pf = pausedFrame {
      return pf
    }
    var currentFrame = seekFrame
    if let sampleTime = updateRenderProgressLocked() {
      currentFrame = min(totalFrames, seekFrame + max(0, sampleTime))
    }
    return currentFrame
  }

  private func currentPositionMsLocked(sampleRate: Double) -> Int {
    guard sampleRate > 0 else { return 0 }
    let relativeFrame = max(0, currentFrameLocked() - leadingTrimFrame)
    return Int((Double(relativeFrame) / sampleRate) * 1000.0)
  }

  private func scheduleFromCurrentFrameLocked() {
    guard let file = audioFile, let node = playerNode else { return }
    guard seekFrame < totalFrames else {
      hasScheduledSegment = false
      isCompleted = true
      isPlaying = false
      return
    }

    let remaining = AVAudioFrameCount(totalFrames - seekFrame)
    let token = scheduleToken &+ 1
    scheduleToken = token
    hasScheduledSegment = true
    isCompleted = false

    node.scheduleSegment(
      file,
      startingFrame: seekFrame,
      frameCount: remaining,
      at: nil,
      completionCallbackType: .dataPlayedBack
    ) { [weak self] _ in
      guard let self = self, let pool = self.pool else { return }
      pool.queue.async { [weak self] in
        guard let self = self, !self.disposed, self.scheduleToken == token else { return }
        self.isPlaying = false
        self.isPaused = false
        self.isCompleted = true
        self.hasScheduledSegment = false
        self.wasPlayingBeforeInterruption = false
        self.seekFrame = self.totalFrames
        self.resetRenderTrackingLocked()
        self.onCompleted(self.playerId)
      }
    }
  }

  @discardableResult
  private func setupEngineIfNeededLocked(
    format: AVAudioFormat,
    forceRebuild: Bool = false
  ) -> Bool {
    if !forceRebuild,
       let existingFormat = engineFormat,
       engine != nil,
       playerNode != nil,
       timePitch != nil,
       equalizer != nil,
       abs(existingFormat.sampleRate - format.sampleRate) < 1.0,
       existingFormat.channelCount == format.channelCount {
      return true
    }

    teardownEngineLocked()

    let eng = AVAudioEngine()
    let node = AVAudioPlayerNode()
    let tp = AVAudioUnitTimePitch()
    tp.overlap = 8.0

    let eq = AVAudioUnitEQ(numberOfBands: Self.eqFrequencies.count)
    for (idx, freq) in Self.eqFrequencies.enumerated() {
      let band = eq.bands[idx]
      band.filterType = .parametric
      band.frequency = freq
      band.bandwidth = 1.0
      band.gain = idx < bandGainsDb.count ? bandGainsDb[idx] : 0.0
      band.bypass = false
    }

    eng.attach(node)
    eng.attach(tp)
    eng.attach(eq)
    eng.connect(node, to: tp, format: format)
    eng.connect(tp, to: eq, format: format)
    eng.connect(eq, to: eng.mainMixerNode, format: format)
    eng.mainMixerNode.outputVolume = 1.0

    node.volume = volume

    configObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange,
      object: eng,
      queue: nil
    ) { [weak self, weak eng] _ in
      guard let self = self, let pool = self.pool, let eng = eng else { return }
      pool.queue.async { [weak self, weak eng] in
        guard let self = self, !self.disposed, let eng = eng, self.engine === eng else { return }
        let wasPlaying = self.isPlaying
        if wasPlaying {
          self.seekFrame = self.currentFrameLocked()
        }
        // Khi CoreAudio đổi cấu hình, AVAudioEngine tự dừng và xóa các segment đã nạp.
        // Đánh dấu needsEngineRebuild để dựng lại engine sạch (tránh AVAudioUnitTimePitch/mixer kẹt im lặng).
        self.scheduleToken &+= 1
        self.playerNode?.stop()
        self.timePitch?.reset()
        self.equalizer?.reset()
        self.hasScheduledSegment = false
        self.needsEngineRebuild = true
        guard wasPlaying else { return }
        self.recoverAfterSessionEventLocked(
          reason: "config_change",
          forceRebuild: true,
          forceResumePaused: false
        )
      }
    }

    engine = eng
    playerNode = node
    timePitch = tp
    equalizer = eq
    engineFormat = format
    applyEffectsLocked()
    eng.prepare()
    return true
  }

  private func configureAudioSessionLocked(forceActivate: Bool = false) {
    let session = AVAudioSession.sharedInstance()
    let needsCategory = isAudioSessionClobbered(session)
    if !needsCategory && !forceActivate {
      return
    }
    do {
      if needsCategory {
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
      }
      try session.setActive(true)
    } catch {
      print("[IosTtsAudioPlayer] AVAudioSession error: \(error)")
    }
  }

  @discardableResult
  private func ensureEngineRunningLocked(forceSessionActivate: Bool = false) -> Bool {
    guard let eng = engine else { return false }

    configureAudioSessionLocked(forceActivate: forceSessionActivate)

    if eng.isRunning {
      return true
    }

    do {
      eng.prepare()
      try eng.start()
      return eng.isRunning
    } catch {
      print("[IosTtsAudioPlayer] engine.start error, recovering session/engine: \(error)")
      configureAudioSessionLocked(forceActivate: true)
      guard let format = audioFile?.processingFormat ?? engineFormat,
            setupEngineIfNeededLocked(format: format, forceRebuild: true),
            let rebuilt = engine else {
        return false
      }
      do {
        rebuilt.prepare()
        try rebuilt.start()
        return rebuilt.isRunning
      } catch {
        print("[IosTtsAudioPlayer] rebuilt engine.start error: \(error)")
        return false
      }
    }
  }

  private func teardownEngineLocked() {
    if let observer = configObserver {
      NotificationCenter.default.removeObserver(observer)
      configObserver = nil
    }
    playerNode?.stop()
    engine?.stop()
    engine?.reset()
    engine = nil
    playerNode = nil
    timePitch = nil
    equalizer = nil
    engineFormat = nil
    hasScheduledSegment = false
    appliedRate = -1
    appliedPitch = -1
    appliedEqEnabled = nil
    appliedBandGainsDb = []
  }

  private func applyEffectsLocked() {
    if let tp = timePitch,
       abs(appliedRate - playbackRate) >= 0.001 || abs(appliedPitch - pitchFactor) >= 0.001 {
      let needsRate = abs(playbackRate - 1.0) >= 0.005
      let needsPitch = abs(pitchFactor - 1.0) >= 0.005
      if !needsRate && !needsPitch {
        tp.rate = 1.0
        tp.pitch = 0.0
        tp.bypass = true
      } else {
        tp.bypass = false
        tp.rate = playbackRate
        tp.pitch = Float(1200.0 * log2(Double(pitchFactor)))
      }
      appliedRate = playbackRate
      appliedPitch = pitchFactor
    }
    if let eq = equalizer,
       appliedEqEnabled != eqEnabled || appliedBandGainsDb != bandGainsDb {
      eq.bypass = !eqEnabled
      for idx in 0..<min(eq.bands.count, bandGainsDb.count) {
        eq.bands[idx].gain = bandGainsDb[idx]
      }
      appliedEqEnabled = eqEnabled
      appliedBandGainsDb = bandGainsDb
    }
  }
}

private final class KsubNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
  weak var channel: FlutterMethodChannel?
  private var pendingPayload: String?

  func consumePendingPayload() -> String? {
    let val = pendingPayload
    pendingPayload = nil
    return val
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    if #available(iOS 14.0, *) {
      completionHandler([.banner, .list, .sound, .badge])
    } else {
      completionHandler([.alert, .sound, .badge])
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if let payload = response.notification.request.content.userInfo["payload"] as? String,
       !payload.isEmpty {
      if let ch = channel {
        DispatchQueue.main.async {
          ch.invokeMethod("onNotificationTap", arguments: payload)
        }
      } else {
        pendingPayload = payload
      }
    }
    completionHandler()
  }
}
