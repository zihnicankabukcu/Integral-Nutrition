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

    @Published private(set) var driveStatus = "iCloud Drive bekleniyor…"
    @Published private(set) var syncing = false
    private var pending = false

    let health = HealthWriter()

    func syncHealth() {
        guard health.enabled, let database else { return }
        do { health.submit(try database.replica()) }
        catch { errorMessage = error.localizedDescription }
    }

    func syncDrive() {
        syncHealth()
        guard let database else {
            driveStatus = "Eşitleme henüz başlatılamadı."
            return
        }
        if syncing { pending = true; return }
        syncing = true
        Task {
            defer {
                syncing = false
                if pending { pending = false; syncDrive() }
            }
            do {
                let local = try database.replica()
                let (incoming, message) = try await Task.detached(priority: .utility) {
                    try CloudDrive.exchange(local)
                }.value
                try CloudDrive.checkAccount()
                if incoming != local {
                    let changes = try database.apply(incoming)
                    if !changes.isEmpty {
                        entries = try database.entries()
                        syncHealth()
                        samples = try database.samples()
                        if changes.contains("catalog"), let list = try database.catalog() { setCatalog(list) }
                    }
                }
                driveStatus = message
            } catch { driveStatus = error.localizedDescription }
        }
    }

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
            syncDrive()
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
            syncDrive()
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
                syncDrive()
                importSummary = "\(list.count) besin kaydedildi. Günlükteki eski porsiyonlar ve değerler korundu."
            } catch { errorMessage = error.localizedDescription }
        }
    }
}

extension DiaryStore {
    func saveBatch(_ items: [DiaryEntry]) throws {
        guard let database else { throw JournalFailure.write }
        try database.insertBatch(items)
        syncDrive()
        entries.append(contentsOf: items)
    }
    func remember(_ sample: PortionSample) throws {
        guard let database else { throw JournalFailure.write }
        try database.addSample(sample)
        syncDrive()
        samples.insert(sample, at: 0)
    }
    func forget(_ id: UUID) throws {
        guard let database else { throw JournalFailure.write }
        try database.removeSample(id)
        syncDrive()
        samples.removeAll { $0.id == id }
    }
}
