import SwiftUI

struct BulkEntry: View {
    @EnvironmentObject private var store: DiaryStore
    @Environment(\.dismiss) private var dismiss
    @State var text: String
    var saved: (Date) -> Void
    @State private var preview: MealBatch?
    @State private var includeRepeats = false
    @State private var error = ""
    @FocusState private var editing: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text).font(.system(.callout, design: .monospaced))
                        .frame(minHeight: 125).autocorrectionDisabled().focused($editing)
                        .onChange(of: text) { _, _ in preview = nil; includeRepeats = false; error = "" }
                    HStack {
                        PasteButton(payloadType: String.self) { values in text = values.joined(separator: "\n") }
                        Spacer()
                        Button("Önizle") { check() }.buttonStyle(.borderedProminent).disabled(text.isEmpty)
                    }
                } header: { Text("Her satır bir besin") } footer: {
                    Text("GG.AA.YYYY SS:DD   G kodu   miktar\n23.12.2026 00:10   G00099   150,00\nSekme veya boşluk kullan. Miktarda nokta ve virgül kabul edilir.")
                }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
                if let batch = preview {
                    if !batch.errors.isEmpty {
                        Section("Düzeltilecek satırlar · \(batch.errors.count)") {
                            ForEach(batch.errors, id: \.self) { Text($0).foregroundStyle(.red) }
                            Text("Hatalar düzeltilmeden hiçbir satır kaydedilmez.")
                        }
                    }
                    if batch.repeats > 0 {
                        Section("Aynı dakika, kod ve miktar") {
                            Toggle("Tekrarları da ekle (\(batch.repeats))", isOn: $includeRepeats)
                                .onChange(of: includeRepeats) { _, _ in check() }
                        }
                    }
                    Section("Eklenecek · \(batch.items.count) kayıt") {
                        let total = batch.items.reduce(0.0) { $0 + $1.nutrients.kcal }
                        Text("Bilinen enerji toplamı · \(JournalStyle.number(total)) kcal").bold()
                        ForEach(batch.items) { e in
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(e.food.id) · \(e.food.name)").font(.subheadline.bold())
                                Text(e.food.status).font(.caption).foregroundStyle(.secondary)
                                Text(e.date.formatted(date: .numeric, time: .shortened) + " · \(JournalStyle.number(e.amount)) \(e.food.unit.symbol)")
                                    .font(.footnote.monospacedDigit())
                            }
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Toplu besin girişi").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Kapat") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Kaydet") { commit() }
                        .disabled(preview?.items.isEmpty != false || preview?.errors.isEmpty != true)
                }
            }
            .onAppear { if !text.isEmpty { check() } }
        }
    }

    private func parse() -> MealBatch {
        MealBatch(text, foods: store.foods, existing: store.entries, calendar: JournalStyle.calendar, allowRepeats: includeRepeats)
    }
    private func check() { editing = false; error = ""; preview = parse() }
    private func commit() {
        let batch = parse()
        guard let old = preview, batch.errors.isEmpty, let last = batch.items.last,
              old.items.map(\.food) == batch.items.map(\.food), old.repeats == batch.repeats else {
            preview = batch; error = "Liste değişti. Önizlemeyi kontrol et."; return
        }
        do { try store.saveBatch(batch.items); saved(last.date); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}
