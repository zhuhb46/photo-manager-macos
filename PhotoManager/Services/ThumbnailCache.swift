import AppKit
import Foundation
import ImageIO

final class ThumbnailCache: @unchecked Sendable {
    static let shared = ThumbnailCache()

    private let memoryCache = NSCache<NSString, NSImage>()
    private let diskCacheDir: URL
    private let decodeQueue: OperationQueue

    private init() {
        memoryCache.countLimit = 900
        memoryCache.totalCostLimit = 180 * 1024 * 1024

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        diskCacheDir = appSupport
            .appendingPathComponent("PhotoManager", isDirectory: true)
            .appendingPathComponent("Thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskCacheDir, withIntermediateDirectories: true)

        decodeQueue = OperationQueue()
        decodeQueue.name = "com.photomanager.thumbnail.decode"
        decodeQueue.maxConcurrentOperationCount = 6
        decodeQueue.qualityOfService = .userInitiated
    }

    func cachedImage(cacheKey: String, pixelSize: Int) -> NSImage? {
        let key = "\(cacheKey)_\(pixelSize)" as NSString
        return memoryCache.object(forKey: key)
    }

    func loadThumbnail(url: URL, cacheKey: String, pixelSize: Int) async -> NSImage? {
        let memKey = "\(cacheKey)_\(pixelSize)" as NSString
        if let hit = memoryCache.object(forKey: memKey) {
            return hit
        }

        return await withCheckedContinuation { continuation in
            decodeQueue.addOperation { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                if let hit = self.memoryCache.object(forKey: memKey) {
                    continuation.resume(returning: hit)
                    return
                }

                let diskFile = self.diskCacheURL(cacheKey: cacheKey, pixelSize: pixelSize)
                if FileManager.default.fileExists(atPath: diskFile.path),
                   let diskImage = NSImage(contentsOf: diskFile)
                {
                    self.memoryCache.setObject(diskImage, forKey: memKey)
                    continuation.resume(returning: diskImage)
                    return
                }

                guard let cgImg = Self.decodeThumbnailCGImage(url: url, maxPixelSize: pixelSize) else {
                    continuation.resume(returning: nil)
                    return
                }

                let nsImg = NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height))
                self.memoryCache.setObject(nsImg, forKey: memKey)
                Self.writeJPEGToDisk(cgImg: cgImg, destinationURL: diskFile)
                continuation.resume(returning: nsImg)
            }
        }
    }

    private func diskCacheURL(cacheKey: String, pixelSize: Int) -> URL {
        let safeName = cacheKey.replacingOccurrences(of: "/", with: "_")
        let prefix = String(safeName.prefix(2))
        let subDir = diskCacheDir.appendingPathComponent(prefix, isDirectory: true)
        try? FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        return subDir.appendingPathComponent("\(safeName)_\(pixelSize).jpg")
    }

    private static func decodeThumbnailCGImage(url: URL, maxPixelSize: Int) -> CGImage? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let sourceOpts: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary) else {
            return nil
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary)
    }

    private static func writeJPEGToDisk(cgImg: CGImage, destinationURL: URL) {
        guard let dest = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            "public.jpeg" as CFString,
            1,
            nil
        ) else { return }
        let opts: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.78
        ]
        CGImageDestinationAddImage(dest, cgImg, opts as CFDictionary)
        CGImageDestinationFinalize(dest)
    }

    func clearMemoryCache() {
        memoryCache.removeAllObjects()
    }
}
