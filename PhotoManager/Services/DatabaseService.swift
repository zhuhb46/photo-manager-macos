import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

enum DatabaseError: LocalizedError {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)
    case volumeReadOnly(String)

    var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "无法打开数据库：\(msg)"
        case .prepareFailed(let msg): return "SQL 语句编译失败：\(msg)"
        case .stepFailed(let msg): return "SQL 执行失败：\(msg)"
        case .volumeReadOnly(let path): return "目标目录不可写入（可能是只读磁盘或 NTFS 分区）：\(path)"
        }
    }
}

struct RenameApplyInput: Sendable {
    let fileId: Int64
    let oldAbsPath: String
    let oldRelPath: String
    let oldFileName: String
    let desiredFileName: String
    let shortTitle: String
}

struct RenameBatchResult: Sendable {
    let batchId: String
    let succeeded: Int
    let skipped: Int
    let failures: [String]
}

struct UndoBatchResult: Sendable {
    let batchId: String
    let restored: Int
    let failures: [String]
}

struct QuarantineResult: Sendable {
    let moved: Int
    let failures: [String]
}

actor DatabaseService {
    private var db: OpaquePointer?
    private(set) var dbPath: String = ""

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    func open(path: String) throws {
        if let db {
            sqlite3_close(db)
            self.db = nil
        }

        let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "错误码 \(rc)"
            if let handle { sqlite3_close(handle) }
            throw DatabaseError.openFailed(msg)
        }

        self.db = handle
        self.dbPath = path
        try execute("PRAGMA busy_timeout = 5000;")
        try execute("PRAGMA journal_mode = WAL;")
        try createSchemaAndMigrate()
    }

    private func requireDB() throws -> OpaquePointer {
        guard let db else {
            throw DatabaseError.openFailed("尚未加载任何图库数据库")
        }
        return db
    }

    private func execute(_ sql: String) throws {
        let db = try requireDB()
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQLite error \(rc)"
            if let errMsg { sqlite3_free(errMsg) }
            throw DatabaseError.stepFailed(msg)
        }
    }

    private func createSchemaAndMigrate() throws {
        try execute(
            """
            CREATE TABLE IF NOT EXISTS files (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                rel_path TEXT UNIQUE NOT NULL,
                abs_path TEXT NOT NULL,
                file_name TEXT NOT NULL,
                ext TEXT NOT NULL,
                media_type TEXT NOT NULL,
                size_bytes INTEGER NOT NULL,
                mtime_iso TEXT,
                taken_at TEXT,
                date_source TEXT,
                orig_date_source TEXT,
                camera_make TEXT,
                camera_model TEXT,
                width INTEGER,
                height INTEGER,
                is_screenshot_name INTEGER DEFAULT 0,
                sha256 TEXT,
                dhash TEXT,
                dup_group TEXT,
                similar_group TEXT,
                match_group TEXT,
                is_primary INTEGER DEFAULT 1,
                primary_id INTEGER,
                dup_role TEXT DEFAULT 'unique',
                ai_status TEXT DEFAULT 'pending',
                ai_model TEXT,
                category TEXT,
                scene TEXT,
                activity TEXT,
                lighting TEXT,
                quality TEXT,
                has_text INTEGER,
                keywords TEXT,
                brief TEXT,
                short_title TEXT,
                ai_raw TEXT,
                ai_error TEXT,
                ai_seconds REAL,
                scanned_at TEXT,
                tagged_at TEXT
            );
            """
        )

        let db = try requireDB()
        var existingCols = Set<String>()
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA table_info(files);", -1, &stmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let cstr = sqlite3_column_text(stmt, 1) {
                    existingCols.insert(String(cString: cstr))
                }
            }
        }
        let migrations: [(String, String)] = [
            ("is_primary", "INTEGER DEFAULT 1"),
            ("primary_id", "INTEGER"),
            ("dup_role", "TEXT DEFAULT 'unique'"),
            ("match_group", "TEXT"),
            ("orig_date_source", "TEXT"),
            ("short_title", "TEXT")
        ]
        for (col, def) in migrations where !existingCols.contains(col) {
            try execute("ALTER TABLE files ADD COLUMN \(col) \(def);")
        }

        try execute(
            """
            CREATE TABLE IF NOT EXISTS move_log (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                batch_id TEXT DEFAULT 'LEGACY',
                file_id INTEGER,
                src_path TEXT NOT NULL,
                dst_path TEXT NOT NULL,
                reason TEXT,
                moved_at TEXT NOT NULL,
                undone INTEGER DEFAULT 0
            );
            """
        )

        var moveCols = Set<String>()
        var mStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA table_info(move_log);", -1, &mStmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(mStmt) }
            while sqlite3_step(mStmt) == SQLITE_ROW {
                if let cstr = sqlite3_column_text(mStmt, 1) {
                    moveCols.insert(String(cString: cstr))
                }
            }
        }
        if !moveCols.contains("batch_id") {
            try execute("ALTER TABLE move_log ADD COLUMN batch_id TEXT DEFAULT 'LEGACY';")
        }
        if !moveCols.contains("undone") {
            try execute("ALTER TABLE move_log ADD COLUMN undone INTEGER DEFAULT 0;")
        }
        try execute("CREATE INDEX IF NOT EXISTS idx_move_log_batch ON move_log(batch_id);")
        try execute(
            """
            CREATE TABLE IF NOT EXISTS rename_log (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                batch_id TEXT NOT NULL,
                file_id INTEGER NOT NULL,
                old_rel_path TEXT NOT NULL,
                new_rel_path TEXT NOT NULL,
                old_abs_path TEXT NOT NULL,
                new_abs_path TEXT NOT NULL,
                old_file_name TEXT NOT NULL,
                new_file_name TEXT NOT NULL,
                renamed_at TEXT NOT NULL,
                undone INTEGER DEFAULT 0
            );
            """
        )
        try execute("CREATE INDEX IF NOT EXISTS idx_files_sha256 ON files(sha256);")
        try execute("CREATE INDEX IF NOT EXISTS idx_files_media ON files(media_type, ai_status);")
        try execute("CREATE INDEX IF NOT EXISTS idx_files_dhash ON files(dhash);")
        try execute("CREATE INDEX IF NOT EXISTS idx_files_match ON files(match_group);")
        try execute("CREATE INDEX IF NOT EXISTS idx_rename_log_batch ON rename_log(batch_id);")
    }

    // MARK: - Facets & Queries (Images Only)

    func loadFacets(hideQuarantined: Bool = true) throws -> LibraryFacets {
        let db = try requireDB()
        var facets = LibraryFacets()
        let qClause = hideQuarantined ? " AND rel_path NOT LIKE '_待清理副本/%' AND abs_path NOT LIKE '%/_待清理副本/%'" : ""

        facets.totalImages = try queryInt(
            db,
            "SELECT COUNT(*) FROM files WHERE media_type = 'image'\(qClause);"
        )
        facets.taggedImages = try queryInt(
            db,
            "SELECT COUNT(*) FROM files WHERE media_type = 'image' AND ai_status IN ('done','synced')\(qClause);"
        )
        facets.pendingPrimaryImages = try queryInt(
            db,
            "SELECT COUNT(*) FROM files WHERE media_type = 'image' AND is_primary = 1 AND ai_status = 'pending'\(qClause);"
        )
        facets.errorImages = try queryInt(
            db,
            "SELECT COUNT(*) FROM files WHERE media_type = 'image' AND ai_status = 'error'\(qClause);"
        )
        facets.withTextCount = try queryInt(
            db,
            "SELECT COUNT(*) FROM files WHERE media_type = 'image' AND has_text = 1\(qClause);"
        )
        facets.primaryCount = try queryInt(
            db,
            "SELECT COUNT(*) FROM files WHERE media_type = 'image' AND is_primary = 1\(qClause);"
        )
        facets.duplicateGroupCount = try queryInt(
            db,
            """
            SELECT COUNT(*) FROM (
                SELECT match_group FROM files
                WHERE media_type = 'image' AND match_group IS NOT NULL AND TRIM(match_group) != ''\(qClause)
                GROUP BY match_group HAVING COUNT(*) > 1
            );
            """
        )

        facets.categories = try queryBuckets(
            db,
            """
            SELECT COALESCE(NULLIF(TRIM(category), ''), '未分类') AS v, COUNT(*) AS c
            FROM files WHERE media_type = 'image'\(qClause)
            GROUP BY v ORDER BY c DESC, v ASC;
            """
        )
        facets.years = try queryBuckets(
            db,
            """
            SELECT
                CASE
                    WHEN LENGTH(COALESCE(NULLIF(taken_at,''), mtime_iso)) >= 4
                    THEN SUBSTR(COALESCE(NULLIF(taken_at,''), mtime_iso), 1, 4)
                    ELSE '未知'
                END AS v,
                COUNT(*) AS c
            FROM files WHERE media_type = 'image'\(qClause)
            GROUP BY v ORDER BY v DESC;
            """
        )
        facets.scenes = try queryBuckets(
            db,
            """
            SELECT COALESCE(NULLIF(TRIM(scene), ''), '未标注') AS v, COUNT(*) AS c
            FROM files WHERE media_type = 'image'\(qClause)
            GROUP BY v ORDER BY c DESC, v ASC;
            """
        )
        facets.activities = try queryBuckets(
            db,
            """
            SELECT COALESCE(NULLIF(TRIM(activity), ''), '未标注') AS v, COUNT(*) AS c
            FROM files WHERE media_type = 'image'\(qClause)
            GROUP BY v ORDER BY c DESC, v ASC;
            """
        )
        facets.lightings = try queryBuckets(
            db,
            """
            SELECT COALESCE(NULLIF(TRIM(lighting), ''), '未标注') AS v, COUNT(*) AS c
            FROM files WHERE media_type = 'image'\(qClause)
            GROUP BY v ORDER BY c DESC, v ASC;
            """
        )
        facets.qualities = try queryBuckets(
            db,
            """
            SELECT COALESCE(NULLIF(TRIM(quality), ''), '未标注') AS v, COUNT(*) AS c
            FROM files WHERE media_type = 'image'\(qClause)
            GROUP BY v ORDER BY c DESC, v ASC;
            """
        )
        facets.dateSources = try queryBuckets(
            db,
            """
            SELECT COALESCE(NULLIF(TRIM(date_source), ''), 'unknown') AS v, COUNT(*) AS c
            FROM files WHERE media_type = 'image'\(qClause)
            GROUP BY v ORDER BY c DESC, v ASC;
            """
        )
        facets.dupRoles = try queryBuckets(
            db,
            """
            SELECT COALESCE(NULLIF(TRIM(dup_role), ''), 'unique') AS v, COUNT(*) AS c
            FROM files WHERE media_type = 'image'\(qClause)
            GROUP BY v ORDER BY c DESC, v ASC;
            """
        )
        return facets
    }

    func fetchPhotos(filter: FilterState) throws -> [PhotoRecord] {
        let db = try requireDB()
        var conditions: [String] = ["media_type = 'image'"]
        var bindings: [String] = []

        if filter.hideQuarantined {
            conditions.append("rel_path NOT LIKE '_待清理副本/%' AND abs_path NOT LIKE '%/_待清理副本/%'")
        }

        if let cat = filter.category {
            if cat == "未分类" {
                conditions.append("(category IS NULL OR TRIM(category) = '')")
            } else {
                conditions.append("TRIM(category) = ?")
                bindings.append(cat)
            }
        }
        if let year = filter.year {
            conditions.append("SUBSTR(COALESCE(NULLIF(taken_at,''), mtime_iso), 1, 4) = ?")
            bindings.append(year)
        }
        if let scene = filter.scene {
            if scene == "未标注" {
                conditions.append("(scene IS NULL OR TRIM(scene) = '')")
            } else {
                conditions.append("TRIM(scene) = ?")
                bindings.append(scene)
            }
        }
        if let activity = filter.activity {
            if activity == "未标注" {
                conditions.append("(activity IS NULL OR TRIM(activity) = '')")
            } else {
                conditions.append("TRIM(activity) = ?")
                bindings.append(activity)
            }
        }
        if let lighting = filter.lighting {
            if lighting == "未标注" {
                conditions.append("(lighting IS NULL OR TRIM(lighting) = '')")
            } else {
                conditions.append("TRIM(lighting) = ?")
                bindings.append(lighting)
            }
        }
        if let quality = filter.quality {
            if quality == "未标注" {
                conditions.append("(quality IS NULL OR TRIM(quality) = '')")
            } else {
                conditions.append("TRIM(quality) = ?")
                bindings.append(quality)
            }
        }
        if let ds = filter.dateSource {
            conditions.append("COALESCE(NULLIF(TRIM(date_source),''), 'unknown') = ?")
            bindings.append(ds)
        }
        if let role = filter.dupRole {
            conditions.append("COALESCE(NULLIF(TRIM(dup_role),''), 'unique') = ?")
            bindings.append(role)
        }
        if filter.onlyWithText {
            conditions.append("has_text = 1")
        }
        if filter.onlyPrimaries {
            conditions.append("is_primary = 1")
        }

        let terms = filter.searchText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }

        for term in terms {
            conditions.append(
                """
                (
                    file_name LIKE ? OR
                    COALESCE(brief,'') LIKE ? OR
                    COALESCE(keywords,'') LIKE ? OR
                    COALESCE(short_title,'') LIKE ? OR
                    COALESCE(category,'') LIKE ? OR
                    COALESCE(scene,'') LIKE ? OR
                    COALESCE(activity,'') LIKE ? OR
                    COALESCE(camera_model,'') LIKE ?
                )
                """
            )
            let pat = "%\(term)%"
            for _ in 0..<8 {
                bindings.append(pat)
            }
        }

        let sql = """
        \(Self.photoSelectPrefix)
        WHERE \(conditions.joined(separator: " AND "))
        ORDER BY \(filter.sortOption.sqlOrderBy);
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        for (idx, val) in bindings.enumerated() {
            sqlite3_bind_text(stmt, Int32(idx + 1), val, -1, SQLITE_TRANSIENT)
        }

        var results: [PhotoRecord] = []
        results.reserveCapacity(512)
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(Self.decodePhotoRow(stmt))
        }
        return results
    }

    // MARK: - Incremental Scan & Native Union-Find Deduplication

    func fetchExistingFileSignatures() throws -> [String: (Int64, String)] {
        let db = try requireDB()
        var map: [String: (Int64, String)] = [:]
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT rel_path, size_bytes, COALESCE(mtime_iso,'') FROM files;", -1, &stmt, nil) == SQLITE_OK,
              let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            let rel = colText(stmt, 0)
            let sz = sqlite3_column_int64(stmt, 1)
            let mt = colText(stmt, 2)
            map[rel] = (sz, mt)
        }
        return map
    }

    func upsertScannedImages(_ items: [ScannedImageInput]) throws -> (added: Int, updated: Int) {
        guard !items.isEmpty else { return (0, 0) }
        let db = try requireDB()
        let existing = try fetchExistingFileSignatures()
        let nowIso = Self.nowISOString()

        var added = 0
        var updated = 0

        try execute("BEGIN IMMEDIATE;")
        do {
            let insertSQL = """
            INSERT INTO files (
                rel_path, abs_path, file_name, ext, media_type, size_bytes, mtime_iso,
                taken_at, date_source, orig_date_source, camera_make, camera_model,
                width, height, is_screenshot_name, sha256, dhash, scanned_at
            ) VALUES (?, ?, ?, ?, 'image', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            let updateSQL = """
            UPDATE files SET
                abs_path=?, file_name=?, ext=?, media_type='image', size_bytes=?, mtime_iso=?,
                taken_at=?, date_source=?, orig_date_source=?, camera_make=?, camera_model=?,
                width=?, height=?, is_screenshot_name=?, sha256=?, dhash=?, scanned_at=?
            WHERE rel_path=?;
            """
            var insStmt: OpaquePointer?
            var updStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, insertSQL, -1, &insStmt, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, updateSQL, -1, &updStmt, nil) == SQLITE_OK,
                  let insStmt, let updStmt else {
                throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer {
                sqlite3_finalize(insStmt)
                sqlite3_finalize(updStmt)
            }

            for item in items {
                if existing[item.relPath] != nil {
                    sqlite3_reset(updStmt)
                    bindText(updStmt, 1, item.absPath)
                    bindText(updStmt, 2, item.fileName)
                    bindText(updStmt, 3, item.ext)
                    sqlite3_bind_int64(updStmt, 4, item.sizeBytes)
                    bindText(updStmt, 5, item.mtimeIso)
                    bindText(updStmt, 6, item.takenAt)
                    bindText(updStmt, 7, item.dateSource)
                    bindText(updStmt, 8, item.dateSource)
                    bindText(updStmt, 9, item.cameraMake)
                    bindText(updStmt, 10, item.cameraModel)
                    sqlite3_bind_int(updStmt, 11, Int32(item.width))
                    sqlite3_bind_int(updStmt, 12, Int32(item.height))
                    sqlite3_bind_int(updStmt, 13, item.isScreenshotName ? 1 : 0)
                    bindText(updStmt, 14, item.sha256)
                    bindText(updStmt, 15, item.dhash)
                    bindText(updStmt, 16, nowIso)
                    bindText(updStmt, 17, item.relPath)
                    guard sqlite3_step(updStmt) == SQLITE_DONE else {
                        throw DatabaseError.stepFailed(String(cString: sqlite3_errmsg(db)))
                    }
                    updated += 1
                } else {
                    sqlite3_reset(insStmt)
                    bindText(insStmt, 1, item.relPath)
                    bindText(insStmt, 2, item.absPath)
                    bindText(insStmt, 3, item.fileName)
                    bindText(insStmt, 4, item.ext)
                    sqlite3_bind_int64(insStmt, 5, item.sizeBytes)
                    bindText(insStmt, 6, item.mtimeIso)
                    bindText(insStmt, 7, item.takenAt)
                    bindText(insStmt, 8, item.dateSource)
                    bindText(insStmt, 9, item.dateSource)
                    bindText(insStmt, 10, item.cameraMake)
                    bindText(insStmt, 11, item.cameraModel)
                    sqlite3_bind_int(insStmt, 12, Int32(item.width))
                    sqlite3_bind_int(insStmt, 13, Int32(item.height))
                    sqlite3_bind_int(insStmt, 14, item.isScreenshotName ? 1 : 0)
                    bindText(insStmt, 15, item.sha256)
                    bindText(insStmt, 16, item.dhash)
                    bindText(insStmt, 17, nowIso)
                    guard sqlite3_step(insStmt) == SQLITE_DONE else {
                        throw DatabaseError.stepFailed(String(cString: sqlite3_errmsg(db)))
                    }
                    added += 1
                }
            }
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
        return (added, updated)
    }

    func refineLibrary(maxHamming: Int = 4) throws -> RefineStats {
        let db = try requireDB()
        var stats = RefineStats()

        struct SlimRow {
            let id: Int64
            let fileName: String
            let sha256: String
            let dhash: String
            let width: Int
            let height: Int
            let sizeBytes: Int64
            var takenAt: String
            var dateSource: String
        }

        // Load all non-quarantined images
        var rows: [SlimRow] = []
        let selSQL = """
        SELECT id, file_name, COALESCE(sha256,''), COALESCE(dhash,''),
               COALESCE(width,0), COALESCE(height,0), size_bytes,
               COALESCE(taken_at,''), COALESCE(date_source,'mtime')
        FROM files
        WHERE media_type = 'image'
          AND rel_path NOT LIKE '_待清理副本/%'
          AND abs_path NOT LIKE '%/_待清理副本/%'
        ORDER BY id ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, selSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(
                SlimRow(
                    id: sqlite3_column_int64(stmt, 0),
                    fileName: colText(stmt, 1),
                    sha256: colText(stmt, 2),
                    dhash: colText(stmt, 3),
                    width: Int(sqlite3_column_int(stmt, 4)),
                    height: Int(sqlite3_column_int(stmt, 5)),
                    sizeBytes: sqlite3_column_int64(stmt, 6),
                    takenAt: colText(stmt, 7),
                    dateSource: colText(stmt, 8)
                )
            )
        }
        sqlite3_finalize(stmt)

        guard !rows.isEmpty else { return stats }

        // 1. Recover hidden filename/unix_ts timestamps for mtime-only rows
        try execute("BEGIN IMMEDIATE;")
        do {
            var dateUpd: OpaquePointer?
            guard sqlite3_prepare_v2(
                db,
                "UPDATE files SET taken_at=?, date_source=?, orig_date_source=COALESCE(orig_date_source,'mtime') WHERE id=?;",
                -1, &dateUpd, nil
            ) == SQLITE_OK, let dateUpd else {
                throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(dateUpd) }

            for i in rows.indices where rows[i].dateSource == "mtime" {
                if let (parsed, src) = PhotoDateParser.parseDateFromFileName(rows[i].fileName) {
                    rows[i].takenAt = parsed
                    rows[i].dateSource = src
                    sqlite3_reset(dateUpd)
                    bindText(dateUpd, 1, parsed)
                    bindText(dateUpd, 2, src)
                    sqlite3_bind_int64(dateUpd, 3, rows[i].id)
                    _ = sqlite3_step(dateUpd)
                    stats.unixTsRecovered += 1
                }
            }

            // Reset grouping fields for active images
            try execute(
                """
                UPDATE files SET match_group=NULL, is_primary=1, primary_id=NULL, dup_role='unique'
                WHERE media_type='image'
                  AND rel_path NOT LIKE '_待清理副本/%'
                  AND abs_path NOT LIKE '%/_待清理副本/%';
                """
            )

            // 2. Union-Find clustering across SHA-256 + dHash Hamming <= maxHamming
            var parent: [Int64: Int64] = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.id) })
            let byId: [Int64: SlimRow] = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })

            func find(_ x: Int64) -> Int64 {
                var cur = x
                while let p = parent[cur], p != cur {
                    parent[cur] = parent[p] ?? p
                    cur = p
                }
                return cur
            }
            func union(_ a: Int64, _ b: Int64) {
                let ra = find(a), rb = find(b)
                if ra != rb { parent[rb] = ra }
            }

            var shaRep: [String: Int64] = [:]
            var dhashRep: [String: Int64] = [:]
            for r in rows {
                if !r.sha256.isEmpty {
                    if let first = shaRep[r.sha256] { union(first, r.id) } else { shaRep[r.sha256] = r.id }
                }
                if !r.dhash.isEmpty {
                    if let first = dhashRep[r.dhash] { union(first, r.id) } else { dhashRep[r.dhash] = r.id }
                }
            }

            // Pigeonhole 4 x 16-bit bucketing for near-duplicate dHash comparison
            let uniqHashes = Array(dhashRep.keys)
            let hashVals: [UInt64] = uniqHashes.map { UInt64($0, radix: 16) ?? 0 }
            var buckets: [[UInt16: [Int]]] = Array(repeating: [:], count: 4)
            for (i, v) in hashVals.enumerated() {
                for b in 0..<4 {
                    let key = UInt16((v >> (b * 16)) & 0xFFFF)
                    buckets[b][key, default: []].append(i)
                }
            }

            var seenPairs = Set<UInt64>()
            for b in 0..<4 {
                for idxs in buckets[b].values where idxs.count > 1 && idxs.count <= 200 {
                    for aPos in 0..<idxs.count {
                        let ia = idxs[aPos]
                        let va = hashVals[ia]
                        for bPos in (aPos + 1)..<idxs.count {
                            let ib = idxs[bPos]
                            let lo = UInt64(min(ia, ib))
                            let hi = UInt64(max(ia, ib))
                            let pairKey = (lo << 32) | hi
                            if seenPairs.contains(pairKey) { continue }
                            seenPairs.insert(pairKey)
                            if (va ^ hashVals[ib]).nonzeroBitCount <= maxHamming {
                                if let idA = dhashRep[uniqHashes[ia]], let idB = dhashRep[uniqHashes[ib]] {
                                    union(idA, idB)
                                }
                            }
                        }
                    }
                }
            }

            var clusters: [Int64: [Int64]] = [:]
            for r in rows {
                clusters[find(r.id), default: []].append(r.id)
            }
            let multiClusters = clusters.values
                .filter { $0.count > 1 }
                .sorted { ($0.min() ?? 0) < ($1.min() ?? 0) }
            stats.matchGroups = multiClusters.count

            var grpStmt: OpaquePointer?
            var grpBorrowStmt: OpaquePointer?
            guard sqlite3_prepare_v2(
                db,
                "UPDATE files SET match_group=?, is_primary=?, primary_id=?, dup_role=? WHERE id=?;",
                -1, &grpStmt, nil
            ) == SQLITE_OK,
            sqlite3_prepare_v2(
                db,
                """
                UPDATE files SET
                    match_group=?, is_primary=?, primary_id=?, dup_role=?,
                    taken_at=?, date_source='borrowed_from_primary',
                    orig_date_source=COALESCE(orig_date_source,'mtime')
                WHERE id=?;
                """,
                -1, &grpBorrowStmt, nil
            ) == SQLITE_OK,
            let grpStmt, let grpBorrowStmt else {
                throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer {
                sqlite3_finalize(grpStmt)
                sqlite3_finalize(grpBorrowStmt)
            }

            for (gIdx, ids) in multiClusters.enumerated() {
                let gName = String(format: "GRP_%04d", gIdx + 1)

                func score(_ fid: Int64) -> (Int, Int, Int64, Int64) {
                    guard let r = byId[fid] else { return (0, 0, 0, -fid) }
                    let area = r.width * r.height
                    let dRank = r.dateSource == "exif" ? 3 : ((r.dateSource == "filename" || r.dateSource == "unix_ts") ? 2 : 0)
                    return (area, dRank, r.sizeBytes, -fid)
                }

                let primaryId = ids.max { score($0) < score($1) } ?? ids[0]
                guard let pRow = byId[primaryId] else { continue }
                let pArea = pRow.width * pRow.height

                // Best reliable timestamp inside cluster
                var bestDateRow: SlimRow? = nil
                for fid in ids {
                    guard let cand = byId[fid], Taxonomy.reliableDateSources.contains(cand.dateSource), !cand.takenAt.isEmpty else {
                        continue
                    }
                    if let cur = bestDateRow {
                        let cr = cand.dateSource == "exif" ? 2 : 1
                        let br = cur.dateSource == "exif" ? 2 : 1
                        if cr > br || (cr == br && cand.takenAt < cur.takenAt) {
                            bestDateRow = cand
                        }
                    } else {
                        bestDateRow = cand
                    }
                }

                for fid in ids {
                    guard let r = byId[fid] else { continue }
                    let isPrim = (fid == primaryId)
                    let role: String
                    if isPrim {
                        role = "primary"
                    } else if !r.sha256.isEmpty && r.sha256 == pRow.sha256 {
                        role = "exact_dup"
                        stats.exactDups += 1
                    } else {
                        let rArea = r.width * r.height
                        if pArea > 0 && rArea > 0 && Double(rArea) < Double(pArea) * 0.9 {
                            role = "low_res_dup"
                            stats.lowResDups += 1
                        } else {
                            role = "similar_dup"
                            stats.similarDups += 1
                        }
                    }

                    if r.dateSource == "mtime", let best = bestDateRow, best.id != fid {
                        sqlite3_reset(grpBorrowStmt)
                        bindText(grpBorrowStmt, 1, gName)
                        sqlite3_bind_int(grpBorrowStmt, 2, isPrim ? 1 : 0)
                        sqlite3_bind_int64(grpBorrowStmt, 3, primaryId)
                        bindText(grpBorrowStmt, 4, role)
                        bindText(grpBorrowStmt, 5, best.takenAt)
                        sqlite3_bind_int64(grpBorrowStmt, 6, fid)
                        _ = sqlite3_step(grpBorrowStmt)
                        stats.datesBorrowed += 1
                    } else {
                        sqlite3_reset(grpStmt)
                        bindText(grpStmt, 1, gName)
                        sqlite3_bind_int(grpStmt, 2, isPrim ? 1 : 0)
                        sqlite3_bind_int64(grpStmt, 3, primaryId)
                        bindText(grpStmt, 4, role)
                        sqlite3_bind_int64(grpStmt, 5, fid)
                        _ = sqlite3_step(grpStmt)
                    }
                }
            }

            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }

        stats.syncedTags = try syncTagsFromPrimaries()
        return stats
    }

    // MARK: - AI Vision Tagging Persistence

    func fetchPendingTagPhotos(limit: Int, retryErrors: Bool, includeDups: Bool) throws -> [PhotoRecord] {
        let db = try requireDB()
        let statusClause = retryErrors ? "ai_status IN ('pending', 'error')" : "ai_status = 'pending'"
        let primClause = includeDups ? "" : " AND is_primary = 1"
        let limitClause = limit > 0 ? " LIMIT \(limit)" : ""
        let sql = """
        \(Self.photoSelectPrefix)
        WHERE media_type = 'image'
          AND \(statusClause)\(primClause)
          AND rel_path NOT LIKE '_待清理副本/%'
          AND abs_path NOT LIKE '%/_待清理副本/%'
        ORDER BY id ASC\(limitClause);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        var list: [PhotoRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            list.append(Self.decodePhotoRow(stmt))
        }
        return list
    }

    func saveAITagResult(fileId: Int64, model: String, output: AITagOutput, seconds: Double) throws {
        let db = try requireDB()
        let sql = """
        UPDATE files SET
            ai_status = 'done', ai_model = ?, category = ?, scene = ?, activity = ?,
            lighting = ?, quality = ?, has_text = ?, keywords = ?, brief = ?,
            short_title = ?, ai_raw = ?, ai_error = NULL, ai_seconds = ?, tagged_at = ?
        WHERE id = ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, model)
        bindText(stmt, 2, output.category)
        bindText(stmt, 3, output.scene)
        bindText(stmt, 4, output.activity)
        bindText(stmt, 5, output.lighting)
        bindText(stmt, 6, output.quality)
        sqlite3_bind_int(stmt, 7, output.hasText ? 1 : 0)
        bindText(stmt, 8, output.keywords)
        bindText(stmt, 9, output.brief)
        bindText(stmt, 10, output.shortTitle)
        bindText(stmt, 11, output.rawJSON)
        sqlite3_bind_double(stmt, 12, (seconds * 100).rounded() / 100)
        bindText(stmt, 13, Self.nowISOString())
        sqlite3_bind_int64(stmt, 14, fileId)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    func saveAITagError(fileId: Int64, errorText: String, seconds: Double) throws {
        let db = try requireDB()
        let sql = "UPDATE files SET ai_status = 'error', ai_error = ?, ai_seconds = ?, tagged_at = ? WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, String(errorText.prefix(400)))
        sqlite3_bind_double(stmt, 2, (seconds * 100).rounded() / 100)
        bindText(stmt, 3, Self.nowISOString())
        sqlite3_bind_int64(stmt, 4, fileId)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    func syncTagsFromPrimaries() throws -> Int {
        let db = try requireDB()
        let sql = """
        UPDATE files
        SET
            ai_status = 'synced',
            ai_model = (SELECT p.ai_model FROM files p WHERE p.id = files.primary_id),
            category = (SELECT p.category FROM files p WHERE p.id = files.primary_id),
            scene = (SELECT p.scene FROM files p WHERE p.id = files.primary_id),
            activity = (SELECT p.activity FROM files p WHERE p.id = files.primary_id),
            lighting = (SELECT p.lighting FROM files p WHERE p.id = files.primary_id),
            quality = (SELECT p.quality FROM files p WHERE p.id = files.primary_id),
            has_text = (SELECT p.has_text FROM files p WHERE p.id = files.primary_id),
            keywords = (SELECT p.keywords FROM files p WHERE p.id = files.primary_id),
            brief = (SELECT p.brief FROM files p WHERE p.id = files.primary_id),
            short_title = (SELECT p.short_title FROM files p WHERE p.id = files.primary_id),
            tagged_at = (SELECT p.tagged_at FROM files p WHERE p.id = files.primary_id)
        WHERE media_type = 'image'
          AND is_primary = 0
          AND primary_id IS NOT NULL
          AND ai_status = 'pending'
          AND EXISTS (SELECT 1 FROM files p WHERE p.id = files.primary_id AND p.ai_status = 'done');
        """
        try execute(sql)
        return Int(sqlite3_changes(db))
    }

    // MARK: - Duplicate Groups & Safe Quarantine

    func fetchDuplicateGroups() throws -> [DuplicateGroupItem] {
        let db = try requireDB()
        let sql = """
        \(Self.photoSelectPrefix)
        WHERE media_type = 'image'
          AND match_group IS NOT NULL AND TRIM(match_group) != ''
          AND rel_path NOT LIKE '_待清理副本/%'
          AND abs_path NOT LIKE '%/_待清理副本/%'
        ORDER BY match_group ASC, is_primary DESC, (COALESCE(width,0) * COALESCE(height,0)) DESC, size_bytes DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        var grouped: [String: [PhotoRecord]] = [:]
        var order: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let p = Self.decodePhotoRow(stmt)
            if grouped[p.matchGroup] == nil {
                order.append(p.matchGroup)
            }
            grouped[p.matchGroup, default: []].append(p)
        }

        return order.compactMap { grp in
            guard let items = grouped[grp], items.count > 1 else { return nil }
            return DuplicateGroupItem(groupName: grp, photos: items)
        }
    }

    func setGroupPrimary(groupName: String, newPrimaryId: Int64) throws {
        let db = try requireDB()
        let sql = """
        \(Self.photoSelectPrefix)
        WHERE match_group = ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        bindText(stmt, 1, groupName)
        var members: [PhotoRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            members.append(Self.decodePhotoRow(stmt))
        }
        sqlite3_finalize(stmt)

        guard let newPrim = members.first(where: { $0.id == newPrimaryId }) else { return }
        let pArea = newPrim.pixelArea

        try execute("BEGIN IMMEDIATE;")
        do {
            var upd: OpaquePointer?
            guard sqlite3_prepare_v2(
                db,
                "UPDATE files SET is_primary = ?, primary_id = ?, dup_role = ? WHERE id = ?;",
                -1, &upd, nil
            ) == SQLITE_OK, let upd else {
                throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(upd) }

            for m in members {
                let isPrim = (m.id == newPrimaryId)
                let role: String
                if isPrim {
                    role = "primary"
                } else if !m.sha256.isEmpty && m.sha256 == newPrim.sha256 {
                    role = "exact_dup"
                } else if pArea > 0 && m.pixelArea > 0 && Double(m.pixelArea) < Double(pArea) * 0.9 {
                    role = "low_res_dup"
                } else {
                    role = "similar_dup"
                }
                sqlite3_reset(upd)
                sqlite3_bind_int(upd, 1, isPrim ? 1 : 0)
                sqlite3_bind_int64(upd, 2, newPrimaryId)
                bindText(upd, 3, role)
                sqlite3_bind_int64(upd, 4, m.id)
                _ = sqlite3_step(upd)
            }
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    func quarantinePhotos(_ photos: [PhotoRecord], sourceRoot: String) throws -> QuarantineResult {
        let db = try requireDB()
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: sourceRoot)
        guard fm.fileExists(atPath: rootURL.path) else {
            throw DatabaseError.openFailed("图库根目录不可访问（移动硬盘可能未连接）：\(sourceRoot)")
        }
        guard fm.isWritableFile(atPath: rootURL.path) else {
            throw DatabaseError.volumeReadOnly(sourceRoot)
        }

        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmmss"
        let now = Date()
        let batchId = "QUAR_\(df.string(from: now))"
        let nowIso = Self.nowISOString(now)
        var moved = 0
        var failures: [String] = []

        for p in photos {
            let srcURL = URL(fileURLWithPath: p.absPath)
            guard fm.fileExists(atPath: srcURL.path) else {
                failures.append("\(p.fileName)：原文件不存在")
                continue
            }

            let grpFolder = p.matchGroup.isEmpty ? "MISC" : p.matchGroup
            let dstDir = rootURL
                .appendingPathComponent("_待清理副本", isDirectory: true)
                .appendingPathComponent(grpFolder, isDirectory: true)
            do {
                try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
                let dstURL = Self.uniqueDestinationURL(in: dstDir, desiredFileName: p.fileName, excludingSource: srcURL)
                try OrganizeService.safeMoveFile(from: srcURL, to: dstURL)

                let newRel = "_待清理副本/\(grpFolder)/\(dstURL.lastPathComponent)"
                let reason = "重复副本隔离 (\(Taxonomy.dupRoleLabel(p.dupRole)))"

                try recordMovedFileInDB(
                    db: db,
                    batchId: batchId,
                    fileId: p.id,
                    srcPath: srcURL.path,
                    dstPath: dstURL.path,
                    newRelPath: newRel,
                    newFileName: dstURL.lastPathComponent,
                    reason: reason,
                    movedAt: nowIso
                )
                moved += 1
            } catch {
                failures.append("\(p.fileName)：\(error.localizedDescription)")
            }
        }
        return QuarantineResult(moved: moved, failures: failures)
    }

    // MARK: - Phase 3: Smart Organize Apply, Category Normalization & Batch Move Rollback

    func fetchAllActiveImages() throws -> [PhotoRecord] {
        var f = FilterState()
        f.sortOption = .dateAsc
        f.hideQuarantined = true
        return try fetchPhotos(filter: f)
    }

    func normalizeDriftedCategories() throws -> Int {
        let db = try requireDB()
        var stmt: OpaquePointer?
        let selSQL = "SELECT id, COALESCE(category,'') FROM files WHERE media_type = 'image' AND category IS NOT NULL AND TRIM(category) != '';"
        guard sqlite3_prepare_v2(db, selSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        var updates: [(Int64, String)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let fid = sqlite3_column_int64(stmt, 0)
            let raw = colText(stmt, 1).trimmingCharacters(in: .whitespacesAndNewlines)
            if !Taxonomy.categories.contains(raw) {
                let norm = Taxonomy.normalizeCategory(raw)
                if norm != raw {
                    updates.append((fid, norm))
                }
            }
        }
        sqlite3_finalize(stmt)

        guard !updates.isEmpty else { return 0 }
        try execute("BEGIN IMMEDIATE;")
        do {
            var uStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "UPDATE files SET category = ? WHERE id = ?;", -1, &uStmt, nil) == SQLITE_OK, let uStmt else {
                throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(uStmt) }
            for (fid, cat) in updates {
                sqlite3_reset(uStmt)
                bindText(uStmt, 1, cat)
                sqlite3_bind_int64(uStmt, 2, fid)
                _ = sqlite3_step(uStmt)
            }
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
        return updates.count
    }

    func applyOrganizePlan(items: [OrganizePlanItem], targetRoot: String) throws -> OrganizeApplyResult {
        let db = try requireDB()
        let fm = FileManager.default
        let targetRootURL = URL(fileURLWithPath: targetRoot).standardizedFileURL
        try fm.createDirectory(at: targetRootURL, withIntermediateDirectories: true)
        guard fm.isWritableFile(atPath: targetRootURL.path) else {
            throw DatabaseError.volumeReadOnly(targetRootURL.path)
        }

        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmmss"
        let now = Date()
        let batchId = "ORG_\(df.string(from: now))"
        let nowIso = Self.nowISOString(now)

        var moved = 0
        var skipped = 0
        var failures: [String] = []

        for item in items {
            let srcURL = URL(fileURLWithPath: item.photo.absPath)
            guard fm.fileExists(atPath: srcURL.path) else {
                failures.append("\(item.photo.fileName)：原文件不存在")
                continue
            }
            if item.alreadyAtTarget {
                skipped += 1
                continue
            }

            let desiredURL = URL(fileURLWithPath: item.targetAbsPath)
            let dstDir = desiredURL.deletingLastPathComponent()
            do {
                try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
                let finalURL = Self.uniqueDestinationURL(
                    in: dstDir,
                    desiredFileName: desiredURL.lastPathComponent,
                    excludingSource: srcURL
                )
                try OrganizeService.safeMoveFile(from: srcURL, to: finalURL)

                let finalRel = Self.replaceFileName(inRelPath: item.targetRelPath, newFileName: finalURL.lastPathComponent)
                try recordMovedFileInDB(
                    db: db,
                    batchId: batchId,
                    fileId: item.photo.id,
                    srcPath: srcURL.path,
                    dstPath: finalURL.path,
                    newRelPath: finalRel,
                    newFileName: finalURL.lastPathComponent,
                    reason: item.reason,
                    movedAt: nowIso
                )
                moved += 1
            } catch {
                failures.append("\(item.photo.fileName)：\(error.localizedDescription)")
            }
        }

        return OrganizeApplyResult(batchId: batchId, moved: moved, skipped: skipped, failures: failures)
    }

    func fetchMoveBatches() throws -> [MoveBatchSummary] {
        let db = try requireDB()
        let sql = """
        SELECT
            COALESCE(NULLIF(batch_id,''), 'LEGACY') AS bid,
            MIN(moved_at) AS moved_at,
            COUNT(*) AS total_cnt,
            SUM(CASE WHEN COALESCE(undone,0) = 0 THEN 1 ELSE 0 END) AS active_cnt,
            SUM(CASE WHEN COALESCE(undone,0) = 1 THEN 1 ELSE 0 END) AS undone_cnt,
            MIN(COALESCE(reason,'')) AS sample_reason,
            MIN(dst_path) AS sample_dst
        FROM move_log
        GROUP BY bid
        ORDER BY MAX(id) DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        var rows: [MoveBatchSummary] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(
                MoveBatchSummary(
                    batchId: colText(stmt, 0),
                    movedAt: colText(stmt, 1),
                    totalCount: Int(sqlite3_column_int(stmt, 2)),
                    activeCount: Int(sqlite3_column_int(stmt, 3)),
                    undoneCount: Int(sqlite3_column_int(stmt, 4)),
                    sampleReason: colText(stmt, 5),
                    sampleDstPath: colText(stmt, 6)
                )
            )
        }
        return rows
    }

    func fetchMoveLogs(batchId: String? = nil) throws -> [MoveLogEntry] {
        let db = try requireDB()
        var stmt: OpaquePointer?
        let sql: String
        if batchId != nil {
            sql = """
            SELECT id, COALESCE(NULLIF(batch_id,''),'LEGACY'), COALESCE(file_id,0),
                   src_path, dst_path, COALESCE(reason,''), moved_at, COALESCE(undone,0)
            FROM move_log
            WHERE COALESCE(NULLIF(batch_id,''),'LEGACY') = ?
            ORDER BY id ASC;
            """
        } else {
            sql = """
            SELECT id, COALESCE(NULLIF(batch_id,''),'LEGACY'), COALESCE(file_id,0),
                   src_path, dst_path, COALESCE(reason,''), moved_at, COALESCE(undone,0)
            FROM move_log
            WHERE COALESCE(undone,0) = 0
            ORDER BY id DESC;
            """
        }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        if let batchId {
            bindText(stmt, 1, batchId)
        }
        var rows: [MoveLogEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(
                MoveLogEntry(
                    id: sqlite3_column_int64(stmt, 0),
                    batchId: colText(stmt, 1),
                    fileId: sqlite3_column_int64(stmt, 2),
                    srcPath: colText(stmt, 3),
                    dstPath: colText(stmt, 4),
                    reason: colText(stmt, 5),
                    movedAt: colText(stmt, 6),
                    undone: sqlite3_column_int(stmt, 7) != 0
                )
            )
        }
        return rows
    }

    func undoMoveBatch(batchId: String, sourceRoot: String) throws -> UndoBatchResult {
        let db = try requireDB()
        let fm = FileManager.default
        let items = try fetchMoveLogs(batchId: batchId).filter { !$0.undone }.reversed()
        let rootPrefix = sourceRoot.hasSuffix("/") ? sourceRoot : "\(sourceRoot)/"
        var restored = 0
        var failures: [String] = []
        var touchedDirs = Set<URL>()

        for entry in items {
            let dstURL = URL(fileURLWithPath: entry.dstPath)
            let srcURL = URL(fileURLWithPath: entry.srcPath)
            guard fm.fileExists(atPath: dstURL.path) else {
                failures.append("\(dstURL.lastPathComponent)：目标文件已不存在，无法回滚")
                continue
            }
            if fm.fileExists(atPath: srcURL.path) {
                failures.append("\(srcURL.lastPathComponent)：原始路径已被其他文件占用")
                continue
            }
            do {
                touchedDirs.insert(dstURL.deletingLastPathComponent())
                try OrganizeService.safeMoveFile(from: dstURL, to: srcURL)

                let restoredRel: String
                if srcURL.path.hasPrefix(rootPrefix) {
                    restoredRel = String(srcURL.path.dropFirst(rootPrefix.count))
                } else {
                    restoredRel = srcURL.lastPathComponent
                }

                try execute("BEGIN IMMEDIATE;")
                do {
                    var uStmt: OpaquePointer?
                    if sqlite3_prepare_v2(
                        db,
                        "UPDATE files SET rel_path = ?, abs_path = ?, file_name = ? WHERE id = ?;",
                        -1, &uStmt, nil
                    ) == SQLITE_OK, let uStmt {
                        defer { sqlite3_finalize(uStmt) }
                        bindText(uStmt, 1, restoredRel)
                        bindText(uStmt, 2, srcURL.path)
                        bindText(uStmt, 3, srcURL.lastPathComponent)
                        sqlite3_bind_int64(uStmt, 4, entry.fileId)
                        _ = sqlite3_step(uStmt)
                    }
                    var lStmt: OpaquePointer?
                    if sqlite3_prepare_v2(db, "UPDATE move_log SET undone = 1 WHERE id = ?;", -1, &lStmt, nil) == SQLITE_OK, let lStmt {
                        defer { sqlite3_finalize(lStmt) }
                        sqlite3_bind_int64(lStmt, 1, entry.id)
                        _ = sqlite3_step(lStmt)
                    }
                    try execute("COMMIT;")
                } catch {
                    try? execute("ROLLBACK;")
                    throw error
                }
                restored += 1
            } catch {
                failures.append("\(dstURL.lastPathComponent)：\(error.localizedDescription)")
            }
        }

        // Clean up empty directories left behind after rollback
        for dir in touchedDirs {
            Self.removeEmptyDirectoryChain(startingAt: dir, stopAtPath: sourceRoot)
        }

        return UndoBatchResult(batchId: batchId, restored: restored, failures: failures)
    }

    func restoreAllQuarantinedMoves(sourceRoot: String) throws -> (restored: Int, failures: [String]) {
        let batches = try fetchMoveBatches().filter { !$0.isFullyUndone && $0.batchId.hasPrefix("QUAR_") }
        var totalRestored = 0
        var allFailures: [String] = []
        for b in batches {
            let r = try undoMoveBatch(batchId: b.batchId, sourceRoot: sourceRoot)
            totalRestored += r.restored
            allFailures.append(contentsOf: r.failures)
        }
        return (totalRestored, allFailures)
    }

    private func recordMovedFileInDB(
        db: OpaquePointer,
        batchId: String,
        fileId: Int64,
        srcPath: String,
        dstPath: String,
        newRelPath: String,
        newFileName: String,
        reason: String,
        movedAt: String
    ) throws {
        try execute("BEGIN IMMEDIATE;")
        do {
            var uStmt: OpaquePointer?
            guard sqlite3_prepare_v2(
                db,
                "UPDATE files SET rel_path = ?, abs_path = ?, file_name = ? WHERE id = ?;",
                -1, &uStmt, nil
            ) == SQLITE_OK, let uStmt else {
                throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(uStmt) }
            bindText(uStmt, 1, newRelPath)
            bindText(uStmt, 2, dstPath)
            bindText(uStmt, 3, newFileName)
            sqlite3_bind_int64(uStmt, 4, fileId)
            _ = sqlite3_step(uStmt)

            var lStmt: OpaquePointer?
            guard sqlite3_prepare_v2(
                db,
                "INSERT INTO move_log (batch_id, file_id, src_path, dst_path, reason, moved_at, undone) VALUES (?, ?, ?, ?, ?, ?, 0);",
                -1, &lStmt, nil
            ) == SQLITE_OK, let lStmt else {
                throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(lStmt) }
            bindText(lStmt, 1, batchId)
            sqlite3_bind_int64(lStmt, 2, fileId)
            bindText(lStmt, 3, srcPath)
            bindText(lStmt, 4, dstPath)
            bindText(lStmt, 5, reason)
            bindText(lStmt, 6, movedAt)
            _ = sqlite3_step(lStmt)
            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    private static func removeEmptyDirectoryChain(startingAt dir: URL, stopAtPath: String) {
        let fm = FileManager.default
        var current = dir.standardizedFileURL
        let stopStd = URL(fileURLWithPath: stopAtPath).standardizedFileURL.path
        for _ in 0..<4 {
            if current.path == stopStd || current.path == "/" { break }
            guard let contents = try? fm.contentsOfDirectory(atPath: current.path) else { break }
            let realItems = contents.filter { $0 != ".DS_Store" }
            if realItems.isEmpty {
                try? fm.removeItem(at: current)
                current = current.deletingLastPathComponent()
            } else {
                break
            }
        }
    }

    // MARK: - Tag Editing

    func updatePhotoTags(
        id: Int64,
        category: String,
        scene: String,
        activity: String,
        lighting: String,
        quality: String,
        hasText: Bool,
        shortTitle: String,
        keywords: String,
        brief: String,
        matchGroup: String,
        syncToGroup: Bool
    ) throws {
        let db = try requireDB()
        let sql = """
        UPDATE files SET
            category = ?, scene = ?, activity = ?, lighting = ?, quality = ?,
            has_text = ?, short_title = ?, keywords = ?, brief = ?
        WHERE id = ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, 1, category)
        bindText(stmt, 2, scene)
        bindText(stmt, 3, activity)
        bindText(stmt, 4, lighting)
        bindText(stmt, 5, quality)
        sqlite3_bind_int(stmt, 6, hasText ? 1 : 0)
        bindText(stmt, 7, shortTitle)
        bindText(stmt, 8, keywords)
        bindText(stmt, 9, brief)
        sqlite3_bind_int64(stmt, 10, id)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }

        if syncToGroup && !matchGroup.isEmpty {
            let syncSQL = """
            UPDATE files SET
                category = ?, scene = ?, activity = ?, lighting = ?, quality = ?,
                has_text = ?, short_title = ?, keywords = ?, brief = ?
            WHERE match_group = ? AND id != ?;
            """
            var syncStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, syncSQL, -1, &syncStmt, nil) == SQLITE_OK, let syncStmt {
                defer { sqlite3_finalize(syncStmt) }
                bindText(syncStmt, 1, category)
                bindText(syncStmt, 2, scene)
                bindText(syncStmt, 3, activity)
                bindText(syncStmt, 4, lighting)
                bindText(syncStmt, 5, quality)
                sqlite3_bind_int(syncStmt, 6, hasText ? 1 : 0)
                bindText(syncStmt, 7, shortTitle)
                bindText(syncStmt, 8, keywords)
                bindText(syncStmt, 9, brief)
                bindText(syncStmt, 10, matchGroup)
                sqlite3_bind_int64(syncStmt, 11, id)
                _ = sqlite3_step(syncStmt)
            }
        }
    }

    func updateShortTitle(fileId: Int64, shortTitle: String) throws {
        let db = try requireDB()
        var stmt: OpaquePointer?
        let sql = "UPDATE files SET short_title = ? WHERE id = ?;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, shortTitle)
        sqlite3_bind_int64(stmt, 2, fileId)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.stepFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    // MARK: - Safe Batch Rename + Undo

    func applyBatchRename(items: [RenameApplyInput]) throws -> RenameBatchResult {
        let db = try requireDB()
        let fm = FileManager.default

        let parentDirs = Set(items.map { URL(fileURLWithPath: $0.oldAbsPath).deletingLastPathComponent().path })
        for dir in parentDirs {
            if fm.fileExists(atPath: dir) && !fm.isWritableFile(atPath: dir) {
                throw DatabaseError.volumeReadOnly(dir)
            }
        }

        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmmss"
        let now = Date()
        let batchId = "RENAME_\(df.string(from: now))"
        let nowIso = Self.nowISOString(now)

        var succeeded = 0
        var skipped = 0
        var failures: [String] = []

        for item in items {
            let oldURL = URL(fileURLWithPath: item.oldAbsPath)
            guard fm.fileExists(atPath: oldURL.path) else {
                failures.append("\(item.oldFileName)：原文件不存在")
                continue
            }
            if item.oldFileName == item.desiredFileName {
                skipped += 1
                continue
            }

            let parentURL = oldURL.deletingLastPathComponent()
            let finalURL = Self.uniqueDestinationURL(
                in: parentURL,
                desiredFileName: item.desiredFileName,
                excludingSource: oldURL
            )
            let finalFileName = finalURL.lastPathComponent

            do {
                if oldURL.path.lowercased() == finalURL.path.lowercased() && oldURL.path != finalURL.path {
                    let tmpURL = parentURL.appendingPathComponent(".__pm_tmp_\(UUID().uuidString)_\(finalFileName)")
                    try fm.moveItem(at: oldURL, to: tmpURL)
                    try fm.moveItem(at: tmpURL, to: finalURL)
                } else {
                    try fm.moveItem(at: oldURL, to: finalURL)
                }

                let newRelPath = Self.replaceFileName(inRelPath: item.oldRelPath, newFileName: finalFileName)
                try updateRenamedFileInDB(
                    db: db,
                    batchId: batchId,
                    fileId: item.fileId,
                    oldRelPath: item.oldRelPath,
                    newRelPath: newRelPath,
                    oldAbsPath: item.oldAbsPath,
                    newAbsPath: finalURL.path,
                    oldFileName: item.oldFileName,
                    newFileName: finalFileName,
                    shortTitle: item.shortTitle,
                    renamedAt: nowIso
                )
                succeeded += 1
            } catch {
                failures.append("\(item.oldFileName) → \(finalFileName)：\(error.localizedDescription)")
            }
        }

        return RenameBatchResult(batchId: batchId, succeeded: succeeded, skipped: skipped, failures: failures)
    }

    func fetchRenameBatches() throws -> [RenameBatchSummary] {
        let db = try requireDB()
        let sql = """
        SELECT
            batch_id,
            MIN(renamed_at) AS renamed_at,
            COUNT(*) AS total_cnt,
            SUM(CASE WHEN undone = 0 THEN 1 ELSE 0 END) AS active_cnt,
            SUM(CASE WHEN undone = 1 THEN 1 ELSE 0 END) AS undone_cnt,
            MIN(old_file_name) AS sample_old,
            MIN(new_file_name) AS sample_new
        FROM rename_log
        GROUP BY batch_id
        ORDER BY MAX(id) DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        var rows: [RenameBatchSummary] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(
                RenameBatchSummary(
                    batchId: colText(stmt, 0),
                    renamedAt: colText(stmt, 1),
                    totalCount: Int(sqlite3_column_int(stmt, 2)),
                    activeCount: Int(sqlite3_column_int(stmt, 3)),
                    undoneCount: Int(sqlite3_column_int(stmt, 4)),
                    sampleOldName: colText(stmt, 5),
                    sampleNewName: colText(stmt, 6)
                )
            )
        }
        return rows
    }

    func fetchRenameLogs(batchId: String) throws -> [RenameLogItem] {
        let db = try requireDB()
        let sql = """
        SELECT id, batch_id, file_id, old_rel_path, new_rel_path,
               old_abs_path, new_abs_path, old_file_name, new_file_name, renamed_at, undone
        FROM rename_log
        WHERE batch_id = ?
        ORDER BY id ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, batchId)

        var list: [RenameLogItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            list.append(
                RenameLogItem(
                    id: sqlite3_column_int64(stmt, 0),
                    batchId: colText(stmt, 1),
                    fileId: sqlite3_column_int64(stmt, 2),
                    oldRelPath: colText(stmt, 3),
                    newRelPath: colText(stmt, 4),
                    oldAbsPath: colText(stmt, 5),
                    newAbsPath: colText(stmt, 6),
                    oldFileName: colText(stmt, 7),
                    newFileName: colText(stmt, 8),
                    renamedAt: colText(stmt, 9),
                    undone: sqlite3_column_int(stmt, 10) != 0
                )
            )
        }
        return list
    }

    func undoRenameBatch(batchId: String) throws -> UndoBatchResult {
        let db = try requireDB()
        let fm = FileManager.default
        let items = try fetchRenameLogs(batchId: batchId).filter { !$0.undone }.reversed()

        var restored = 0
        var failures: [String] = []

        for item in items {
            let currentURL = URL(fileURLWithPath: item.newAbsPath)
            let originalURL = URL(fileURLWithPath: item.oldAbsPath)

            guard fm.fileExists(atPath: currentURL.path) else {
                failures.append("\(item.newFileName)：当前文件不存在，无法还原")
                continue
            }
            if fm.fileExists(atPath: originalURL.path) && currentURL.path.lowercased() != originalURL.path.lowercased() {
                failures.append("\(item.newFileName)：原文件名 \(item.oldFileName) 已被其他文件占用")
                continue
            }

            do {
                if currentURL.path.lowercased() == originalURL.path.lowercased() && currentURL.path != originalURL.path {
                    let tmpURL = originalURL.deletingLastPathComponent()
                        .appendingPathComponent(".__pm_undo_\(UUID().uuidString)_\(item.oldFileName)")
                    try fm.moveItem(at: currentURL, to: tmpURL)
                    try fm.moveItem(at: tmpURL, to: originalURL)
                } else {
                    try fm.moveItem(at: currentURL, to: originalURL)
                }

                try execute("BEGIN IMMEDIATE;")
                do {
                    var uStmt: OpaquePointer?
                    let uSQL = "UPDATE files SET rel_path = ?, abs_path = ?, file_name = ? WHERE id = ?;"
                    guard sqlite3_prepare_v2(db, uSQL, -1, &uStmt, nil) == SQLITE_OK, let uStmt else {
                        throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
                    }
                    defer { sqlite3_finalize(uStmt) }
                    bindText(uStmt, 1, item.oldRelPath)
                    bindText(uStmt, 2, item.oldAbsPath)
                    bindText(uStmt, 3, item.oldFileName)
                    sqlite3_bind_int64(uStmt, 4, item.fileId)
                    guard sqlite3_step(uStmt) == SQLITE_DONE else {
                        throw DatabaseError.stepFailed(String(cString: sqlite3_errmsg(db)))
                    }

                    var lStmt: OpaquePointer?
                    let lSQL = "UPDATE rename_log SET undone = 1 WHERE id = ?;"
                    guard sqlite3_prepare_v2(db, lSQL, -1, &lStmt, nil) == SQLITE_OK, let lStmt else {
                        throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
                    }
                    defer { sqlite3_finalize(lStmt) }
                    sqlite3_bind_int64(lStmt, 1, item.id)
                    guard sqlite3_step(lStmt) == SQLITE_DONE else {
                        throw DatabaseError.stepFailed(String(cString: sqlite3_errmsg(db)))
                    }
                    try execute("COMMIT;")
                } catch {
                    try? execute("ROLLBACK;")
                    throw error
                }
                restored += 1
            } catch {
                failures.append("\(item.newFileName) → \(item.oldFileName)：\(error.localizedDescription)")
            }
        }

        return UndoBatchResult(batchId: batchId, restored: restored, failures: failures)
    }

    // MARK: - Internal Helpers

    private static let photoSelectPrefix = """
    SELECT
        id, rel_path, abs_path, file_name, ext, media_type, size_bytes,
        COALESCE(mtime_iso,''), COALESCE(taken_at,''), COALESCE(date_source,''),
        COALESCE(camera_make,''), COALESCE(camera_model,''),
        COALESCE(width,0), COALESCE(height,0), COALESCE(is_screenshot_name,0),
        COALESCE(sha256,''), COALESCE(match_group,''),
        COALESCE(is_primary,1), primary_id, COALESCE(dup_role,'unique'),
        COALESCE(ai_status,'pending'), COALESCE(ai_model,''),
        COALESCE(category,''), COALESCE(scene,''), COALESCE(activity,''),
        COALESCE(lighting,''), COALESCE(quality,''), COALESCE(has_text,0),
        COALESCE(keywords,''), COALESCE(brief,''), COALESCE(short_title,'')
    FROM files
    """

    private func updateRenamedFileInDB(
        db: OpaquePointer,
        batchId: String,
        fileId: Int64,
        oldRelPath: String,
        newRelPath: String,
        oldAbsPath: String,
        newAbsPath: String,
        oldFileName: String,
        newFileName: String,
        shortTitle: String,
        renamedAt: String
    ) throws {
        try execute("BEGIN IMMEDIATE;")
        do {
            var uStmt: OpaquePointer?
            let uSQL = "UPDATE files SET rel_path = ?, abs_path = ?, file_name = ?, short_title = ? WHERE id = ?;"
            guard sqlite3_prepare_v2(db, uSQL, -1, &uStmt, nil) == SQLITE_OK, let uStmt else {
                throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(uStmt) }
            bindText(uStmt, 1, newRelPath)
            bindText(uStmt, 2, newAbsPath)
            bindText(uStmt, 3, newFileName)
            bindText(uStmt, 4, shortTitle)
            sqlite3_bind_int64(uStmt, 5, fileId)
            guard sqlite3_step(uStmt) == SQLITE_DONE else {
                throw DatabaseError.stepFailed(String(cString: sqlite3_errmsg(db)))
            }

            var iStmt: OpaquePointer?
            let iSQL = """
            INSERT INTO rename_log (
                batch_id, file_id, old_rel_path, new_rel_path,
                old_abs_path, new_abs_path, old_file_name, new_file_name, renamed_at, undone
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0);
            """
            guard sqlite3_prepare_v2(db, iSQL, -1, &iStmt, nil) == SQLITE_OK, let iStmt else {
                throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(iStmt) }
            bindText(iStmt, 1, batchId)
            sqlite3_bind_int64(iStmt, 2, fileId)
            bindText(iStmt, 3, oldRelPath)
            bindText(iStmt, 4, newRelPath)
            bindText(iStmt, 5, oldAbsPath)
            bindText(iStmt, 6, newAbsPath)
            bindText(iStmt, 7, oldFileName)
            bindText(iStmt, 8, newFileName)
            bindText(iStmt, 9, renamedAt)
            guard sqlite3_step(iStmt) == SQLITE_DONE else {
                throw DatabaseError.stepFailed(String(cString: sqlite3_errmsg(db)))
            }

            try execute("COMMIT;")
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    private static func uniqueDestinationURL(
        in folder: URL,
        desiredFileName: String,
        excludingSource sourceURL: URL
    ) -> URL {
        let fm = FileManager.default
        let initial = folder.appendingPathComponent(desiredFileName)
        if !fm.fileExists(atPath: initial.path) || initial.path.lowercased() == sourceURL.path.lowercased() {
            return initial
        }
        let ns = desiredFileName as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        var index = 1
        while true {
            let suffix = String(format: "_%02d", index)
            let candName = ext.isEmpty ? "\(stem)\(suffix)" : "\(stem)\(suffix).\(ext)"
            let candURL = folder.appendingPathComponent(candName)
            if !fm.fileExists(atPath: candURL.path) {
                return candURL
            }
            index += 1
        }
    }

    private static func replaceFileName(inRelPath relPath: String, newFileName: String) -> String {
        let ns = relPath as NSString
        let dir = ns.deletingLastPathComponent
        if dir.isEmpty || dir == "." {
            return newFileName
        }
        return (dir as NSString).appendingPathComponent(newFileName)
    }

    private static func nowISOString(_ date: Date = Date()) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return df.string(from: date)
    }

    private func queryInt(_ db: OpaquePointer, _ sql: String) throws -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            return Int(sqlite3_column_int(stmt, 0))
        }
        return 0
    }

    private func queryBuckets(_ db: OpaquePointer, _ sql: String) throws -> [FacetBucket] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        var buckets: [FacetBucket] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let v = colText(stmt, 0)
            let c = Int(sqlite3_column_int(stmt, 1))
            buckets.append(FacetBucket(value: v, count: c))
        }
        return buckets
    }

    private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
    }

    private func colText(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let cstr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cstr)
    }

    private static func decodePhotoRow(_ stmt: OpaquePointer) -> PhotoRecord {
        func text(_ i: Int32) -> String {
            guard let c = sqlite3_column_text(stmt, i) else { return "" }
            return String(cString: c)
        }
        let primaryId: Int64? = sqlite3_column_type(stmt, 18) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, 18)
        return PhotoRecord(
            id: sqlite3_column_int64(stmt, 0),
            relPath: text(1),
            absPath: text(2),
            fileName: text(3),
            ext: text(4),
            mediaType: text(5),
            sizeBytes: sqlite3_column_int64(stmt, 6),
            mtimeIso: text(7),
            takenAt: text(8),
            dateSource: text(9),
            cameraMake: text(10),
            cameraModel: text(11),
            width: Int(sqlite3_column_int(stmt, 12)),
            height: Int(sqlite3_column_int(stmt, 13)),
            isScreenshotName: sqlite3_column_int(stmt, 14) != 0,
            sha256: text(15),
            matchGroup: text(16),
            isPrimary: sqlite3_column_int(stmt, 17) != 0,
            primaryId: primaryId,
            dupRole: text(19),
            aiStatus: text(20),
            aiModel: text(21),
            category: text(22),
            scene: text(23),
            activity: text(24),
            lighting: text(25),
            quality: text(26),
            hasText: sqlite3_column_int(stmt, 27) != 0,
            keywords: text(28),
            brief: text(29),
            shortTitle: text(30)
        )
    }
}
