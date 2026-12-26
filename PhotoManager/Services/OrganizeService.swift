import Foundation

enum OrganizeService {
    /// Builds a dry-run archive plan with refined rules for screenshots, documents/receipts, duplicates, and blurry shots.
    static func buildPlan(photos: [PhotoRecord], config: OrganizeConfig) -> ([OrganizePlanItem], [OrganizeBucketSummary]) {
        let fm = FileManager.default
        let targetRootURL = URL(fileURLWithPath: config.targetRoot).standardizedFileURL

        var items: [OrganizePlanItem] = []
        items.reserveCapacity(photos.count)
        var bucketCounts: [String: (count: Int, bytes: Int64)] = [:]

        for p in photos {
            let taken = p.effectiveDate
            let year: String = {
                if taken.count >= 4, taken.prefix(4).allSatisfy(\.isNumber) {
                    return String(taken.prefix(4))
                }
                return "未知年份"
            }()
            let month: String = {
                if taken.count >= 7 {
                    let s = taken.index(taken.startIndex, offsetBy: 5)
                    let e = taken.index(taken.startIndex, offsetBy: 7)
                    let m = String(taken[s..<e])
                    if m.allSatisfy(\.isNumber) { return m }
                }
                return "00"
            }()

            let cat = p.category.trimmingCharacters(in: .whitespacesAndNewlines)
            let safeCat = ShortTitleGenerator.sanitizeTitle(cat.isEmpty ? "未分类" : cat)

            let topBucket: String
            let relComponents: [String]
            let reason: String

            if config.separateExactDups && p.dupRole == "exact_dup" {
                topBucket = "待确认_完全重复"
                relComponents = [topBucket, p.matchGroup.isEmpty ? "DUP" : p.matchGroup, p.fileName]
                reason = "完全重复副本（主图已保留）"
            } else if config.separateLowResDups && p.dupRole == "low_res_dup" {
                topBucket = "待确认_低清重复"
                relComponents = [topBucket, p.matchGroup.isEmpty ? "LOW" : p.matchGroup, p.fileName]
                reason = "低分辨率副本（主图已保留高清）"
            } else if config.separateBlurry && (p.quality == "严重模糊/废片" || p.quality == "疑似误拍" || p.quality == "过曝/过暗") {
                topBucket = "待确认_疑似废片"
                relComponents = [topBucket, year, p.fileName]
                reason = "AI画质建议：\(p.quality)"
            } else if config.separateScreenshots && (cat == "屏幕截图" || p.isScreenshotName) {
                topBucket = "屏幕截图"
                relComponents = [topBucket, year, "\(year)-\(month)", p.fileName]
                reason = "屏幕截图独立归档"
            } else if config.separateDocumentsAndReceipts && (cat == "文档证件" || cat == "发票小票") {
                topBucket = "文档与票据"
                relComponents = [topBucket, cat, year, p.fileName]
                reason = "\(cat)独立归档"
            } else if config.separateUnreliableDates && p.dateSource == "mtime" {
                topBucket = "待确认_无拍摄时间"
                relComponents = [topBucket, year, p.fileName]
                reason = "仅文件修改时间（无 EXIF/文件名日期）"
            } else {
                topBucket = "照片"
                switch config.photoLayout {
                case .yearMonth:
                    relComponents = [topBucket, year, "\(year)-\(month)", p.fileName]
                    reason = "照片按年月归档"
                case .yearCategory:
                    relComponents = [topBucket, year, safeCat, p.fileName]
                    reason = "照片按年份/类别归档"
                case .categoryYear:
                    relComponents = [topBucket, safeCat, year, p.fileName]
                    reason = "照片按类别/年份归档"
                }
            }

            let relPath = relComponents.joined(separator: "/")
            let absURL = targetRootURL.appendingPathComponent(relPath)
            let exists = fm.fileExists(atPath: p.absPath)
            let alreadyThere = URL(fileURLWithPath: p.absPath).standardizedFileURL.path == absURL.standardizedFileURL.path

            items.append(
                OrganizePlanItem(
                    id: p.id,
                    photo: p,
                    isSelected: exists && !alreadyThere,
                    topBucket: topBucket,
                    targetRelPath: relPath,
                    targetAbsPath: absURL.path,
                    reason: reason,
                    fileExists: exists,
                    alreadyAtTarget: alreadyThere
                )
            )

            var cur = bucketCounts[topBucket] ?? (0, 0)
            cur.count += 1
            cur.bytes += p.sizeBytes
            bucketCounts[topBucket] = cur
        }

        let bucketOrder = [
            "照片", "屏幕截图", "文档与票据",
            "待确认_完全重复", "待确认_低清重复", "待确认_疑似废片", "待确认_无拍摄时间"
        ]
        let summaries = bucketCounts
            .map { OrganizeBucketSummary(name: $0.key, count: $0.value.count, totalBytes: $0.value.bytes) }
            .sorted { a, b in
                let ia = bucketOrder.firstIndex(of: a.name) ?? 99
                let ib = bucketOrder.firstIndex(of: b.name) ?? 99
                if ia != ib { return ia < ib }
                return a.count > b.count
            }

        return (items, summaries)
    }

