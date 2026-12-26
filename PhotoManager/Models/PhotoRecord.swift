import Foundation

struct PhotoRecord: Identifiable, Hashable, Sendable {
    let id: Int64
    var relPath: String
    var absPath: String
    var fileName: String
    var ext: String
    var mediaType: String
    var sizeBytes: Int64
    var mtimeIso: String
    var takenAt: String
    var dateSource: String
    var cameraMake: String
    var cameraModel: String
    var width: Int
    var height: Int
    var isScreenshotName: Bool
    var sha256: String
    var matchGroup: String
    var isPrimary: Bool
    var primaryId: Int64?
    var dupRole: String
    var aiStatus: String
    var aiModel: String
    var category: String
    var scene: String
    var activity: String
    var lighting: String
    var quality: String
    var hasText: Bool
    var keywords: String
    var brief: String
    var shortTitle: String

    var fileURL: URL {
        URL(fileURLWithPath: absPath)
    }

    var effectiveDate: String {
        if !takenAt.isEmpty { return takenAt }
        if !mtimeIso.isEmpty { return mtimeIso }
        return ""
    }

    var yearString: String {
        let d = effectiveDate
        if d.count >= 4 {
            return String(d.prefix(4))
        }
        return "未知"
    }

    var cacheKey: String {
        if !sha256.isEmpty {
            return sha256
        }
        return "id_\(id)"
    }

    var pixelArea: Int {
        width * height
    }

    var resolutionText: String {
        if width > 0 && height > 0 {
            let mp = Double(width * height) / 10_000.0
            return "\(width) × \(height) (\(String(format: "%.0f", mp))万像素)"
        }
        return "未知分辨率"
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    var displayShortTitle: String {
        if !shortTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return shortTitle
        }
        return ShortTitleGenerator.extractRuleBased(
            brief: brief,
            keywords: keywords,
            category: category,
            maxLength: 8
        )
    }

    var isTagged: Bool {
        aiStatus == "done" || aiStatus == "synced"
    }

    var isQuarantined: Bool {
        relPath.contains("_待清理副本/") || absPath.contains("/_待清理副本/")
    }
}

struct FacetBucket: Identifiable, Hashable, Sendable {
    var id: String { value }
    let value: String
    let count: Int
}

struct LibraryFacets: Sendable {
    var totalImages: Int = 0
    var taggedImages: Int = 0
    var pendingPrimaryImages: Int = 0
    var errorImages: Int = 0
    var withTextCount: Int = 0
    var primaryCount: Int = 0
    var duplicateGroupCount: Int = 0
    var categories: [FacetBucket] = []
    var years: [FacetBucket] = []
    var scenes: [FacetBucket] = []
    var activities: [FacetBucket] = []
    var lightings: [FacetBucket] = []
    var qualities: [FacetBucket] = []
    var dateSources: [FacetBucket] = []
    var dupRoles: [FacetBucket] = []
}

enum PhotoSortOption: String, CaseIterable, Identifiable {
    case dateDesc = "时间降序 (最新优先)"
    case dateAsc = "时间升序 (最早优先)"
    case nameAsc = "文件名 A→Z"
    case nameDesc = "文件名 Z→A"
    case sizeDesc = "文件大小降序"

    var id: String { rawValue }

    var sqlOrderBy: String {
        switch self {
        case .dateDesc: return "COALESCE(NULLIF(taken_at,''), mtime_iso) DESC, id DESC"
        case .dateAsc: return "COALESCE(NULLIF(taken_at,''), mtime_iso) ASC, id ASC"
        case .nameAsc: return "file_name COLLATE NOCASE ASC, id ASC"
        case .nameDesc: return "file_name COLLATE NOCASE DESC, id DESC"
        case .sizeDesc: return "size_bytes DESC, id ASC"
        }
    }
}

struct FilterState: Equatable {
    var searchText: String = ""
    var category: String? = nil
    var year: String? = nil
    var scene: String? = nil
    var activity: String? = nil
    var lighting: String? = nil
    var quality: String? = nil
    var dateSource: String? = nil
    var dupRole: String? = nil
    var onlyWithText: Bool = false
    var onlyPrimaries: Bool = false
    var hideQuarantined: Bool = true
    var sortOption: PhotoSortOption = .dateDesc

    var hasActiveFilters: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || category != nil
            || year != nil
            || scene != nil
            || activity != nil
            || lighting != nil
            || quality != nil
            || dateSource != nil
            || dupRole != nil
            || onlyWithText
            || onlyPrimaries
    }

    mutating func reset() {
        searchText = ""
        category = nil
        year = nil
        scene = nil
        activity = nil
        lighting = nil
        quality = nil
        dateSource = nil
        dupRole = nil
        onlyWithText = false
        onlyPrimaries = false
    }
}

