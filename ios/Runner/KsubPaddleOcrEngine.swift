import CoreGraphics
import Foundation
import OnnxRuntimeBindings

final class KsubPaddleOcrEngine {
    enum Variant {
        case v6Tiny
        case v4Mobile

        init(engineId: String) {
            switch engineId {
            case "paddle_v4_mobile":
                self = .v4Mobile
            default:
                self = .v6Tiny
            }
        }

        var engineId: String {
            switch self {
            case .v6Tiny: return "paddle_v6_tiny"
            case .v4Mobile: return "paddle_v4_mobile"
            }
        }

        var displayName: String {
            switch self {
            case .v6Tiny: return "PP-OCRv6 Tiny"
            case .v4Mobile: return "PP-OCRv4 Mobile"
            }
        }

        var detAssetPath: String {
            switch self {
            case .v6Tiny: return "assets/models/ppocrv6_tiny_det.onnx"
            case .v4Mobile: return "assets/models/ppocrv4_mobile_det.onnx"
            }
        }

        var recAssetPath: String {
            switch self {
            case .v6Tiny: return "assets/models/ppocrv6_tiny_rec.onnx"
            case .v4Mobile: return "assets/models/ppocrv4_mobile_rec.onnx"
            }
        }

        var dictAssetPath: String {
            switch self {
            case .v6Tiny: return "assets/models/ppocrv6_tiny_dict.txt"
            case .v4Mobile: return "assets/models/ppocrv4_mobile_dict.txt"
            }
        }

        var detParams: (limitSideLen: Int, thresh: Float, boxThresh: Float, unclipRatio: Float) {
            switch self {
            case .v6Tiny: return (640, 0.20, 0.40, 1.4)
            case .v4Mobile: return (736, 0.30, 0.50, 1.6)
            }
        }
    }

    private struct TextBox {
        let minX: Int
        let minY: Int
        let maxX: Int
        let maxY: Int
        var width: Int { maxX - minX }
        var height: Int { maxY - minY }
        var midY: Float { Float(minY + maxY) * 0.5 }
    }

    let variant: Variant
    let requestedEp: String
    private(set) var activeBackend = "ONNX Runtime"

    var engineId: String { variant.engineId }
    var displayName: String { variant.displayName }

    private var env: ORTEnv?
    private var detSession: ORTSession?
    private var recSession: ORTSession?
    private var detInputName = "x"
    private var detOutputName = ""
    private var recInputName = "x"
    private var recOutputName = ""
    private var dictionary: [String] = []
    private var isLoaded = false

    init(variant: Variant, epName: String) {
        self.variant = variant
        self.requestedEp = epName.lowercased()
    }

    func loadModelIfNeeded() throws -> Int {
        if isLoaded, detSession != nil, recSession != nil {
            return 0
        }
        let start = DispatchTime.now().uptimeNanoseconds

        guard let detPath = KsubAssetLocator.resolve(variant.detAssetPath) else {
            throw KsubOcrEngineError.modelNotFound(variant.detAssetPath)
        }
        guard let recPath = KsubAssetLocator.resolve(variant.recAssetPath) else {
            throw KsubOcrEngineError.modelNotFound(variant.recAssetPath)
        }
        guard let dictPath = KsubAssetLocator.resolve(variant.dictAssetPath) else {
            throw KsubOcrEngineError.modelNotFound(variant.dictAssetPath)
        }

        dictionary = try loadDictionary(from: dictPath)
        let ortEnv = try ORTEnv(loggingLevel: .warning)
        self.env = ortEnv

        let (det, rec, backendDesc) = try createSessions(env: ortEnv, detPath: detPath, recPath: recPath)
        self.detSession = det
        self.recSession = rec
        self.activeBackend = backendDesc

        if let dIn = try det.inputNames().first { detInputName = dIn }
        if let dOut = try det.outputNames().first { detOutputName = dOut }
        if let rIn = try rec.inputNames().first { recInputName = rIn }
        if let rOut = try rec.outputNames().first { recOutputName = rOut }

        isLoaded = true
        let end = DispatchTime.now().uptimeNanoseconds
        return Int((end - start) / 1_000_000)
    }

