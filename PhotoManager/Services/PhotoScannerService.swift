import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

enum PhotoDateParser {
    private static let screenshotRegex = try! NSRegularExpression(
        pattern: #"(screenshot|screen[_ -]?shot|截屏|截图)"#,
        options: [.caseInsensitive]
    )
    // Supports YYYYMMDD_HHMMSS, YYYY-MM-DD-HH-MM-SS, YYYY-MM-DD HH:MM:SS, YYYYMMDD
    private static let dateNameRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)(20\d{2}|19\d{2})[-_]?(\d{2})[-_]?(\d{2})(?:[-_ ]?(\d{2})[-_:]?(\d{2})[-_:]?(\d{2}))?(?!\d)"#,
        options: []
    )
    // WeChat mmexport<13-digit ms> or standalone 13-digit ms timestamp (2005~2030)
    private static let unixMsRegex = try! NSRegularExpression(
        pattern: #"(?:mmexport|wx_camera|SAVE_)?(1[1-8]\d{11})(?!\d)"#,
        options: [.caseInsensitive]
    )

    static func isScreenshotFileName(_ name: String) -> Bool {
        let range = NSRange(name.startIndex..., in: name)
        return screenshotRegex.firstMatch(in: name, options: [], range: range) != nil
    }

    static func parseExifDate(_ raw: String?) -> String? {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
            return nil
        }
        s = s.replacingOccurrences(of: "\0", with: "")
        let prefix = String(s.prefix(19))
        let fmts = ["yyyy:MM:dd HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy:MM:dd HH:mm"]
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        for fmt in fmts {
            df.dateFormat = fmt
            if let d = df.date(from: prefix) {
                let cal = Calendar.current
                let y = cal.component(.year, from: d)
                if (1990...2035).contains(y) {
                    let out = DateFormatter()
                    out.locale = Locale(identifier: "en_US_POSIX")
                    out.dateFormat = "yyyy-MM-dd HH:mm:ss"
                    return out.string(from: d)
                }
            }
        }
        return nil
    }

    static func parseDateFromFileName(_ name: String) -> (String, String)? {
        let ns = name as NSString
        let range = NSRange(location: 0, length: ns.length)

        if let m = dateNameRegex.firstMatch(in: name, options: [], range: range) {
            let y = Int(ns.substring(with: m.range(at: 1))) ?? 0
            let mo = Int(ns.substring(with: m.range(at: 2))) ?? 0
            let d = Int(ns.substring(with: m.range(at: 3))) ?? 0
            let hh = m.range(at: 4).location != NSNotFound ? (Int(ns.substring(with: m.range(at: 4))) ?? 0) : 0
            let mm = m.range(at: 5).location != NSNotFound ? (Int(ns.substring(with: m.range(at: 5))) ?? 0) : 0
            let ss = m.range(at: 6).location != NSNotFound ? (Int(ns.substring(with: m.range(at: 6))) ?? 0) : 0
            if (1990...2035).contains(y), (1...12).contains(mo), (1...31).contains(d),
               (0...23).contains(hh), (0...59).contains(mm), (0...59).contains(ss)
            {
                let formatted = String(format: "%04d-%02d-%02d %02d:%02d:%02d", y, mo, d, hh, mm, ss)
                return (formatted, "filename")
            }
        }

        if let m = unixMsRegex.firstMatch(in: name, options: [], range: range),
           m.range(at: 1).location != NSNotFound,
           let ms = Double(ns.substring(with: m.range(at: 1)))
        {
            let date = Date(timeIntervalSince1970: ms / 1000.0)
            let y = Calendar.current.component(.year, from: date)
            if (2005...2030).contains(y) {
                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.dateFormat = "yyyy-MM-dd HH:mm:ss"
                return (df.string(from: date), "unix_ts")
            }
        }

        return nil
    }
}

enum PhotoScannerService {
    /// Incremental images-only scan + SHA-256 + EXIF + native ImageIO dHash + Union-Find deduplication.
    static func scanDirectory(
        sourceRoot: String,
        db: DatabaseService,
        maxHamming: Int = 4,
        onProgress: @escaping @Sendable (ScanProgress) -> Void
    ) async throws -> (ScanProgress, RefineStats) {
        let rootURL = URL(fileURLWithPath: sourceRoot).standardizedFileURL
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootURL.path) else {
            throw DatabaseError.openFailed("目标目录不存在或移动硬盘未连接：\(sourceRoot)")
        }

        var progress = ScanProgress(phase: "枚举图片文件...")
        onProgress(progress)

        let existing = try await db.fetchExistingFileSignatures()

        // 1. Discover all image files cleanly (skipping videos, hidden files, ._*, _photo_manager, _待清理副本, .photoslibrary)
        var discovered: [(url: URL, relPath: String, ext: String)] = []
        let rootPathWithSlash = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"

