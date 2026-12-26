import CoreGraphics
import Foundation
import ImageIO

enum OllamaTaggerError: LocalizedError {
    case imageDecodeFailed(String)
    case invalidResponse(String)
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .imageDecodeFailed(let p): return "无法解码图片：\(p)"
        case .invalidResponse(let msg): return "模型返回解析失败：\(msg)"
        case .serverError(let msg): return "Ollama 服务错误：\(msg)"
        }
    }
}

enum OllamaTaggerService {
    private static var visionPrompt: String {
        """
        你是本地照片整理助手。请仔细观察这张图片，只输出一个合法 JSON 对象，不要输出任何额外文字、解释或 markdown 代码块。
        字段要求：
        - category: 从以下选1个最合适的: \(Taxonomy.categories.joined(separator: ", "))
        - scene: 从以下选1个最合适的: \(Taxonomy.scenes.joined(separator: ", "))
        - activity: 从以下选1个最合适的: \(Taxonomy.activities.joined(separator: ", "))
        - lighting: 从以下选1个最合适的: \(Taxonomy.lightings.joined(separator: ", "))
        - quality: 从以下选1个最合适的: \(Taxonomy.qualities.joined(separator: ", "))
        - has_text: 布尔值 true 或 false（图片中是否包含明显可识别的文字/证件/票据/界面文字）
        - keywords: 3到6个简洁的中文关键词数组（如：["猫", "海边", "火锅"]）
        - short_title: 4到8个中文字的极简画面概括，适合直接做文件名，不要标点符号或空格（如：海边夕阳合照、微信聊天截图）
        - brief: 一句话简洁中文描述（不超过30字）
        """
    }

    static func checkConnectionAndModels(host: String) async -> (connected: Bool, models: [String]) {
        do {
            let models = try await ShortTitleGenerator.fetchOllamaModels(host: host)
            return (true, models)
        } catch {
            return (false, [])
        }
    }

    static func tagImage(
        fileURL: URL,
        host: String,
        model: String,
        maxSide: Int = 768,
        timeout: TimeInterval = 120
    ) async throws -> AITagOutput {
        guard let b64 = encodeImageToBase64JPEG(url: fileURL, maxSide: maxSide) else {
            throw OllamaTaggerError.imageDecodeFailed(fileURL.lastPathComponent)
        }

        let cleanHost = host.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let endpoint = URL(string: "\(cleanHost)/api/chat") else {
            throw OllamaTaggerError.invalidResponse("无效的 Ollama 地址：\(host)")
        }

        let payload: [String: Any] = [
            "model": model,
            "stream": false,
            "options": [
                "temperature": 0.1,
                "num_predict": 1024
            ],
            "messages": [
                [
                    "role": "user",
                    "content": visionPrompt,
                    "images": [b64]
                ]
            ]
        ]

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let errText = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw OllamaTaggerError.serverError(errText)
        }

        guard
            let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let msg = root["message"] as? [String: Any],
            let rawContent = msg["content"] as? String
        else {
            throw OllamaTaggerError.invalidResponse("缺少 message.content 字段")
        }

        let parsed = try parseTolerantJSON(rawContent)

        let rawCategory = (parsed["category"] as? String) ?? ""
        let rawScene = (parsed["scene"] as? String) ?? ""
        let rawActivity = (parsed["activity"] as? String) ?? ""
        let rawLighting = (parsed["lighting"] as? String) ?? ""
        let rawQuality = (parsed["quality"] as? String) ?? ""

        let category = Taxonomy.normalizeCategory(rawCategory)
        let scene = Taxonomy.normalize(rawScene, allowed: Taxonomy.scenes, fallback: "其他")
        let activity = Taxonomy.normalize(rawActivity, allowed: Taxonomy.activities, fallback: "其他")
        let lighting = Taxonomy.normalize(rawLighting, allowed: Taxonomy.lightings, fallback: "不明")
        let quality = Taxonomy.normalize(rawQuality, allowed: Taxonomy.qualities, fallback: "清晰")

        let hasText: Bool
        if let b = parsed["has_text"] as? Bool {
            hasText = b
        } else if let n = parsed["has_text"] as? NSNumber {
            hasText = n.boolValue
        } else if let s = parsed["has_text"] as? String {
            hasText = (s.lowercased() == "true" || s == "1" || s == "是")
        } else {
            hasText = false
        }

        let keywords: String
        if let arr = parsed["keywords"] as? [Any] {
            keywords = arr.map { "\($0)".trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " / ")
        } else if let s = parsed["keywords"] as? String {
            keywords = s.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            keywords = ""
        }

        let brief = ((parsed["brief"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawShort = ((parsed["short_title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let shortTitle: String
        let sanitizedShort = ShortTitleGenerator.sanitizeTitle(rawShort)
        if sanitizedShort.count >= 2 {
            shortTitle = String(sanitizedShort.prefix(10))
        } else {
            shortTitle = ShortTitleGenerator.extractRuleBased(
                brief: brief,
                keywords: keywords,
                category: category,
                maxLength: 8
            )
        }

        return AITagOutput(
            category: category,
            scene: scene,
            activity: activity,
            lighting: lighting,
            quality: quality,
            hasText: hasText,
            keywords: keywords,
            brief: brief,
            shortTitle: shortTitle,
            rawJSON: rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private static func parseTolerantJSON(_ raw: String) throws -> [String: Any] {
        // Strip <think>...</think> if a thinking model is used
        var cleaned = raw.replacingOccurrences(
            of: #"<think>[\s\S]*?</think>"#,
            with: "",
            options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip markdown code fences
        if cleaned.hasPrefix("```") {
            cleaned = cleaned.replacingOccurrences(of: #"^```(?:json)?\s*"#, with: "", options: .regularExpression)
            cleaned = cleaned.replacingOccurrences(of: #"\s*```$"#, with: "", options: .regularExpression)
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Extract first {...} block if extra prose exists
        if !cleaned.hasPrefix("{") || !cleaned.hasSuffix("}") {
            if let start = cleaned.firstIndex(of: "{"), let end = cleaned.lastIndex(of: "}"), start < end {
                cleaned = String(cleaned[start...end])
            }
        }

        guard let jsonData = cleaned.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        else {
            throw OllamaTaggerError.invalidResponse(String(cleaned.prefix(160)))
        }
        return obj
    }

    /// Hardware-accelerated resize & JPEG Base64 encoding (supports JPG/PNG/WebP/HEIC/NEF RAW natively).
    private static func encodeImageToBase64JPEG(url: URL, maxSide: Int) -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary) else {
            return nil
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide
        ]
        guard let cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else {
            return nil
        }

        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData as CFMutableData, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        let saveOpts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.82]
        CGImageDestinationAddImage(dest, cgImg, saveOpts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return (outData as Data).base64EncodedString()
    }
}
