import Foundation

// Each replica holds the last known version of each record, including deletions.
struct Replica: Codable, Equatable, Sendable {
    struct Record: Codable, Equatable, Sendable {
        let stamp: Int64
        let tie: String
        let data: Data?
        func supersedes(_ old: Record?) -> Bool {
            guard let old else { return true }
            // Deleted identifiers are never reused, even after an offline edit.
            if (data == nil) != (old.data == nil) { return data == nil }
            return stamp == old.stamp ? tie > old.tie : stamp > old.stamp
        }
    }

    var version = 1
    var values: [String: Record] = [:]

    mutating func merge(_ other: Self) throws {
        guard other.version == 1 else { throw JournalFailure.invalid }
        for (key, row) in other.values where row.supersedes(values[key]) {
            values[key] = row
        }
    }

    func validated() throws -> Self {
        guard version == 1 else { throw JournalFailure.invalid }
        let decoder = JSONDecoder()
        for (key, row) in values {
            guard row.stamp >= 0, row.stamp < Int64.max - 1000000, row.tie.count <= 64 else { throw JournalFailure.invalid }
            if key == "catalog" {
                guard let data = row.data else { throw JournalFailure.invalid }
                let foods = try decoder.decode([Food].self, from: data)
                guard !foods.isEmpty, Set(foods.map(\.id)).count == foods.count,
                      foods.allSatisfy({ $0.nutrients.valid }) else { throw JournalFailure.invalid }
                continue
            }
            guard let id = UUID(uuidString: String(key.dropFirst())), String(key.dropFirst()) == id.uuidString,
                  key.first == "j" || key.first == "s" else { throw JournalFailure.invalid }
            guard let data = row.data else { continue }
            if key.first == "j" {
                let e = try decoder.decode(DiaryEntry.self, from: data)
                guard e.id == id, e.valid else { throw JournalFailure.invalid }
            } else {
                let s = try decoder.decode(PortionSample.self, from: data)
                guard s.id == id, s.actual > 0, s.estimate > 0 else { throw JournalFailure.invalid }
            }
        }
        return self
    }
}
