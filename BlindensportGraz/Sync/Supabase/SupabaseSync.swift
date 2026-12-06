import Foundation
import Supabase
import SwiftData
import os

/// Keeps the local SwiftData cache in sync with the club data in Supabase
/// (v0.3.0; replaces the former CloudKit public-database sync).
///
/// - Writes go through the durable `PendingPush` outbox: record locally,
///   upsert/delete via PostgREST with a short retry, clear the outbox row on
///   success. `drainOutbox` replays anything left over (offline, app killed).
/// - Pulls are incremental: per table, only rows whose `updated_at` is at or
///   after the stored cursor, plus `public.deletions` since its cursor. A
///   full pull (no cursor) also removes local rows the server no longer
///   returns — which is how a change of account, role or approval (the
///   "access signature") shrinks or grows what this device holds.
/// - Anonymous and pending accounts only get `public_schedule`; everything
///   else is removed from the cache (the server wouldn't return it anyway).
///
/// The server enforces all access rules (RLS); this class never decides who
/// may see or change what. A push the server refuses (401/403/42501) is
/// dropped from the outbox instead of being retried forever.
@MainActor
final class SupabaseSync {
    static let shared = SupabaseSync()

    let logger = Logger(subsystem: "it.a11y.BlindensportGraz", category: "SupabaseSync")
    var client: SupabaseClient { SupabaseClientSingleton.shared.client }

    /// The main store, set once at launch (`BlindensportGrazApp.init`).
    /// Without it (unit tests) the outbox is skipped and pushes are
    /// best-effort only.
    var modelContainer: ModelContainer?

    /// The outbox's own store (`OutboxStore`), set at launch, so a reset of
    /// the main store keeps unsent changes. Without it the outbox uses the
    /// main store (unit tests that only set `modelContainer`).
    var outboxContainer: ModelContainer?

    private var _outboxContext: ModelContext?
    private var outboxContext: ModelContext? {
        if let _outboxContext { return _outboxContext }
        guard let container = outboxContainer ?? modelContainer else { return nil }
        let context = ModelContext(container)
        _outboxContext = context
        return context
    }

    /// Reads club data (the files of queued uploads) from the main store.
    private var _dataContext: ModelContext?
    private var dataContext: ModelContext? {
        if let _dataContext { return _dataContext }
        guard let modelContainer else { return nil }
        let context = ModelContext(modelContainer)
        _dataContext = context
        return context
    }

    let defaults = UserDefaults.standard
    private var handoverFailed = false
    /// Serializes the sends for each record (see `send`).
    private let pushQueue = RecordPushQueue()
    /// Gets a fresh access token after the server called the current one
    /// expired or invalid (replaceable in tests).
    var refreshSession: @MainActor () async -> Void = {
        _ = try? await SupabaseClientSingleton.shared.client.auth.refreshSession()
    }
    init() {}

    // MARK: - Retry

    /// Up to 4 attempts (0.5 s / 1 s / 2 s backoff). Returns `.denied` without
    /// retrying when the server refuses the write for good.
    /// `isCurrent` is checked before every attempt: once it returns false (a
    /// newer edit of the same record was queued), this older write stops
    /// with `.superseded` — the newer send carries the latest data.
    enum Outcome { case done, failed, denied, superseded }