enum WorkspaceTab: String, CaseIterable, Identifiable {
    case gallery = "图库"
    case smartSearch = "智能找图"
    case scanAndTag = "扫描打标"
    case duplicates = "重复对比"
    case batchRename = "批量重命名"
    case organize = "智能归档"
    case renameHistory = "撤销历史"

    var id: String { rawValue }
}

enum RenameDateFormat: String, CaseIterable, Identifiable {
    case compactDateTime = "YYYYMMDD_HHMMSS（推荐）"
    case dashedDateTime = "YYYY-MM-DD_HH-MM-SS"
    case compactDate = "YYYYMMDD"
    case dashedDate = "YYYY-MM-DD"

    var id: String { rawValue }
}

enum RenameScope: String, CaseIterable, Identifiable {
    case filtered = "当前筛选结果"
    case selected = "当前已勾选照片"
    case allTagged = "全库已打标图片"

    var id: String { rawValue }
}

struct RenamePreviewRow: Identifiable, Hashable {
    let id: Int64
    let photo: PhotoRecord
    var isSelected: Bool
    var customShortTitle: String
    var proposedFileName: String
    var isAlreadyFormatted: Bool
    var hasChanged: Bool
    var fileExists: Bool
    var note: String
}

struct RenameLogItem: Identifiable, Hashable, Sendable {
    let id: Int64
    let batchId: String
    let fileId: Int64
    let oldRelPath: String
    let newRelPath: String
    let oldAbsPath: String
    let newAbsPath: String
    let oldFileName: String
    let newFileName: String
    let renamedAt: String
    let undone: Bool
}

struct RenameBatchSummary: Identifiable, Hashable, Sendable {
    var id: String { batchId }
    let batchId: String
    let renamedAt: String
    let totalCount: Int
    let activeCount: Int
    let undoneCount: Int
    let sampleOldName: String
    let sampleNewName: String

    var isFullyUndone: Bool {
        activeCount == 0
    }
}

// MARK: - Phase 2 Models: Multi-Library, Scan, Tagging, Duplicates & Quarantine

enum LibraryVolumeState: Sendable {
    case onlineWritable
    case onlineReadOnly
    case offline

    var label: String {
        switch self {
        case .onlineWritable: return "在线"
        case .onlineReadOnly: return "只读盘"
        case .offline: return "离线(仅查索引)"
        }
    }
}

struct LibraryEntry: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var sourceRoot: String
    var dbPath: String

    init(id: UUID = UUID(), name: String, sourceRoot: String, dbPath: String) {
        self.id = id
        self.name = name
        self.sourceRoot = sourceRoot
        self.dbPath = dbPath
    }

    // Backward-compatible decoding for Phase 1 UserDefaults entries without sourceRoot
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        dbPath = try c.decode(String.self, forKey: .dbPath)
        if let sr = try c.decodeIfPresent(String.self, forKey: .sourceRoot), !sr.isEmpty {
            sourceRoot = sr
        } else {
            let dbURL = URL(fileURLWithPath: dbPath)
            let parent = dbURL.deletingLastPathComponent()
            if parent.lastPathComponent == "_photo_manager" {
                sourceRoot = parent.deletingLastPathComponent().path
            } else {
                sourceRoot = parent.path
            }
        }
    }

    var isExternalDrive: Bool {
        sourceRoot.hasPrefix("/Volumes/")
    }

    var volumeState: LibraryVolumeState {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceRoot) else {
            return .offline
        }
        return fm.isWritableFile(atPath: sourceRoot) ? .onlineWritable : .onlineReadOnly
    }
}

struct ScannedImageInput: Sendable {
    let relPath: String
    let absPath: String
    let fileName: String
    let ext: String
    let sizeBytes: Int64
    let mtimeIso: String
    let takenAt: String
    let dateSource: String
    let cameraMake: String
    let cameraModel: String
    let width: Int
    let height: Int
    let isScreenshotName: Bool
    let sha256: String
    let dhash: String
}

struct RefineStats: Sendable {
    var unixTsRecovered: Int = 0
    var matchGroups: Int = 0
    var exactDups: Int = 0
    var lowResDups: Int = 0
    var similarDups: Int = 0
    var datesBorrowed: Int = 0
    var syncedTags: Int = 0
}