    private func createSessions(
        env: ORTEnv,
        detPath: String,
        recPath: String
    ) throws -> (ORTSession, ORTSession, String) {
        if requestedEp == "coreml" {
            do {
                let opts = try makeOptions(ep: "coreml")
                let det = try ORTSession(env: env, modelPath: detPath, sessionOptions: opts)
                let rec = try ORTSession(env: env, modelPath: recPath, sessionOptions: opts)
                return (det, rec, "CoreML + Fallback")
            } catch {
                // CoreML EP có thể kén dynamic shape; rơi về XNNPACK để chạy ổn định
                let opts = try makeOptions(ep: "xnnpack")
                let det = try ORTSession(env: env, modelPath: detPath, sessionOptions: opts)
                let rec = try ORTSession(env: env, modelPath: recPath, sessionOptions: opts)
                return (det, rec, "XNNPACK (CoreML fallback)")
            }
        }

        if requestedEp == "xnnpack" {
            do {
                let opts = try makeOptions(ep: "xnnpack")
                let det = try ORTSession(env: env, modelPath: detPath, sessionOptions: opts)
                let rec = try ORTSession(env: env, modelPath: recPath, sessionOptions: opts)
                return (det, rec, "XNNPACK")
            } catch {
                let opts = try makeOptions(ep: "cpu")
                let det = try ORTSession(env: env, modelPath: detPath, sessionOptions: opts)
                let rec = try ORTSession(env: env, modelPath: recPath, sessionOptions: opts)
                return (det, rec, "CPU")
            }
        }

        let opts = try makeOptions(ep: "cpu")
        let det = try ORTSession(env: env, modelPath: detPath, sessionOptions: opts)
        let rec = try ORTSession(env: env, modelPath: recPath, sessionOptions: opts)
        return (det, rec, "CPU")
    }

    private func makeOptions(ep: String) throws -> ORTSessionOptions {
        let opts = try ORTSessionOptions()
        try opts.setGraphOptimizationLevel(.all)
        try opts.setIntraOpNumThreads(4)

        switch ep {
        case "coreml":
            let coreml = ORTCoreMLExecutionProviderOptions()
            coreml.enableOnSubgraphs = true
            try opts.appendCoreMLExecutionProvider(with: coreml)
        case "xnnpack":
            let xnn = ORTXnnpackExecutionProviderOptions()
            xnn.intra_op_num_threads = 4
            try opts.appendXnnpackExecutionProvider(with: xnn)
        default:
            break
        }
        return opts
    }

    private func loadDictionary(from path: String) throws -> [String] {
        let content = try String(contentsOfFile: path, encoding: .utf8)
        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var rawLines = normalized.components(separatedBy: "\n")
        // Chỉ bỏ phần tử rỗng cuối cùng do trailing newline; KHÔNG trim khoảng trắng (giữ U+3000)
        if rawLines.last == "" {
            rawLines.removeLast()
        }
        var tokens = ["blank"]
        tokens.append(contentsOf: rawLines)
        tokens.append(" ")
        return tokens
    }

    func recognize(cgImage: CGImage) throws -> (text: String, confidence: Float) {
        guard let detSession = detSession, let recSession = recSession else {
            throw KsubOcrEngineError.inferenceFailed("ONNX session chưa được nạp")
        }

        let boxes = try runDetection(session: detSession, image: cgImage)
        if boxes.isEmpty {
            return ("", 0.0)
        }

        var lineGroups: [[TextBox]] = []
        for box in boxes {
            if let lastGroup = lineGroups.last, let anchor = lastGroup.first {
                let rowTolerance = Float(max(anchor.height, box.height)) * 0.55
                if abs(anchor.midY - box.midY) <= rowTolerance {
                    lineGroups[lineGroups.count - 1].append(box)
                    continue
                }
            }
            lineGroups.append([box])
        }

        var lineTexts: [String] = []
        var confValues: [Float] = []

        for group in lineGroups {
            let sortedRow = group.sorted { $0.minX < $1.minX }
            var rowSegments: [String] = []

            for box in sortedRow {
                let rect = CGRect(x: box.minX, y: box.minY, width: box.width, height: box.height)
                guard let crop = cgImage.cropping(to: rect) else { continue }
                let (segText, segConf) = try runRecognition(session: recSession, crop: crop)
                let cleaned = segText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty && segConf >= 0.45 {
                    rowSegments.append(cleaned)
                    confValues.append(segConf)
                }
            }

            if !rowSegments.isEmpty {
                lineTexts.append(rowSegments.joined(separator: " "))
            }
        }

        if lineTexts.isEmpty {
            return ("", 0.0)
        }
        let avgConf = confValues.reduce(Float(0), +) / Float(max(1, confValues.count))
        return (lineTexts.joined(separator: "\n"), avgConf)
    }

