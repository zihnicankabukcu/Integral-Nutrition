import Foundation
import Combine

@MainActor
final class DiaryStore: ObservableObject {
    @Published private(set) var entries: [DiaryEntry] = []
    @Published private(set) var samples: [PortionSample] = []
    @Published private(set) var foods: [Food] = []
    @Published var errorMessage: String?
    @Published var importSummary: String?
    @Published private(set) var importing = false
    private var index: [(String, Food)] = []
    private var database: JournalDatabase?
    private var calendar: Calendar { Calendar(identifier: .gregorian) }

    init() {
        do {
            let manager = FileManager.default
            let folder = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let url = folder.appendingPathComponent("Diary.sqlite")
            let db = try JournalDatabase(at: url)
            entries = try db.entries()
            samples = try db.samples()
            database = db
            if let local = try db.catalog() {
                setCatalog(local)
            } else if let source = Bundle.main.url(forResource: "food_database", withExtension: "sqlite")
                        ?? Bundle.main.url(forResource: "Integral_Nutrition_Veritabani", withExtension: "txt") {
                setCatalog(try Catalogue.read(source))
            }
        } catch { errorMessage = error.localizedDescription }
    }

    private func setCatalog(_ items: [Food]) {
        index = items.map { (Food.normalize($0.id + " " + $0.name + " " + $0.status), $0) }
        foods = items
    }
    func entries(on day: Date) -> [DiaryEntry] {
        guard let span = calendar.dateInterval(of: .day, for: day) else { return [] }
        return entries.filter { $0.date >= span.start && $0.date < span.end }
    }
    func totals(on day: Date) -> Nutrients {
        entries(on: day).reduce(Nutrients()) { $0 + $1.nutrients }
    }
    func search(_ query: String) -> [Food] {
        let parts = Food.normalize(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return index.compactMap { key, food in parts.allSatisfy { key.contains($0) } ? food : nil }
    }
    @discardableResult func save(_ entry: DiaryEntry) -> Bool {
        do {
            guard let database else { throw JournalFailure.write }
            try database.upsert(entry)
            if let found = entries.firstIndex(where: { $0.id == entry.id }) {
                entries[found] = entry
            } else { entries.append(entry) }
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }
    func delete(_ entry: DiaryEntry) {
        do {
            guard let database else { throw JournalFailure.write }
            try database.remove(entry.id)
            entries.removeAll { $0.id == entry.id }
        } catch { errorMessage = error.localizedDescription }
    }
    func numbersText(on day: Date) -> String {
        NumbersExport.text(entries(on: day), calendar: calendar)
    }

    func importCatalog(from url: URL) {
        guard !importing else { return }
        importing = true
        Task {
            defer { importing = false }
            do {
                guard let database else { throw JournalFailure.write }
                let list = try await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try Catalogue.read(url)
                }.value
                try database.replaceCatalog(list)
                setCatalog(list)
                importSummary = "\(list.count) besin kaydedildi. Günlükteki eski porsiyonlar ve değerler korundu."
            } catch { errorMessage = error.localizedDescription }
        }
    }
}

extension DiaryStore {
    func saveBatch(_ items: [DiaryEntry]) throws {
        guard let database else { throw JournalFailure.write }
        try database.insertBatch(items)
        entries.append(contentsOf: items)
    }
    func remember(_ sample: PortionSample) throws {
        guard let database else { throw JournalFailure.write }
        try database.addSample(sample)
        samples.insert(sample, at: 0)
    }
    func forget(_ id: UUID) throws {
        guard let database else { throw JournalFailure.write }
        try database.removeSample(id)
        samples.removeAll { $0.id == id }
    }
}
