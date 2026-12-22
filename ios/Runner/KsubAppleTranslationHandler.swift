import Flutter
import Foundation
import UIKit

#if canImport(Translation) && canImport(SwiftUI)
import SwiftUI
import Translation
#endif

/// Cầu nối Apple Translation Framework (iOS 18+) chạy on-device trên Neural Engine.
/// An toàn tuyệt đối trên iOS 15.5–17.x nhờ `#if canImport(Translation)` + `@available(iOS 18.0, *)`
/// và weak-link framework trong project.pbxproj; máy cũ sẽ nhận mã `UNAVAILABLE` để Dart fallback sang ML Kit.
final class KsubAppleTranslationHandler: NSObject {
    private let channel: FlutterMethodChannel

    #if canImport(Translation) && canImport(SwiftUI)
    private var coordinatorStorage: AnyObject?
    #endif

    init(messenger: FlutterBinaryMessenger) {
        self.channel = FlutterMethodChannel(
            name: "com.ksub.app/apple_translation",
            binaryMessenger: messenger
        )
        super.init()
        channel.setMethodCallHandler { [weak self] call, result in
            self?.handleMethodCall(call, result: result)
        }
    }

    private func handleMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        #if canImport(Translation) && canImport(SwiftUI)
        if #available(iOS 18.0, *) {
            switch call.method {
            case "isAvailable":
                result(true)
            case "checkStatus":
                handleCheckStatus(call, result: result)
            case "translate":
                handleTranslate(call, result: result)
            case "translateBatch":
                handleTranslateBatch(call, result: result)
            default:
                result(FlutterMethodNotImplemented)
            }
            return
        }
        #endif

        switch call.method {
        case "isAvailable":
            result(false)
        case "checkStatus":
            result("unavailable")
        case "translate", "translateBatch":
            result(
                FlutterError(
                    code: "UNAVAILABLE",
                    message: "Apple Translation chỉ hỗ trợ từ iOS 18.0 trở lên",
                    details: nil
                )
            )
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    #if canImport(Translation) && canImport(SwiftUI)
    @available(iOS 18.0, *)
    @MainActor
    private func coordinator() -> KsubAppleTranslationCoordinator {
        if let existing = coordinatorStorage as? KsubAppleTranslationCoordinator {
            return existing
        }
        let created = KsubAppleTranslationCoordinator()
        coordinatorStorage = created
        return created
    }

    @available(iOS 18.0, *)
    private func handleCheckStatus(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any],
              let sourceTag = args["source"] as? String,
              let targetTag = args["target"] as? String else {
            result(FlutterError(code: "INVALID_ARGS", message: "Thiếu source/target", details: nil))
            return
        }
        let source = KsubAppleTranslationCoordinator.normalizeLanguage(sourceTag)
        let target = KsubAppleTranslationCoordinator.normalizeLanguage(targetTag)
        Task {
            let status = await LanguageAvailability().status(from: source, to: target)
            let code: String
            switch status {
            case .installed:
                code = "installed"
            case .supported:
                code = "supported"
            case .unsupported:
                code = "unsupported"
            @unknown default:
                code = "unsupported"
            }
            DispatchQueue.main.async { result(code) }
        }
    }

    @available(iOS 18.0, *)
    private func handleTranslate(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any],
              let text = args["text"] as? String,
              let sourceTag = args["source"] as? String,
              let targetTag = args["target"] as? String else {
            result(FlutterError(code: "INVALID_ARGS", message: "Thiếu text/source/target", details: nil))
            return
        }
        let source = KsubAppleTranslationCoordinator.normalizeLanguage(sourceTag)
        let target = KsubAppleTranslationCoordinator.normalizeLanguage(targetTag)
        Task { @MainActor in
            let coord = self.coordinator()
            do {
                let outputs = try await coord.translate(texts: [text], from: source, to: target)
                result(outputs.first ?? text)
            } catch let err as KsubAppleTranslationError {
                result(err.toFlutterError())
            } catch {
                result(
                    FlutterError(
                        code: KsubAppleTranslationCoordinator.errorCode(for: error),
                        message: error.localizedDescription,
                        details: nil
                    )
                )
            }
        }
    }

    @available(iOS 18.0, *)
    private func handleTranslateBatch(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any],
              let texts = args["texts"] as? [String],
              let sourceTag = args["source"] as? String,
              let targetTag = args["target"] as? String else {
            result(FlutterError(code: "INVALID_ARGS", message: "Thiếu texts/source/target", details: nil))
            return
        }
        if texts.isEmpty {
            result([String]())
            return
        }
        let source = KsubAppleTranslationCoordinator.normalizeLanguage(sourceTag)
        let target = KsubAppleTranslationCoordinator.normalizeLanguage(targetTag)
        Task { @MainActor in
            let coord = self.coordinator()
            do {
                let outputs = try await coord.translate(texts: texts, from: source, to: target)
                result(outputs)
            } catch let err as KsubAppleTranslationError {
                result(err.toFlutterError())
            } catch {
                result(
                    FlutterError(
                        code: KsubAppleTranslationCoordinator.errorCode(for: error),
                        message: error.localizedDescription,
                        details: nil
                    )
                )
            }
        }
    }
    #endif
}

