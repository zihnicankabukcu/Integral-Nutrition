import Foundation
import SQLite3

enum JournalFailure: LocalizedError {
    case read, write, invalid
    var errorDescription: String? {
        switch self {
        case .read: return "Günlük açılamadı. Mevcut kayıtlar korunuyor."
        case .write: return "Kayıt tamamlanamadı. Cihazın boş alanını kontrol et."
        case .invalid: return "Besin adı, miktar veya besin değerleri geçersiz."
        }
    }
}

// Only the diary and a local catalogue override are writable. Each log entry
// keeps its own food snapshot so a catalogue edit never rewrites history.
final class JournalDatabase {
    private var connection: OpaquePointer?
    init(at url: URL) throws {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            throw JournalFailure.read
        }
        connection = handle
        sqlite3_busy_timeout(handle, 2000)
        let setup = """
            CREATE TABLE IF NOT EXISTS journal (id TEXT PRIMARY KEY, entry BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS catalog (id INTEGER PRIMARY KEY CHECK (id=1), payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS portion_examples (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS versions (k TEXT PRIMARY KEY, stamp INTEGER NOT NULL, tie TEXT NOT NULL, payload BLOB);
            CREATE INDEX IF NOT EXISTS versions_time ON versions(stamp);
            INSERT OR IGNORE INTO versions SELECT 'j'||id,0,hex(randomblob(16)),entry FROM journal;
            INSERT OR IGNORE INTO versions SELECT 's'||id,0,hex(randomblob(16)),payload FROM portion_examples;
            INSERT OR IGNORE INTO versions SELECT 'catalog',0,hex(randomblob(16)),payload FROM catalog;
            """
        guard sqlite3_exec(handle, setup + Self.changeTracking, nil, nil, nil) == SQLITE_OK else {
            throw JournalFailure.read
        }
    }
    deinit { sqlite3_close(connection) }
    private func write(_ sql: String, key: String, data: Data) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else { throw JournalFailure.write }
        defer { sqlite3_finalize(stmt) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(stmt, 1, key, -1, copy) == SQLITE_OK,
              data.withUnsafeBytes({ bytes in sqlite3_bind_blob(stmt, 2, bytes.baseAddress, Int32(bytes.count), copy) }) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_DONE else { throw JournalFailure.write }
    }
    private func read<T: Decodable>(_ type: T.Type, _ sql: String) throws -> [T] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &stmt, nil) == SQLITE_OK else { throw JournalFailure.read }
        defer { sqlite3_finalize(stmt) }
        var results: [T] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return results
            case SQLITE_ROW:
                guard let ptr = sqlite3_column_blob(stmt, 0) else { throw JournalFailure.read }
                let data = Data(bytes: ptr, count: Int(sqlite3_column_bytes(stmt, 0)))
                results.append(try JSONDecoder().decode(T.self, from: data))
            default: throw JournalFailure.read
            }
        }
    }
    func entries() throws -> [DiaryEntry] { try read(DiaryEntry.self, "SELECT entry FROM journal ORDER BY rowid") }
    func catalog() throws -> [Food]? { try read([Food].self, "SELECT payload FROM catalog WHERE id=1").first }
    func replaceCatalog(_ foods: [Food]) throws {
        guard !foods.isEmpty else { throw JournalFailure.invalid }
        try write("INSERT OR REPLACE INTO catalog (id,payload) VALUES (?1,?2)", key: "1", data: JSONEncoder().encode(foods))
    }
    func upsert(_ entry: DiaryEntry) throws {
        guard entry.valid else { throw JournalFailure.invalid }
        try write("INSERT INTO journal(id,entry) VALUES (?1,?2) ON CONFLICT(id) DO UPDATE SET entry=excluded.entry",
                  key: entry.id.uuidString, data: JSONEncoder().encode(entry))
    }
    func remove(_ id: UUID) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(connection, "DELETE FROM journal WHERE id=?1", -1, &stmt, nil) == SQLITE_OK else { throw JournalFailure.write }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_bind_text(stmt, 1, id.uuidString, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_DONE else { throw JournalFailure.write }
    }
}

