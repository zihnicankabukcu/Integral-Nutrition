import Foundation

enum HealthField: String, CaseIterable {
    case kcal, protein, carbs, fat, fiber, sugar, saturated, caffeine, water

    func key(_ id: UUID) -> String { "Integral.\(id.uuidString).\(rawValue)" }

    // kcal, grams (including caffeine), or millilitres for drinking water.
    func value(_ entry: DiaryEntry) -> Double? {
        let food = entry.food
        guard entry.valid, !food.missing.contains(rawValue) else { return nil }
        let n = entry.nutrients
        let v: Double
        switch self {
        case .kcal: v = n.kcal
        case .protein: v = n.protein
        case .carbs: v = n.carbs
        case .fat: v = n.fat
        case .fiber: v = n.fiber
        case .water:
            guard food.id == "G02001", Food.normalize(food.name) == "su", food.unit != .piece else { return nil }
            v = entry.amount
        case .sugar, .saturated, .caffeine:
            let label = self == .sugar ? "ŞEKER" : (self == .saturated ? "DOYMUŞ YAĞ" : "KAFEİN")
            guard food.unit != .piece, let raw = food.extra[label + " (g/100 g)"],
                  let grams = Double(raw.replacingOccurrences(of: ",", with: ".")), grams <= 100 else { return nil }
            v = grams * entry.amount / 100
        }
        return v.isFinite && v > 0 ? v : nil
    }
}