    // MARK: - Text Detection (DBNet)

    private func runDetection(session: ORTSession, image: CGImage) throws -> [TextBox] {
        let origW = image.width
        let origH = image.height
        guard origW >= 8, origH >= 8 else { return [] }

        let params = variant.detParams
        let maxSide = max(origW, origH)
        let ratio: Float = maxSide > params.limitSideLen
            ? Float(params.limitSideLen) / Float(maxSide)
            : 1.0

        let detW = max(32, Int((Float(origW) * ratio / 32.0).rounded()) * 32)
        let detH = max(32, Int((Float(origH) * ratio / 32.0).rounded()) * 32)

        guard let rgbBytes = rasterizeRGBA(image: image, width: detW, height: detH) else {
            return []
        }

        let planeSize = detW * detH
        var chw = [Float](repeating: 0, count: 3 * planeSize)
        let normScale: Float = 1.0 / 255.0
        // PaddleOCR det img_mode = BGR, mean = [0.485, 0.456, 0.406], std = [0.229, 0.224, 0.225]
        let mean0: Float = 0.485
        let mean1: Float = 0.456
        let mean2: Float = 0.406
        let invStd0: Float = 1.0 / 0.229
        let invStd1: Float = 1.0 / 0.224
        let invStd2: Float = 1.0 / 0.225

        for i in 0..<planeSize {
            let r = Float(rgbBytes[i * 4]) * normScale
            let g = Float(rgbBytes[i * 4 + 1]) * normScale
            let b = Float(rgbBytes[i * 4 + 2]) * normScale

            chw[i] = (b - mean0) * invStd0
            chw[planeSize + i] = (g - mean1) * invStd1
            chw[2 * planeSize + i] = (r - mean2) * invStd2
        }

        let tensorData = chw.withUnsafeBytes { rawBuf -> NSMutableData in
            NSMutableData(bytes: rawBuf.baseAddress!, length: rawBuf.count)
        }
        let shapeNums: [NSNumber] = [1, 3, NSNumber(value: detH), NSNumber(value: detW)]
        let inputValue = try ORTValue(tensorData: tensorData, elementType: .float, shape: shapeNums)

        let outputs = try session.run(
            withInputs: [detInputName: inputValue],
            outputNames: Set([detOutputName]),
            runOptions: nil
        )
        guard let outVal = outputs[detOutputName] else { return [] }

        let outInfo = try outVal.tensorTypeAndShapeInfo()
        let outShape = outInfo.shape.map { $0.intValue }
        let outData = try outVal.tensorData()

        let mapH = outShape.count >= 2 ? outShape[outShape.count - 2] : detH
        let mapW = outShape.count >= 1 ? outShape[outShape.count - 1] : detW
        let expectedCount = mapH * mapW
        guard expectedCount > 0, outData.length >= expectedCount * MemoryLayout<Float>.size else {
            return []
        }

        let probMap: [Float] = (outData as Data).withUnsafeBytes { rawBuf in
            let ptr = rawBuf.bindMemory(to: Float.self)
            return Array(ptr.prefix(expectedCount))
        }

        return dbPostProcess(
            probMap: probMap,
            mapW: mapW,
            mapH: mapH,
            origW: origW,
            origH: origH,
            thresh: params.thresh,
            boxThresh: params.boxThresh,
            unclipRatio: params.unclipRatio
        )
    }