extension JournalDatabase {
    func insertBatch(_ entries: [DiaryEntry]) throws {
        guard !entries.isEmpty, sqlite3_exec(connection, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { throw JournalFailure.write }
        do {
            for e in entries {
                guard e.valid else { throw JournalFailure.invalid }
                try write("INSERT INTO journal(id,entry) VALUES (?1,?2)", key: e.id.uuidString, data: JSONEncoder().encode(e))
            }
            guard sqlite3_exec(connection, "COMMIT", nil, nil, nil) == SQLITE_OK else { throw JournalFailure.write }
        } catch {
            sqlite3_exec(connection, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }
    func samples() throws -> [PortionSample] {
        try read(PortionSample.self, "SELECT payload FROM portion_examples ORDER BY rowid DESC")
    }
    func addSample(_ sample: PortionSample) throws {
        guard sample.estimate > 0, sample.actual > 0 else { throw JournalFailure.invalid }
        try write("INSERT INTO portion_examples(id,payload) VALUES (?1,?2)", key: sample.id.uuidString, data: JSONEncoder().encode(sample))
    }
    func removeSample(_ id: UUID) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(connection, "DELETE FROM portion_examples WHERE id=?1", -1, &stmt, nil) == SQLITE_OK else { throw JournalFailure.write }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_bind_text(stmt, 1, id.uuidString, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_DONE else { throw JournalFailure.write }
    }
}

extension JournalDatabase {
    // The change and its sync metadata commit or roll back as a unit.
    private static var changeTracking: String {
        var sql = """
        CREATE TRIGGER IF NOT EXISTS prevent_resurrection BEFORE INSERT ON journal
        WHEN EXISTS(SELECT 1 FROM versions WHERE k='j'||NEW.id AND payload IS NULL)
        BEGIN SELECT RAISE(ABORT,'Deleted entry'); END;
        """
        for (table, prefix, column) in [("journal","j","entry"), ("portion_examples","s","payload"), ("catalog","catalog","payload")] {
            for op in ["INSERT", "UPDATE", "DELETE"] {
                if op == "DELETE" && table == "catalog" { continue }
                let source = op == "DELETE" ? "OLD" : "NEW"
                let key = table == "catalog" ? "'catalog'" : "'\(prefix)' || \(source).id"
                let value = op == "DELETE" ? "NULL" : "NEW.\(column)"
                sql += """
                CREATE TRIGGER IF NOT EXISTS track_\(table)_\(op) AFTER \(op) ON \(table)
                BEGIN
                    INSERT INTO versions(k,stamp,tie,payload) VALUES (
                      \(key),max(CAST((julianday('now')-2440587.5)*1000000 AS INTEGER),
                      coalesce((SELECT max(stamp) FROM versions),0)+1),hex(randomblob(16)),\(value))
                    ON CONFLICT(k) DO UPDATE SET stamp=excluded.stamp,tie=excluded.tie,payload=excluded.payload;
                END;
                """
            }
        }
        return sql
    }

    func replica() throws -> Replica {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(connection, "SELECT k,stamp,tie,payload FROM versions", -1, &stmt, nil) == SQLITE_OK else { throw JournalFailure.read }
        defer { sqlite3_finalize(stmt) }
        var result = Replica()
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return result
            case SQLITE_ROW:
                guard let k = sqlite3_column_text(stmt, 0), let t = sqlite3_column_text(stmt, 2) else { throw JournalFailure.read }
                let payload = sqlite3_column_blob(stmt, 3).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(stmt, 3))) }
                result.values[String(cString: k)] = .init(stamp: sqlite3_column_int64(stmt, 1), tie: String(cString: t), data: payload)
            default: throw JournalFailure.read
            }
        }
    }

    func apply(_ incoming: Replica) throws -> Set<String> {
        let valid = try incoming.validated()
        let current = try replica()
        let changes = valid.values.filter { $0.value.supersedes(current.values[$0.key]) }
        guard !changes.isEmpty else { return [] }
        guard sqlite3_exec(connection,"BEGIN IMMEDIATE",nil,nil,nil) == SQLITE_OK else { throw JournalFailure.write }
        do {
            for (k, row) in changes {
                let key = String(k.dropFirst())
                if let data = row.data {
                    if k == "catalog" {
                        try write("INSERT OR REPLACE INTO catalog(id,payload) VALUES(?1,?2)", key:"1", data:data)
                    } else if k.first == "j" {
                        try write("INSERT OR REPLACE INTO journal(id,entry) VALUES(?1,?2)", key:key, data:data)
                    } else {
                        try write("INSERT OR REPLACE INTO portion_examples(id,payload) VALUES(?1,?2)", key:key, data:data)
                    }
                } else if let id = UUID(uuidString: key) {
                    if k.first == "j" { try remove(id) } else { try removeSample(id) }
                }
                try setVersion(k, row)
            }
            guard sqlite3_exec(connection,"COMMIT",nil,nil,nil) == SQLITE_OK else { throw JournalFailure.write }
            return Set(changes.keys)
        } catch {
            sqlite3_exec(connection,"ROLLBACK",nil,nil,nil)
            throw error
        }
    }

    private func setVersion(_ key: String, _ row: Replica.Record) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(connection,"INSERT OR REPLACE INTO versions(k,stamp,tie,payload) VALUES(?1,?2,?3,?4)",-1,&stmt,nil) == SQLITE_OK else { throw JournalFailure.write }
        defer { sqlite3_finalize(stmt) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(stmt,1,key,-1,copy) == SQLITE_OK,
              sqlite3_bind_int64(stmt,2,row.stamp) == SQLITE_OK,
              sqlite3_bind_text(stmt,3,row.tie,-1,copy) == SQLITE_OK else { throw JournalFailure.write }
        if let data = row.data {
            guard data.withUnsafeBytes({ sqlite3_bind_blob(stmt,4,$0.baseAddress,Int32($0.count),copy) }) == SQLITE_OK else { throw JournalFailure.write }
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw JournalFailure.write }
    }
}
