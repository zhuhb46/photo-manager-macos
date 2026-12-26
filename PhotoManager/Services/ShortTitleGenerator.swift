import Foundation

enum ShortTitleGenerator {
    private static let leadingFillers: [String] = [
        "这张图片展示了", "这张图片是", "这张照片展示了", "这张照片是",
        "图片展示了", "图片显示了", "图片显示", "图片中是", "图片中",
        "照片展示了", "照片中是", "照片中", "画面展示了", "画面中是", "画面中",
        "图中展示了", "图中是", "图中", "这是一张关于", "这是一张", "这是一本关于",
        "这是一本", "这是一个", "这是一幅", "这是一段", "这是",
        "一本关于", "一张关于", "一个关于", "一部关于", "一张", "一本", "一个", "一位", "一群", "两只", "一只"
    ]

    private static let clauseSeparators = CharacterSet(charactersIn: "，,。.;；！!？?：:\n\r")
    private static let illegalFilenameChars = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n\t\0")

    /// Instant rule-based 4~10 char summary extracted from `brief` / `keywords` / `category`.
    static func extractRuleBased(
        brief: String,
        keywords: String,
        category: String,
        maxLength: Int = 8
    ) -> String {
        let limit = max(3, min(maxLength, 20))
        var candidate = brief.trimmingCharacters(in: .whitespacesAndNewlines)

        if !candidate.isEmpty {
            // Strip common leading filler phrases
            var changed = true
            while changed {
                changed = false
                for filler in leadingFillers {
                    if candidate.hasPrefix(filler) && candidate.count > filler.count + 1 {
                        candidate.removeFirst(filler.count)
                        candidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                        changed = true
                        break
                    }
                }
            }

            // Prefer the first clause before punctuation
            let clauses = candidate
                .components(separatedBy: clauseSeparators)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            if let first = clauses.first {
                if first.count >= 4 {
                    candidate = first
                } else if clauses.count >= 2 {
                    candidate = first + clauses[1]
                } else {
                    candidate = first
                }
            }
        }

        candidate = sanitizeTitle(candidate)

        // Fallback to keywords if brief is missing or too short
        if candidate.count < 2 {
            let kws = keywords
                .components(separatedBy: CharacterSet(charactersIn: "/、,， "))
                .map { sanitizeTitle($0) }
                .filter { !$0.isEmpty }
            if !kws.isEmpty {
                var joined = ""
                for kw in kws {
                    if joined.count + kw.count <= limit {
                        joined += kw
                    } else if joined.isEmpty {
                        joined = String(kw.prefix(limit))
                        break
                    } else {
                        break
                    }
                }
                candidate = joined
            }
        }

        // Final fallback to category
        if candidate.isEmpty {
            candidate = sanitizeTitle(category)
        }
        if candidate.isEmpty {
            candidate = "照片"
        }

        if candidate.count > limit {
            candidate = String(candidate.prefix(limit))
            while let last = candidate.last, "的了着和中与及在".contains(last), candidate.count > 3 {
                candidate.removeLast()
            }
        }

        return sanitizeTitle(candidate)
    }

    static func sanitizeTitle(_ raw: String) -> String {
        let strippedScalars = raw.unicodeScalars.filter { !illegalFilenameChars.contains($0) }
        var s = String(String.UnicodeScalarView(strippedScalars))
        // Remove surrounding quotes/brackets and collapse whitespace
        s = s.replacingOccurrences(of: "“", with: "")
            .replacingOccurrences(of: "”", with: "")
            .replacingOccurrences(of: "‘", with: "")
            .replacingOccurrences(of: "’", with: "")
            .replacingOccurrences(of: "《", with: "")
            .replacingOccurrences(of: "》", with: "")
            .replacingOccurrences(of: "（", with: "")
            .replacingOccurrences(of: "）", with: "")
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{3000}", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "._- "))
        return s
    }

