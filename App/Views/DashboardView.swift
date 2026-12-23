import SwiftUI
import UniformTypeIdentifiers
import UIKit

private enum EntrySheet: Identifiable {
    case bulk, assistant
    case add(Date)
    case edit(DiaryEntry)

    var id: String {
        switch self {
        case .bulk: return "bulk"
        case .assistant: return "assistant"
        case .add: return "add"
        case .edit(let entry): return entry.id.uuidString
        }
    }
}

struct DashboardView: View {
    @EnvironmentObject private var store: DiaryStore
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var day = Date.now
    @State private var sheet: EntrySheet?
    @State private var removal: DiaryEntry?
    @State private var showingHealth = false
    @State private var showingDrive = false
    @State private var showingAPI = false
    @State private var importing = false
    @State private var copyStatus: String?

    private var calendar: Calendar { JournalStyle.calendar }
    private var catalogTypes: [UTType] {
        [.plainText, .tabSeparatedText, .commaSeparatedText, .text] +
        ["sqlite", "sqlite3", "db"].compactMap { UTType(filenameExtension: $0) }
    }
    private var entries: [DiaryEntry] { store.entries(on: day).sorted { $0.date > $1.date } }
    private var missingAllDay: Set<String> {
        let items = entries
        guard let first = items.first else { return [] }
        return items.dropFirst().reduce(first.food.missing) { $0.intersection($1.food.missing) }
    }
    private var groups: [MealTime] {
        let grouped = Dictionary(grouping: entries, by: { JournalStyle.clock($0.date) })
        return grouped.keys.sorted(by: >).map { MealTime(id: $0, items: grouped[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let wide = proxy.size.width >= 780 && !typeSize.isAccessibilitySize
                HStack(alignment: .top, spacing: 0) {
                    if wide {
                        ScrollView {
                            overview.padding(.horizontal, 20).padding(.vertical, 10)
                        }
                        .frame(width: min(430, proxy.size.width * 0.45))
                        Divider()
                    }
                    journal(includeOverview: !wide)
                        .safeAreaInset(edge: .bottom, spacing: 0) { addButton }
                }
                .background(JournalStyle.page)
            }
            .navigationTitle("Günlük")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Bugün") { day = .now }
                        .disabled(calendar.isDateInToday(day))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { sheet = .bulk } label: { Label("Toplu besin girişi", systemImage: "doc.on.clipboard") }
                        Button { sheet = .assistant } label: { Label("Besin asistanı", systemImage: "sparkles") }
                        Button { showingHealth = true } label: { Label("Apple Sağlık", systemImage: "heart.fill") }
                        Button { showingDrive = true } label: { Label("iCloud Drive", systemImage: "icloud") }
                        Button { showingAPI = true } label: {
                            Label("Yapay zekâ API", systemImage: "key")
                        }
                        Button { copyForNumbers() } label: {
                            Label("Numbers için kopyala", systemImage: "doc.on.doc")
                        }
                        .disabled(entries.isEmpty)
                        Button { importing = true } label: {
                            Label("Besin listesini içe aktar", systemImage: "square.and.arrow.down")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Günlük seçenekleri")
                }
            }
        }
        .tint(JournalStyle.accent)
        .environment(\.locale, JournalStyle.locale)
        .sheet(item: $sheet) { route in
            switch route {
            case .bulk: BulkEntry(text: "") { day = $0 }
            case .assistant: MealAssistant(day: day) { day = $0 }
            case let .add(date):
                EntryComposer(date: date, entry: nil) { day = $0 }
            case let .edit(entry):
                EntryComposer(date: entry.date, entry: entry) { day = $0 }
            }
        }
        .sheet(isPresented: $showingHealth) { HealthSettings(writer: store.health) }
        .sheet(isPresented: $showingDrive) {
            NavigationStack {
                Form {
                    Section("Dosyalar → iCloud Drive → Integral Nutrition") {
                        Label(store.syncing ? "Eşitleniyor…" : store.driveStatus, systemImage: "icloud")
                        Button("Şimdi eşitle") { store.syncDrive() }.disabled(store.syncing)
                    }
                    Section("Cihazlar arası eşitleme") {
                        Text("Günlük, porsiyon kalibrasyonları ve içe aktardığın besin listesi aynı iCloud hesabında birleşir. Çevrimdışı çalışmak için cihazda bir kopya kalır.")
                        Text("Her cihaz ayrı bir dosya yazar. Bu dosyaları paylaşma veya elle değiştirme. Aynı kayıtta son düzenleme geçerlidir. Silme işlemi önceliklidir.")
                        Text("API anahtarları, fotoğraflar ve sohbetler bu klasöre yazılmaz.")
                    }
                }
                .navigationTitle("iCloud Drive")
                .toolbar { Button("Bitti") { showingDrive = false } }
            }
        }
        .sheet(isPresented: $showingAPI) { APISettings() }
        .fileImporter(isPresented: $importing, allowedContentTypes: catalogTypes) { result in
            switch result {
            case .success(let url): store.importCatalog(from: url)
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError { store.errorMessage = error.localizedDescription }
            }
        }
        .alert("Kaydı sil?", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { item in
            Button("Sil", role: .destructive) { store.delete(item) }
            Button("Vazgeç", role: .cancel) {}
        } message: { item in
            Text("\(JournalStyle.clock(item.date)) · \(item.food.name) kaydı günlükten silinecek.")
        }
        .alert("Numbers", isPresented: Binding(get: { copyStatus != nil }, set: { if !$0 { copyStatus = nil } })) {
            Button("Tamam", role: .cancel) {}
        } message: { Text(copyStatus ?? "") }
    }

    private var overview: some View {
        VStack(spacing: 16) {
            DayNavigator(selection: $day, loggedDays: Set(store.entries.map { calendar.startOfDay(for: $0.date) }))
            DailyTotalCard(nutrients: store.totals(on: day), missing: missingAllDay)
            if entries.contains(where: { !$0.food.missing.isEmpty }) {
                Label("Bazı besin değerleri eksik. Toplamlar yalnızca bilinen değerleri içerir.", systemImage: "info.circle")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func journal(includeOverview: Bool) -> some View {
        List {
            if includeOverview {
                overview
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if entries.isEmpty {
                ContentUnavailableView("Bu gün için kayıt yok", systemImage: "fork.knife")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                ForEach(groups) { meal in
                    Section {
                        ForEach(meal.items) { entry in
                            Button { sheet = .edit(entry) } label: {
                                EntryLine(entry: entry)
                            }
                            .buttonStyle(.plain)
                            .swipeActions(allowsFullSwipe: false) {
                                Button(role: .destructive) { removal = entry } label: {
                                    Label("Sil", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                Button { sheet = .edit(entry) } label: {
                                    Label("Düzenle", systemImage: "pencil")
                                }
                                Button(role: .destructive) { removal = entry } label: {
                                    Label("Sil", systemImage: "trash")
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Label(meal.id, systemImage: "clock")
                            Spacer()
                            if meal.items.count > 1 {
                                Text("\(meal.kcalText) kcal")
                            }
                        }
                        .textCase(nil)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, 10, for: .scrollContent)
    }

    private var addButton: some View {
        HStack(spacing: 10) {
            Button { sheet = .bulk } label: {
                Image(systemName: "doc.on.clipboard").frame(width: 48, height: 52).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
            }.accessibilityLabel("Toplu besin girişi")
            singleEntry
            Button { sheet = .assistant } label: {
                Image(systemName: "sparkles").frame(width: 48, height: 52).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
            }.accessibilityLabel("Besin asistanı")
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var singleEntry: some View {
        Button {
            let time = calendar.dateComponents([.hour, .minute], from: Date.now)
            let date = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: day) ?? day
            sheet = .add(date)
        } label: {
            Label("Besin ekle", systemImage: "plus")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Color(red: 0, green: 0.39, blue: 0.34), in: RoundedRectangle(cornerRadius: 17))
        }
        .buttonStyle(.plain)

    }

    private func copyForNumbers() {
        let export = store.numbersText(on: day)
        let count = export.split(whereSeparator: { $0.isNewline }).count
        guard count > 0 else {
            copyStatus = "Seçili günde G kodlu kayıt yok. Elle eklenen besinler kopyalanmaz."
            return
        }
        UIPasteboard.general.string = export
        let omitted = entries.count - count
        copyStatus = "\(count) satır kopyalandı." + (omitted > 0 ? " G kodu olmayan \(omitted) kayıt dışarıda bırakıldı." : "")
    }
}

private struct MealTime: Identifiable {
    let id: String
    let items: [DiaryEntry]
    var kcalText: String {
        let total = items.reduce(0.0) { $0 + $1.nutrients.kcal }
        return JournalStyle.metric(total, digits: 1, missing: items.allSatisfy { $0.food.missing.contains("kcal") })
    }
}

private struct EntryLine: View {
    let entry: DiaryEntry

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                description
                Spacer(minLength: 0)
                energy.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) { description; energy }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Kaydı düzenle")
    }

    private var description: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(entry.food.name).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            if !entry.food.status.isEmpty {
                Text(entry.food.status).font(.caption).foregroundStyle(.secondary)
            }
            Text("\(JournalStyle.number(entry.amount)) \(entry.food.unit.symbol)" +
                    (entry.food.id.hasPrefix("G") ? "  ·  \(entry.food.id)" : ""))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private var energy: some View {
        Text("\(JournalStyle.metric(entry.nutrients.kcal, digits: 1, missing: entry.food.missing.contains("kcal"))) kcal")
            .font(.subheadline.weight(.semibold).monospacedDigit())
            .foregroundStyle(JournalStyle.accent)
    }
}
