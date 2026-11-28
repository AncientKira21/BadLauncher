import Foundation
import AppKit
import SwiftData
import SQLite3

/// 直接从 macOS 原生 Launchpad 数据库导入布局
class NativeLaunchpadImporter {
    private let modelContext: ModelContext

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    static func nativeLaunchpadDatabasePath() throws -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/getconf")
        task.arguments = ["DARWIN_USER_DIR"]

        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe

        try task.run()
        task.waitUntilExit()

        guard task.terminationStatus == 0 else {
            throw ImportError.systemError("Failed to get user directory path")
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let userDir = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let basePath = "/private\(userDir)com.apple.dock.launchpad/db"
        let nestedPath = "\(basePath)/db"
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: basePath, isDirectory: &isDir) {
            if isDir.boolValue {
                return nestedPath
            }
            return basePath
        }
        return nestedPath
    }

    /// Save current Launchpad pages and folders back into the macOS system Launchpad SQLite DB.
    static func exportToNativeLaunchpadDatabase(items: [LaunchpadItem], itemsPerPage: Int) throws {
        let dbPath = try nativeLaunchpadDatabasePath()
        guard FileManager.default.fileExists(atPath: dbPath) else {
            throw ImportError.databaseNotFound("Native Launchpad database not found")
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            throw ImportError.databaseError("Cannot open native Launchpad database for writing")
        }
        defer { sqlite3_close(db) }

        func execSQL(_ sql: String) throws {
            var errMsg: UnsafeMutablePointer<CChar>?
            if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
                let msg = errMsg.map { String(cString: $0) } ?? "SQLite error"
                sqlite3_free(errMsg)
                throw ImportError.databaseError(msg)
            }
        }

        // Map existing app item_ids by bundleid and lowercased title
        var bundleToItemID: [String: Int64] = [:]
        var titleToItemID: [String: Int64] = [:]
        do {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT item_id, bundleid, title FROM apps;", -1, &stmt, nil) == SQLITE_OK {
                defer { sqlite3_finalize(stmt) }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let itemID = sqlite3_column_int64(stmt, 0)
                    if let cBundle = sqlite3_column_text(stmt, 1) {
                        let bundle = String(cString: cBundle).lowercased()
                        if !bundle.isEmpty { bundleToItemID[bundle] = itemID }
                    }
                    if let cTitle = sqlite3_column_text(stmt, 2) {
                        let title = String(cString: cTitle).lowercased()
                        if !title.isEmpty { titleToItemID[title] = itemID }
                    }
                }
            }
        }

        // Find root container (type = 1, parent_id = 0) and existing root pages (type = 3)
        var rootID: Int64 = 1
        do {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT rowid FROM items WHERE type = 1 AND parent_id = 0 LIMIT 1;", -1, &stmt, nil) == SQLITE_OK {
                defer { sqlite3_finalize(stmt) }
                if sqlite3_step(stmt) == SQLITE_ROW {
                    rootID = sqlite3_column_int64(stmt, 0)
                }
            }
        }

        var existingRootPages: [Int64] = []
        do {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT rowid FROM items WHERE type = 3 AND parent_id = ? ORDER BY ordering ASC;", -1, &stmt, nil) == SQLITE_OK {
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int64(stmt, 1, rootID)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    existingRootPages.append(sqlite3_column_int64(stmt, 0))
                }
            }
        }

        // Map existing groups (folders) by lowercased title to preserve rowids when possible
        var existingFolderByTitle: [String: (groupID: Int64, pageID: Int64)] = [:]
        do {
            var stmt: OpaquePointer?
            let sql = """
            SELECT g.item_id, g.title, p.rowid
            FROM groups g
            LEFT JOIN items p ON p.parent_id = g.item_id AND p.type = 3
            ORDER BY p.ordering ASC;
            """
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                defer { sqlite3_finalize(stmt) }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let groupID = sqlite3_column_int64(stmt, 0)
                    let title = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                    let pageID = sqlite3_column_int64(stmt, 2)
                    let key = title.lowercased()
                    if existingFolderByTitle[key] == nil, pageID > 0 {
                        existingFolderByTitle[key] = (groupID, pageID)
                    }
                }
            }
        }

        func resolveAppItemID(_ app: AppInfo) -> Int64? {
            if let bundleID = Bundle(url: app.url)?.bundleIdentifier?.lowercased(),
               let id = bundleToItemID[bundleID] {
                return id
            }
            if let id = titleToItemID[app.name.lowercased()] {
                return id
            }
            let fileStem = app.url.deletingPathExtension().lastPathComponent.lowercased()
            return titleToItemID[fileStem]
        }

        let perPage = max(1, itemsPerPage)
        let pageCount = max(1, Int(ceil(Double(items.count) / Double(perPage))))

        try execSQL("BEGIN IMMEDIATE TRANSACTION;")
        do {
            try execSQL("UPDATE dbinfo SET value = 1 WHERE key = 'ignore_items_update_triggers';")

            // Ensure enough root pages exist
            var rootPages = existingRootPages
            while rootPages.count < pageCount {
                let uuid = UUID().uuidString
                let order = Int64(rootPages.count)
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, "INSERT INTO items (uuid, flags, type, parent_id, ordering) VALUES (?, 0, 3, ?, ?);", -1, &stmt, nil) == SQLITE_OK {
                    defer { sqlite3_finalize(stmt) }
                    let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                    uuid.withCString { sqlite3_bind_text(stmt, 1, $0, -1, SQLITE_TRANSIENT) }
                    sqlite3_bind_int64(stmt, 2, rootID)
                    sqlite3_bind_int64(stmt, 3, order)
                    if sqlite3_step(stmt) == SQLITE_DONE {
                        rootPages.append(sqlite3_last_insert_rowid(db))
                    }
                }
            }

            func updateItemPlacement(itemID: Int64, parentID: Int64, ordering: Int64) {
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, "UPDATE items SET parent_id = ?, ordering = ? WHERE rowid = ?;", -1, &stmt, nil) == SQLITE_OK {
                    defer { sqlite3_finalize(stmt) }
                    sqlite3_bind_int64(stmt, 1, parentID)
                    sqlite3_bind_int64(stmt, 2, ordering)
                    sqlite3_bind_int64(stmt, 3, itemID)
                    _ = sqlite3_step(stmt)
                }
            }

            func ensureFolder(named name: String) -> (groupID: Int64, pageID: Int64)? {
                let key = name.lowercased()
                if let existing = existingFolderByTitle[key] {
                    return existing
                }
                let groupUUID = UUID().uuidString
                let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                var groupID: Int64 = 0
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, "INSERT INTO items (uuid, flags, type, parent_id, ordering) VALUES (?, 0, 2, ?, 0);", -1, &stmt, nil) == SQLITE_OK {
                    defer { sqlite3_finalize(stmt) }
                    groupUUID.withCString { sqlite3_bind_text(stmt, 1, $0, -1, SQLITE_TRANSIENT) }
                    sqlite3_bind_int64(stmt, 2, rootPages[0])
                    if sqlite3_step(stmt) == SQLITE_DONE {
                        groupID = sqlite3_last_insert_rowid(db)
                    }
                }
                guard groupID > 0 else { return nil }

                var gStmt: OpaquePointer?
                if sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO groups (item_id, category_id, title) VALUES (?, NULL, ?);", -1, &gStmt, nil) == SQLITE_OK {
                    defer { sqlite3_finalize(gStmt) }
                    sqlite3_bind_int64(gStmt, 1, groupID)
                    name.withCString { sqlite3_bind_text(gStmt, 2, $0, -1, SQLITE_TRANSIENT) }
                    _ = sqlite3_step(gStmt)
                }

                let pageUUID = UUID().uuidString
                var pageID: Int64 = 0
                var pStmt: OpaquePointer?
                if sqlite3_prepare_v2(db, "INSERT INTO items (uuid, flags, type, parent_id, ordering) VALUES (?, 0, 3, ?, 0);", -1, &pStmt, nil) == SQLITE_OK {
                    defer { sqlite3_finalize(pStmt) }
                    pageUUID.withCString { sqlite3_bind_text(pStmt, 1, $0, -1, SQLITE_TRANSIENT) }
                    sqlite3_bind_int64(pStmt, 2, groupID)
                    if sqlite3_step(pStmt) == SQLITE_DONE {
                        pageID = sqlite3_last_insert_rowid(db)
                    }
                }
                guard pageID > 0 else { return nil }
                existingFolderByTitle[key] = (groupID, pageID)
                return (groupID, pageID)
            }

            for (globalIndex, item) in items.enumerated() {
                let pageIndex = min(globalIndex / perPage, rootPages.count - 1)
                let slotOrder = Int64(globalIndex % perPage)
                let parentPageID = rootPages[pageIndex]

                switch item {
                case .app(let app):
                    if let appItemID = resolveAppItemID(app) {
                        updateItemPlacement(itemID: appItemID, parentID: parentPageID, ordering: slotOrder)
                    }
                case .folder(let folder):
                    if let (groupID, folderPageID) = ensureFolder(named: folder.name) {
                        updateItemPlacement(itemID: groupID, parentID: parentPageID, ordering: slotOrder)
                        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                        var titleStmt: OpaquePointer?
                        if sqlite3_prepare_v2(db, "UPDATE groups SET title = ? WHERE item_id = ?;", -1, &titleStmt, nil) == SQLITE_OK {
                            defer { sqlite3_finalize(titleStmt) }
                            folder.name.withCString { sqlite3_bind_text(titleStmt, 1, $0, -1, SQLITE_TRANSIENT) }
                            sqlite3_bind_int64(titleStmt, 2, groupID)
                            _ = sqlite3_step(titleStmt)
                        }
                        for (appOrder, app) in folder.apps.enumerated() {
                            if let appItemID = resolveAppItemID(app) {
                                updateItemPlacement(itemID: appItemID, parentID: folderPageID, ordering: Int64(appOrder))
                            }
                        }
                    }
                case .empty, .missingApp:
                    break
                }
            }

            try execSQL("UPDATE dbinfo SET value = 0 WHERE key = 'ignore_items_update_triggers';")
            try execSQL("COMMIT;")
        } catch {
            _ = try? execSQL("UPDATE dbinfo SET value = 0 WHERE key = 'ignore_items_update_triggers';")
            _ = try? execSQL("ROLLBACK;")
            throw error
        }
    }

    static func hasNativeLaunchpadDatabase() -> Bool {
        guard let path = try? nativeLaunchpadDatabasePath() else { return false }
        return FileManager.default.fileExists(atPath: path)
    }

    static func hasImportableNativeLaunchpadDatabase() -> Bool {
        guard let path = try? nativeLaunchpadDatabasePath(),
              FileManager.default.fileExists(atPath: path) else { return false }

        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            return false
        }
        defer { sqlite3_close(db) }

        return schemaTableExists(in: db, name: "apps")
            && schemaTableExists(in: db, name: "groups")
            && schemaTableExists(in: db, name: "items")
    }

    private static func schemaTableExists(in db: OpaquePointer?, name: String) -> Bool {
        let query = "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }

        name.withCString { cstr in
            let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            _ = sqlite3_bind_text(stmt, 1, cstr, -1, SQLITE_TRANSIENT)
        }

        if sqlite3_step(stmt) == SQLITE_ROW {
            return sqlite3_column_int(stmt, 0) > 0
        }
        return false
    }

    /// 从原生 Launchpad 数据库导入布局
    func importFromNativeLaunchpad() throws -> ImportResult {
        let nativeLaunchpadDB = try getNativeLaunchpadDatabasePath()

        // 检查数据库是否存在和可访问
        guard FileManager.default.fileExists(atPath: nativeLaunchpadDB) else {
            throw ImportError.databaseNotFound("Native Launchpad database not found")
        }

        // 解析数据库
        let launchpadData = try parseLaunchpadDatabase(at: nativeLaunchpadDB)

        // 转换并保存到 LaunchNext 格式
        let result = try convertAndSave(launchpadData: launchpadData)

        return result
    }

    /// Import layout directly from LaunchOS (`~/Library/Application Support/LaunchOS/LaunchOS.sqlite`)
    func importFromLaunchOS(databaseURL: URL? = nil) throws -> ImportResult {
        let fm = FileManager.default
        let sourceURL = databaseURL ?? fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/LaunchOS/LaunchOS.sqlite")
        guard fm.fileExists(atPath: sourceURL.path) else {
            throw ImportError.databaseNotFound("LaunchOS database not found at \(sourceURL.path)")
        }

        // Copy .sqlite + -wal + -shm into a temporary folder so WAL entries are safely readable even while LaunchOS is running.
        let tempDir = fm.temporaryDirectory.appendingPathComponent("LaunchOSImport-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let tempDB = tempDir.appendingPathComponent("LaunchOS.sqlite")
        try fm.copyItem(at: sourceURL, to: tempDB)
        for suffix in ["-wal", "-shm"] {
            let sidecarSrc = URL(fileURLWithPath: sourceURL.path + suffix)
            if fm.fileExists(atPath: sidecarSrc.path) {
                try? fm.copyItem(at: sidecarSrc, to: URL(fileURLWithPath: tempDB.path + suffix))
            }
        }

        var db: OpaquePointer?
        guard sqlite3_open_v2(tempDB.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open LaunchOS database"
            if let db { sqlite3_close(db) }
            throw ImportError.databaseError(msg)
        }
        defer { sqlite3_close(db) }

        struct LaunchOSGroup {
            let pk: Int
            let isFolder: Bool
            let page: Int
            let order: Int
            let name: String
        }
        struct LaunchOSApp {
            let groupPK: Int
            let order: Int
            let name: String
            let bundleId: String
            let rawURL: String
        }

        var groups: [LaunchOSGroup] = []
        do {
            var stmt: OpaquePointer?
            let query = "SELECT Z_PK, COALESCE(ZISFOLDER, 0), COALESCE(ZPAGE, 0), COALESCE(ZORDER, 0), COALESCE(ZNAME, '') FROM ZGROUPENTITY ORDER BY ZPAGE, ZORDER, Z_PK"
            guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else {
                throw ImportError.databaseError("Failed to query LaunchOS ZGROUPENTITY")
            }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                let pk = Int(sqlite3_column_int(stmt, 0))
                let isFolder = sqlite3_column_int(stmt, 1) != 0
                let page = Int(sqlite3_column_int(stmt, 2))
                let order = Int(sqlite3_column_int(stmt, 3))
                let name = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? ""
                groups.append(LaunchOSGroup(pk: pk, isFolder: isFolder, page: page, order: order, name: name))
            }
        }

        var appsByGroup: [Int: [LaunchOSApp]] = [:]
        do {
            var stmt: OpaquePointer?
            let query = "SELECT COALESCE(ZGROUP, 0), COALESCE(ZORDER, 0), COALESCE(ZNAME, ''), COALESCE(ZBUNDLEID, ''), COALESCE(ZURL, '') FROM ZAPPENTITY WHERE COALESCE(ZHIDDEN, 0) = 0 ORDER BY ZGROUP, ZORDER, Z_PK"
            guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else {
                throw ImportError.databaseError("Failed to query LaunchOS ZAPPENTITY")
            }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                let groupPK = Int(sqlite3_column_int(stmt, 0))
                let order = Int(sqlite3_column_int(stmt, 1))
                let name = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
                let bundleId = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""
                let rawURL = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? ""
                appsByGroup[groupPK, default: []].append(
                    LaunchOSApp(groupPK: groupPK, order: order, name: name, bundleId: bundleId, rawURL: rawURL)
                )
            }
        }

        func resolveApp(_ entry: LaunchOSApp) -> AppInfo? {
            if !entry.rawURL.isEmpty,
               let parsedURL = URL(string: entry.rawURL)?.standardizedFileURL,
               fm.fileExists(atPath: parsedURL.path) {
                return AppInfo.from(url: parsedURL,
                                    preferredName: entry.name.isEmpty ? nil : entry.name,
                                    loadIcon: PerformanceMode.current == .full)
            }
            if !entry.bundleId.isEmpty {
                return findLocalApp(bundleId: entry.bundleId, title: entry.name)
            }
            return nil
        }

        try clearExistingData()

        var convertedApps = 0
        var convertedFolders = 0
        var failedApps: [String] = []

        let groupedByPage = Dictionary(grouping: groups, by: { $0.page })
        let sortedPages = groupedByPage.keys.sorted()

        for (normalizedPageIndex, rawPage) in sortedPages.enumerated() {
            let pageGroups = (groupedByPage[rawPage] ?? []).sorted {
                if $0.order != $1.order { return $0.order < $1.order }
                return $0.pk < $1.pk
            }

            var occupied = Set<Int>()
            var maxPos = -1

            for group in pageGroups {
                let children = (appsByGroup[group.pk] ?? []).sorted { $0.order < $1.order }
                guard !children.isEmpty else { continue }

                var slot = max(0, group.order)
                while occupied.contains(slot) { slot += 1 }

                if group.isFolder {
                    var folderApps: [AppInfo] = []
                    for child in children {
                        if let resolved = resolveApp(child) {
                            folderApps.append(resolved)
                            convertedApps += 1
                        } else if !child.name.isEmpty {
                            failedApps.append(child.name)
                        }
                    }
                    guard !folderApps.isEmpty else { continue }
                    let trimmedName = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let finalName = trimmedName.isEmpty ? "Folder" : trimmedName
                    try saveFolderToPosition(name: finalName, apps: folderApps, pageIndex: normalizedPageIndex, position: slot)
                    occupied.insert(slot)
                    maxPos = max(maxPos, slot)
                    convertedFolders += 1
                } else {
                    let entry = children[0]
                    if let resolved = resolveApp(entry) {
                        try saveAppToPosition(appInfo: resolved, pageIndex: normalizedPageIndex, position: slot)
                        occupied.insert(slot)
                        maxPos = max(maxPos, slot)
                        convertedApps += 1
                    } else if !entry.name.isEmpty {
                        failedApps.append(entry.name)
                    }
                }
            }

            if maxPos >= 0 {
                for pos in 0...maxPos where !occupied.contains(pos) {
                    try saveEmptySlot(pageIndex: normalizedPageIndex, position: pos)
                }
            }
        }

        try modelContext.save()
        return ImportResult(convertedApps: convertedApps, convertedFolders: convertedFolders, failedApps: failedApps)
    }

    /// 从指定的数据库路径导入（适配旧版 apps/groups/items 架构）
    func importFromDatabasePath(_ dbPath: String) throws -> ImportResult {
        guard FileManager.default.fileExists(atPath: dbPath) else {
            throw ImportError.databaseNotFound("Database not found: \(dbPath)")
        }
        let data = try parseLaunchpadDatabase(at: dbPath)
        return try convertAndSave(launchpadData: data)
    }

    /// 从旧版归档（.lmy/.zip）导入：归档中包含名为 db 的 SQLite 文件
    func importFromLegacyArchive(at url: URL) throws -> ImportResult {
        let fm = FileManager.default
        let ext = url.pathExtension.lowercased()

        // 如果直接给的是 SQLite 文件
        if ext == "db" {
            return try importFromDatabasePath(url.path)
        }

        // 仅支持 .lmy/.zip
        guard ext == "lmy" || ext == "zip" else {
            throw ImportError.systemError("Unsupported file type: .\(ext)")
        }

        let tmpDir = fm.temporaryDirectory.appendingPathComponent("LNImport_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        // 使用系统 unzip 解压
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        task.arguments = ["-o", url.path, "-d", tmpDir.path]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            throw ImportError.systemError("Unzip failed")
        }

        let dbPath = tmpDir.appendingPathComponent("db").path
        guard fm.fileExists(atPath: dbPath) else {
            throw ImportError.databaseNotFound("db file not found in archive")
        }

        return try importFromDatabasePath(dbPath)
    }

    /// Import from a folder containing macOS Launchpad `db` (and optional `db-shm` / `db-wal`) files
    func importFromLaunchpadDBFolder(at folderURL: URL) throws -> ImportResult {
        let fm = FileManager.default
        let srcDB = folderURL.appendingPathComponent("db")
        guard fm.fileExists(atPath: srcDB.path) else {
            throw ImportError.databaseNotFound("No 'db' file found in the selected folder.")
        }

        // Copy db, db-shm, db-wal into a temp folder so SQLite can safely read WAL even from read-only media
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("LNImportDBFolder_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        for name in ["db", "db-shm", "db-wal"] {
            let src = folderURL.appendingPathComponent(name)
            if fm.fileExists(atPath: src.path) {
                try fm.copyItem(at: src, to: tmpDir.appendingPathComponent(name))
            }
        }

        return try importFromDatabasePath(tmpDir.appendingPathComponent("db").path)
    }

    /// Shared SQLite Launchpad database writer used by both `.lmy` export and Launchpad DB folder export
    static func writeLaunchpadDatabase(items: [LaunchpadItem], itemsPerPage: Int, to dbURL: URL, enableWAL: Bool = false) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let db else {
            throw ImportError.databaseError("Failed to create Launchpad database.")
        }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        func execSQL(_ sql: String) throws {
            var errMsg: UnsafeMutablePointer<CChar>?
            if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
                let message = errMsg.map { String(cString: $0) } ?? "Unknown SQLite error"
                sqlite3_free(errMsg)
                throw ImportError.databaseError(message)
            }
        }

        do {
            if enableWAL {
                try execSQL("PRAGMA journal_mode=WAL;")
            }
            try execSQL("""
                CREATE TABLE items (
                    rowid INTEGER PRIMARY KEY,
                    uuid VARCHAR,
                    flags INTEGER,
                    type INTEGER,
                    parent_id INTEGER,
                    ordering INTEGER
                );
                CREATE TABLE apps (
                    item_id INTEGER PRIMARY KEY,
                    title VARCHAR,
                    bundleid VARCHAR,
                    storeid VARCHAR
                );
                CREATE TABLE groups (
                    item_id INTEGER PRIMARY KEY,
                    category_id INTEGER,
                    title VARCHAR
                );
                INSERT INTO items (rowid, uuid, flags, type, parent_id, ordering)
                VALUES (1, 'ROOTPAGE', 0, 1, 0, 0);
            """)

            var insertItemStmt: OpaquePointer?
            var insertAppStmt: OpaquePointer?
            var insertGroupStmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "INSERT INTO items (rowid, uuid, flags, type, parent_id, ordering) VALUES (?, ?, 0, ?, ?, ?);", -1, &insertItemStmt, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, "INSERT INTO apps (item_id, title, bundleid, storeid) VALUES (?, ?, ?, '');", -1, &insertAppStmt, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, "INSERT INTO groups (item_id, category_id, title) VALUES (?, 0, ?);", -1, &insertGroupStmt, nil) == SQLITE_OK else {
                throw ImportError.databaseError("Failed to prepare SQLite statements.")
            }
            defer {
                sqlite3_finalize(insertItemStmt)
                sqlite3_finalize(insertAppStmt)
                sqlite3_finalize(insertGroupStmt)
            }

            var nextRowId: Int32 = 2
            func insertItem(type: Int32, parentId: Int32, ordering: Int32) throws -> Int32 {
                let rowId = nextRowId
                nextRowId += 1
                sqlite3_reset(insertItemStmt)
                sqlite3_clear_bindings(insertItemStmt)
                sqlite3_bind_int(insertItemStmt, 1, rowId)
                let uuidStr = UUID().uuidString
                uuidStr.withCString { sqlite3_bind_text(insertItemStmt, 2, $0, -1, transient) }
                sqlite3_bind_int(insertItemStmt, 3, type)
                sqlite3_bind_int(insertItemStmt, 4, parentId)
                sqlite3_bind_int(insertItemStmt, 5, ordering)
                guard sqlite3_step(insertItemStmt) == SQLITE_DONE else {
                    throw ImportError.databaseError("Failed to insert layout item.")
                }
                return rowId
            }

            func insertApp(itemId: Int32, app: AppInfo) throws {
                let bundleId = Bundle(url: app.url)?.bundleIdentifier ?? ""
                sqlite3_reset(insertAppStmt)
                sqlite3_clear_bindings(insertAppStmt)
                sqlite3_bind_int(insertAppStmt, 1, itemId)
                app.name.withCString { sqlite3_bind_text(insertAppStmt, 2, $0, -1, transient) }
                bundleId.withCString { sqlite3_bind_text(insertAppStmt, 3, $0, -1, transient) }
                guard sqlite3_step(insertAppStmt) == SQLITE_DONE else {
                    throw ImportError.databaseError("Failed to insert app row.")
                }
            }

            func insertGroup(itemId: Int32, title: String) throws {
                sqlite3_reset(insertGroupStmt)
                sqlite3_clear_bindings(insertGroupStmt)
                sqlite3_bind_int(insertGroupStmt, 1, itemId)
                title.withCString { sqlite3_bind_text(insertGroupStmt, 2, $0, -1, transient) }
                guard sqlite3_step(insertGroupStmt) == SQLITE_DONE else {
                    throw ImportError.databaseError("Failed to insert folder row.")
                }
            }

            let perPage = max(1, itemsPerPage)
            let pageCount = max(1, (items.count + perPage - 1) / perPage)

            try execSQL("BEGIN TRANSACTION;")
            for pageIndex in 0..<pageCount {
                let pageRowId = try insertItem(type: 3, parentId: 1, ordering: Int32(pageIndex))
                let start = pageIndex * perPage
                let end = min(start + perPage, items.count)
                guard start < end else { continue }

                for slotIndex in start..<end {
                    let ordering = Int32(slotIndex - start)
                    switch items[slotIndex] {
                    case .app(let appInfo):
                        let appRowId = try insertItem(type: 4, parentId: pageRowId, ordering: ordering)
                        try insertApp(itemId: appRowId, app: appInfo)
                    case .folder(let folderInfo):
                        let folderRowId = try insertItem(type: 2, parentId: pageRowId, ordering: ordering)
                        try insertGroup(itemId: folderRowId, title: folderInfo.name)
                        let folderPageRowId = try insertItem(type: 3, parentId: folderRowId, ordering: 0)
                        for (childIndex, childApp) in folderInfo.apps.enumerated() {
                            let childRowId = try insertItem(type: 4, parentId: folderPageRowId, ordering: Int32(childIndex))
                            try insertApp(itemId: childRowId, app: childApp)
                        }
                    case .empty, .missingApp:
                        continue
                    }
                }
            }
            try execSQL("COMMIT;")
        } catch {
            sqlite3_close(db)
            throw error
        }
        sqlite3_close(db)
    }

    /// Export current BadLauncher layout into a folder containing macOS Launchpad `db`, `db-shm`, and `db-wal` files
    static func exportLaunchpadDBFolder(items: [LaunchpadItem], itemsPerPage: Int, to parentFolder: URL) throws -> URL {
        let fm = FileManager.default
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let destDir = parentFolder.appendingPathComponent("Launchpad_DB_\(formatter.string(from: Date()))", isDirectory: true)
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)

        let dbURL = destDir.appendingPathComponent("db")
        try writeLaunchpadDatabase(items: items, itemsPerPage: itemsPerPage, to: dbURL, enableWAL: true)

        // Ensure companion db-shm and db-wal files exist alongside db for direct drop-in transfer to older Macs
        for companion in ["db-shm", "db-wal"] {
            let companionURL = destDir.appendingPathComponent(companion)
            if !fm.fileExists(atPath: companionURL.path) {
                fm.createFile(atPath: companionURL.path, contents: Data())
            }
        }
        return destDir
    }

    /// Export current BadLauncher layout into a Launchpad Manager (.lmy) archive containing SQLite `db`
    static func exportToLMY(items: [LaunchpadItem], itemsPerPage: Int, to destURL: URL) throws {
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("LNExportLMY_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        let dbURL = tmpDir.appendingPathComponent("db")
        try writeLaunchpadDatabase(items: items, itemsPerPage: itemsPerPage, to: dbURL, enableWAL: false)

        if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
        }

        let zipTask = Process()
        zipTask.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zipTask.arguments = ["-j", "-q", destURL.path, dbURL.path]
        let pipe = Pipe()
        zipTask.standardOutput = pipe
        zipTask.standardError = pipe
        try zipTask.run()
        zipTask.waitUntilExit()
        guard zipTask.terminationStatus == 0 else {
            throw ImportError.systemError("Failed to package .lmy archive.")
        }
    }

    // MARK: - 私有方法

    /// 获取原生 Launchpad 数据库路径
    private func getNativeLaunchpadDatabasePath() throws -> String {
        try Self.nativeLaunchpadDatabasePath()
    }

    private func parseLaunchpadDatabase(at dbPath: String) throws -> LaunchpadData {
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw ImportError.databaseError("Failed to open native Launchpad database")
        }
        defer { sqlite3_close(db) }

        // 打印数据库里有哪些表，便于兼容不同 macOS 版本
        logAllTables(in: db)

        // 快速自检：检查我们依赖的三张表是否存在
        let hasLegacySchema =
            tableExists(in: db, name: "apps") &&
            tableExists(in: db, name: "groups") &&
            tableExists(in: db, name: "items")
        guard hasLegacySchema else {
            // Currently only legacy schema supported; provide table list to adapt Z*-based schema
            throw ImportError.databaseError("Non-legacy schema detected. Please provide table list for adaptation.")
        }

        // 解析应用
        let apps = try parseApps(from: db)
        print("📱 Found \(apps.count) apps")

        // 解析文件夹
        let groups = try parseGroups(from: db)
        print("📁 Found \(groups.count) folders")

        // 解析层级结构
        let items = try parseItems(from: db)
        print("🗂 Found \(items.count) layout items")

        return LaunchpadData(apps: apps, groups: groups, items: items)
    }

    // MARK: - 数据库结构探测
    private func logAllTables(in db: OpaquePointer?) {
        let query = "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name;"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK {
            var names: [String] = []
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let cName = sqlite3_column_text(stmt, 0) {
                    names.append(String(cString: cName))
                }
            }
            print("🧩 Tables in native DB: \(names.joined(separator: ", "))")
        }
    }

    private func tableExists(in db: OpaquePointer?, name: String) -> Bool {
        let query = "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        name.withCString { cstr in
            let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            _ = sqlite3_bind_text(stmt, 1, cstr, -1, SQLITE_TRANSIENT)
        }
        if sqlite3_step(stmt) == SQLITE_ROW {
            let count = sqlite3_column_int(stmt, 0)
            return count > 0
        }
        return false
    }

    private func parseApps(from db: OpaquePointer?) throws -> [String: LaunchpadDBApp] {
        var apps: [String: LaunchpadDBApp] = [:]
        let query = "SELECT item_id, title, bundleid, storeid FROM apps"
        var stmt: OpaquePointer?

        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else {
            throw ImportError.databaseError("Failed to query apps table")
        }
        defer { sqlite3_finalize(stmt) }

        while sqlite3_step(stmt) == SQLITE_ROW {
            let itemId = String(sqlite3_column_int(stmt, 0))

            // 安全获取字符串，处理 NULL 值
            let title = sqlite3_column_text(stmt, 1) != nil
                ? String(cString: sqlite3_column_text(stmt, 1))
                : "Unknown App"

            let bundleId = sqlite3_column_text(stmt, 2) != nil
                ? String(cString: sqlite3_column_text(stmt, 2))
                : ""

            if bundleId == "com.apple.Maps" || bundleId == "com.apple.Music" {
                print("[Importer][Debug] bundleId=\(bundleId) title=\(title)")
            }

            apps[itemId] = LaunchpadDBApp(
                itemId: itemId,
                title: title,
                bundleId: bundleId
            )
        }

        return apps
    }

    private func parseGroups(from db: OpaquePointer?) throws -> [String: LaunchpadGroup] {
        var groups: [String: LaunchpadGroup] = [:]
        let query = "SELECT item_id, title FROM groups"
        var stmt: OpaquePointer?

        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else {
            throw ImportError.databaseError("Failed to query groups table")
        }
        defer { sqlite3_finalize(stmt) }

        while sqlite3_step(stmt) == SQLITE_ROW {
            let itemId = String(sqlite3_column_int(stmt, 0))
            let title = sqlite3_column_text(stmt, 1) != nil
                ? String(cString: sqlite3_column_text(stmt, 1))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                : "Untitled"

            groups[itemId] = LaunchpadGroup(
                itemId: itemId,
                title: title.isEmpty ? "Untitled" : title
            )
        }

        return groups
    }

    private func parseItems(from db: OpaquePointer?) throws -> [LaunchpadDBItem] {
        var items: [LaunchpadDBItem] = []
        let query = """
            SELECT rowid, uuid, flags, type, parent_id, ordering
            FROM items
            ORDER BY parent_id, ordering
        """
        var stmt: OpaquePointer?

        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK else {
            throw ImportError.databaseError("Failed to query items table")
        }
        defer { sqlite3_finalize(stmt) }

        while sqlite3_step(stmt) == SQLITE_ROW {
            let rowId = String(sqlite3_column_int(stmt, 0))
            let type = sqlite3_column_int(stmt, 3)
            let parentId = sqlite3_column_int(stmt, 4)
            let ordering = sqlite3_column_int(stmt, 5)

            items.append(LaunchpadDBItem(
                rowId: rowId,
                type: Int(type),
                parentId: Int(parentId),
                ordering: Int(ordering)
            ))
        }

        return items
    }

    private func convertAndSave(launchpadData: LaunchpadData) throws -> ImportResult {
        print("🔄 Start converting data...")

        // 为便于定位，先构建父子索引
        var childrenByParent: [Int: [LaunchpadDBItem]] = [:]
        for item in launchpadData.items { childrenByParent[item.parentId, default: []].append(item) }
        for key in childrenByParent.keys { childrenByParent[key]?.sort { $0.ordering < $1.ordering } }

        // 1) 顶层容器（即顶层页组）：parent_id = 1, type = 3
        let topContainers = launchpadData.items
            .filter { $0.type == 3 && $0.parentId == 1 }
            .sorted { $0.ordering < $1.ordering }

        #if DEBUG
        print("🧭 顶层容器顺序: \(topContainers.map{ $0.rowId }.joined(separator: ", "))")
        #endif

        // 清空现有数据
        try clearExistingData()
        print("🗑 Clearing existing layout data")

        var convertedApps = 0
        var convertedFolders = 0
        var failedApps: [String] = []

        // 2) 逐个顶层容器构建页面
        for (pageIndex, container) in topContainers.enumerated() {
            let containerId = Int(container.rowId) ?? 0
            let direct = (childrenByParent[containerId] ?? [])
            let directApps = direct.filter { $0.type == 4 }
            let folderPages = direct.filter { $0.type == 2 }

            // 本页最大位置 = 两类条目的 ordering 最大值
            let maxPos = max(directApps.map{ $0.ordering }.max() ?? -1,
                             folderPages.map{ $0.ordering }.max() ?? -1)

            print("📄 Page #\(pageIndex + 1): apps=\(directApps.count), folderPages=\(folderPages.count), maxPos=\(maxPos)")

            var occupied = Set<Int>()

            // 2.1) 放置直接应用
            for appItem in directApps {
                if let app = launchpadData.apps[appItem.rowId],
                   let appInfo = findLocalApp(bundleId: app.bundleId, title: app.title) {
                    try saveAppToPosition(appInfo: appInfo, pageIndex: pageIndex, position: appItem.ordering)
                    occupied.insert(appItem.ordering)
                    convertedApps += 1
                } else {
                    try saveEmptySlot(pageIndex: pageIndex, position: appItem.ordering)
                    occupied.insert(appItem.ordering)
                    failedApps.append(launchpadData.apps[appItem.rowId]?.title ?? appItem.rowId)
                }
            }

            // 2.2) 放置文件夹（由子页 type=2 表示）
            for page in folderPages {
                let folderNameRaw = (launchpadData.groups[page.rowId]?.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let pageId = Int(page.rowId) ?? 0
                let slotContainers = (childrenByParent[pageId] ?? []).filter { $0.type == 3 }
                var folderAppInfos: [AppInfo] = []
                for sc in slotContainers {
                    let scId = Int(sc.rowId) ?? 0
                    for child in (childrenByParent[scId] ?? []) where child.type == 4 {
                        if let app = launchpadData.apps[child.rowId],
                           let info = findLocalApp(bundleId: app.bundleId, title: app.title) {
                            folderAppInfos.append(info)
                        }
                    }
                }

                let finalName: String
                if isPlaceholderFolderTitle(folderNameRaw) {
                    // 用 DB 内的应用标题生成
                    var names: [String] = []
                    for sc in slotContainers {
                        let scId = Int(sc.rowId) ?? 0
                        for child in (childrenByParent[scId] ?? []) where child.type == 4 {
                            if let app = launchpadData.apps[child.rowId] {
                                let t = app.title.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !t.isEmpty { names.append(t) }
                            }
                        }
                    }
                    let top = Array(names.prefix(3))
                    if top.isEmpty { finalName = "Untitled" }
                    else if top.count == 1 { finalName = top[0] }
                    else if top.count == 2 { finalName = top[0] + " + " + top[1] }
                    else { finalName = top[0] + " + " + top[1] + " + …" }
                } else {
                    finalName = folderNameRaw
                }

                try saveFolderToPosition(name: finalName, apps: folderAppInfos, pageIndex: pageIndex, position: page.ordering)
                occupied.insert(page.ordering)
                convertedFolders += 1
            }

            // 2.3) 补齐空位
            if maxPos >= 0 {
                for pos in 0...maxPos where !occupied.contains(pos) {
                    try saveEmptySlot(pageIndex: pageIndex, position: pos)
                }
            }
        }

        try modelContext.save()
        print("💾 Save completed")

        let result = ImportResult(convertedApps: convertedApps, convertedFolders: convertedFolders, failedApps: failedApps)
        print("✅ Import finished: \(convertedApps) apps, \(convertedFolders) folders")
        if !failedApps.isEmpty { print("⚠️ \(failedApps.count) apps not found: \(failedApps.prefix(5).joined(separator: ", "))") }
        return result
    }

    private func buildHierarchy(from data: LaunchpadData) -> LaunchpadHierarchy {
        // 说明（旧版 schema 结构）：
        // 层级关系为 Root(type=1) → TopContainers(type=3) → Pages(type=2) → Slots(type=3) → Apps(type=4)
        // 页面顺序应当按：TopContainers 的 ordering，再按各 TopContainer 下 Pages 的 ordering 依次展开。
        // 槽位顺序：按 Page 的直接子项 Slots(type=3) 的 ordering。

        // 构建 parent -> children 的索引，便于快速查找
        var childrenByParent: [Int: [LaunchpadDBItem]] = [:]
        for item in data.items {
            childrenByParent[item.parentId, default: []].append(item)
        }
        for key in childrenByParent.keys {
            childrenByParent[key]?.sort { $0.ordering < $1.ordering }
        }

        // 寻找 Root 节点（可能存在多个 type=1，仅取作父级的那些）
        let roots = data.items.filter { $0.type == 1 }
        let rootIds: [Int]
        if roots.isEmpty {
            rootIds = [1] // 兜底：典型旧库中 root 为 1
        } else {
            // 按 ordering 排序（若无意义，则自然顺序）
            rootIds = roots.sorted { $0.ordering < $1.ordering }.map { intValue($0.rowId) }
        }

        // Top-level 容器（直接隶属于 Root 的 type=3）
        var topContainers: [(rootIndex: Int, container: LaunchpadDBItem)] = []
        for (idx, rootId) in rootIds.enumerated() {
            let containers = (childrenByParent[rootId] ?? []).filter { $0.type == 3 }
            for c in containers { topContainers.append((rootIndex: idx, container: c)) }
        }
        // 仅保留“真正承载页面”的容器（其直接子项包含 type=2）
        topContainers = topContainers.filter { entry in
            let pid = intValue(entry.container.rowId)
            return (childrenByParent[pid] ?? []).contains(where: { $0.type == 2 })
        }
        // 以 (rootIndex, container.ordering) 排序，保持各 Root 内部顺序
        topContainers.sort { lhs, rhs in
            if lhs.rootIndex == rhs.rootIndex { return lhs.container.ordering < rhs.container.ordering }
            return lhs.rootIndex < rhs.rootIndex
        }
        #if DEBUG
        let tcIds = topContainers.map { $0.container.rowId }
        print("🧭 顶层容器顺序: \(tcIds.joined(separator: ", "))")
        #endif

        // 计算页面顺序：每个 topContainer 下的 pages(type=2) 依次追加
        var orderedPages: [LaunchpadDBItem] = []
        for entry in topContainers {
            let parentId = intValue(entry.container.rowId)
            let pagesUnder = (childrenByParent[parentId] ?? []).filter { $0.type == 2 }
            orderedPages.append(contentsOf: pagesUnder)
        }
        #if DEBUG
        let pageIds = orderedPages.map { $0.rowId }
        print("🧭 页面顺序: \(pageIds.joined(separator: ", "))")
        #endif

        // 槽位（每页的直接子项 type=3）
        var pages: [LaunchpadPage] = []
        for page in orderedPages {
            let pid = intValue(page.rowId)
            let slots = (childrenByParent[pid] ?? []).filter { $0.type == 3 }
            pages.append(LaunchpadPage(items: slots))
        }

        // 文件夹映射：任意 containerId(type=3) → 其子应用(type=4)
        var slotIdToApps: [String: [LaunchpadDBItem]] = [:]
        for item in data.items where item.type == 4 {
            slotIdToApps[String(item.parentId), default: []].append(item)
        }
        for key in slotIdToApps.keys {
            slotIdToApps[key]?.sort { $0.ordering < $1.ordering }
        }

        return LaunchpadHierarchy(pages: pages, folderItems: slotIdToApps)
    }

    private func intValue(_ s: String) -> Int {
        return Int(s) ?? 0
    }

    private func findLocalApp(bundleId: String, title: String) -> AppInfo? {
        // 优先使用 NSWorkspace 查找
        if let appPath = NSWorkspace.shared.absolutePathForApplication(withBundleIdentifier: bundleId) {
            return AppInfo.from(url: URL(fileURLWithPath: appPath),
                                preferredName: title,
                                loadIcon: PerformanceMode.current == .full)
        }

        // 备用方案：在常见路径中搜索
        let searchPaths = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            "/Applications/Utilities"
        ]

        for searchPath in searchPaths {
            if let app = searchAppInDirectory(searchPath, bundleId: bundleId, title: title) {
                return app
            }
        }

        return nil
    }

    private func searchAppInDirectory(_ path: String, bundleId: String, title: String) -> AppInfo? {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(at: URL(fileURLWithPath: path),
                                                      includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]) else {
            return nil
        }

        for case let url as URL in enumerator {
            if url.pathExtension == "app" {
                if let bundle = Bundle(url: url) {
                    // 精确匹配 bundle ID
                    if bundle.bundleIdentifier == bundleId {
                        return AppInfo.from(url: url,
                                            preferredName: title,
                                            loadIcon: PerformanceMode.current == .full)
                    }
                    // 备用：名称匹配
                    if let appName = bundle.infoDictionary?["CFBundleName"] as? String,
                       appName == title {
                        return AppInfo.from(url: url,
                                            preferredName: title,
                                            loadIcon: PerformanceMode.current == .full)
                    }
                }
            }
        }

        return nil
    }

    private func findFolderApps(groupId: String, hierarchy: LaunchpadHierarchy, launchpadData: LaunchpadData) -> [AppInfo] {
        let folderItems = hierarchy.folderItems[groupId] ?? []
        var apps: [AppInfo] = []

        for item in folderItems {
            if item.type == 4, // 应用
               let app = launchpadData.apps[item.rowId],
               let appInfo = findLocalApp(bundleId: app.bundleId, title: app.title) {
                apps.append(appInfo)
            }
        }

        return apps
    }

    private func findSingleApp(inContainerId containerId: String, launchpadData: LaunchpadData, hierarchy: LaunchpadHierarchy) -> AppInfo? {
        // 旧版 schema：单个应用的顶层项通常是一个 type=3 的容器，
        // 其下挂着一个 type=4 的应用项。这里取第一个 app 子项。
        if let items = hierarchy.folderItems[containerId] {
            if let appItem = items.first, let app = launchpadData.apps[appItem.rowId] {
                return findLocalApp(bundleId: app.bundleId, title: app.title)
            }
        }
        return nil
    }

    private func computeFolderName(from apps: [AppInfo]) -> String {
        let names = apps.prefix(3).map { $0.name }
        switch names.count {
        case 0: return "Untitled"
        case 1: return names[0]
        case 2: return names[0] + " + " + names[1]
        default: return names[0] + " + " + names[1] + " + …"
        }
    }

    private func isPlaceholderFolderTitle(_ s: String) -> Bool {
        if s.isEmpty { return true }
        let lower = s.lowercased()
        let placeholders: Set<String> = [
            "untitled",
            "untitled folder",
            "folder",
            "new folder",
            "未命名",
            "未命名文件夹"
        ]
        return placeholders.contains(lower)
    }

    private func computeFolderNameFromDB(groupId: String, launchpadData: LaunchpadData, hierarchy: LaunchpadHierarchy) -> String {
        let items = hierarchy.folderItems[groupId] ?? []
        let titles: [String] = items.compactMap { (child: LaunchpadDBItem) -> String? in
            guard child.type == 4, let app = launchpadData.apps[child.rowId] else { return nil }
            let t = app.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        let top = Array(titles.prefix(3))
        if top.isEmpty { return "" }
        if top.count == 1 { return top[0] }
        if top.count == 2 { return top[0] + " + " + top[1] }
        return top[0] + " + " + top[1] + " + …"
    }

    private func clearExistingData() throws {
        let descriptor = FetchDescriptor<PageEntryData>()
        let existingEntries = try modelContext.fetch(descriptor)
        for entry in existingEntries {
            modelContext.delete(entry)
        }
    }

    private func saveAppToPosition(appInfo: AppInfo, pageIndex: Int, position: Int) throws {
        let slotId = "page-\(pageIndex)-pos-\(position)"
        let entry = PageEntryData(
            slotId: slotId,
            pageIndex: pageIndex,
            position: position,
            kind: "app",
            appPath: appInfo.url.path
        )
        modelContext.insert(entry)
    }

    private func saveFolderToPosition(name: String, apps: [AppInfo], pageIndex: Int, position: Int) throws {
        let slotId = "page-\(pageIndex)-pos-\(position)"
        let folderId = UUID().uuidString
        let appPaths = apps.map { $0.url.path }

        let entry = PageEntryData(
            slotId: slotId,
            pageIndex: pageIndex,
            position: position,
            kind: "folder",
            folderId: folderId,
            folderName: name,
            appPaths: appPaths
        )
        modelContext.insert(entry)
    }

    private func saveEmptySlot(pageIndex: Int, position: Int) throws {
        let slotId = "page-\(pageIndex)-pos-\(position)"
        let entry = PageEntryData(
            slotId: slotId,
            pageIndex: pageIndex,
            position: position,
            kind: "empty"
        )
        modelContext.insert(entry)
    }
}