    /// Formats `YYYY-MM-DD HH:MM:SS` into the selected timestamp prefix.
    static func formatDatePrefix(from effectiveDate: String, format: RenameDateFormat) -> String {
        // Parse digits from "2023-05-01 18:24:10"
        let digits = effectiveDate.filter(\.isNumber)
        guard digits.count >= 8 else {
            return "00000000_000000"
        }
        let y = String(digits.prefix(4))
        let m = String(digits.dropFirst(4).prefix(2))
        let d = String(digits.dropFirst(6).prefix(2))
        let hh = digits.count >= 10 ? String(digits.dropFirst(8).prefix(2)) : "00"
        let mm = digits.count >= 12 ? String(digits.dropFirst(10).prefix(2)) : "00"
        let ss = digits.count >= 14 ? String(digits.dropFirst(12).prefix(2)) : "00"

        switch format {
        case .compactDateTime:
            return "\(y)\(m)\(d)_\(hh)\(mm)\(ss)"
        case .dashedDateTime:
            return "\(y)-\(m)-\(d)_\(hh)-\(mm)-\(ss)"
        case .compactDate:
            return "\(y)\(m)\(d)"
        case .dashedDate:
            return "\(y)-\(m)-\(d)"
        }
    }

    static func isAlreadyFormatted(_ fileName: String) -> Bool {
        let pattern = #"^(\d{8}_\d{6}_|\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}_)"#
        return fileName.range(of: pattern, options: .regularExpression) != nil
    }

    static func buildProposedFileName(
        photo: PhotoRecord,
        shortTitle: String,
        dateFormat: RenameDateFormat,
        separator: String = "_",
        maxLength: Int = 8
    ) -> String {
        let datePrefix = formatDatePrefix(from: photo.effectiveDate, format: dateFormat)
        var title = sanitizeTitle(shortTitle)
        if title.count > maxLength {
            title = String(title.prefix(maxLength))
        }
        if title.isEmpty {
            title = extractRuleBased(
                brief: photo.brief,
                keywords: photo.keywords,
                category: photo.category,
                maxLength: maxLength
            )
        }
        let ext = photo.ext.isEmpty ? (photo.fileURL.pathExtension.isEmpty ? "" : ".\(photo.fileURL.pathExtension)") : photo.ext
        return "\(datePrefix)\(separator)\(title)\(ext)"
    }

    // MARK: - Optional Ollama Text-Only Short Title Refinement

    static func fetchOllamaModels(host: String = "http://127.0.0.1:11434") async throws -> [String] {
        guard let url = URL(string: "\(host.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/api/tags") else {
            return []
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        let (data, _) = try await URLSession.shared.data(for: req)
        struct TagsResp: Decodable {
            struct Model: Decodable { let name: String }
            let models: [Model]
        }
        let decoded = try JSONDecoder().decode(TagsResp.self, from: data)
        return decoded.models.map(\.name)
    }

    static func refineTitleWithOllama(
        host: String = "http://127.0.0.1:11434",
        model: String,
        brief: String,
        keywords: String,
        category: String,
        maxLength: Int = 8
    ) async throws -> String {
        guard let url = URL(string: "\(host.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/api/chat") else {
            throw URLError(.badURL)
        }
        let prompt = """
        请把下面这张照片的描述提炼成一个极简中文文件名标题：
        要求：严格控制在4到\(maxLength)个中文字以内，不要任何标点符号、引号、空格或解释，只输出最终标题本身。
        类别：\(category)
        关键词：\(keywords)
        描述：\(brief)
        """
        let body: [String: Any] = [
            "model": model,
            "stream": false,
            "options": [
                "temperature": 0.1,
                "num_predict": 32
            ],
            "messages": [
                ["role": "user", "content": prompt]
            ]
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, _) = try await URLSession.shared.data(for: req)
        guard
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let message = json["message"] as? [String: Any],
            let content = message["content"] as? String
        else {
            return extractRuleBased(brief: brief, keywords: keywords, category: category, maxLength: maxLength)
        }

        // Strip potential <think>...</think> just in case user selects a thinking model
        var cleaned = content.replacingOccurrences(
            of: #"<think>[\s\S]*?</think>"#,
            with: "",
            options: .regularExpression
        )
        cleaned = cleaned.components(separatedBy: .newlines).first ?? cleaned
        cleaned = sanitizeTitle(cleaned)
        if cleaned.isEmpty {
            return extractRuleBased(brief: brief, keywords: keywords, category: category, maxLength: maxLength)
        }
        return String(cleaned.prefix(maxLength))
    }
}