    private func dbPostProcess(
        probMap: [Float],
        mapW: Int,
        mapH: Int,
        origW: Int,
        origH: Int,
        thresh: Float,
        boxThresh: Float,
        unclipRatio: Float
    ) -> [TextBox] {
        let total = mapW * mapH
        var visited = [UInt8](repeating: 0, count: total)
        var queue = [Int]()
        queue.reserveCapacity(512)

        let scaleX = Float(origW) / Float(mapW)
        let scaleY = Float(origH) / Float(mapH)
        var boxes: [TextBox] = []

        for idx in 0..<total {
            if visited[idx] != 0 || probMap[idx] < thresh {
                continue
            }

            visited[idx] = 1
            queue.removeAll(keepingCapacity: true)
            queue.append(idx)

            var head = 0
            var minX = idx % mapW
            var maxX = minX
            var minY = idx / mapW
            var maxY = minY
            var compProbSum: Float = 0

            while head < queue.count {
                let curr = queue[head]
                head += 1
                compProbSum += probMap[curr]

                let cx = curr % mapW
                let cy = curr / mapW
                if cx < minX { minX = cx }
                if cx > maxX { maxX = cx }
                if cy < minY { minY = cy }
                if cy > maxY { maxY = cy }

                if cx > 0 {
                    let n = curr - 1
                    if visited[n] == 0 && probMap[n] >= thresh {
                        visited[n] = 1
                        queue.append(n)
                    }
                }
                if cx + 1 < mapW {
                    let n = curr + 1
                    if visited[n] == 0 && probMap[n] >= thresh {
                        visited[n] = 1
                        queue.append(n)
                    }
                }
                if cy > 0 {
                    let n = curr - mapW
                    if visited[n] == 0 && probMap[n] >= thresh {
                        visited[n] = 1
                        queue.append(n)
                    }
                }
                if cy + 1 < mapH {
                    let n = curr + mapW
                    if visited[n] == 0 && probMap[n] >= thresh {
                        visited[n] = 1
                        queue.append(n)
                    }
                }
            }

            let pixelCount = queue.count
            let boxW = maxX - minX + 1
            let boxH = maxY - minY + 1
            if pixelCount < 6 || boxW < 3 || boxH < 2 {
                continue
            }

            let compMean = compProbSum / Float(pixelCount)
            var bboxSum: Float = 0
            for y in minY...maxY {
                let rowStart = y * mapW
                for x in minX...maxX {
                    bboxSum += probMap[rowStart + x]
                }
            }
            let bboxMean = bboxSum / Float(boxW * boxH)
            let combinedScore = 0.65 * compMean + 0.35 * bboxMean
            if combinedScore < boxThresh || compMean < boxThresh {
                continue
            }

            let area = Float(boxW * boxH)
            let perimeter = Float(2 * (boxW + boxH))
            let distance = (area * unclipRatio) / max(1.0, perimeter)
            let padX = distance
            let padY = distance * 1.15

            let expandedMinX = max(0.0, Float(minX) - padX)
            let expandedMinY = max(0.0, Float(minY) - padY)
            let expandedMaxX = min(Float(mapW), Float(maxX + 1) + padX)
            let expandedMaxY = min(Float(mapH), Float(maxY + 1) + padY)

            let origMinX = max(0, Int((expandedMinX * scaleX).rounded(.down)))
            let origMinY = max(0, Int((expandedMinY * scaleY).rounded(.down)))
            let origMaxX = min(origW, Int((expandedMaxX * scaleX).rounded(.up)))
            let origMaxY = min(origH, Int((expandedMaxY * scaleY).rounded(.up)))

            if (origMaxX - origMinX) >= 4 && (origMaxY - origMinY) >= 4 {
                boxes.append(TextBox(minX: origMinX, minY: origMinY, maxX: origMaxX, maxY: origMaxY))
            }

            if boxes.count >= 30 {
                break
            }
        }

        return boxes.sorted { a, b in
            let tol = Float(max(a.height, b.height)) * 0.55
            if abs(a.midY - b.midY) > tol {
                return a.midY < b.midY
            }
            return a.minX < b.minX
        }
    }

    // MARK: - Text Recognition (SVTR / CRNN + CTC)