// MARK: - 数据模型 (复用之前的)

struct LaunchpadData {
    let apps: [String: LaunchpadDBApp]
    let groups: [String: LaunchpadGroup]
    let items: [LaunchpadDBItem]
}

struct LaunchpadDBApp {
    let itemId: String
    let title: String
    let bundleId: String
}

struct LaunchpadGroup {
    let itemId: String
    let title: String
}

struct LaunchpadDBItem {
    let rowId: String
    let type: Int  // 1=root, 2=page, 3=folder, 4=app
    let parentId: Int
    let ordering: Int
}

struct LaunchpadHierarchy {
    let pages: [LaunchpadPage]
    let folderItems: [String: [LaunchpadDBItem]]
}

struct LaunchpadPage {
    let items: [LaunchpadDBItem]
}

struct ImportResult {
    let convertedApps: Int
    let convertedFolders: Int
    let failedApps: [String]

    var summary: String {
        var lines = [
            "Import Completed",
            "Apps: \(convertedApps)",
            "Folders: \(convertedFolders)"
        ]

        if !failedApps.isEmpty {
            lines.append("Not found: \(failedApps.count)")
        }
        
        return lines.joined(separator: "\n")
    }
}

enum ImportError: LocalizedError {
    case databaseNotFound(String)
    case databaseError(String)
    case systemError(String)
    case conversionError(String)

    var errorDescription: String? {
        switch self {
        case .databaseNotFound(let msg):
            return "Database not found: \(msg)"
        case .databaseError(let msg):
            return "Database error: \(msg)"
        case .systemError(let msg):
            return "System error: \(msg)"
        case .conversionError(let msg):
            return "Conversion error: \(msg)"
        }
    }
}

// MARK: - 扩展

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}
