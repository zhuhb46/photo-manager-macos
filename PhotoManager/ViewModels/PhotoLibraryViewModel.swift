import AppKit
import CryptoKit
import Foundation
import SwiftUI

@MainActor
@Observable
final class PhotoLibraryViewModel {
    static var defaultSourceRoot: String {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Desktop/Photo/history").path
    }
    static var defaultDBPath: String {
        URL(fileURLWithPath: defaultSourceRoot)
            .appendingPathComponent("_photo_manager/catalog.db")
            .path
    }
    private static let savedLibrariesKey = "PhotoManager.SavedLibraries.v2"
    private static let legacyLibrariesKey = "PhotoManager.SavedLibraries.v1"

    let db = DatabaseService()

    // Libraries (local folders + external drives)
    var libraries: [LibraryEntry] = []
    var activeLibrary: LibraryEntry? = nil

    // Navigation & Data
    var activeTab: WorkspaceTab = .gallery
    var filter = FilterState()
    var facets = LibraryFacets()
    var photos: [PhotoRecord] = []
    var selectedPhotoIDs: Set<Int64> = []
    var focusedPhotoID: Int64? = nil

    // Display settings
    var thumbnailScale: Double = 176
    var showInspector: Bool = true
    var isLoading: Bool = false
    var statusBanner: String? = nil
    var errorMessage: String? = nil

    // Phase 2: Scan State
    var isScanning: Bool = false
    var scanProgress = ScanProgress()
    private var scanTask: Task<Void, Never>?

    // Phase 2: Ollama Vision Tagger State
    var ollamaHost: String = "http://127.0.0.1:11434"
    var ollamaConnected: Bool = false
    var availableOllamaModels: [String] = []
    var selectedOllamaModel: String = "qwen3-vl:8b-instruct"
    var tagMaxSide: Int = 768
    var tagBatchLimit: Int = 0
    var tagRetryErrors: Bool = false
    var isTagging: Bool = false
    var tagTotalInRun: Int = 0
    var tagCompletedInRun: Int = 0
    var tagSuccessInRun: Int = 0
    var tagErrorInRun: Int = 0
    var tagAvgSeconds: Double = 0
    var currentlyTaggingPhoto: PhotoRecord? = nil
    var recentTagLogs: [RecentTagLogEntry] = []
    private var tagTask: Task<Void, Never>?

    // Phase 2: Duplicate Groups & Quarantine State
    var duplicateGroups: [DuplicateGroupItem] = []
    var moveLogs: [MoveLogEntry] = []

    // Phase 3: Smart Organize & Move Rollback State
    var organizeConfig = OrganizeConfig()
    private var organizeSourcePhotos: [PhotoRecord] = []
    var organizePlanItems: [OrganizePlanItem] = []
    var organizeBuckets: [OrganizeBucketSummary] = []
    var isOrganizing: Bool = false
    var moveBatches: [MoveBatchSummary] = []
    var selectedMoveBatchId: String? = nil
    var selectedMoveBatchLogs: [MoveLogEntry] = []

    // Smart AI Photo Search State
    var smartSearchQuery: String = ""
    var smartSearchOnlyPrimaries: Bool = true
    var smartSearchPlan: SmartSearchPlan? = nil
    var smartSearchHits: [SmartSearchHit] = []
    var isSmartSearching: Bool = false
    var smartSearchStageText: String = ""
    var isVisuallyVerifying: Bool = false
    var visualVerifyStatus: String = ""
    private var smartSearchTask: Task<Void, Never>?
    private var visualVerifyTask: Task<Void, Never>?

    // Batch Rename Workbench State
    var renameScope: RenameScope = .filtered
    var renameDateFormat: RenameDateFormat = .compactDateTime
    var renameSeparator: String = "_"
    var renameMaxTitleLength: Int = 8
    var skipAlreadyFormatted: Bool = true
    var renameRows: [RenamePreviewRow] = []
    var isRenaming: Bool = false
    var isRefiningTitles: Bool = false
    var refineProgressText: String = ""

    // Undo / History
    var renameBatches: [RenameBatchSummary] = []
    var selectedBatchLogs: [RenameLogItem] = []
    var selectedBatchId: String? = nil

    private var searchDebounceTask: Task<Void, Never>?
    private var refineTask: Task<Void, Never>?

    var focusedPhoto: PhotoRecord? {
        if let id = focusedPhotoID {
            if let p = photos.first(where: { $0.id == id }) {
                return p
            }
            if let h = smartSearchHits.first(where: { $0.photo.id == id }) {
                return h.photo
            }
        }
        return nil
    }

    init() {
        loadSavedLibraries()
        if let first = libraries.first {
            Task { await openLibrary(first) }
        }
    }

    // MARK: - Library Management (Local + External Drives)

    private func loadSavedLibraries() {
        if let data = UserDefaults.standard.data(forKey: Self.savedLibrariesKey)
            ?? UserDefaults.standard.data(forKey: Self.legacyLibrariesKey),
           let decoded = try? JSONDecoder().decode([LibraryEntry].self, from: data),
           !decoded.isEmpty
        {
            libraries = decoded
            saveLibraries()
        } else if FileManager.default.fileExists(atPath: Self.defaultDBPath) {
            libraries = [
                LibraryEntry(
                    name: "本地历史图库 (history)",
                    sourceRoot: Self.defaultSourceRoot,
                    dbPath: Self.defaultDBPath
                )
            ]
            saveLibraries()
        }
    }