    private func runRecognition(session: ORTSession, crop: CGImage) throws -> (text: String, confidence: Float) {
        let srcW = crop.width
        let srcH = crop.height
        guard srcW >= 2, srcH >= 2 else { return ("", 0.0) }

        let targetH = 48
        let maxW = 1600
        let ratio = Float(srcW) / Float(srcH)
        let resizedW = min(maxW, max(1, Int(ceil(Float(targetH) * ratio))))
        let canvasW = max(320, resizedW)

        guard let rgbBytes = rasterizeRGBA(image: crop, width: resizedW, height: targetH) else {
            return ("", 0.0)
        }

        let planeSize = targetH * canvasW
        var chw = [Float](repeating: 0.0, count: 3 * planeSize)
        // Rec norm: pixel / 127.5 - 1.0, img_mode = BGR, right-padded with 0.0
        for y in 0..<targetH {
            let srcRow = y * resizedW
            let dstRow = y * canvasW
            for x in 0..<resizedW {
                let sIdx = (srcRow + x) * 4
                let dIdx = dstRow + x
                let r = Float(rgbBytes[sIdx]) / 127.5 - 1.0
                let g = Float(rgbBytes[sIdx + 1]) / 127.5 - 1.0
                let b = Float(rgbBytes[sIdx + 2]) / 127.5 - 1.0

                chw[dIdx] = b
                chw[planeSize + dIdx] = g
                chw[2 * planeSize + dIdx] = r
            }
        }

        let tensorData = chw.withUnsafeBytes { rawBuf -> NSMutableData in
            NSMutableData(bytes: rawBuf.baseAddress!, length: rawBuf.count)
        }
        let shapeNums: [NSNumber] = [1, 3, NSNumber(value: targetH), NSNumber(value: canvasW)]
        let inputValue = try ORTValue(tensorData: tensorData, elementType: .float, shape: shapeNums)

        let outputs = try session.run(
            withInputs: [recInputName: inputValue],
            outputNames: Set([recOutputName]),
            runOptions: nil
        )
        guard let outVal = outputs[recOutputName] else { return ("", 0.0) }

        let outInfo = try outVal.tensorTypeAndShapeInfo()
        let outShape = outInfo.shape.map { $0.intValue }
        guard outShape.count == 3, outShape[1] > 0, outShape[2] > 0 else {
            return ("", 0.0)
        }

        let timesteps = outShape[1]
        let numClasses = outShape[2]
        let outData = try outVal.tensorData()
        let expected = timesteps * numClasses
        guard outData.length >= expected * MemoryLayout<Float>.size else {
            return ("", 0.0)
        }

        return (outData as Data).withUnsafeBytes { rawBuf in
            let ptr = rawBuf.bindMemory(to: Float.self)
            return decodeCTC(ptr: ptr, timesteps: timesteps, numClasses: numClasses)
        }
    }

    private func decodeCTC(
        ptr: UnsafeBufferPointer<Float>,
        timesteps: Int,
        numClasses: Int
    ) -> (text: String, confidence: Float) {
        var chars: [String] = []
        var confs: [Float] = []
        chars.reserveCapacity(timesteps)
        confs.reserveCapacity(timesteps)

        var prevIdx = -1
        for t in 0..<timesteps {
            let rowOffset = t * numClasses
            var maxVal = ptr[rowOffset]
            var maxIdx = 0
            var minVal = maxVal

            for c in 1..<numClasses {
                let v = ptr[rowOffset + c]
                if v > maxVal {
                    maxVal = v
                    maxIdx = c
                } else if v < minVal {
                    minVal = v
                }
            }

            if maxIdx != 0 && maxIdx != prevIdx {
                if maxIdx < dictionary.count {
                    chars.append(dictionary[maxIdx])

                    let prob: Float
                    if minVal < -0.001 || maxVal > 1.001 {
                        var sumExp: Float = 0
                        for c in 0..<numClasses {
                            sumExp += expf(ptr[rowOffset + c] - maxVal)
                        }
                        prob = sumExp > 0 ? (1.0 / sumExp) : 0.0
                    } else {
                        prob = max(0.0, min(1.0, maxVal))
                    }
                    confs.append(prob)
                }
            }
            prevIdx = maxIdx
        }

        if chars.isEmpty {
            return ("", 0.0)
        }
        let avgConf = confs.reduce(Float(0), +) / Float(max(1, confs.count))
        return (chars.joined(), avgConf)
    }

    // MARK: - CoreGraphics Pixel Rasterizer

    private func rasterizeRGBA(image: CGImage, width: Int, height: Int) -> [UInt8]? {
        let bytesPerRow = width * 4
        var buf = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let ctx = CGContext(
            data: &buf,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buf
    }
}