    func performWithRetry(_ description: String, isCurrent: () -> Bool = { true },
                          operation: () async throws -> Void) async -> Outcome {
        let backoffs: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2)]
        var lastError: Error?
        for attempt in 0...backoffs.count {
            guard isCurrent() else { return .superseded }
            do {
                try await operation()
                SyncState.shared.markSynced()
                return .done
            } catch {
                lastError = error
                if Self.isDenied(error) {
                    logger.error("\(description, privacy: .public) refused by the server: \(String(describing: error), privacy: .public)")
                    SyncState.shared.markFailed("\(description): \(error)")
                    return .denied
                }
                guard attempt < backoffs.count else { break }
                if Self.isExpiredSession(error) {
                    await refreshSession()
                } else {
                    try? await Task.sleep(for: backoffs[attempt])
                }
            }
        }
        logger.error("\(description, privacy: .public) failed after \(backoffs.count + 1) attempts: \(String(describing: lastError), privacy: .public)")
        SyncState.shared.markFailed("\(description): \(lastError.map { String(describing: $0) } ?? "-")")
        return .failed
    }

    /// Permission/validation refusals — retrying can't help. An expired
    /// or invalid access token is not one: a refreshed session sends the
    /// same write fine, so it stays queued.
    nonisolated static func isDenied(_ error: Error) -> Bool {
        if error is FileUploadError { return true }
        if isExpiredSession(error) { return false }
        if let error = error as? PostgrestError {
            // 42501 RLS / privilege, 23xxx constraint violations, other PGRST3xx JWT problems.
            // Not 23503 (missing parent row): the parent is usually still on
            // its way (a new member's contacts before the member), so the
            // write is retried and stays queued instead of being dropped.
            let code = error.code ?? ""
            if code == "23503" { return false }
            return code == "42501" || code.hasPrefix("23") || code.hasPrefix("PGRST3")
        }
        if let error = error as? StorageError {
            return ["400", "401", "403", "413"].contains(error.statusCode ?? "")
        }
        return false
    }

    /// The server rejected the access token itself (expired, or signed with
    /// a key it no longer accepts): PostgREST says PGRST301, Storage puts
    /// "jwt" in its message (with status 400 or 401).
    nonisolated static func isExpiredSession(_ error: Error) -> Bool {
        if let error = error as? PostgrestError {
            return error.code == "PGRST301"
        }
        if let error = error as? StorageError {
            return error.message.localizedCaseInsensitiveContains("jwt")
                || (error.error ?? "").localizedCaseInsensitiveContains("jwt")
        }
        return false
    }

    // MARK: - Push

    /// Upsert one row (outbox-backed).
    /// `after`: the parent table whose row with the same id must arrive
    /// first (`member_contacts` → `members`); the write then waits for it,
    /// or the server refuses it for the missing parent.
    func save<Row: Encodable>(_ row: Row, table: String, id: UUID, after parentTable: String? = nil) {
        let payload = Self.payload(row)
        let version = enqueue(operation: PendingPush.saveOperation, table: table, id: id, payload: payload)
        send("push to \(table) \(id)", table: table, id: id, version: version,
             queueKey: parentTable.map { Self.outboxKey(table: $0, id: id) }) {
            try await self.upsert(payload: payload, table: table)
        }
    }

    /// Delete one row (outbox-backed).
    func delete(table: String, id: UUID) {
        let version = enqueue(operation: PendingPush.deleteOperation, table: table, id: id, payload: Data())
        send("delete from \(table) \(id)", table: table, id: id, version: version) {
            try await self.client.from(table).delete().eq("id", value: id.uuidString).execute()
        }
    }

    /// Sends one queued write. Writes for the same record go out one at a
    /// time (`pushQueue`), a write a newer edit has replaced is skipped, and
    /// only this write's own outbox version is cleared afterwards — so two
    /// quick edits can neither arrive in the wrong order nor lose the newer
    /// one. A failed write stays queued for `drainOutbox`.
    private func send(_ description: String, table: String, id: UUID, version: Date?, queueKey: String? = nil,
                      operation: @escaping @MainActor () async throws -> Void) {
        pushQueue.enqueue(key: queueKey ?? Self.outboxKey(table: table, id: id)) {
            let outcome = await self.performWithRetry(description,
                                                      isCurrent: { self.isOutboxEntryCurrent(table: table, id: id, version: version) },
                                                      operation: operation)
            if outcome == .done || outcome == .denied {
                self.clearOutboxEntry(table: table, id: id, version: version)
            }
        }
    }

    static func outboxKey(table: String, id: UUID) -> String { "\(table)/\(id.uuidString)" }

    /// A row as the JSON PostgREST receives (and the outbox stores).
    static func payload<Row: Encodable>(_ row: Row) -> Data {
        do {
            return try PostgrestClient.Configuration.jsonEncoder.encode(row)
        } catch {
            // Can't happen for the *DBRow types; if it does, the empty
            // payload is dropped by drainOutbox instead of sent.
            Logger(subsystem: "it.a11y.BlindensportGraz", category: "SupabaseSync")
                .fault("Encoding \(String(describing: Row.self), privacy: .public) failed: \(String(describing: error), privacy: .public)")
            assertionFailure("Encoding \(Row.self) failed: \(error)")
            return Data()
        }
    }

    // MARK: - Files (Storage + metadata row)

    /// Tables whose rows describe a file in Storage, with the bucket it lives in.
    static let fileBuckets: [String: String] = [
        "event_images": "event-images",
        "expense_receipts": "receipts",
        "tournament_invitations": "tournament-invitations"
    ]

    /// Where an upload's file goes.
    nonisolated struct FileTarget: Equatable {
        let bucket: String
        let path: String
        let contentType: String
    }

    /// An upload that can never succeed: unknown table or a row without a
    /// storage path. Treated like a server refusal (`isDenied`), so it is
    /// dropped instead of retried forever.
    nonisolated enum FileUploadError: Error {
        case unknownTable(String)
        case malformedRow
    }

    /// Reads the bucket, storage path and content type from the row an
    /// upload was queued with.
    static func fileTarget(table: String, payload: Data) throws -> FileTarget {
        guard let bucket = fileBuckets[table] else { throw FileUploadError.unknownTable(table) }
        nonisolated struct FileRow: Decodable {
            let storagePath: String
            let contentType: String?
            enum CodingKeys: String, CodingKey {
                case storagePath = "storage_path"
                case contentType = "content_type"
            }
        }
        guard let row = try? JSONDecoder().decode(FileRow.self, from: payload), !row.storagePath.isEmpty else {
            throw FileUploadError.malformedRow
        }
        return FileTarget(bucket: bucket, path: row.storagePath, contentType: row.contentType ?? "image/jpeg")
    }

    /// Uploads a photo, receipt or document: the file to Storage, then its
    /// row. Outbox-backed like `save`, so a failed upload is retried by
    /// `drainOutbox` and the local copy is kept until the server has it.
    func upload<Row: Encodable>(_ row: Row, table: String, id: UUID, data: Data) {
        let payload = Self.payload(row)
        let version = enqueue(operation: PendingPush.uploadOperation, table: table, id: id, payload: payload)
        send("upload to \(table) \(id)", table: table, id: id, version: version) {
            try await self.uploadFile(table: table, payload: payload, data: data)
        }
    }

    private func uploadFile(table: String, payload: Data, data: Data) async throws {
        let target = try Self.fileTarget(table: table, payload: payload)
        try await client.storage.from(target.bucket)
            .upload(target.path, data: data, options: FileOptions(contentType: target.contentType, upsert: true))
        try await upsert(payload: payload, table: table)
    }

    /// This device's copy of a queued upload's file; nil once the photo,
    /// receipt or document was deleted here (the upload is then dropped).
    func localFileData(table: String, id: UUID) -> Data? {
        guard let dataContext else { return nil }
        switch table {
        case "event_images":
            var descriptor = FetchDescriptor<EventImage>(predicate: #Predicate { $0.id == id })
            descriptor.fetchLimit = 1
            return try? dataContext.fetch(descriptor).first?.imageData
        case "expense_receipts":
            var descriptor = FetchDescriptor<ExpenseReceipt>(predicate: #Predicate { $0.id == id })
            descriptor.fetchLimit = 1
            return try? dataContext.fetch(descriptor).first?.imageData
        case "tournament_invitations":
            var descriptor = FetchDescriptor<TournamentInvitation>(predicate: #Predicate { $0.id == id })
            descriptor.fetchLimit = 1
            return try? dataContext.fetch(descriptor).first?.fileData
        default:
            return nil
        }
    }

    private func upsert(payload: Data, table: String) async throws {
        let row = try PostgrestClient.Configuration.jsonDecoder.decode(AnyJSON.self, from: payload)
        try await client.from(table).upsert(row, onConflict: "id", returning: .minimal).execute()
    }

    // MARK: - Outbox

    /// Returns the queued version's stamp (nil without an outbox, in unit tests).
    private func enqueue(operation: String, table: String, id: UUID, payload: Data) -> Date? {
        guard let outboxContext else { return nil }
        let version = PendingPush.enqueue(in: outboxContext, operation: operation, recordType: table,
                                          recordName: id.uuidString, payload: payload)
        refreshPendingCount()
        return version
    }

    private func isOutboxEntryCurrent(table: String, id: UUID, version: Date?) -> Bool {
        guard let version, let outboxContext else { return true }
        return PendingPush.isCurrent(recordName: id.uuidString, recordType: table,
                                     enqueuedAt: version, in: outboxContext)
    }

    private func clearOutboxEntry(table: String, id: UUID, version: Date?) {
        guard let outboxContext, let version else { return }
        PendingPush.clear(recordName: id.uuidString, recordType: table, enqueuedAt: version, in: outboxContext)
        refreshPendingCount()
    }

    private func refreshPendingCount() {
        guard let outboxContext else { return }
        SyncState.shared.setPendingCount(PendingPush.count(in: outboxContext))
    }

    /// The resend in progress, if any. The network coming back and a sync
    /// starting can both ask for one; the second waits instead of sending
    /// the same writes again.
    private var runningDrain: Task<Void, Never>?

    /// One attempt per queued write, oldest first; called at the start of
    /// `syncAll` and when the network returns. Refused writes are dropped.
    func drainOutbox() async {
        if let runningDrain {
            await runningDrain.value
            return
        }
        let drain = Task { await performDrain() }
        runningDrain = drain
        await drain.value
        runningDrain = nil
    }

    private func performDrain() async {
        guard let outboxContext else { return }
        let rows = PendingPush.all(in: outboxContext)
        guard !rows.isEmpty else { refreshPendingCount(); return }
        var refreshedSession = false

        for row in rows where Self.outboxTables.contains(row.recordType) {
            // A send for this record is still queued or running; it owns the row.
            if let id = UUID(uuidString: row.recordName),
               pushQueue.isBusy(Self.outboxKey(table: row.recordType, id: id)) { continue }
            do {
                if row.operation == PendingPush.deleteOperation {
                    guard let id = UUID(uuidString: row.recordName) else { outboxContext.delete(row); continue }
                    try await client.from(row.recordType).delete().eq("id", value: id.uuidString).execute()
                } else if row.operation == PendingPush.uploadOperation {
                    guard let id = UUID(uuidString: row.recordName),
                          let data = localFileData(table: row.recordType, id: id) else {
                        logger.info("outbox: dropping upload for \(row.recordType, privacy: .public) \(row.recordName, privacy: .public): file no longer on this device")
                        outboxContext.delete(row)
                        continue
                    }
                    try await uploadFile(table: row.recordType, payload: row.payloadData, data: data)
                } else {
                    guard !row.payloadData.isEmpty else { outboxContext.delete(row); continue }
                    try await upsert(payload: row.payloadData, table: row.recordType)
                }
                SyncState.shared.markSynced()
                outboxContext.delete(row)
            } catch where Self.isDenied(error) {
                logger.error("outbox: dropping refused \(row.operation, privacy: .public) for \(row.recordType, privacy: .public) \(row.recordName, privacy: .public): \(String(describing: error), privacy: .public)")
                outboxContext.delete(row)
            } catch {
                row.attemptCount += 1
                row.lastAttemptAt = .now
                row.lastError = String(describing: error)
                // Kept for the next drain; the rows after it get a fresh token.
                if Self.isExpiredSession(error), !refreshedSession {
                    refreshedSession = true
                    await refreshSession()
                }
            }
        }
        try? outboxContext.save()
        refreshPendingCount()
    }

    /// True if this row still has an unconfirmed local write — never prune it.
    func hasPendingPush(_ id: UUID) -> Bool {
        guard let outboxContext else { return false }
        let name = id.uuidString
        let descriptor = FetchDescriptor<PendingPush>(predicate: #Predicate { $0.recordName == name })
        return ((try? outboxContext.fetchCount(descriptor)) ?? 0) > 0
    }

    /// The pulled rows that may overwrite their local copy: not the ones
    /// with a local edit still waiting in the outbox, which is newer than
    /// what the server sent. Once that edit reaches the server its
    /// `updated_at` moves past the cursor, so the next pull brings it back.
    func rowsToApply<Row>(_ rows: [Row], id: (Row) -> UUID) -> [Row] {
        let pending = pendingIDs()
        return rows.filter { !pending.contains(id($0)) }
    }

    /// Every record with an unconfirmed local write, read once — a pull or
    /// prune of thousands of rows would otherwise ask the outbox per row.
    func pendingIDs() -> Set<UUID> {
        guard let outboxContext else { return [] }
        let rows = (try? outboxContext.fetch(FetchDescriptor<PendingPush>())) ?? []
        return Set(rows.compactMap { UUID(uuidString: $0.recordName) })
    }

    // MARK: - Fetch helpers

    /// Rows changed at/after `since` (all rows when nil), oldest first, paged.
    /// Every selected column list must include `id` and `updated_at`.
    func fetchChanged<Row: Decodable & Sendable>(_ table: String, since: Date?,
                                                  columns: String = "*") async throws -> [Row] {
        let start = since.map { Self.iso(Self.queryStart(after: $0)) }
        let pageSize = Self.pageSize
        return try await Self.collectPages(pageSize: pageSize) { after in
            var query = self.client.from(table).select(columns)
            if let start { query = query.gte("updated_at", value: start) }
            if let after { query = query.or(Self.pageFilter(after: after)) }
            return try await query
                .order("updated_at", ascending: true)
                .order("id", ascending: true)
                .limit(pageSize)
                .execute().data
        }
    }

    nonisolated static let pageSize = 1000

    /// The last row of a page: where the next page starts.
    nonisolated struct PageKey: Decodable, Equatable, Sendable {
        let id: UUID
        /// The server's own text, so microseconds survive (a `Date` printed
        /// back would lose them and match the wrong rows).
        let updatedAt: String

        enum CodingKeys: String, CodingKey {
            case id
            case updatedAt = "updated_at"
        }
    }

    /// Rows after `key` in `updated_at, id` order. Pages continue from the
    /// last row read, not by count: a row edited during the pull moves to
    /// the end, which with offsets shifted the rest back and skipped one —
    /// and a full pull then deleted the skipped row on this device.
    nonisolated static func pageFilter(after key: PageKey) -> String {
        let stamp = "\"\(key.updatedAt)\""
        let id = key.id.uuidString.lowercased()
        return "updated_at.gt.\(stamp),and(updated_at.eq.\(stamp),id.gt.\(id))"
    }

    /// Reads pages until one comes back short. A row edited mid-pull can be
    /// read twice (old and new version); only its last copy is kept.
    static func collectPages<Row: Decodable>(
        pageSize: Int, fetchPage: (PageKey?) async throws -> Data
    ) async throws -> [Row] {
        let decoder = PostgrestClient.Configuration.jsonDecoder
        var rows: [Row] = []
        var ids: [UUID] = []
        var after: PageKey?
        while true {
            let data = try await fetchPage(after)
            let page = try decoder.decode([Row].self, from: data)
            let keys = try decoder.decode([PageKey].self, from: data)
            rows += page
            ids += keys.map(\.id)
            guard keys.count == pageSize, let last = keys.last, last != after else { break }
            after = last
        }
        var lastIndex: [UUID: Int] = [:]
        for (index, id) in ids.enumerated() { lastIndex[id] = index }
        return rows.indices.filter { lastIndex[ids[$0]] == $0 }.map { rows[$0] }
    }

    /// How far before the cursor an incremental pull starts. The server
    /// stamps `updated_at`/`deleted_at` with `now()`, the time the transaction
    /// *started*: a save that started earlier but committed after the last
    /// pull carries a time before the cursor and would otherwise be skipped
    /// until the next full sync. Re-reading the overlap is harmless — rows
    /// apply idempotently, unsent local edits are skipped (`rowsToApply`),
    /// cached files aren't downloaded again.
    nonisolated static let cursorOverlap: TimeInterval = 120

    /// Where an incremental pull starts for a stored cursor.
    nonisolated static func queryStart(after cursor: Date) -> Date {
        cursor.addingTimeInterval(-cursorOverlap)
    }

    nonisolated static func iso(_ date: Date) -> String {
        date.formatted(isoStyle)
    }

    /// `2026-11-21T09:00:00.123Z`; a value type, so one shared copy is safe.
    private nonisolated static let isoStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    // MARK: - Cursors

    private func cursorKey(_ table: String) -> String {
        "SupabaseSync.cursor.\(SupabaseConfig.projectURL?.host() ?? "-").\(table)"
    }

    func cursor(_ table: String) -> Date? { defaults.object(forKey: cursorKey(table)) as? Date }

    /// Moves a table's cursor forward. `allowBackwards` lets the deletions
    /// log step back to an entry it skipped (see `applyDeletions`).
    func setCursor(_ table: String, _ date: Date?, allowBackwards: Bool = false) {
        guard let date else { return }
        if !allowBackwards, let current = cursor(table), current >= date { return }
        defaults.set(date, forKey: cursorKey(table))
    }

    func resetCursors() {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("SupabaseSync.cursor.") {
            defaults.removeObject(forKey: key)
        }
    }

    /// Who this device syncs as. A different signature than last time means
    /// the visible data may differ: start over with a full pull.
    enum Access: Equatable {
        case scheduleOnly
        case full(signature: String)
    }

    func currentAccess() -> Access {
        guard let auth = AuthContext.current, let claims = auth.claims else { return .scheduleOnly }
        let isAdmin = claims.role == .admin || claims.role == .root
        guard claims.approved || isAdmin else { return .scheduleOnly }
        return .full(signature: "\(claims.userID.uuidString)|\(claims.role?.rawValue ?? "-")|\(claims.approved)")
    }

    private var signatureKey: String { "SupabaseSync.accessSignature.\(SupabaseConfig.projectURL?.host() ?? "-")" }

    // MARK: - Lookups (shared by pulls, services and the backup importer)

    func findTeam(_ id: UUID?, modelContext: ModelContext) -> Team? {
        guard let id else { return nil }
        var descriptor = FetchDescriptor<Team>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first
    }

    func findTeams(_ ids: [UUID], modelContext: ModelContext) -> [Team] {
        ids.compactMap { findTeam($0, modelContext: modelContext) }
    }

    func findUser(_ id: UUID, modelContext: ModelContext) -> User? {
        var descriptor = FetchDescriptor<User>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first
    }

    func findMember(_ id: UUID, modelContext: ModelContext) -> Member? {
        var descriptor = FetchDescriptor<Member>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first
    }

    /// Any SportEvent subclass (Training, Tournament) resolves too.
    func findEvent(_ id: UUID, modelContext: ModelContext) -> SportEvent? {
        var descriptor = FetchDescriptor<SportEvent>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first
    }

    func findMembership(_ id: UUID, modelContext: ModelContext) -> TeamMembership? {
        var descriptor = FetchDescriptor<TeamMembership>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first
    }

    // MARK: - Sync

    /// Pull order and `save()` stages are load-bearing (inherited from the
    /// CloudKit sync): later stages resolve relationships against rows
    /// earlier stages inserted, and smaller save batches avoid the SwiftData
    /// Release-build crash on large relationship-heavy transactions
    /// (bug-221, bug-371).
    /// The sync in progress, if any. A second request (pull-to-refresh, the
    /// app coming back to the foreground) waits for it instead of running a
    /// second pull alongside.
    private var runningSync: Task<Void, Never>?

    func syncAll(modelContext: ModelContext) async {
        if let runningSync {
            await runningSync.value
            return
        }
        let sync = Task { await performSyncAll(modelContext: modelContext) }
        runningSync = sync
        await sync.value
        runningSync = nil
    }

    private func performSyncAll(modelContext: ModelContext) async {
        SyncState.shared.markSyncing()
        handoverFailed = false
        await handOverFromCloudKitIfNeeded(modelContext: modelContext)
        guard !handoverFailed else {
            SyncState.shared.markFailed("Übergabe der lokalen Daten fehlgeschlagen – wird beim nächsten Sync wiederholt.")
            return
        }
        await drainOutbox()

        let access = currentAccess()
        let signature: String
        switch access {
        case .scheduleOnly: signature = "schedule"
        case .full(let value): signature = value
        }
        if defaults.string(forKey: signatureKey) != signature {
            resetCursors()
            defaults.set(signature, forKey: signatureKey)
        }

        do {
            switch access {
            case .scheduleOnly:
                try await pullSchedule(modelContext: modelContext)
                try modelContext.save()
            case .full:
                try await pullAll(modelContext: modelContext)
            }
            SyncState.shared.markSynced()
        } catch {
            logger.error("sync failed: \(String(describing: error), privacy: .public)")
            try? modelContext.save()
            SyncState.shared.markFailed(String(describing: error))
        }
    }

    private func pullAll(modelContext: ModelContext) async throws {
        // Read-only lists with built-in fallbacks: a failure here (e.g. a
        // server without migration 20261119000001) must not stop the sync.
        do {
            try await pullSports(modelContext: modelContext)
            try await pullEventTypes(modelContext: modelContext)
        } catch {
            logger.error("Sport/event-type lists not synced: \(String(describing: error), privacy: .public)")
        }
        try await pullMembers(modelContext: modelContext)
        try await pullTeams(modelContext: modelContext)
        try modelContext.save()
        try await pullMemberships(modelContext: modelContext)
        try modelContext.save()
        try await pullEvents(modelContext: modelContext)
        try modelContext.save()
        try await pullEventImages(modelContext: modelContext)
        try await pullExpenseReceipts(modelContext: modelContext)
        try await pullTournamentInvitations(modelContext: modelContext)
        try modelContext.save()
        try await pullParticipations(modelContext: modelContext)
        try await pullEventMemberships(modelContext: modelContext)
        try await pullBudgetEntries(modelContext: modelContext)
        try modelContext.save()
        try await pullAttendances(modelContext: modelContext)
        try modelContext.save()
        try await pullTrainingFavorites(modelContext: modelContext)
        try await pullMemberChangeRequests(modelContext: modelContext)
        try await pullWelcomeContent(modelContext: modelContext)
        try modelContext.save()
        try await applyDeletions(modelContext: modelContext)
        try modelContext.save()
    }

    // MARK: - Handover from the CloudKit era

    /// Set once this device's CloudKit-era data has been handed over (a new
    /// key: devices that ran the earlier, lossy version run this once more).
    private static let handoverKey = "SupabaseSync.cloudKitHandoverDone"

    /// Tables the Supabase outbox writes to. Any other `recordType` in the
    /// outbox is a CloudKit-era row (archived CKRecord) that can't be replayed.
    static let outboxTables: Set<String> = [
        "teams", "team_memberships", "members", "member_contacts", "events", "attendances",
        "event_participations", "event_memberships", "budget_entries", "training_favorites",
        "welcome_content", "member_change_requests",
        "event_images", "expense_receipts", "tournament_invitations"
    ]

    var isHandoverDone: Bool { defaults.bool(forKey: Self.handoverKey) }

    /// First full-access sync after the CloudKit era: nothing on this device
    /// may be lost. Uploads every local row the server doesn't have, and
    /// re-sends every row still queued in the CloudKit-era outbox (edits that
    /// never reached CloudKit), before the first pull prunes anything. Rows
    /// queued here, files included, are protected from pruning by their
    /// outbox entries (`hasPendingPush`). The server decides what this account may write;
    /// refused rows are dropped and then pruned like any other.
    ///
    /// Trade-off: a row deleted in CloudKit that a stale device still holds
    /// comes back. Losing data that never left a phone is worse.
    private func handOverFromCloudKitIfNeeded(modelContext: ModelContext) async {
        guard !isHandoverDone, case .full = currentAccess() else { return }
        let queued = cloudKitEraOutboxIDs()

        do {
            func missing(_ table: String) async throws -> (UUID) -> Bool {
                let onServer = try await serverIDs(table)
                return { !onServer.contains($0) || queued.contains($0) }
            }
            func all<Model: PersistentModel>(_ type: Model.Type) -> [Model] {
                (try? modelContext.fetch(FetchDescriptor<Model>())) ?? []
            }
            // Parents before children, so foreign keys resolve on the server
            // (anything that still lands too early stays queued and is retried).
            var upload = try await missing("members")
            for member in all(Member.self) where upload(member.id) { pushMember(member) }
            upload = try await missing("teams")
            for team in all(Team.self) where upload(team.id) { pushTeam(team) }
            upload = try await missing("team_memberships")
            for membership in all(TeamMembership.self) where upload(membership.id) { pushMembership(membership) }
            upload = try await missing("events")
            for event in all(SportEvent.self) where upload(event.id) { pushEvent(event) }
            upload = try await missing("attendances")
            for attendance in all(Attendance.self) where upload(attendance.id) { pushAttendance(attendance) }
            upload = try await missing("event_participations")
            for participation in all(EventParticipation.self) where upload(participation.id) {
                pushParticipation(participation)
            }
            upload = try await missing("event_memberships")
            for membership in all(EventMembership.self) where upload(membership.id) { pushEventMembership(membership) }
            upload = try await missing("budget_entries")
            for entry in all(BudgetEntry.self) where upload(entry.id) { pushBudgetEntry(entry) }
            upload = try await missing("training_favorites")
            for favorite in all(TrainingFavorite.self) where upload(favorite.id) { pushTrainingFavorite(favorite) }
            upload = try await missing("welcome_content")
            for content in all(WelcomeContent.self) where upload(content.id) { pushWelcomeContent(content) }
            // Change requests carry the proposer's account: only re-send the
            // ones this device itself had queued, never other people's.
            for request in all(MemberChangeRequest.self) where queued.contains(request.id) {
                pushMemberChangeRequest(request)
            }
            upload = try await missing("event_images")
            for image in all(EventImage.self) where upload(image.id) {
                pushEventImage(image)
            }
            upload = try await missing("expense_receipts")
            for receipt in all(ExpenseReceipt.self) where upload(receipt.id) {
                pushExpenseReceipt(receipt)
            }
            upload = try await missing("tournament_invitations")
            for invitation in all(TournamentInvitation.self) where upload(invitation.id) {
                pushTournamentInvitation(invitation)
            }
        } catch {
            // Try again on the next sync; the pull below must not prune yet.
            logger.error("handover: could not list server rows: \(String(describing: error), privacy: .public)")
            handoverFailed = true
            return
        }

        if let outboxContext {
            for row in PendingPush.all(in: outboxContext) where !Self.outboxTables.contains(row.recordType) {
                outboxContext.delete(row)
            }
            try? outboxContext.save()
            refreshPendingCount()
        }
        defaults.set(true, forKey: Self.handoverKey)
        logger.info("handover from CloudKit done (\(queued.count) queued CloudKit-era writes re-sent)")
    }

    /// Ids of rows queued in the CloudKit-era outbox (record name = id).
    private func cloudKitEraOutboxIDs() -> Set<UUID> {
        guard let outboxContext else { return [] }
        return Set(PendingPush.all(in: outboxContext)
            .filter { !Self.outboxTables.contains($0.recordType) }
            .compactMap { UUID(uuidString: $0.recordName) })
    }

    /// Every id in `table` this account can see (paged).
    private func serverIDs(_ table: String) async throws -> Set<UUID> {
        var ids = Set<UUID>()
        let pageSize = 1000
        var offset = 0
        while true {
            let page: [IDOnlyRow] = try await client.from(table).select("id").order("id")
                .range(from: offset, to: offset + pageSize - 1).execute().value
            ids.formUnion(page.map(\.id))
            guard page.count == pageSize else { return ids }
            offset += pageSize
        }
    }
}

nonisolated struct IDOnlyRow: Decodable, Sendable {
    let id: UUID
}