#if canImport(Translation) && canImport(SwiftUI)
@available(iOS 18.0, *)
private enum KsubAppleTranslationError: Error {
    case unsupported
    case noWindow
    case cancelled(String)
    case timeout(String)
    case failed(String)

    func toFlutterError() -> FlutterError {
        switch self {
        case .unsupported:
            return FlutterError(
                code: "UNSUPPORTED",
                message: "Cặp ngôn ngữ không được Apple Translation hỗ trợ",
                details: nil
            )
        case .noWindow:
            return FlutterError(
                code: "NO_WINDOW",
                message: "Không tìm thấy cửa sổ giao diện để khởi tạo Apple Translation",
                details: nil
            )
        case .cancelled(let msg):
            return FlutterError(code: "CANCELLED", message: msg, details: nil)
        case .timeout(let msg):
            return FlutterError(code: "TIMEOUT", message: msg, details: nil)
        case .failed(let msg):
            return FlutterError(code: "TRANSLATION_FAILED", message: msg, details: nil)
        }
    }
}

@available(iOS 18.0, *)
private final class KsubTranslationHostModel: ObservableObject {
    @Published var configuration: TranslationSession.Configuration?
    var onSessionReady: ((TranslationSession) async -> Void)?
}

@available(iOS 18.0, *)
private struct KsubTranslationHostView: View {
    @ObservedObject var model: KsubTranslationHostModel

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .translationTask(model.configuration) { session in
                await model.onSessionReady?(session)
            }
    }
}

@available(iOS 18.0, *)
@MainActor
private final class KsubAppleTranslationCoordinator {
    private final class Job {
        let id: UUID
        let pairKey: String
        let source: Locale.Language
        let target: Locale.Language
        let texts: [String]
        let continuation: CheckedContinuation<[String], Error>
        var timeoutTask: Task<Void, Never>?
        var completed = false

        init(
            id: UUID,
            pairKey: String,
            source: Locale.Language,
            target: Locale.Language,
            texts: [String],
            continuation: CheckedContinuation<[String], Error>
        ) {
            self.id = id
            self.pairKey = pairKey
            self.source = source
            self.target = target
            self.texts = texts
            self.continuation = continuation
        }
    }

    private let availability = LanguageAvailability()
    private let hostModel = KsubTranslationHostModel()
    private var hostController: UIHostingController<KsubTranslationHostView>?
    private var pendingJobs: [UUID: Job] = [:]
    private var jobOrder: [UUID] = []
    private var activePairKey: String?
    private var isStartingSession = false
    private var isConsumingSession = false

    init() {
        hostModel.onSessionReady = { [weak self] session in
            await self?.consumeSession(session)
        }
    }