        let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )

        while let itemURL = enumerator?.nextObject() as? URL {
            if Task.isCancelled { break }
            let name = itemURL.lastPathComponent
            if name.hasPrefix(".") || name.hasPrefix("._") {
                continue
            }
            let values = try? itemURL.resourceValues(forKeys: [.isDirectoryKey])
            if values?.isDirectory == true {
                if name == "_photo_manager" || name == "_待清理副本" || name.lowercased().hasSuffix(".photoslibrary") {
                    enumerator?.skipDescendants()
                }
                continue
            }

            let ext = itemURL.pathExtension.isEmpty ? "" : ".\(itemURL.pathExtension.lowercased())"
            if !Taxonomy.imageExtensions.contains(ext) {
                progress.ignoredNonImages += 1
                continue
            }

            let stdPath = itemURL.standardizedFileURL.path
            let relPath = stdPath.hasPrefix(rootPathWithSlash) ? String(stdPath.dropFirst(rootPathWithSlash.count)) : name
            discovered.append((itemURL, relPath, ext))
        }

        progress.discoveredImages = discovered.count
        progress.phase = "增量解析 EXIF / SHA-256 / dHash"
        onProgress(progress)

        let mtimeDF = DateFormatter()
        mtimeDF.locale = Locale(identifier: "en_US_POSIX")
        mtimeDF.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var batch: [ScannedImageInput] = []
        batch.reserveCapacity(40)

        for entry in discovered {
            if Task.isCancelled { break }
            progress.processed += 1
            progress.currentFile = entry.relPath

            do {
                let attrs = try fm.attributesOfItem(atPath: entry.url.path)
                let sizeBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                let mtimeDate = (attrs[.modificationDate] as? Date) ?? Date()
                let mtimeIso = mtimeDF.string(from: mtimeDate)

                if let prev = existing[entry.relPath], prev.0 == sizeBytes && prev.1 == mtimeIso {
                    progress.skipped += 1
                    if progress.processed % 100 == 0 || progress.processed == progress.discoveredImages {
                        onProgress(progress)
                    }
                    continue
                }

                let sha = try computeSHA256(url: entry.url)
                let meta = extractImageMetaAndDHash(url: entry.url)

                let takenAt: String
                let dateSource: String
                if let exifDate = meta.takenAt {
                    takenAt = exifDate
                    dateSource = "exif"
                } else if let (fnDate, fnSrc) = PhotoDateParser.parseDateFromFileName(entry.url.lastPathComponent) {
                    takenAt = fnDate
                    dateSource = fnSrc
                } else {
                    takenAt = mtimeIso
                    dateSource = "mtime"
                }

                let item = ScannedImageInput(
                    relPath: entry.relPath,
                    absPath: entry.url.standardizedFileURL.path,
                    fileName: entry.url.lastPathComponent,
                    ext: entry.ext,
                    sizeBytes: sizeBytes,
                    mtimeIso: mtimeIso,
                    takenAt: takenAt,
                    dateSource: dateSource,
                    cameraMake: meta.cameraMake,
                    cameraModel: meta.cameraModel,
                    width: meta.width,
                    height: meta.height,
                    isScreenshotName: PhotoDateParser.isScreenshotFileName(entry.url.lastPathComponent),
                    sha256: sha,
                    dhash: meta.dhash
                )
                batch.append(item)

                if batch.count >= 40 {
                    let res = try await db.upsertScannedImages(batch)
                    progress.added += res.added
                    progress.updated += res.updated
                    batch.removeAll(keepingCapacity: true)
                    onProgress(progress)
                } else if progress.processed % 10 == 0 {
                    onProgress(progress)
                }
            } catch {
                progress.errors += 1
                onProgress(progress)
            }
        }

        if !batch.isEmpty {
            let res = try await db.upsertScannedImages(batch)
            progress.added += res.added
            progress.updated += res.updated
            batch.removeAll()
        }

        progress.phase = "执行去重聚类与时间修复..."
        onProgress(progress)

        let refineStats = try await db.refineLibrary(maxHamming: maxHamming)
        progress.phase = Task.isCancelled ? "已中断（进度已保存）" : "扫描与去重完成"
        onProgress(progress)

        return (progress, refineStats)
    }

    // MARK: - Streaming SHA-256

    private static func computeSHA256(url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024)
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Native ImageIO EXIF + 64-bit dHash (supports JPG/PNG/HEIC/WebP/NEF RAW)

    private struct ExtractedMeta {
        var takenAt: String? = nil
        var cameraMake: String = ""
        var cameraModel: String = ""
        var width: Int = 0
        var height: Int = 0
        var dhash: String = ""
    }

    private static func extractImageMetaAndDHash(url: URL) -> ExtractedMeta {
        var meta = ExtractedMeta()
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary) else {
            return meta
        }

        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            let rawW = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let rawH = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            let orient = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            if (5...8).contains(orient) {
                meta.width = rawH
                meta.height = rawW
            } else {
                meta.width = rawW
                meta.height = rawH
            }

            if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                if let make = tiff[kCGImagePropertyTIFFMake] as? String {
                    meta.cameraMake = make.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if let model = tiff[kCGImagePropertyTIFFModel] as? String {
                    meta.cameraModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if meta.takenAt == nil, let dtStr = tiff[kCGImagePropertyTIFFDateTime] as? String {
                    meta.takenAt = PhotoDateParser.parseExifDate(dtStr)
                }
            }

            if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                if let dtOrig = exif[kCGImagePropertyExifDateTimeOriginal] as? String,
                   let parsed = PhotoDateParser.parseExifDate(dtOrig)
                {
                    meta.takenAt = parsed
                } else if let dtDig = exif[kCGImagePropertyExifDateTimeDigitized] as? String,
                          let parsed = PhotoDateParser.parseExifDate(dtDig)
                {
                    meta.takenAt = parsed
                }
            }
        }

        // Compute 64-bit dHash using 9x8 grayscale thumbnail via hardware-accelerated ImageIO
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 64
        ]
        if let cgThumb = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) {
            meta.dhash = computeDHash(cgImage: cgThumb)
        }
        return meta
    }

    private static func computeDHash(cgImage: CGImage) -> String {
        let w = 9
        let h = 8
        var pixels = [UInt8](repeating: 0, count: w * h)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return ""
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        var bits: UInt64 = 0
        for row in 0..<h {
            let rowStart = row * w
            for col in 0..<8 {
                bits <<= 1
                if pixels[rowStart + col] < pixels[rowStart + col + 1] {
                    bits |= 1
                }
            }
        }
        return String(format: "%016llx", bits)
    }
}