    /// Safe cross-volume move: atomic `moveItem` on same volume; copy -> size-verify -> remove on cross-volume.
    static func safeMoveFile(from srcURL: URL, to dstURL: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dstURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let srcVol = try? srcURL.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        let dstVol = try? dstURL.deletingLastPathComponent().resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        let sameVolume = (srcVol != nil && dstVol != nil && srcVol == dstVol)

        if sameVolume {
            try fm.moveItem(at: srcURL, to: dstURL)
            return
        }

        // Cross-volume safe transfer: copy -> verify byte count -> delete original
        let srcAttrs = try fm.attributesOfItem(atPath: srcURL.path)
        let srcSize = (srcAttrs[.size] as? NSNumber)?.int64Value ?? -1

        try fm.copyItem(at: srcURL, to: dstURL)

        let dstAttrs = try fm.attributesOfItem(atPath: dstURL.path)
        let dstSize = (dstAttrs[.size] as? NSNumber)?.int64Value ?? -2

        guard srcSize >= 0 && srcSize == dstSize else {
            try? fm.removeItem(at: dstURL)
            throw NSError(
                domain: "PhotoManager.Organize",
                code: 5001,
                userInfo: [NSLocalizedDescriptionKey: "跨盘复制校验失败（原大小 \(srcSize) ≠ 目标大小 \(dstSize)），已保留原文件"]
            )
        }

        try fm.removeItem(at: srcURL)
    }

    /// Exports organize preview plan as UTF-8-SIG CSV for Excel / Numbers.
    static func exportPlanCSV(items: [OrganizePlanItem], to destinationURL: URL) throws {
        var lines: [String] = []
        lines.reserveCapacity(items.count + 1)
        lines.append(["原路径", "目标路径", "归档分组", "归档原因"].map(csvEscape).joined(separator: ","))
        for item in items {
            lines.append([item.photo.absPath, item.targetAbsPath, item.topBucket, item.reason].map(csvEscape).joined(separator: ","))
        }
        let content = "\u{FEFF}" + lines.joined(separator: "\n") + "\n"
        try content.write(to: destinationURL, atomically: true, encoding: .utf8)
    }

    /// Exports full photo catalog as UTF-8-SIG CSV (compatible with Excel / Numbers).
    static func exportCatalogCSV(photos: [PhotoRecord], to destinationURL: URL) throws {
        let headers = [
            "ID", "相对路径", "文件名", "扩展名", "大小(MB)",
            "拍摄/参考时间", "时间来源", "设备型号", "宽", "高", "像素(万)",
            "相似/重复组", "是否主图", "重复角色",
            "AI状态", "主类别", "场景环境", "活动主题", "光线氛围", "画质建议",
            "含文字", "简短标题", "关键词标签", "一句话描述"
        ]
        var lines: [String] = []
        lines.reserveCapacity(photos.count + 1)
        lines.append(headers.map(csvEscape).joined(separator: ","))

        for p in photos {
            let sizeMB = String(format: "%.2f", Double(p.sizeBytes) / 1_048_576.0)
            let mp = (p.width > 0 && p.height > 0) ? String(format: "%.1f", Double(p.width * p.height) / 10_000.0) : ""
            let row: [String] = [
                "\(p.id)", p.relPath, p.fileName, p.ext, sizeMB,
                p.effectiveDate, Taxonomy.dateSourceLabel(p.dateSource), p.cameraModel,
                p.width > 0 ? "\(p.width)" : "", p.height > 0 ? "\(p.height)" : "", mp,
                p.matchGroup, p.isPrimary ? "是" : "否", Taxonomy.dupRoleLabel(p.dupRole),
                p.aiStatus, p.category, p.scene, p.activity, p.lighting, p.quality,
                p.hasText ? "是" : "否", p.displayShortTitle, p.keywords, p.brief
            ]
            lines.append(row.map(csvEscape).joined(separator: ","))
        }

        let content = "\u{FEFF}" + lines.joined(separator: "\n") + "\n"
        try content.write(to: destinationURL, atomically: true, encoding: .utf8)
    }

    private static func csvEscape(_ s: String) -> String {
        if s.contains(",") || s.contains("\"") || s.contains("\n") || s.contains("\r") {
            return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return s
    }
}
