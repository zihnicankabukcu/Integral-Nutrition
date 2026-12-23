import Foundation

struct Nutrients: Codable, Hashable {
    var kcal = 0.0
    var protein = 0.0
    var carbs = 0.0
    var fat = 0.0
    var fiber = 0.0

    var valid: Bool { [kcal, protein, carbs, fat, fiber].allSatisfy { $0.isFinite && $0 >= 0 } }
    func scaled(by factor: Double) -> Nutrients {
        Nutrients(kcal: kcal * factor, protein: protein * factor,
                  carbs: carbs * factor, fat: fat * factor, fiber: fiber * factor)
    }
    static func + (x: Nutrients, y: Nutrients) -> Nutrients {
        Nutrients(kcal: x.kcal + y.kcal, protein: x.protein + y.protein,
                  carbs: x.carbs + y.carbs, fat: x.fat + y.fat, fiber: x.fiber + y.fiber)
    }
}

enum FoodUnit: String, Codable, CaseIterable, Identifiable {
    case gram, milliliter, piece
    var symbol: String {
        switch self {
        case .gram: return "g"
        case .milliliter: return "ml"
        case .piece: return "adet"
        }
    }
    var id: String { rawValue }
    var basis: Double { self == .piece ? 1 : 100 }
}

struct Food: Codable, Hashable, Identifiable {
    var id: String
    var name: String
    var unit: FoodUnit
    var nutrients: Nutrients
    var extra: [String: String] = [:]
    var missing: Set<String> = []
    var status: String { extra["DURUM"] ?? extra["Durum"] ?? extra["durum"] ?? "" }
    func nutrition(for amount: Double) -> Nutrients { nutrients.scaled(by: amount / unit.basis) }

    static func normalize(_ text: String) -> String {
        text.replacingOccurrences(of: "ı", with: "i")
            .replacingOccurrences(of: "İ", with: "I")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
    }
}

struct DiaryEntry: Codable, Hashable, Identifiable {
    var id = UUID()
    var date: Date
    var food: Food
    var amount: Double
    var nutrients: Nutrients { food.nutrition(for: amount) }
    var valid: Bool {
        !food.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        amount.isFinite && amount > 0 && amount <= 1_000_000 && nutrients.valid
    }
}

enum NumbersExport {
    static func text(_ entries: [DiaryEntry], calendar: Calendar) -> String {
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.calendar = calendar
        clock.timeZone = calendar.timeZone
        clock.dateFormat = "dd.MM.yyyy HH:mm"
        return entries.sorted { $0.date < $1.date }.compactMap { item -> String? in
            guard item.food.id.range(of: #"^G[0-9]{5}$"#, options: .regularExpression) != nil,
                  item.food.id.utf8.count == 6 else { return nil }
            let weight = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), item.amount)
                .replacingOccurrences(of: ".", with: ",")
            return [clock.string(from: item.date), item.food.id, weight].joined(separator: "\t")
        }.joined(separator: "\n")
    }
}