    nonisolated static func normalizeLanguage(_ raw: String) -> Locale.Language {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "zh" || lower == "zh-cn" || lower == "zh-sg" || lower == "zh-hans" {
            return Locale.Language(identifier: "zh-Hans")
        }
        if lower == "zh-tw" || lower == "zh-hk" || lower == "zh-mo" || lower == "zh-hant" {
            return Locale.Language(identifier: "zh-Hant")
        }
        return Locale.Language(identifier: raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    nonisolated static func pairKey(source: Locale.Language, target: Locale.Language) -> String {
        "\(source.minimalIdentifier)->\(target.minimalIdentifier)"
    }

    nonisolated static func errorCode(for error: Error) -> String {
        if let te = error as? TranslationError {
            switch te {
            case .unsupportedSourceLanguage, .unsupportedTargetLanguage, .unsupportedLanguagePairing:
                return "UNSUPPORTED"
            default:
                break
            }
        }
        let nsErr = error as NSError
        if nsErr.domain == NSCocoaErrorDomain && nsErr.code == NSUserCancelledError {
            return "CANCELLED"
        }
        return "TRANSLATION_FAILED"
    }

    func translate(
        texts: [String],
        from source: Locale.Language,
        to target: Locale.Language
    ) async throws -> [String] {
        let status = await availability.status(from: source, to: target)
        if status == .unsupported {
            throw KsubAppleTranslationError.unsupported
        }

        // Fast path trên iOS 26+: nếu gói đã cài sẵn thì gọi trực tiếp, không cần SwiftUI host view.
        if #available(iOS 26.0, *), status == .installed {
            let session = TranslationSession(installedSource: source, target: target)
            return try await runTranslation(texts: texts, on: session)
        }

        // Với iOS 18–25 hoặc khi cần tải gói ngôn ngữ (.supported): chạy qua SwiftUI .translationTask ẩn.
        return try await enqueueHostJob(
            texts: texts,
            source: source,
            target: target,
            needsDownload: status == .supported
        )
    }

    private func enqueueHostJob(
        texts: [String],
        source: Locale.Language,
        target: Locale.Language,
        needsDownload: Bool
    ) async throws -> [String] {
        guard ensureHostAttached() else {
            throw KsubAppleTranslationError.noWindow
        }

        let jobId = UUID()
        let key = Self.pairKey(source: source, target: target)

        return try await withCheckedThrowingContinuation { continuation in
            let job = Job(
                id: jobId,
                pairKey: key,
                source: source,
                target: target,
                texts: texts,
                continuation: continuation
            )
            let timeoutNs: UInt64 = needsDownload ? 75_000_000_000 : 18_000_000_000
            job.timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNs)
                self?.failJob(
                    id: jobId,
                    error: KsubAppleTranslationError.timeout("Hết thời gian chờ Apple Translation")
                )
            }
            pendingJobs[jobId] = job
            jobOrder.append(jobId)
            scheduleNextIfIdle()
        }
    }

    private func scheduleNextIfIdle() {
        guard !isConsumingSession && !isStartingSession else { return }
        while let firstId = jobOrder.first, pendingJobs[firstId] == nil {
            jobOrder.removeFirst()
        }
        guard let nextId = jobOrder.first, let job = pendingJobs[nextId] else {
            activePairKey = nil
            hostModel.configuration = nil
            return
        }

        isStartingSession = true
        activePairKey = job.pairKey
        if var existing = hostModel.configuration,
           existing.source == job.source,
           existing.target == job.target {
            existing.invalidate()
            hostModel.configuration = existing
        } else {
            hostModel.configuration = TranslationSession.Configuration(
                source: job.source,
                target: job.target
            )
        }
    }

    private func consumeSession(_ session: TranslationSession) async {
        isStartingSession = false
        isConsumingSession = true
        defer {
            isConsumingSession = false
            scheduleNextIfIdle()
        }

        let currentPair = activePairKey
        guard let currentPair = currentPair else { return }

        // Kiểm tra & kích hoạt hộp thoại tải gói của iOS một lần duy nhất cho cả batch.
        var firstNeedsCheck = true
        while let nextId = jobOrder.first(where: { pendingJobs[$0]?.pairKey == currentPair }) {
            guard let job = takeJob(id: nextId) else { continue }
            do {
                if firstNeedsCheck {
                    firstNeedsCheck = false
                    let status = await availability.status(from: job.source, to: job.target)
                    if status == .unsupported {
                        completeJob(job, with: .failure(KsubAppleTranslationError.unsupported))
                        failRemainingJobs(pairKey: currentPair, error: KsubAppleTranslationError.unsupported)
                        return
                    }
                    if status == .supported {
                        try await session.prepareTranslation()
                    }
                }
                let translated = try await runTranslation(texts: job.texts, on: session)
                completeJob(job, with: .success(translated))
            } catch {
                let code = Self.errorCode(for: error)
                let wrapped: KsubAppleTranslationError
                if code == "CANCELLED" {
                    wrapped = .cancelled(error.localizedDescription)
                } else if code == "UNSUPPORTED" {
                    wrapped = .unsupported
                } else {
                    wrapped = .failed(error.localizedDescription)
                }
                completeJob(job, with: .failure(wrapped))
                if code == "CANCELLED" || code == "UNSUPPORTED" {
                    failRemainingJobs(pairKey: currentPair, error: wrapped)
                    return
                }
            }
        }
    }

    private func runTranslation(
        texts: [String],
        on session: TranslationSession
    ) async throws -> [String] {
        if texts.count == 1 {
            let res = try await session.translate(texts[0])
            return [res.targetText]
        }
        let requests = texts.enumerated().map { idx, text in
            TranslationSession.Request(sourceText: text, clientIdentifier: "\(idx)")
        }
        let responses = try await session.translations(from: requests)
        var out = texts
        for resp in responses {
            if let cid = resp.clientIdentifier, let idx = Int(cid), idx >= 0, idx < out.count {
                out[idx] = resp.targetText
            }
        }
        return out
    }

    private func takeJob(id: UUID) -> Job? {
        jobOrder.removeAll { $0 == id }
        guard let job = pendingJobs.removeValue(forKey: id) else { return nil }
        return job
    }

    private func completeJob(_ job: Job, with result: Result<[String], Error>) {
        guard !job.completed else { return }
        job.completed = true
        job.timeoutTask?.cancel()
        job.timeoutTask = nil
        job.continuation.resume(with: result)
    }

    private func failJob(id: UUID, error: Error) {
        guard let job = takeJob(id: id) else { return }
        completeJob(job, with: .failure(error))
        if pendingJobs.isEmpty && !isConsumingSession {
            isStartingSession = false
            activePairKey = nil
            hostModel.configuration = nil
        }
    }

    private func failRemainingJobs(pairKey: String, error: Error) {
        let matching = jobOrder.filter { pendingJobs[$0]?.pairKey == pairKey }
        for id in matching {
            failJob(id: id, error: error)
        }
    }

    private func ensureHostAttached() -> Bool {
        guard let root = findRootViewController() else {
            return false
        }
        if let existing = hostController, existing.parent === root, existing.view.superview != nil {
            return true
        }
        hostController?.willMove(toParent: nil)
        hostController?.view.removeFromSuperview()
        hostController?.removeFromParent()

        let hosting = UIHostingController(rootView: KsubTranslationHostView(model: hostModel))
        hosting.view.backgroundColor = .clear
        hosting.view.isUserInteractionEnabled = false
        hosting.view.alpha = 0.01
        hosting.view.frame = CGRect(x: 0, y: 0, width: 1, height: 1)

        root.addChild(hosting)
        root.view.addSubview(hosting.view)
        hosting.didMove(toParent: root)
        self.hostController = hosting
        return true
    }

    private func findRootViewController() -> UIViewController? {
        let windowScenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let activeScene = windowScenes.first(where: { $0.activationState == .foregroundActive })
            ?? windowScenes.first(where: { $0.activationState == .foregroundInactive })
            ?? windowScenes.first
        if let keyRoot = activeScene?.windows.first(where: { $0.isKeyWindow })?.rootViewController {
            return keyRoot
        }
        return activeScene?.windows.first(where: { $0.rootViewController != nil })?.rootViewController
    }
}
#endif