struct ScanProgress: Sendable {
    var discoveredImages: Int = 0
    var processed: Int = 0
    var added: Int = 0
    var updated: Int = 0
    var skipped: Int = 0
    var ignoredNonImages: Int = 0
    var errors: Int = 0
    var currentFile: String = ""
    var phase: String = "准备中"
}

struct AITagOutput: Sendable {
    let category: String
    let scene: String
    let activity: String
    let lighting: String
    let quality: String
    let hasText: Bool
    let keywords: String
    let brief: String
    let shortTitle: String
    let rawJSON: String
}

struct RecentTagLogEntry: Identifiable, Hashable, Sendable {
    let id: Int64
    let fileName: String
    let absPath: String
    let cacheKey: String
    let category: String
    let shortTitle: String
    let brief: String
    let seconds: Double
    let error: String?
}

enum DuplicateGroupFilter: String, CaseIterable, Identifiable {
    case all = "全部重复组"
    case exact = "含完全重复"
    case lowRes = "含低清副本"
    case similar = "含高度相似"

    var id: String { rawValue }
}

struct DuplicateGroupItem: Identifiable, Hashable, Sendable {
    var id: String { groupName }
    let groupName: String
    let photos: [PhotoRecord]

    var primaryPhoto: PhotoRecord? {
        photos.first(where: \.isPrimary) ?? photos.first
    }

    var nonPrimaryPhotos: [PhotoRecord] {
        photos.filter { !$0.isPrimary && !$0.isQuarantined }
    }

    var reclaimableBytes: Int64 {
        nonPrimaryPhotos.reduce(0) { $0 + $1.sizeBytes }
    }

    var hasExactDup: Bool {
        photos.contains { $0.dupRole == "exact_dup" && !$0.isQuarantined }
    }

    var hasLowResDup: Bool {
        photos.contains { $0.dupRole == "low_res_dup" && !$0.isQuarantined }
    }

    var hasSimilarDup: Bool {
        photos.contains { $0.dupRole == "similar_dup" && !$0.isQuarantined }
    }
}

struct MoveLogEntry: Identifiable, Hashable, Sendable {
    let id: Int64
    let batchId: String
    let fileId: Int64
    let srcPath: String
    let dstPath: String
    let reason: String
    let movedAt: String
    let undone: Bool
}

struct MoveBatchSummary: Identifiable, Hashable, Sendable {
    var id: String { batchId }
    let batchId: String
    let movedAt: String
    let totalCount: Int
    let activeCount: Int
    let undoneCount: Int
    let sampleReason: String
    let sampleDstPath: String

    var isFullyUndone: Bool {
        activeCount == 0
    }
}

enum OrganizePhotoLayout: String, CaseIterable, Identifiable {
    case yearMonth = "照片/年份/年-月（推荐）"
    case yearCategory = "照片/年份/主类别"
    case categoryYear = "照片/主类别/年份"

    var id: String { rawValue }
}

struct OrganizeConfig: Equatable, Sendable {
    var targetRoot: String = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Desktop/Photo/organized").path
    var photoLayout: OrganizePhotoLayout = .yearMonth
    var separateScreenshots: Bool = true
    var separateDocumentsAndReceipts: Bool = true
    var separateExactDups: Bool = true
    var separateLowResDups: Bool = true
    var separateBlurry: Bool = true
    var separateUnreliableDates: Bool = false
}

struct OrganizePlanItem: Identifiable, Hashable, Sendable {
    let id: Int64
    let photo: PhotoRecord
    var isSelected: Bool
    let topBucket: String
    let targetRelPath: String
    let targetAbsPath: String
    let reason: String
    let fileExists: Bool
    let alreadyAtTarget: Bool
}

struct OrganizeBucketSummary: Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let count: Int
    let totalBytes: Int64
}

struct OrganizeApplyResult: Sendable {
    let batchId: String
    let moved: Int
    let skipped: Int
    let failures: [String]
}

// MARK: - Smart AI Photo Search Models

struct SmartSearchPlan: Sendable {
    let intentSummary: String
    let categories: [String]
    let scenes: [String]
    let activities: [String]
    let lightings: [String]
    let qualities: [String]
    let years: [String]
    let hasText: Bool?
    let mustKeywords: [String]
    let relatedKeywords: [String]
    let visualDetails: String
}

struct SmartSearchHit: Identifiable, Hashable, Sendable {
    var id: Int64 { photo.id }
    let photo: PhotoRecord
    var score: Int                  // 0...100
    var matchLevel: String          // "高度匹配" / "比较接近" / "可能相关" / "不太符合"
    var reason: String
    var visuallyVerified: Bool
}