    private func saveLibraries() {
        if let data = try? JSONEncoder().encode(libraries) {
            UserDefaults.standard.set(data, forKey: Self.savedLibrariesKey)
        }
    }

    /// Add any local folder OR external hard drive directory (`/Volumes/...`).
    /// Index DB is kept on Mac internal SSD unless `<folder>/_photo_manager/catalog.db` already exists.
    func promptAddPhotoFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择要管理的照片目录（支持本地目录或移动硬盘）"
        panel.prompt = "添加图库目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let folderURL = panel.url else { return }

        let sourcePath = folderURL.standardizedFileURL.path
        if let existing = libraries.first(where: { $0.sourceRoot == sourcePath }) {
            Task {
                await openLibrary(existing)
                activeTab = .scanAndTag
            }
            return
        }

        let legacyDB = folderURL
            .appendingPathComponent("_photo_manager", isDirectory: true)
            .appendingPathComponent("catalog.db")
            .path

        let dbPath: String
        if FileManager.default.fileExists(atPath: legacyDB) {
            dbPath = legacyDB
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let catalogDir = appSupport
                .appendingPathComponent("PhotoManager", isDirectory: true)
                .appendingPathComponent("Catalogs", isDirectory: true)
            try? FileManager.default.createDirectory(at: catalogDir, withIntermediateDirectories: true)
            let hash = SHA256.hash(data: Data(sourcePath.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
            let cleanName = ShortTitleGenerator.sanitizeTitle(folderURL.lastPathComponent)
            dbPath = catalogDir.appendingPathComponent("\(cleanName.isEmpty ? "lib" : cleanName)_\(hash).db").path
        }

        let displayName = sourcePath.hasPrefix("/Volumes/")
            ? "\(folderURL.lastPathComponent) (移动硬盘)"
            : folderURL.lastPathComponent

        let entry = LibraryEntry(name: displayName, sourceRoot: sourcePath, dbPath: dbPath)
        libraries.append(entry)
        saveLibraries()

        Task {
            await openLibrary(entry)
            activeTab = .scanAndTag
            showBanner("已添加图库「\(displayName)」，点击「开始增量扫描（仅图片）」即可建立索引")
        }
    }

    func promptAddLibraryDB() {
        let panel = NSOpenPanel()
        panel.title = "打开已有数据库 (catalog.db)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.database, .data]
        if panel.runModal() == .OK, let url = panel.url {
            let parent = url.deletingLastPathComponent()
            let sourceDir = parent.lastPathComponent == "_photo_manager"
                ? parent.deletingLastPathComponent()
                : parent
            let entry = LibraryEntry(
                name: sourceDir.lastPathComponent.isEmpty ? url.lastPathComponent : sourceDir.lastPathComponent,
                sourceRoot: sourceDir.path,
                dbPath: url.path
            )
            if !libraries.contains(where: { $0.dbPath == entry.dbPath }) {
                libraries.append(entry)
                saveLibraries()
            }
            Task { await openLibrary(entry) }
        }
    }

    func removeLibraryBookmark(_ entry: LibraryEntry) {
        guard !isScanning && !isTagging else { return }
        libraries.removeAll { $0.id == entry.id }
        saveLibraries()
        if activeLibrary?.id == entry.id {
            activeLibrary = nil
            photos = []
            facets = LibraryFacets()
            duplicateGroups = []
            if let next = libraries.first {
                Task { await openLibrary(next) }
            }
        }
    }

    func openLibrary(_ entry: LibraryEntry) async {
        guard !isScanning && !isTagging else {
            showBanner("请先停止当前扫描或打标任务再切换图库")
            return
        }
        isLoading = true
        errorMessage = nil
        do {
            try await db.open(path: entry.dbPath)
            activeLibrary = entry
            selectedPhotoIDs.removeAll()
            focusedPhotoID = nil
            scanProgress = ScanProgress()
            recentTagLogs = []
            tagTotalInRun = 0
            tagCompletedInRun = 0
            await reloadAll()
            await refreshOllamaModels()
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    func reloadAll() async {
        isLoading = true
        errorMessage = nil
        do {
            async let f = db.loadFacets(hideQuarantined: filter.hideQuarantined)
            async let p = db.fetchPhotos(filter: filter)
            async let b = db.fetchRenameBatches()
            async let d = db.fetchDuplicateGroups()
            async let m = db.fetchMoveLogs(batchId: nil)
            async let mb = db.fetchMoveBatches()
            let (loadedFacets, loadedPhotos, loadedBatches, loadedDups, loadedMoves, loadedMoveBatches) = try await (f, p, b, d, m, mb)
            facets = loadedFacets
            photos = loadedPhotos
            renameBatches = loadedBatches
            duplicateGroups = loadedDups
            moveLogs = loadedMoves
            moveBatches = loadedMoveBatches
            if let lib = activeLibrary {
                let defaultTarget = URL(fileURLWithPath: lib.sourceRoot)
                    .deletingLastPathComponent()
                    .appendingPathComponent("organized")
                    .path
                if organizeConfig.targetRoot.isEmpty {
                    organizeConfig.targetRoot = defaultTarget
                }
            }
            if let focused = focusedPhotoID, !photos.contains(where: { $0.id == focused }) {
                focusedPhotoID = photos.first?.id
            }
            if activeTab == .batchRename {
                rebuildRenamePreview()
            } else if activeTab == .organize {
                await prepareOrganizePlan()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    func reloadDuplicatesAndMoves() async {
        do {
            async let d = db.fetchDuplicateGroups()
            async let m = db.fetchMoveLogs(batchId: nil)
            async let mb = db.fetchMoveBatches()
            (duplicateGroups, moveLogs, moveBatches) = try await (d, m, mb)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Phase 3: Smart Organize, Category Cleanup & CSV Export

    func promptSelectOrganizeTargetRoot() {
        let panel = NSOpenPanel()
        panel.title = "选择归档目标根目录（可指向本地或移动硬盘）"
        panel.prompt = "设为归档目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            organizeConfig.targetRoot = url.standardizedFileURL.path
            rebuildOrganizePlan()
        }
    }

    func prepareOrganizePlan() async {
        do {
            if let lib = activeLibrary {
                let suggested = URL(fileURLWithPath: lib.sourceRoot)
                    .deletingLastPathComponent()
                    .appendingPathComponent("organized")
                    .path
                let defaultOrganizeRoot = URL(fileURLWithPath: NSHomeDirectory())
                    .appendingPathComponent("Desktop/Photo/organized").path
                if organizeConfig.targetRoot == defaultOrganizeRoot && lib.sourceRoot != Self.defaultSourceRoot {
                    organizeConfig.targetRoot = suggested
                }
            }
            organizeSourcePhotos = try await db.fetchAllActiveImages()
            rebuildOrganizePlan()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func rebuildOrganizePlan() {
        let (items, buckets) = OrganizeService.buildPlan(photos: organizeSourcePhotos, config: organizeConfig)
        organizePlanItems = items
        organizeBuckets = buckets
    }

    func setAllOrganizeItemsSelected(_ selected: Bool) {
        for idx in organizePlanItems.indices {
            if selected {
                organizePlanItems[idx].isSelected = organizePlanItems[idx].fileExists && !organizePlanItems[idx].alreadyAtTarget
            } else {
                organizePlanItems[idx].isSelected = false
            }
        }
    }

    func executeOrganizePlan() async {
        let targets = organizePlanItems.filter { $0.isSelected && $0.fileExists && !$0.alreadyAtTarget }
        guard !targets.isEmpty else {
            showBanner("没有勾选待移动的归档图片")
            return
        }
        isOrganizing = true
        errorMessage = nil
        do {
            let res = try await db.applyOrganizePlan(items: targets, targetRoot: organizeConfig.targetRoot)
            await reloadAll()
            await prepareOrganizePlan()
            if res.failures.isEmpty {
                showBanner("归档完成：已安全移动 \(res.moved) 张图片（批次 \(res.batchId)，随时可在「撤销历史」一键回滚）")
            } else {
                showBanner("归档完成：成功 \(res.moved) 张，失败 \(res.failures.count) 张")
                errorMessage = res.failures.prefix(8).joined(separator: "\n")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isOrganizing = false
    }

    func loadMoveBatchLogs(batchId: String) async {
        selectedMoveBatchId = batchId
        do {
            selectedMoveBatchLogs = try await db.fetchMoveLogs(batchId: batchId)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func undoMoveBatch(batchId: String) async {
        guard let lib = activeLibrary else { return }
        isOrganizing = true
        errorMessage = nil
        do {
            let res = try await db.undoMoveBatch(batchId: batchId, sourceRoot: lib.sourceRoot)
            await reloadAll()
            if selectedMoveBatchId == batchId {
                await loadMoveBatchLogs(batchId: batchId)
            }
            if res.failures.isEmpty {
                showBanner("已完整回滚批次 \(batchId)：还原 \(res.restored) 个文件回原路径")
            } else {
                showBanner("回滚部分完成：还原 \(res.restored) 个，失败 \(res.failures.count) 个")
                errorMessage = res.failures.prefix(8).joined(separator: "\n")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isOrganizing = false
    }

    func normalizeDriftedCategories() async {
        do {
            let count = try await db.normalizeDriftedCategories()
            await reloadAll()
            if activeTab == .organize {
                await prepareOrganizePlan()
            }
            if count > 0 {
                showBanner("已将 \(count) 条异常漂移类目归一化回标准 15 类")
            } else {
                showBanner("检查完成：当前所有图片类目均已符合标准枚举，无需清理")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func exportOrganizePlanCSV() {
        guard !organizePlanItems.isEmpty else { return }
        let panel = NSSavePanel()
        panel.title = "导出归档计划预览表 (CSV)"
        panel.nameFieldStringValue = "organize_plan.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try OrganizeService.exportPlanCSV(items: organizePlanItems, to: url)
                showBanner("已导出归档计划 CSV（\(organizePlanItems.count) 项）：\(url.lastPathComponent)")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func exportFullCatalogCSV() async {
        do {
            let allPhotos = try await db.fetchAllActiveImages()
            let panel = NSSavePanel()
            panel.title = "导出全库多维标签总表 (UTF-8 CSV)"
            panel.nameFieldStringValue = "photos_catalog.csv"
            panel.allowedContentTypes = [.commaSeparatedText]
            if panel.runModal() == .OK, let url = panel.url {
                try OrganizeService.exportCatalogCSV(photos: allPhotos, to: url)
                showBanner("已导出全库标签 CSV（\(allPhotos.count) 张图片）：\(url.lastPathComponent)")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func applyFilters() {
        searchDebounceTask?.cancel()
        searchDebounceTask = Task {
            do {
                let loaded = try await db.fetchPhotos(filter: filter)
                if !Task.isCancelled {
                    photos = loaded
                    if let focused = focusedPhotoID, !photos.contains(where: { $0.id == focused }) {
                        focusedPhotoID = nil
                    }
                    if activeTab == .batchRename {
                        rebuildRenamePreview()
                    }
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func scheduleSearchFilter() {
        searchDebounceTask?.cancel()
        searchDebounceTask = Task {
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }
            applyFilters()
        }
    }

    func resetFilters() {
        filter.reset()
        applyFilters()
    }

    // MARK: - Phase 2: Incremental Scan & Refine

    func startIncrementalScan() {
        guard !isScanning, !isTagging, let lib = activeLibrary else { return }
        if lib.volumeState == .offline {
            errorMessage = "目录不可访问，请先插入对应的移动硬盘：\(lib.sourceRoot)"
            return
        }

        isScanning = true
        scanProgress = ScanProgress(phase: "准备扫描...")
        let sourceRoot = lib.sourceRoot
        let database = db

        scanTask = Task {
            do {
                let (finalProg, refineStats) = try await PhotoScannerService.scanDirectory(
                    sourceRoot: sourceRoot,
                    db: database,
                    maxHamming: 4
                ) { prog in
                    Task { @MainActor in
                        self.scanProgress = prog
                    }
                }
                self.scanProgress = finalProg
                self.isScanning = false
                await self.reloadAll()
                self.showBanner(
                    "扫描完成：共发现 \(finalProg.discoveredImages) 张图片（新增 \(finalProg.added)，未变跳过 \(finalProg.skipped)，已忽略非图片 \(finalProg.ignoredNonImages)），重复组 \(refineStats.matchGroups) 组"
                )
            } catch {
                self.isScanning = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
    }

    func runRefineOnly() async {
        guard !isScanning, !isTagging else { return }
        isLoading = true
        do {
            let stats = try await db.refineLibrary(maxHamming: 4)
            await reloadAll()
            showBanner(
                "去重与时间修复完成：重复组 \(stats.matchGroups) 组（完全重复 \(stats.exactDups)，低清 \(stats.lowResDups)，相似 \(stats.similarDups)），救回时间戳 \(stats.unixTsRecovered)，借用时间 \(stats.datesBorrowed)，同步标签 \(stats.syncedTags)"
            )
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    // MARK: - Phase 2: Local Ollama Vision Tagging

    func refreshOllamaModels() async {
        let res = await OllamaTaggerService.checkConnectionAndModels(host: ollamaHost)
        ollamaConnected = res.connected
        if !res.models.isEmpty {
            availableOllamaModels = res.models
            if !res.models.contains(selectedOllamaModel) {
                if let preferred = res.models.first(where: { $0.lowercased().contains("instruct") && $0.lowercased().contains("vl") }) {
                    selectedOllamaModel = preferred
                } else if let vl = res.models.first(where: { $0.lowercased().contains("vl") }) {
                    selectedOllamaModel = vl
                } else if let first = res.models.first {
                    selectedOllamaModel = first
                }
            }
        }
    }

    func startVisionTagging() {
        guard !isTagging, !isScanning, let lib = activeLibrary else { return }
        if lib.volumeState == .offline {
            errorMessage = "原图目录离线，请先插入对应移动硬盘后再执行 AI 打标"
            return
        }

        let host = ollamaHost
        let model = selectedOllamaModel
        let maxSide = tagMaxSide
        let limit = tagBatchLimit
        let retryErrors = tagRetryErrors

        isTagging = true
        tagCompletedInRun = 0
        tagSuccessInRun = 0
        tagErrorInRun = 0
        tagAvgSeconds = 0
        currentlyTaggingPhoto = nil

        tagTask = Task {
            do {
                let pending = try await db.fetchPendingTagPhotos(
                    limit: limit,
                    retryErrors: retryErrors,
                    includeDups: false
                )
                tagTotalInRun = pending.count
                if pending.isEmpty {
                    let synced = try await db.syncTagsFromPrimaries()
                    isTagging = false
                    await reloadAll()
                    showBanner("没有待打标的主图（已自动同步副本标签：\(synced) 张）")
                    return
                }

                let runStart = Date()
                for photo in pending {
                    if Task.isCancelled { break }
                    currentlyTaggingPhoto = photo
                    let itemStart = Date()
                    do {
                        let out = try await OllamaTaggerService.tagImage(
                            fileURL: photo.fileURL,
                            host: host,
                            model: model,
                            maxSide: maxSide
                        )
                        let elapsed = Date().timeIntervalSince(itemStart)
                        try await db.saveAITagResult(
                            fileId: photo.id,
                            model: model,
                            output: out,
                            seconds: elapsed
                        )
                        tagSuccessInRun += 1
                        recentTagLogs.insert(
                            RecentTagLogEntry(
                                id: photo.id,
                                fileName: photo.fileName,
                                absPath: photo.absPath,
                                cacheKey: photo.cacheKey,
                                category: out.category,
                                shortTitle: out.shortTitle,
                                brief: out.brief,
                                seconds: elapsed,
                                error: nil
                            ),
                            at: 0
                        )
                    } catch {
                        let elapsed = Date().timeIntervalSince(itemStart)
                        try? await db.saveAITagError(
                            fileId: photo.id,
                            errorText: error.localizedDescription,
                            seconds: elapsed
                        )
                        tagErrorInRun += 1
                        recentTagLogs.insert(
                            RecentTagLogEntry(
                                id: photo.id,
                                fileName: photo.fileName,
                                absPath: photo.absPath,
                                cacheKey: photo.cacheKey,
                                category: "",
                                shortTitle: "",
                                brief: "",
                                seconds: elapsed,
                                error: error.localizedDescription
                            ),
                            at: 0
                        )
                    }

                    if recentTagLogs.count > 40 {
                        recentTagLogs.removeLast(recentTagLogs.count - 40)
                    }
                    tagCompletedInRun += 1
                    tagAvgSeconds = Date().timeIntervalSince(runStart) / Double(max(1, tagCompletedInRun))

                    if tagCompletedInRun % 5 == 0 {
                        if let f = try? await db.loadFacets(hideQuarantined: filter.hideQuarantined) {
                            facets = f
                        }
                    }
                }

                let synced = (try? await db.syncTagsFromPrimaries()) ?? 0
                currentlyTaggingPhoto = nil
                isTagging = false
                await reloadAll()

                if Task.isCancelled {
                    showBanner("已安全暂停打标（本次完成 \(tagSuccessInRun) 张，同步副本 \(synced) 张），下次点击继续自动从断点接续")
                } else {
                    showBanner("本批 AI 打标完成：成功 \(tagSuccessInRun) 张，失败 \(tagErrorInRun) 张，自动同步同组副本 \(synced) 张")
                }
            } catch {
                currentlyTaggingPhoto = nil
                isTagging = false
                errorMessage = error.localizedDescription
            }
        }
    }

    func cancelTagging() {
        tagTask?.cancel()
        tagTask = nil
    }

    // MARK: - Phase 2: Duplicate Review & Safe Quarantine

    func setDuplicateGroupPrimary(groupName: String, newPrimaryId: Int64) async {
        do {
            try await db.setGroupPrimary(groupName: groupName, newPrimaryId: newPrimaryId)
            await reloadAll()
            showBanner("已将选定照片设为 \(groupName) 的主图")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func quarantineDuplicates(_ items: [PhotoRecord]) async {
        guard !items.isEmpty, let lib = activeLibrary else { return }
        isRenaming = true
        do {
            let res = try await db.quarantinePhotos(items, sourceRoot: lib.sourceRoot)
            await reloadAll()
            if res.failures.isEmpty {
                showBanner("已将 \(res.moved) 张副本安全移入 `_待清理副本/`（未删除，随时可一键还原）")
            } else {
                showBanner("隔离完成：成功 \(res.moved) 张，失败 \(res.failures.count) 张")
                errorMessage = res.failures.prefix(8).joined(separator: "\n")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isRenaming = false
    }

    func restoreAllQuarantined() async {
        guard let lib = activeLibrary else { return }
        isRenaming = true
        do {
            let res = try await db.restoreAllQuarantinedMoves(sourceRoot: lib.sourceRoot)
            await reloadAll()
            if res.failures.isEmpty {
                showBanner("已将全部 \(res.restored) 张隔离副本还原回原始位置")
            } else {
                showBanner("还原完成：成功 \(res.restored) 张，失败 \(res.failures.count) 张")
                errorMessage = res.failures.prefix(8).joined(separator: "\n")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isRenaming = false
    }

    // MARK: - Selection & QuickLook

    func selectPhoto(_ photo: PhotoRecord, extending: Bool) {
        if extending {
            if selectedPhotoIDs.contains(photo.id) {
                selectedPhotoIDs.remove(photo.id)
            } else {
                selectedPhotoIDs.insert(photo.id)
            }
        } else {
            selectedPhotoIDs = [photo.id]
        }
        focusedPhotoID = photo.id
        QuickLookCoordinator.shared.updateIfVisible(url: photo.fileURL)
    }

    func selectSmartSearchPhoto(_ photo: PhotoRecord) {
        selectedPhotoIDs = [photo.id]
        focusedPhotoID = photo.id
        QuickLookCoordinator.shared.updateIfVisible(url: photo.fileURL)
    }

    // MARK: - Smart AI Photo Search (Qwen Semantic + Optional Qwen-VL Visual Verify)

    func startSmartSearch() {
        let q = smartSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        guard !selectedOllamaModel.isEmpty else {
            errorMessage = "未检测到本地 Ollama 模型，请先确认 ollama serve 正在运行"
            return
        }

        smartSearchTask?.cancel()
        visualVerifyTask?.cancel()
        isVisuallyVerifying = false
        isSmartSearching = true
        smartSearchStageText = "第 1 步：Qwen 正在理解你的描述并扩展关联词..."
        errorMessage = nil

        let host = ollamaHost
        let model = selectedOllamaModel
        let onlyPrim = smartSearchOnlyPrimaries

        smartSearchTask = Task {
            do {
                // Stage 1: Parse intent & expand keywords
                let plan = try await SmartSearchService.parseUserIntent(
                    query: q,
                    host: host,
                    model: model
                )
                if Task.isCancelled { return }
                smartSearchPlan = plan

                // Stage 2A: Fast local multi-signal recall across full active image catalog
                smartSearchStageText = "第 2 步：在全库中快速召回候选照片..."
                let allActive = try await db.fetchAllActiveImages()
                if Task.isCancelled { return }
                let recalled = SmartSearchService.recallCandidates(
                    from: allActive,
                    query: q,
                    plan: plan,
                    onlyPrimaries: onlyPrim,
                    maxCandidates: 36
                )

                if recalled.isEmpty {
                    smartSearchHits = []
                    isSmartSearching = false
                    showBanner("全库未召回到相近照片，可以尝试换更简洁的描述")
                    return
                }

                // Stage 2B: Qwen semantic rerank & reasoning
                smartSearchStageText = "第 3 步：Qwen 正在精排 \(min(30, recalled.count)) 张候选图并生成推荐理由..."
                let ranked = try await SmartSearchService.rerankCandidatesWithQwen(
                    query: q,
                    plan: plan,
                    candidates: recalled,
                    host: host,
                    model: model
                )
                if Task.isCancelled { return }

                smartSearchHits = ranked
                if let first = ranked.first {
                    focusedPhotoID = first.photo.id
                    selectedPhotoIDs = [first.photo.id]
                }
                isSmartSearching = false
                showBanner("智能找图完成：为你找到 \(ranked.count) 张符合或接近的照片（可一键开启 Qwen-VL 逐张看图复核）")
            } catch {
                if !Task.isCancelled {
                    isSmartSearching = false
                    errorMessage = "智能找图失败：\(error.localizedDescription)"
                }
            }
        }
    }

    func cancelSmartSearch() {
        smartSearchTask?.cancel()
        smartSearchTask = nil
        isSmartSearching = false
    }

    func startVisualVerifyTopHits(limit: Int = 12) {
        guard !isVisuallyVerifying, !smartSearchHits.isEmpty else { return }
        let q = smartSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }

        let targetIds = Array(smartSearchHits.prefix(limit).map(\.id))
        let host = ollamaHost
        let model = selectedOllamaModel

        isVisuallyVerifying = true
        visualVerifyStatus = "准备看图复核 0 / \(targetIds.count)..."

        visualVerifyTask = Task {
            var done = 0
            for pid in targetIds {
                if Task.isCancelled { break }
                guard let idx = smartSearchHits.firstIndex(where: { $0.id == pid }) else { continue }
                let photo = smartSearchHits[idx].photo
                visualVerifyStatus = "Qwen-VL 看图复核中：\(done + 1)/\(targetIds.count)（\(photo.fileName)）"
                do {
                    let res = try await SmartSearchService.visuallyVerifyPhoto(
                        photo: photo,
                        query: q,
                        host: host,
                        model: model,
                        maxSide: 512
                    )
                    if Task.isCancelled { break }
                    if let curIdx = smartSearchHits.firstIndex(where: { $0.id == pid }) {
                        smartSearchHits[curIdx].score = res.score
                        smartSearchHits[curIdx].matchLevel = res.level
                        smartSearchHits[curIdx].reason = res.reason
                        smartSearchHits[curIdx].visuallyVerified = true
                        smartSearchHits.sort { a, b in
                            if a.score != b.score { return a.score > b.score }
                            if a.visuallyVerified != b.visuallyVerified { return a.visuallyVerified }
                            return a.photo.effectiveDate > b.photo.effectiveDate
                        }
                    }
                    done += 1
                } catch {
                    done += 1
                }
            }
            isVisuallyVerifying = false
            visualVerifyStatus = ""
            showBanner("Qwen-VL 视觉看图复核完成（共核验 \(done) 张，已按真实画面相关度重新排序）")
        }
    }

    func visuallyVerifySingleHit(photoId: Int64) async {
        let q = smartSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, let idx = smartSearchHits.firstIndex(where: { $0.id == photoId }) else { return }
        let photo = smartSearchHits[idx].photo
        isVisuallyVerifying = true
        visualVerifyStatus = "Qwen-VL 正在看图核验：\(photo.fileName)..."
        do {
            let res = try await SmartSearchService.visuallyVerifyPhoto(
                photo: photo,
                query: q,
                host: ollamaHost,
                model: selectedOllamaModel,
                maxSide: 512
            )
            if let curIdx = smartSearchHits.firstIndex(where: { $0.id == photoId }) {
                smartSearchHits[curIdx].score = res.score
                smartSearchHits[curIdx].matchLevel = res.level
                smartSearchHits[curIdx].reason = res.reason
                smartSearchHits[curIdx].visuallyVerified = true
                smartSearchHits.sort { $0.score > $1.score }
            }
            showBanner("看图核验完成：\(photo.fileName) → \(res.score)%（\(res.reason)）")
        } catch {
            errorMessage = error.localizedDescription
        }
        isVisuallyVerifying = false
        visualVerifyStatus = ""
    }

    func cancelVisualVerify() {
        visualVerifyTask?.cancel()
        visualVerifyTask = nil
        isVisuallyVerifying = false
        visualVerifyStatus = ""
    }

    func selectAllFiltered() {
        selectedPhotoIDs = Set(photos.map(\.id))
    }

    func clearSelection() {
        selectedPhotoIDs.removeAll()
    }

    func toggleQuickLookForFocused() {
        QuickLookCoordinator.shared.togglePreview(url: focusedPhoto?.fileURL)
    }

    func revealInFinder(_ photo: PhotoRecord) {
        guard FileManager.default.fileExists(atPath: photo.absPath) else {
            showBanner("原文件不存在（可能位于未挂载的移动硬盘）：\(photo.absPath)")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([photo.fileURL])
    }

    // MARK: - Tag Editing

    func saveTags(
        for photo: PhotoRecord,
        category: String,
        scene: String,
        activity: String,
        lighting: String,
        quality: String,
        hasText: Bool,
        shortTitle: String,
        keywords: String,
        brief: String,
        syncToGroup: Bool
    ) async {
        do {
            try await db.updatePhotoTags(
                id: photo.id,
                category: category,
                scene: scene,
                activity: activity,
                lighting: lighting,
                quality: quality,
                hasText: hasText,
                shortTitle: ShortTitleGenerator.sanitizeTitle(shortTitle),
                keywords: keywords,
                brief: brief,
                matchGroup: photo.matchGroup,
                syncToGroup: syncToGroup
            )
            await reloadAll()
            showBanner(syncToGroup && !photo.matchGroup.isEmpty ? "已保存标签并同步至同组副本" : "已保存标签修改")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Batch Rename Workbench

    func rebuildRenamePreview() {
        let sourcePhotos: [PhotoRecord]
        switch renameScope {
        case .selected:
            sourcePhotos = photos.filter { selectedPhotoIDs.contains($0.id) }
        case .filtered:
            sourcePhotos = photos
        case .allTagged:
            sourcePhotos = photos.filter(\.isTagged)
        }

        let existingTitleEdits = Dictionary(uniqueKeysWithValues: renameRows.map { ($0.id, $0.customShortTitle) })
        let fm = FileManager.default

        var seenNamesPerDir: [String: Int] = [:]
        var rows: [RenamePreviewRow] = []
        rows.reserveCapacity(sourcePhotos.count)

        for p in sourcePhotos {
            let title: String
            if let edited = existingTitleEdits[p.id], !edited.isEmpty {
                title = edited
            } else if !p.shortTitle.isEmpty {
                title = p.shortTitle
            } else {
                title = ShortTitleGenerator.extractRuleBased(
                    brief: p.brief,
                    keywords: p.keywords,
                    category: p.category,
                    maxLength: renameMaxTitleLength
                )
            }

            let baseProposed = ShortTitleGenerator.buildProposedFileName(
                photo: p,
                shortTitle: title,
                dateFormat: renameDateFormat,
                separator: renameSeparator,
                maxLength: renameMaxTitleLength
            )

            let parentDir = p.fileURL.deletingLastPathComponent().path
            let key = "\(parentDir)/\(baseProposed.lowercased())"
            let count = seenNamesPerDir[key, default: 0]
            seenNamesPerDir[key] = count + 1

            let finalProposed: String
            if count == 0 {
                finalProposed = baseProposed
            } else {
                let ns = baseProposed as NSString
                let ext = ns.pathExtension
                let stem = ns.deletingPathExtension
                let suffix = String(format: "_%02d", count)
                finalProposed = ext.isEmpty ? "\(stem)\(suffix)" : "\(stem)\(suffix).\(ext)"
            }

            let alreadyFormatted = ShortTitleGenerator.isAlreadyFormatted(p.fileName)
            let changed = finalProposed != p.fileName
            let exists = fm.fileExists(atPath: p.absPath)
            let defaultSelected = exists && changed && !(skipAlreadyFormatted && alreadyFormatted)

            var note = ""
            if !exists {
                note = "原文件缺失"
            } else if alreadyFormatted {
                note = "已符合时间前缀格式"
            } else if !changed {
                note = "文件名无变化"
            } else if count > 0 {
                note = "同秒自动加序号"
            }

            rows.append(
                RenamePreviewRow(
                    id: p.id,
                    photo: p,
                    isSelected: defaultSelected,
                    customShortTitle: title,
                    proposedFileName: finalProposed,
                    isAlreadyFormatted: alreadyFormatted,
                    hasChanged: changed,
                    fileExists: exists,
                    note: note
                )
            )
        }

        renameRows = rows
    }

    func regenerateAllRuleTitles() {
        for idx in renameRows.indices {
            let p = renameRows[idx].photo
            renameRows[idx].customShortTitle = ShortTitleGenerator.extractRuleBased(
                brief: p.brief,
                keywords: p.keywords,
                category: p.category,
                maxLength: renameMaxTitleLength
            )
        }
        recomputeProposedNamesKeepingEdits()
        showBanner("已按当前字数上限（\(renameMaxTitleLength)字）重新生成短标题")
    }

    func updateRowShortTitle(rowId: Int64, newTitle: String) {
        guard let idx = renameRows.firstIndex(where: { $0.id == rowId }) else { return }
        renameRows[idx].customShortTitle = newTitle
        recomputeProposedNamesKeepingEdits()
    }

    func recomputeProposedNamesKeepingEdits() {
        var seenNamesPerDir: [String: Int] = [:]
        for idx in renameRows.indices {
            let p = renameRows[idx].photo
            let baseProposed = ShortTitleGenerator.buildProposedFileName(
                photo: p,
                shortTitle: renameRows[idx].customShortTitle,
                dateFormat: renameDateFormat,
                separator: renameSeparator,
                maxLength: renameMaxTitleLength
            )
            let parentDir = p.fileURL.deletingLastPathComponent().path
            let key = "\(parentDir)/\(baseProposed.lowercased())"
            let count = seenNamesPerDir[key, default: 0]
            seenNamesPerDir[key] = count + 1

            let finalProposed: String
            if count == 0 {
                finalProposed = baseProposed
            } else {
                let ns = baseProposed as NSString
                let ext = ns.pathExtension
                let stem = ns.deletingPathExtension
                let suffix = String(format: "_%02d", count)
                finalProposed = ext.isEmpty ? "\(stem)\(suffix)" : "\(stem)\(suffix).\(ext)"
            }

            renameRows[idx].proposedFileName = finalProposed
            renameRows[idx].hasChanged = finalProposed != p.fileName
            if !renameRows[idx].fileExists {
                renameRows[idx].note = "原文件缺失"
            } else if count > 0 {
                renameRows[idx].note = "同秒自动加序号"
            } else if !renameRows[idx].hasChanged {
                renameRows[idx].note = "文件名无变化"
            } else if renameRows[idx].isAlreadyFormatted {
                renameRows[idx].note = "已符合时间前缀格式"
            } else {
                renameRows[idx].note = ""
            }
        }
    }

    func setAllRenameRowsSelected(_ selected: Bool) {
        for idx in renameRows.indices {
            if selected {
                renameRows[idx].isSelected = renameRows[idx].fileExists && renameRows[idx].hasChanged
            } else {
                renameRows[idx].isSelected = false
            }
        }
    }

    func executeSelectedRenames() async {
        let targets = renameRows.filter { $0.isSelected && $0.fileExists && $0.hasChanged }
        guard !targets.isEmpty else {
            showBanner("没有勾选需要重命名的文件")
            return
        }

        isRenaming = true
        errorMessage = nil
        do {
            let inputs = targets.map { row in
                RenameApplyInput(
                    fileId: row.photo.id,
                    oldAbsPath: row.photo.absPath,
                    oldRelPath: row.photo.relPath,
                    oldFileName: row.photo.fileName,
                    desiredFileName: row.proposedFileName,
                    shortTitle: ShortTitleGenerator.sanitizeTitle(row.customShortTitle)
                )
            }
            let result = try await db.applyBatchRename(items: inputs)
            await reloadAll()
            rebuildRenamePreview()
            if result.failures.isEmpty {
                showBanner("重命名完成：成功 \(result.succeeded) 张（批次 \(result.batchId)，可随时一键撤销）")
            } else {
                showBanner("重命名完成：成功 \(result.succeeded) 张，失败 \(result.failures.count) 张")
                errorMessage = result.failures.prefix(8).joined(separator: "\n")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isRenaming = false
    }

    // MARK: - Ollama Optional Text-Only Short Title Refinement

    func startOllamaTitleRefinement() {
        guard !isRefiningTitles else { return }
        let selectedIndices = renameRows.indices.filter { renameRows[$0].isSelected }
        guard !selectedIndices.isEmpty else {
            showBanner("请先勾选需要 AI 提炼短标题的照片")
            return
        }
        guard !selectedOllamaModel.isEmpty else {
            errorMessage = "未检测到本地 Ollama 模型，请先确认 ollama serve 正在运行"
            return
        }

        isRefiningTitles = true
        refineProgressText = "准备提炼 0 / \(selectedIndices.count)..."
        let host = ollamaHost
        let model = selectedOllamaModel
        let maxLen = renameMaxTitleLength

        refineTask = Task {
            var done = 0
            for idx in selectedIndices {
                if Task.isCancelled { break }
                guard idx < renameRows.count else { break }
                let photo = renameRows[idx].photo
                do {
                    let title = try await ShortTitleGenerator.refineTitleWithOllama(
                        host: host,
                        model: model,
                        brief: photo.brief,
                        keywords: photo.keywords,
                        category: photo.category,
                        maxLength: maxLen
                    )
                    if Task.isCancelled { break }
                    renameRows[idx].customShortTitle = title
                    try? await db.updateShortTitle(fileId: photo.id, shortTitle: title)
                    done += 1
                    refineProgressText = "AI 提炼中：\(done) / \(selectedIndices.count)（\(title)）"
                    if done % 5 == 0 || done == selectedIndices.count {
                        recomputeProposedNamesKeepingEdits()
                    }
                } catch {
                    refineProgressText = "第 \(done + 1) 张请求失败：\(error.localizedDescription)"
                }
            }
            recomputeProposedNamesKeepingEdits()
            isRefiningTitles = false
            showBanner("Ollama 纯文本短标题提炼完成：已更新 \(done) 张")
        }
    }

    func cancelOllamaRefinement() {
        refineTask?.cancel()
        refineTask = nil
        isRefiningTitles = false
        refineProgressText = "已暂停"
    }

    // MARK: - Rename History & Undo

    func loadBatchLogs(batchId: String) async {
        selectedBatchId = batchId
        do {
            selectedBatchLogs = try await db.fetchRenameLogs(batchId: batchId)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func undoBatch(batchId: String) async {
        isRenaming = true
        errorMessage = nil
        do {
            let res = try await db.undoRenameBatch(batchId: batchId)
            await reloadAll()
            if selectedBatchId == batchId {
                await loadBatchLogs(batchId: batchId)
            }
            if res.failures.isEmpty {
                showBanner("已完整撤销批次 \(batchId)：还原 \(res.restored) 个原始文件名")
            } else {
                showBanner("撤销部分完成：还原 \(res.restored) 个，失败 \(res.failures.count) 个")
                errorMessage = res.failures.prefix(8).joined(separator: "\n")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isRenaming = false
    }

    func showBanner(_ text: String) {
        statusBanner = text
    }
}
