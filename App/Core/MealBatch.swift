import Foundation

struct MealBatch {
    var items: [DiaryEntry] = []
    var errors: [String] = []
    var repeats = 0

    static func quantity(_ raw: String) -> Double? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard s.range(of: #"^[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil,
              let n = Double(s), n > 0, n <= 1_000_000 else { return nil }
        return n
    }

    init(_ source: String, foods: [Food], existing: [DiaryEntry], calendar: Calendar, allowRepeats: Bool = false) {
        guard source.utf8.count < 256_000 else { errors = ["Metni daha küçük gruplara böl."]; return }
        let catalogue = Dictionary(uniqueKeysWithValues: foods.map { ($0.id, $0) })
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.calendar = calendar
        fmt.timeZone = calendar.timeZone
        fmt.dateFormat = "dd.MM.yyyy HH:mm"
        fmt.isLenient = false
        func signature(_ e: DiaryEntry) -> String {
            let minute = Int(floor(e.date.timeIntervalSince1970 / 60))
            return "\(minute)/\(e.food.id)/\(Int((e.amount * 100).rounded()))"
        }
        var seen = Set(existing.map(signature))
        for (i, line) in source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            if fields.isEmpty { continue }
            let label = "Satır \(i + 1) · "
            guard fields.count == 4 else { errors.append(label + "Tarih, saat, kod ve miktar bekleniyor."); continue }
            let stamp = fields[0] + " " + fields[1]
            guard let date = fmt.date(from: stamp), fmt.string(from: date) == stamp else {
                errors.append(label + "Tarih veya saat geçersiz."); continue
            }
            guard let food = catalogue[fields[2].uppercased()] else {
                errors.append(label + "Kod bulunamadı (\(fields[2].prefix(15)))."); continue
            }
            guard let amount = Self.quantity(fields[3]) else {
                errors.append(label + "Miktarı kontrol et."); continue
            }
            let entry = DiaryEntry(date: date, food: food, amount: amount)
            if !seen.insert(signature(entry)).inserted {
                repeats += 1
                if !allowRepeats { continue }
            }
            items.append(entry)
        }
    }
}

struct PortionSample: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    let code: String
    let unit: FoodUnit
    let estimate: Double
    let actual: Double
    let note: String
    var errorPercent: Double { (estimate - actual) / actual * 100 }

    static func adjusted(_ amount: Double, samples: [Self], food: Food) -> Double? {
        let factors = samples.filter { $0.code == food.id && $0.unit == food.unit && $0.estimate > 0 && $0.actual > 0 }
            .map { $0.actual / $0.estimate }.sorted()
        guard !factors.isEmpty else { return nil }
        let middle = factors.count / 2
        let median = (factors[(factors.count - 1) / 2] + factors[middle]) / 2
        let result = median * amount
        return result > 0 && result <= 1_000_000 ? result : nil
    }

    static func prediction(_ response: String) -> Double? {
        for line in response.split(whereSeparator: \.isNewline).reversed() {
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2 && parts[0].trimmingCharacters(in: .whitespaces) == "TAHMIN" {
                return MealBatch.quantity(String(parts[1]))
            }
        }
        return nil
    }
}
