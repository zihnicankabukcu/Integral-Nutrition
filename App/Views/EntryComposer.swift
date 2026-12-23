import SwiftUI

struct EntryComposer: View {
    @EnvironmentObject private var store: DiaryStore
    @Environment(\.dismiss) private var dismiss
    @State private var date: Date
    @State private var draft: FoodDraft?
    @State private var query = ""
    @State private var amount: String
    @State private var saveError: String?
    private let original: DiaryEntry?
    private let onSave: (Date) -> Void

    init(date: Date, entry: DiaryEntry?, onSave: @escaping (Date) -> Void) {
        self.original = entry
        self.onSave = onSave
        _date = State(initialValue: date)
        _draft = State(initialValue: entry.map { FoodDraft(food: $0.food) })
        _amount = State(initialValue: entry.map { FoodDraft.string($0.amount) } ?? "")
    }

    var body: some View {
        NavigationStack {
            Group {
                if let draft {
                    detail(draft)
                } else {
                    FoodSelection(query: $query) { choice in
                        draft = FoodDraft(food: choice)
                        amount = choice.map { FoodDraft.string($0.unit.basis) } ?? ""
                    }
                }
            }
            .navigationTitle(original == nil ? "Besin ekle" : "Kaydı düzenle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Vazgeç") { dismiss() }
                }
                if draft != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Kaydet") { save() }
                            .disabled(preparedEntry == nil)
                    }
                }
            }
        }
        .tint(JournalStyle.accent)
        .environment(\.locale, JournalStyle.locale)
        .alert("Kaydedilemedi", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("Tamam", role: .cancel) {}
        } message: { Text(saveError ?? "") }
    }

    private func detail(_ current: FoodDraft) -> some View {
        Form {
            Section {
                if let food = current.catalog {
                    Text(food.name).font(.headline)
                    if !food.status.isEmpty {
                        Text(food.status).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text(food.id).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    if !food.missing.isEmpty {
                        Label("Bu besinin bazı değerleri eksik. Hesaplama yalnızca bilinen değerleri içerir.", systemImage: "info.circle")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    CustomFoodFields(draft: Binding(get: { draft ?? current }, set: { draft = $0 }))
                }
                Button("Başka besin seç") { draft = nil; query = "" }
            }
            Section {
                DecimalLine(label: "Miktar (\(current.unit.symbol))", text: $amount)
                DatePicker("Zaman", selection: $date, displayedComponents: [.date, .hourAndMinute])
            } header: {
                Text("Tüketim")
            }
            if let entry = preparedEntry {
                PortionSummary(entry: entry)
                if current.catalog != nil && !entry.food.extra.isEmpty {
                    SourceDetails(entry: entry)
                }
            } else {
                Section {
                    Text(current.catalog == nil
                         ? "Besin adını ve tüm değerleri doldur. Miktar sıfırdan büyük olmalı."
                         : "Sıfırdan büyük bir miktar gir.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var preparedEntry: DiaryEntry? {
        guard let food = draft?.food, let quantity = FoodDraft.number(amount), quantity > 0 else { return nil }
        let entry = DiaryEntry(id: original?.id ?? UUID(), date: date, food: food, amount: quantity)
        let n = entry.nutrients
        guard [n.kcal, n.protein, n.carbs, n.fat, n.fiber].allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        return entry
    }

    private func save() {
        guard let entry = preparedEntry else { return }
        if store.save(entry) {
            onSave(entry.date)
            dismiss()
        } else {
            saveError = store.errorMessage ?? "Kayıt saklanamadı. Lütfen tekrar dene."
            store.errorMessage = nil
        }
    }
}

private struct FoodSelection: View {
    @EnvironmentObject private var store: DiaryStore
    @Binding var query: String
    let choose: (Food?) -> Void

    private var filter: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var recent: [Food] {
        var seen: Set<String> = []
        var list: [Food] = []
        for entry in store.entries.sorted(by: { $0.date > $1.date }) {
            let food = entry.food
            guard seen.insert(food.id).inserted else { continue }
            if food.id.hasPrefix("G") {
                guard let current = store.foods.first(where: { $0.id == food.id }) else { continue }
                list.append(current)
            } else {
                list.append(food)
            }
            if list.count == 10 { break }
        }
        return list
    }

    var body: some View {
        let matches = filter.isEmpty ? store.foods : store.search(filter)
        let prior = recent
        List {
            Section {
                Button { choose(nil) } label: {
                    Label("Elle besin gir", systemImage: "square.and.pencil")
                }
            }
            if filter.isEmpty && !prior.isEmpty {
                Section("Son kullanılanlar") {
                    ForEach(prior) { food in row(food) }
                }
            }
            if !matches.isEmpty {
                Section("Besin listesi · \(matches.count)") {
                    ForEach(matches) { food in row(food) }
                }
            } else if !filter.isEmpty {
                ContentUnavailableView("Sonuç bulunamadı", systemImage: "magnifyingglass")
            } else if store.foods.isEmpty {
                Section {
                    Text("Besin listesini günlükteki ••• menüsünden içe aktarabilir veya elle besin girebilirsin.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Besin adı veya G kodu")
        .autocorrectionDisabled()
        .scrollDismissesKeyboard(.immediately)
    }

    private func row(_ food: Food) -> some View {
        Button { choose(food) } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(food.name).foregroundStyle(.primary).font(.body.weight(.medium))
                if !food.status.isEmpty {
                    Text(food.status).font(.caption).foregroundStyle(.secondary)
                }
                Text((food.id.hasPrefix("G") ? food.id : "Elle girildi") + "  ·  " +
                     JournalStyle.metric(food.nutrients.kcal, digits: 1, missing: food.missing.contains("kcal")) + " kcal / " +
                     JournalStyle.number(food.unit.basis) + " " + food.unit.symbol)
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .padding(.vertical, 3)
        }
        .buttonStyle(.plain)
    }
}

private struct FoodDraft {
    let catalog: Food?
    let id: String
    var name: String
    var unit: FoodUnit
    var kcal: String
    var protein: String
    var carbs: String
    var fat: String
    var fiber: String

    init(food: Food?) {
        catalog = food?.id.hasPrefix("G") == true ? food : nil
        id = food?.id ?? UUID().uuidString
        name = food?.name ?? ""
        unit = food?.unit ?? .gram
        kcal = food.map { Self.string($0.nutrients.kcal) } ?? ""
        protein = food.map { Self.string($0.nutrients.protein) } ?? ""
        carbs = food.map { Self.string($0.nutrients.carbs) } ?? ""
        fat = food.map { Self.string($0.nutrients.fat) } ?? ""
        fiber = food.map { Self.string($0.nutrients.fiber) } ?? ""
    }

    var food: Food? {
        if let catalog { return catalog }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let energy = Self.number(kcal), let p = Self.number(protein),
              let c = Self.number(carbs), let f = Self.number(fat), let l = Self.number(fiber) else { return nil }
        return Food(id: id, name: clean, unit: unit, nutrients: Nutrients(kcal: energy, protein: p, carbs: c, fat: f, fiber: l))
    }

    static func string(_ value: Double) -> String {
        JournalStyle.number(value, digits: 8)
    }

    static func number(_ input: String) -> Double? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard text.allSatisfy({ $0.isNumber || $0 == "." }), let value = Double(text),
              value.isFinite, value >= 0, value <= 1_000_000 else { return nil }
        return value
    }
}

private struct CustomFoodFields: View {
    @Binding var draft: FoodDraft

    var body: some View {
        TextField("Besin adı", text: $draft.name)
        Picker("Birim", selection: $draft.unit) {
            ForEach(FoodUnit.allCases) { unit in
                Text(unit.symbol).tag(unit)
            }
        }
        .pickerStyle(.segmented)
        Text("\(JournalStyle.number(draft.unit.basis)) \(draft.unit.symbol) için besin değerleri")
            .font(.subheadline.weight(.semibold))
        DecimalLine(label: "Enerji (kcal)", text: $draft.kcal)
        DecimalLine(label: "Protein (g)", text: $draft.protein)
        DecimalLine(label: "Karbonhidrat (g)", text: $draft.carbs)
        DecimalLine(label: "Yağ (g)", text: $draft.fat)
        DecimalLine(label: "Lif (g)", text: $draft.fiber)
    }
}

private struct DecimalLine: View {
    let label: String
    @Binding var text: String

    var body: some View {
        LabeledContent(label) {
            TextField("—", text: $text)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .keyboardType(.decimalPad)
                .frame(minWidth: 68)
                .accessibilityLabel(label)
        }
    }
}

private struct PortionSummary: View {
    let entry: DiaryEntry

    private func amount(_ value: Double, _ key: String) -> String {
        if entry.food.missing.contains(key) { return "—" }
        return JournalStyle.metric(value, missing: false) + (key == "kcal" ? " kcal" : " g")
    }

    var body: some View {
        let n = entry.nutrients
        Section("Bu miktarda") {
            LabeledContent("Enerji", value: amount(n.kcal, "kcal")).font(.headline)
            LabeledContent("Protein", value: amount(n.protein, "protein"))
            LabeledContent("Karbonhidrat", value: amount(n.carbs, "carbs"))
            LabeledContent("Yağ", value: amount(n.fat, "fat"))
            LabeledContent("Lif", value: amount(n.fiber, "fiber"))
        }
        .monospacedDigit()
    }
}

private struct SourceDetails: View {
    let entry: DiaryEntry
    @State private var expanded = false
    private let metadata = ["ID", "DURUM", "YEMEK ADI / VERİLER"]

    private var keys: [String] {
        let all = entry.food.extra.keys
        return metadata.filter { all.contains($0) } +
            all.filter { !metadata.contains($0) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var body: some View {
        Section {
            DisclosureGroup("Tüm besin değerleri", isExpanded: $expanded) {
                ForEach(keys, id: \.self) { key in
                    let row = detail(key)
                    LabeledContent(row.label) {
                        Text(row.value).monospacedDigit().multilineTextAlignment(.trailing)
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    private func detail(_ key: String) -> (label: String, value: String) {
        let raw = (entry.food.extra[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if metadata.contains(key) { return (key, raw.isEmpty ? "—" : raw) }
        let label = key.replacingOccurrences(of: #"/\s*100\s*(?:g|ml)"#, with: "",
                                             options: [.regularExpression, .caseInsensitive])
        guard let base = Double(raw.replacingOccurrences(of: ",", with: ".")), base.isFinite else {
            return (label, raw.isEmpty || raw == "-" ? "—" : raw)
        }
        let value = base * (entry.amount / entry.food.unit.basis)
        guard value.isFinite else { return (label, "—") }
        let text = value.formatted(.number.locale(JournalStyle.locale)
            .precision(.significantDigits(1...8)).grouping(.never))
        return (label, text)
    }
}
