import HealthKit
import SwiftUI

extension HealthField {
    var specification: (String, HKQuantityTypeIdentifier, HKUnit) {
        switch self {
        case .kcal: return ("Besin enerjisi", .dietaryEnergyConsumed, .kilocalorie())
        case .protein: return ("Protein", .dietaryProtein, .gram())
        case .carbs: return ("Karbonhidrat", .dietaryCarbohydrates, .gram())
        case .fat: return ("Toplam yağ", .dietaryFatTotal, .gram())
        case .fiber: return ("Lif", .dietaryFiber, .gram())
        case .sugar: return ("Şeker", .dietarySugar, .gram())
        case .saturated: return ("Doymuş yağ", .dietaryFatSaturated, .gram())
        case .caffeine: return ("Kafein", .dietaryCaffeine, .gram())
        case .water: return ("İçme suyu", .dietaryWater, .literUnit(with: .milli))
        }
    }
    var type: HKQuantityType { HKQuantityType(specification.1) }
}

@MainActor
final class HealthWriter: ObservableObject {
    private let store = HKHealthStore()
    private let defaults = UserDefaults.standard
    @Published private(set) var enabled = UserDefaults.standard.bool(forKey: "healthEnabled")
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    @Published private(set) var allowed: [HealthField] = []
    private var queued: Replica?
    var available: Bool { HKHealthStore.isHealthDataAvailable() }

    func refresh() {
        allowed = available ? HealthField.allCases.filter { store.authorizationStatus(for: $0.type) == .sharingAuthorized } : []
    }
    func stop() {
        enabled = false
        defaults.set(false, forKey: "healthEnabled")
        queued = nil
        message = "Aktarım durduruldu. Sağlık’taki eski kayıtlar korundu."
    }
    func authorize() async {
        guard available, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let types = Set<HKSampleType>(HealthField.allCases.map { $0.type })
            try await store.requestAuthorization(toShare: types, read: [])
            refresh()
            enabled = !allowed.isEmpty
            defaults.set(enabled, forKey: "healthEnabled")
            message = enabled ? "Yazma izni verildi." : "Yazma izni yok. Sağlık uygulamasındaki izinleri kontrol et."
        } catch { message = error.localizedDescription }
    }

    func submit(_ replica: Replica) {
        guard enabled, available else { return }
        queued = replica
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            while enabled, let batch = queued {
                queued = nil
                refresh()
                guard !allowed.isEmpty else { message = "Yazma izni yok. Sağlık izinlerini kontrol et."; return }
                do {
                    try await export(batch)
                    message = "Son kontrol " + Date.now.formatted(date: .abbreviated, time: .shortened)
                } catch { message = "Aktarım tamamlanamadı. " + error.localizedDescription }
            }
        }
    }

    private func export(_ batch: Replica) async throws {
        // Only per-device receipts are persisted. No HealthKit data is queried.
        var receipts = defaults.dictionary(forKey: "healthReceipts") as? [String: String] ?? [:]
        var changed = false
        defer { if changed { defaults.set(receipts, forKey: "healthReceipts") } }
        var samples: [HKQuantitySample] = []
        var saved: [String: String] = [:]
        var removals: [HealthField: [String]] = [:]
        for (k, row) in batch.values where k.first == "j" {
            guard let id = UUID(uuidString: String(k.dropFirst())) else { continue }
            let revision = "\(row.stamp)-\(row.tie)"
            let fields = allowed.filter { receipts[$0.key(id)] != revision }
            guard !fields.isEmpty else { continue }
            let entry = try row.data.map { try JSONDecoder().decode(DiaryEntry.self, from: $0) }
            for field in fields {
                let key = field.key(id)
                guard let entry, let value = field.value(entry) else {
                    if receipts[key] != nil { removals[field, default: []].append(key) }
                    continue
                }
                let metadata: [String: Any] = [
                    HKMetadataKeySyncIdentifier: key,
                    HKMetadataKeySyncVersion: NSNumber(value: max(1, row.stamp)),
                    HKMetadataKeyFoodType: entry.food.name
                ]
                samples.append(HKQuantitySample(type: field.type, quantity: HKQuantity(unit: field.specification.2, doubleValue: value),
                                                start: entry.date, end: entry.date, metadata: metadata))
                saved[key] = revision
            }
        }
        if !samples.isEmpty {
            try await store.save(samples)
            receipts.merge(saved) { _, new in new }
            changed = true
        }
        for (field, keys) in removals {
            let predicate = HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: keys)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                store.deleteObjects(of: field.type, predicate: predicate) { ok, _, error in
                    if let error { continuation.resume(throwing: error) }
                    else if ok { continuation.resume() }
                    else { continuation.resume(throwing: JournalFailure.write) }
                }
            }
            for key in keys { receipts.removeValue(forKey: key) }
            changed = true
        }
    }
}

struct HealthSettings: View {
    @ObservedObject var writer: HealthWriter
    @EnvironmentObject private var diary: DiaryStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                if writer.available {
                    Section("Günlükten Apple Sağlık’a") {
                        Text("İzin verdiğin değerler mevcut ve yeni öğünlerden aktarılır. Düzenlemeler ve silmeler Integral’in yazdığı kayıtlara uygulanır. Sağlık’tan veri okunmaz.")
                        Text("Aynı günlüğü iki cihazda kullanıyorsan aktarımı yalnızca birinde aç. iCloud’dan gelen kayıtlar da aktarılır.")
                        if writer.busy { ProgressView("İşleniyor…") }
                        if !writer.message.isEmpty { Text(writer.message) }
                        if writer.enabled {
                            Button("Şimdi aktar") { diary.syncHealth() }
                            Button("Aktarımı durdur", role: .destructive) { writer.stop() }
                        } else {
                            Button("Yazma izni iste ve günlüğü aktar") {
                                Task { await writer.authorize(); diary.syncHealth() }
                            }
                        }
                    }.disabled(writer.busy)
                    Section("Yazma izinleri") {
                        ForEach(HealthField.allCases, id: \.rawValue) { field in
                            LabeledContent(field.specification.0, value: writer.allowed.contains(field) ? "İzin var" : "Kapalı")
                        }
                        Text("İzinleri Sağlık uygulamasında profilindeki uygulamalar bölümünden değiştirebilirsin. Eksik değerler atlanır. Su için yalnız G02001 kullanılır.").font(.footnote)
                    }
                } else { Text("Bu cihazda Apple Sağlık kullanılamıyor.") }
            }
            .navigationTitle("Apple Sağlık")
            .toolbar { Button("Bitti") { dismiss() } }
            .onAppear { writer.refresh() }
        }
    }
}
