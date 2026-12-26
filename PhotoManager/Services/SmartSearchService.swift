import CoreGraphics
import Foundation
import ImageIO

enum SmartSearchService {
    // MARK: - Stage 1: Qwen Natural-Language Query Understanding & Expansion

    static func parseUserIntent(
        query: String,
        host: String,
        model: String
    ) async throws -> SmartSearchPlan {
        let prompt = """
        你是本地照片智能检索引擎的意图解析器。用户会用自然语言描述想找的照片，请你将其解析为结构化检索条件，只输出一个合法 JSON 对象，不要任何额外解释或 markdown 代码块。

        可选枚举值（仅在用户描述明确或强相关时填入，不确定的留空数组 []）：
        - categories: \(Taxonomy.categories.joined(separator: ", "))
        - scenes: \(Taxonomy.scenes.joined(separator: ", "))
        - activities: \(Taxonomy.activities.joined(separator: ", "))
        - lightings: \(Taxonomy.lightings.joined(separator: ", "))
        - qualities: \(Taxonomy.qualities.joined(separator: ", "))

        输出 JSON 字段：
        - intent_summary: 一句话概括用户想找什么图（不超过25字）
        - categories: 字符串数组（从上述枚举选0到3个最相关的）
        - scenes: 字符串数组（从上述枚举选0到3个）
        - activities: 字符串数组（从上述枚举选0到2个）
        - lightings: 字符串数组（从上述枚举选0到2个）
        - qualities: 字符串数组（仅当用户提到清晰/模糊等画质要求时填）
        - years: 4位年份字符串数组（如 ["2019"]，未提及则 []）
        - has_text: true / false / null（提到文字/截图/书籍/证件/发票/路牌/聊天记录则 true，否则 null）
        - must_keywords: 1到5个最核心的中文检索词数组（直接提取自用户描述）
        - related_keywords: 4到10个近义词、上下位词或画面常见关联词数组（帮助召回表达略有差异的照片）
        - visual_details: 画面外观细节补充（如颜色、人物衣着、物体位置等，没有则空字符串）

        用户描述：\(query)
        """

        let raw = try await callOllamaText(host: host, model: model, prompt: prompt, numPredict: 512, timeout: 45)
        let dict = parseTolerantJSONObject(raw) ?? [:]

        func strArr(_ key: String) -> [String] {
            if let arr = dict[key] as? [Any] {
                return arr.map { "\($0)".trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            }
            return []
        }

        let hasText: Bool? = {
            if let b = dict["has_text"] as? Bool { return b }
            if let n = dict["has_text"] as? NSNumber { return n.boolValue }
            return nil
        }()

        let rawMust = strArr("must_keywords")
        let fallbackTokens = extractSimpleTokens(from: query)

        return SmartSearchPlan(
            intentSummary: ((dict["intent_summary"] as? String) ?? query).trimmingCharacters(in: .whitespacesAndNewlines),
            categories: strArr("categories"),
            scenes: strArr("scenes"),
            activities: strArr("activities"),
            lightings: strArr("lightings"),
            qualities: strArr("qualities"),
            years: strArr("years"),
            hasText: hasText,
            mustKeywords: rawMust.isEmpty ? fallbackTokens : rawMust,
            relatedKeywords: strArr("related_keywords"),
            visualDetails: ((dict["visual_details"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    // MARK: - Stage 2A: Instant Local Multi-Signal Recall (Milliseconds across 10k+ photos)

    static func recallCandidates(
        from allPhotos: [PhotoRecord],
        query: String,
        plan: SmartSearchPlan,
        onlyPrimaries: Bool,
        maxCandidates: Int = 36
    ) -> [(photo: PhotoRecord, localScore: Double, matchedHints: [String])] {
        let pool = onlyPrimaries ? allPhotos.filter(\.isPrimary) : allPhotos
        let queryLower = query.lowercased()
        let rawTokens = extractSimpleTokens(from: query)

        var scored: [(photo: PhotoRecord, localScore: Double, matchedHints: [String])] = []
        scored.reserveCapacity(256)

        for p in pool {
            var score: Double = 0
            var hints: [String] = []

            let searchable = "\(p.shortTitle) \(p.brief) \(p.keywords) \(p.fileName) \(p.cameraModel)".lowercased()
            let catLower = p.category.lowercased()
            let sceneLower = p.scene.lowercased()
            let actLower = p.activity.lowercased()
            let lightLower = p.lighting.lowercased()

            // Must keywords (strongest lexical signal)
            for kw in plan.mustKeywords {
                let k = kw.lowercased()
                guard !k.isEmpty else { continue }
                if searchable.contains(k) {
                    score += 14
                    hints.append(kw)
                } else if catLower.contains(k) || sceneLower.contains(k) || actLower.contains(k) {
                    score += 9
                    hints.append(kw)
                }
            }

            // Related semantic expansion keywords
            for kw in plan.relatedKeywords {
                let k = kw.lowercased()
                guard !k.isEmpty else { continue }
                if searchable.contains(k) {
                    score += 6
                    if hints.count < 4 && !hints.contains(kw) {
                        hints.append(kw)
                    }
                } else if catLower.contains(k) || sceneLower.contains(k) || actLower.contains(k) {
                    score += 4
                }
            }

            // Direct user query token overlap
            for tok in rawTokens where tok.count >= 2 {
                if searchable.contains(tok.lowercased()) {
                    score += 5
                }
            }

            // Structured facet bonuses
            if !plan.categories.isEmpty && plan.categories.contains(where: { p.category.contains($0) || $0.contains(p.category) && !p.category.isEmpty }) {
                score += 8
                if !p.category.isEmpty { hints.append(p.category) }
            }
            if !plan.scenes.isEmpty && plan.scenes.contains(where: { p.scene.contains($0) || $0.contains(p.scene) && !p.scene.isEmpty }) {
                score += 5
            }
            if !plan.activities.isEmpty && plan.activities.contains(where: { p.activity.contains($0) || $0.contains(p.activity) && !p.activity.isEmpty }) {
                score += 5
            }
            if !plan.lightings.isEmpty && plan.lightings.contains(where: { p.lighting.contains($0) || $0.contains(p.lighting) && !p.lighting.isEmpty }) {
                score += 4
            }
            if !plan.qualities.isEmpty && plan.qualities.contains(where: { p.quality == $0 }) {
                score += 4
            }
            if !plan.years.isEmpty && plan.years.contains(p.yearString) {
                score += 10
                hints.append("\(p.yearString)年")
            }
            if let ht = plan.hasText, p.hasText == ht {
                score += 3
            }

            // Character-level fallback for very fuzzy queries
            if score == 0 && !queryLower.isEmpty {
                let chars = Set(queryLower.filter { !$0.isWhitespace && !$0.isPunctuation })
                if !chars.isEmpty {
                    let overlap = chars.filter { searchable.contains($0) }.count
                    let ratio = Double(overlap) / Double(chars.count)
                    if ratio >= 0.45 {
                        score += ratio * 6.0
                    }
                }
            }

            if score > 0 {
                // Small quality & primary preference tie-breaker
                if p.quality == "清晰" { score += 0.8 }
                if p.isPrimary { score += 0.5 }
                scored.append((p, score, Array(hints.prefix(4))))
            }
        }

        scored.sort { a, b in
            if a.localScore != b.localScore { return a.localScore > b.localScore }
            return a.photo.effectiveDate > b.photo.effectiveDate
        }

        return Array(scored.prefix(maxCandidates))
    }

    // MARK: - Stage 2B: Qwen Semantic Reranker (Single fast batch call)

    static func rerankCandidatesWithQwen(
        query: String,
        plan: SmartSearchPlan,
        candidates: [(photo: PhotoRecord, localScore: Double, matchedHints: [String])],
        host: String,
        model: String
    ) async throws -> [SmartSearchHit] {
        guard !candidates.isEmpty else { return [] }

        let topForLLM = Array(candidates.prefix(30))
        let byId = Dictionary(uniqueKeysWithValues: topForLLM.map { ($0.photo.id, $0) })

        var catalogLines: [String] = []
        for c in topForLLM {
            let p = c.photo
            let dateShort = String(p.effectiveDate.prefix(10))
            catalogLines.append(
                "ID=\(p.id) | \(dateShort) | 类:\(p.category) | 景:\(p.scene) | 活:\(p.activity) | 光:\(p.lighting) | 词:\(p.keywords) | 述:\(p.brief)"
            )
        }

        let prompt = """
        你是本地照片智能找图助手。请根据用户的找图需求，从下面候选照片摘要中挑选出「符合」或「接近」的照片，按相关度从高到低排序，并给出 0~100 的匹配分数和一句简洁中文推荐理由（不超过20字）。

        用户需求：\(query)
        意图概括：\(plan.intentSummary)

        候选照片列表：
        \(catalogLines.joined(separator: "\n"))

        请只输出一个合法 JSON 对象（不要任何多余文字或 markdown 代码块），格式如下：
        {"matches":[{"id":123,"score":95,"level":"高度匹配","reason":"室内双人吃火锅聚餐，画面清晰"}]}

        规则：
        1. level 只能是："高度匹配"（>=80分）、"比较接近"（60~79分）、"可能相关"（40~59分）。
        2. 过滤掉明显无关的候选，最多返回 24 条最相关的结果；如果都只是略微接近，也尽量挑选最接近的几张并如实说明差距。
        """

        let raw = try await callOllamaText(host: host, model: model, prompt: prompt, numPredict: 1400, timeout: 60)

        var hits: [SmartSearchHit] = []
        var seenIds = Set<Int64>()

        if let obj = parseTolerantJSONObject(raw),
           let matches = obj["matches"] as? [[String: Any]]
        {
            for m in matches {
                let fid: Int64? = {
                    if let n = m["id"] as? NSNumber { return n.int64Value }
                    if let s = m["id"] as? String { return Int64(s) }
                    return nil
                }()
                guard let fid, let cand = byId[fid], !seenIds.contains(fid) else { continue }
                seenIds.insert(fid)

                let scoreVal: Int = {
                    if let n = m["score"] as? NSNumber { return max(0, min(100, n.intValue)) }
                    return 65
                }()
                let level = ((m["level"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let finalLevel = level.isEmpty ? levelForScore(scoreVal) : level
                let reason = ((m["reason"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

                hits.append(
                    SmartSearchHit(
                        photo: cand.photo,
                        score: scoreVal,
                        matchLevel: finalLevel,
                        reason: reason.isEmpty ? cand.photo.brief : reason,
                        visuallyVerified: false
                    )
                )
            }
        }

        // Graceful fallback if JSON parsing returned empty despite having local candidates
        if hits.isEmpty {
            let maxLocal = max(1.0, candidates.first?.localScore ?? 1.0)
            for c in candidates.prefix(20) {
                let normScore = min(92, max(45, Int((c.localScore / maxLocal) * 88.0)))
                let hintText = c.matchedHints.isEmpty ? c.photo.brief : "命中：\(c.matchedHints.joined(separator: "、"))"
                hits.append(
                    SmartSearchHit(
                        photo: c.photo,
                        score: normScore,
                        matchLevel: levelForScore(normScore),
                        reason: hintText,
                        visuallyVerified: false
                    )
                )
            }
        }

        hits.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.photo.effectiveDate > b.photo.effectiveDate
        }
        return hits
    }

    // MARK: - Stage 3: True Vision Verification with Qwen-VL (Actually looks at the pixels!)

    static func visuallyVerifyPhoto(
        photo: PhotoRecord,
        query: String,
        host: String,
        model: String,
        maxSide: Int = 512
    ) async throws -> (score: Int, level: String, reason: String) {
        guard let b64 = encodeImageBase64(url: photo.fileURL, maxSide: maxSide) else {
            throw OllamaTaggerError.imageDecodeFailed(photo.fileName)
        }

        let prompt = """
        用户正在找图，需求是：「\(query)」
        请仔细观察这张真实图片，判断它与用户需求的匹配程度。只输出一个合法 JSON 对象，不要任何多余文字或 markdown 代码块：
        {"score": 88, "level": "高度匹配", "reason": "画面中确实有...（不超过22字中文说明）"}
        其中 score 为 0~100 的整数，level 只能从 ["高度匹配", "比较接近", "可能相关", "不太符合"] 中选1个。
        """

        let cleanHost = host.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let endpoint = URL(string: "\(cleanHost)/api/chat") else {
            throw URLError(.badURL)
        }
        let payload: [String: Any] = [
            "model": model,
            "stream": false,
            "options": ["temperature": 0.1, "num_predict": 256],
            "messages": [
                ["role": "user", "content": prompt, "images": [b64]]
            ]
        ]

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 90
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let errText = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw OllamaTaggerError.serverError(errText)
        }
        guard
            let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let msg = root["message"] as? [String: Any],
            let content = msg["content"] as? String,
            let parsed = parseTolerantJSONObject(content)
        else {
            throw OllamaTaggerError.invalidResponse("视觉复核返回格式异常")
        }

        let score = max(0, min(100, (parsed["score"] as? NSNumber)?.intValue ?? 50))
        let levelRaw = ((parsed["level"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let level = levelRaw.isEmpty ? levelForScore(score) : levelRaw
        let reason = ((parsed["reason"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (score, level, reason.isEmpty ? "已完成视觉核验" : reason)
    }

    // MARK: - Helpers

    private static func levelForScore(_ score: Int) -> String {
        if score >= 80 { return "高度匹配" }
        if score >= 60 { return "比较接近" }
        if score >= 40 { return "可能相关" }
        return "不太符合"
    }

    private static func callOllamaText(
        host: String,
        model: String,
        prompt: String,
        numPredict: Int,
        timeout: TimeInterval
    ) async throws -> String {
        let cleanHost = host.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let endpoint = URL(string: "\(cleanHost)/api/chat") else {
            throw URLError(.badURL)
        }
        let payload: [String: Any] = [
            "model": model,
            "stream": false,
            "options": [
                "temperature": 0.1,
                "num_predict": numPredict
            ],
            "messages": [
                ["role": "user", "content": prompt]
            ]
        ]

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let errText = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw OllamaTaggerError.serverError(errText)
        }
        guard
            let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let msg = root["message"] as? [String: Any],
            let content = msg["content"] as? String
        else {
            throw OllamaTaggerError.invalidResponse("Ollama 返回缺少 message.content")
        }
        return content
    }

    private static func parseTolerantJSONObject(_ raw: String) -> [String: Any]? {
        var cleaned = raw.replacingOccurrences(
            of: #"<think>[\s\S]*?</think>"#,
            with: "",
            options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        if cleaned.hasPrefix("```") {
            cleaned = cleaned.replacingOccurrences(of: #"^```(?:json)?\s*"#, with: "", options: .regularExpression)
            cleaned = cleaned.replacingOccurrences(of: #"\s*```$"#, with: "", options: .regularExpression)
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}"), start < end {
            cleaned = String(cleaned[start...end])
        }

        guard let data = cleaned.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        return obj
    }

    private static func extractSimpleTokens(from text: String) -> [String] {
        let sep = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        return text.components(separatedBy: sep)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 }
    }

    private static func encodeImageBase64(url: URL, maxSide: Int) -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            return nil
        }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return (out as Data).base64EncodedString()
    }
}
