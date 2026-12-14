import Foundation

enum KsubSrtAssembler {
    private struct RawCluster {
        var startMs: Int
        var lastFrameMs: Int
        var samples: [KsubOcrFrameSample]
    }

    static func normalizeDisplayText(_ raw: String) -> String {
        let unified = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let lines = unified.components(separatedBy: "\n").compactMap { line -> String? in
            let cleanedScalars = line.unicodeScalars.filter { scalar in
                scalar == " " || scalar == "\t" || !CharacterSet.controlCharacters.contains(scalar)
            }
            var collapsed = String(String.UnicodeScalarView(cleanedScalars))
                .replacingOccurrences(of: "\t", with: " ")
            while collapsed.contains("  ") {
                collapsed = collapsed.replacingOccurrences(of: "  ", with: " ")
            }
            let trimmed = collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return lines.joined(separator: "\n")
    }

    static func comparisonKey(_ text: String) -> String {
        let stripSet = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters)
            .union(.symbols)
        let scalars = text.unicodeScalars.filter { !stripSet.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    static func textSimilarity(_ a: String, _ b: String) -> Double {
        let ka = comparisonKey(a)
        let kb = comparisonKey(b)
        if ka.isEmpty && kb.isEmpty { return 1.0 }
        if ka.isEmpty || kb.isEmpty { return 0.0 }
        if ka == kb { return 1.0 }

        let charsA = Array(ka)
        let charsB = Array(kb)
        let maxLen = max(charsA.count, charsB.count)
        let minLen = min(charsA.count, charsB.count)

        if minLen >= 2 && (ka.contains(kb) || kb.contains(ka)) {
            let ratio = Double(minLen) / Double(maxLen)
            if ratio >= 0.65 {
                return max(ratio, 0.80)
            }
        }

        let dist = levenshteinDistance(charsA, charsB)
        return max(0.0, 1.0 - Double(dist) / Double(maxLen))
    }

    private static func levenshteinDistance(_ a: [Character], _ b: [Character]) -> Int {
        let m = a.count
        let n = b.count
        if m == 0 { return n }
        if n == 0 { return m }

        var prev = Array(0...n)
        var curr = [Int](repeating: 0, count: n + 1)

        for i in 1...m {
            curr[0] = i
            for j in 1...n {
                let cost = (a[i - 1] == b[j - 1]) ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    min(curr[j - 1] + 1, prev[j - 1] + cost)
                )
            }
            swap(&prev, &curr)
        }
        return prev[n]
    }

    static func assemble(
        samples: [KsubOcrFrameSample],
        stepMs: Int,
        videoDurationMs: Int
    ) -> (cues: [KsubSrtCue], srtText: String) {
        guard !samples.isEmpty else {
            return ([], "")
        }

        var clusters: [RawCluster] = []
        let similarityThreshold = 0.78
        let bridgeGapMs = max(350, stepMs + 80)

        for sample in samples {
            let clean = normalizeDisplayText(sample.text)
            if clean.isEmpty {
                continue
            }
            let normalizedSample = KsubOcrFrameSample(
                timeMs: sample.timeMs,
                text: clean,
                confidence: sample.confidence,
                ocrCalled: sample.ocrCalled
            )

            if var last = clusters.popLast() {
                let gap = normalizedSample.timeMs - last.lastFrameMs
                let repText = pickMajorityText(from: last.samples).text
                let sim = textSimilarity(repText, clean)
                if gap <= bridgeGapMs && sim >= similarityThreshold {
                    last.lastFrameMs = normalizedSample.timeMs
                    last.samples.append(normalizedSample)
                    clusters.append(last)
                } else {
                    clusters.append(last)
                    clusters.append(RawCluster(
                        startMs: normalizedSample.timeMs,
                        lastFrameMs: normalizedSample.timeMs,
                        samples: [normalizedSample]
                    ))
                }
            } else {
                clusters.append(RawCluster(
                    startMs: normalizedSample.timeMs,
                    lastFrameMs: normalizedSample.timeMs,
                    samples: [normalizedSample]
                ))
            }
        }

        var cues: [KsubSrtCue] = []
        for i in 0..<clusters.count {
            let cluster = clusters[i]
            let winner = pickMajorityText(from: cluster.samples)
            let strippedLen = comparisonKey(winner.text).count
            if winner.text.isEmpty || strippedLen == 0 {
                continue
            }

            let startMs = max(0, cluster.startMs)
            let rawEndMs = cluster.lastFrameMs + max(180, stepMs)
            let nextStart = (i + 1 < clusters.count) ? clusters[i + 1].startMs : videoDurationMs
            let cappedEnd = min(videoDurationMs > 0 ? videoDurationMs : rawEndMs, min(rawEndMs, nextStart))
            let endMs = max(startMs + 1, cappedEnd)

            // Bỏ qua nhiễu chớp 1 frame quá ngắn và ít hơn 2 ký tự
            if cluster.samples.count == 1 && (endMs - startMs) < 180 && strippedLen < 2 {
                continue
            }

            cues.append(KsubSrtCue(
                index: cues.count + 1,
                startMs: startMs,
                endMs: endMs,
                text: winner.text,
                confidence: winner.confidence,
                sampleCount: cluster.samples.count
            ))
        }

        let srtText = formatSrt(cues)
        return (cues, srtText)
    }

    private static func pickMajorityText(from samples: [KsubOcrFrameSample]) -> (text: String, confidence: Float) {
        struct Bucket {
            var displayVariants: [String: Int] = [:]
            var count: Int = 0
            var confSum: Float = 0
            var bestText: String = ""
        }

        var buckets: [String: Bucket] = [:]
        var totalConf: Float = 0

        for s in samples {
            totalConf += s.confidence
            let key = comparisonKey(s.text)
            let bucketKey = key.isEmpty ? s.text : key
            var b = buckets[bucketKey] ?? Bucket()
            b.count += 1
            b.confSum += s.confidence
            b.displayVariants[s.text, default: 0] += 1
            b.bestText = b.displayVariants.max { a, c in
                if a.value != c.value { return a.value < c.value }
                return a.key.count < c.key.count
            }?.key ?? s.text
            buckets[bucketKey] = b
        }

        let chosen = buckets.values.max { a, b in
            if a.count != b.count { return a.count < b.count }
            let aLen = comparisonKey(a.bestText).count
            let bLen = comparisonKey(b.bestText).count
            if aLen != bLen { return aLen < bLen }
            return (a.confSum / Float(max(1, a.count))) < (b.confSum / Float(max(1, b.count)))
        }

        let avgConf = samples.isEmpty ? 0.0 : (totalConf / Float(samples.count))
        return (chosen?.bestText ?? samples.first?.text ?? "", avgConf)
    }

    static func formatSrt(_ cues: [KsubSrtCue]) -> String {
        if cues.isEmpty { return "" }
        var lines: [String] = []
        lines.reserveCapacity(cues.count * 4)
        for (idx, cue) in cues.enumerated() {
            lines.append("\(idx + 1)")
            lines.append("\(formatTimestamp(cue.startMs)) --> \(formatTimestamp(cue.endMs))")
            lines.append(cue.text)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    static func formatTimestamp(_ ms: Int) -> String {
        let clamped = max(0, ms)
        let hours = clamped / 3_600_000
        let minutes = (clamped % 3_600_000) / 60_000
        let seconds = (clamped % 60_000) / 1_000
        let millis = clamped % 1_000
        return String(format: "%02d:%02d:%02d,%03d", hours, minutes, seconds, millis)
    }
}
