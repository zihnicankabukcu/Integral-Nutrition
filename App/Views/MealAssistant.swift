import SwiftUI
import PhotosUI
import ImageIO

private struct Exchange: Identifiable {
    let id = UUID()
    let question: String
    let reply: String
}

struct MealAssistant: View {
    @EnvironmentObject private var store: DiaryStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("api.active") private var active = AIProvider.openai.rawValue
    @AppStorage("api.profiles") private var profiles = Data()
    @State private var settings = false
    @State private var choosing = false
    @State private var search = ""
    @State private var food: Food?
    @State private var prompt = ""
    @State private var history: [Exchange] = []
    @State private var estimate = ""
    @State private var actual = ""
    @State private var note = ""
    @State private var notice = ""
    @State private var running = false
    @State private var task: Task<Void, Never>?
    @State private var imageItem: PhotosPickerItem?
    @State private var photo: Data?
    @State private var photoBusy = false
    @State private var preview = false
    @State private var discard = false
    @State private var queue: [DiaryEntry] = []
    @State private var remove: PortionSample?
    @State private var recorded = false
    @State private var date: Date
    @State private var model = ""
    let saved: (Date) -> Void

    init(day: Date, saved: @escaping (Date) -> Void) {
        self.saved = saved
        let c = JournalStyle.calendar
        let now = Date.now
        _date = State(initialValue: c.date(bySettingHour: c.component(.hour, from: now), minute: c.component(.minute, from: now), second: 0, of: day) ?? day)
    }

    private var provider: AIProvider? {
        let list = (try? JSONDecoder().decode([AIProvider.Profile].self, from: profiles)) ?? []
        return (AIProvider.allCases + list.compactMap { AIProvider($0) }).first { $0.selection == active }
    }
    private var samples: [PortionSample] {
        store.samples.filter { $0.code == food?.id && $0.unit == food?.unit }
    }
    private var raw: Double? { MealBatch.quantity(estimate) }
    private var measured: Double? { MealBatch.quantity(actual) }
    private var adjusted: Double? {
        guard let food, let raw else { return nil }
        return PortionSample.adjusted(raw, samples: samples, food: food)
    }
    private var amount: Double? { actual.isEmpty ? (adjusted ?? raw) : measured }
    private func num(_ n: Double) -> String { JournalStyle.number(n) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { settings = true } label: {
                        Label((provider?.rawValue ?? "API seç") + " · " + (model.isEmpty ? "Model seç" : model), systemImage: "key")
                    }.disabled(running)
                    Button { choosing = true } label: {
                        Label(food.map { $0.id + " · " + $0.name } ?? "Katalogdan besin seç", systemImage: "magnifyingglass")
                    }.disabled(running)
                    if let food { Text(food.status).font(.caption).foregroundStyle(.secondary) }
                }
                conversation
                if !notice.isEmpty { Text(notice).font(.callout) }
                if let food { calibration(food) }
                if !queue.isEmpty { basket }
            }
            .interactiveDismissDisabled(!queue.isEmpty)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Besin asistanı").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Kapat") { if queue.isEmpty { dismiss() } else { discard = true } } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Yeni soru") { reset(); food = nil }.disabled(running)
                }
            }
            .confirmationDialog("Kaydedilmemiş taslak silinsin mi?", isPresented: $discard, titleVisibility: .visible) {
                Button("Taslağı sil ve kapat", role: .destructive) { dismiss() }
                Button("Vazgeç", role: .cancel) {}
            }
            .sheet(isPresented: $settings, onDismiss: loadModel) { APISettings() }
            .sheet(isPresented: $choosing) { chooser }
            .sheet(isPresented: $preview) {
                BulkEntry(text: NumbersExport.text(queue, calendar: JournalStyle.calendar)) { day in
                    queue = []; saved(day); notice = "Öğün günlüğe kaydedildi."
                }
            }
            .onAppear { loadModel() }
            .onChange(of: active) { _, _ in history = []; imageItem = nil; photo = nil }
            .task(id: imageItem) { await preparePhoto() }
            .onDisappear { task?.cancel() }
            .alert("Ölçüm silinsin mi?", isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }), presenting: remove) { sample in
                Button("Sil", role: .destructive) {
                    do { try store.forget(sample.id); recorded = false }
                    catch { notice = error.localizedDescription }
                }
                Button("Vazgeç", role: .cancel) {}
            }
        }
    }

    private var chooser: some View {
        NavigationStack {
            List(store.search(search)) { item in
                Button {
                    if food != nil && food?.id != item.id { reset() }
                    food = item; choosing = false; search = ""
                } label: {
                    VStack(alignment: .leading) {
                        Text(item.id + " · " + item.name)
                        Text(item.status).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .searchable(text: $search, prompt: "G kodu, besin veya durum")
            .navigationTitle("Besin seç")
            .toolbar { Button("Kapat") { choosing = false } }
        }
    }

    @ViewBuilder private var conversation: some View {
        if !history.isEmpty {
            Section("Konuşma") {
                ForEach(history) { pair in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(pair.question).font(.subheadline.bold()).foregroundStyle(JournalStyle.accent)
                        Text(verbatim: pair.reply).textSelection(.enabled)
                    }
                }
            }
        }
        Section {
            if let photo, let image = UIImage(data: photo) {
                Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 185)
                Button("Fotoğrafı kaldır", role: .destructive) { self.photo = nil; imageItem = nil }
            }
            PhotosPicker(selection: $imageItem, matching: .images) {
                Label(photo == nil ? "Fotoğraf seç" : "Fotoğrafı değiştir", systemImage: "photo")
            }
            TextField("Örn. Bu tabakta kaç gram pilav var?", text: $prompt, axis: .vertical).lineLimit(2...6)
            if running || photoBusy { ProgressView() }
            Button(history.isEmpty ? "Asistana sor" : "Düzelt veya devam et") { ask() }
                .disabled(photoBusy || (photo == nil && prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        } header: { Text("Soru ve düzeltme") } footer: {
            Text("Gönderdiğinde seçili sağlayıcı sorunu, ekli fotoğrafı, seçili besinin bilgilerini ve son 6 soru-cevap çiftini alır. Günlük ve tartı geçmişin yapay zekâya gönderilmez. Görsel için uyumlu model gerekir. API kullanımı ücretli olabilir.")
        }.disabled(running)
    }

    private func calibration(_ f: Food) -> some View {
        Group {
            Section {
                amountField("İlk tahmin", $estimate, f)
                amountField("Gerçek ölçüm", $actual, f)
                TextField("Düzeltme notu (isteğe bağlı)", text: $note)
                if let raw, let measured {
                    LabeledContent("Tahmin hatası", value: num((raw - measured) * 100 / measured) + " %")
                }
                if let adjusted {
                    LabeledContent("Kalibre tahmin", value: num(adjusted) + " " + f.unit.symbol)
                }
                Button(recorded ? "Ölçüm kaydedildi" : "Kalibrasyona kaydet") {
                    guard let raw, let measured else { return }
                    do {
                        try store.remember(PortionSample(code: f.id, unit: f.unit, estimate: raw, actual: measured, note: note))
                        recorded = true; notice = "Ölçüm kaydedildi. Günlüğe henüz eklenmedi."
                    } catch { notice = error.localizedDescription }
                }.disabled(recorded || raw == nil || measured == nil)
                if !samples.isEmpty {
                    DisclosureGroup("Ölçüm geçmişi · \(samples.count)") {
                        ForEach(samples) { s in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text("\(num(s.estimate)) → \(num(s.actual)) \(s.unit.symbol) · \(num(s.errorPercent)) %")
                                    Text(s.date.formatted() + " " + s.note).font(.caption)
                                }
                                Spacer()
                                Button(role: .destructive) { remove = s } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                            }
                        }
                    }
                }
            } header: { Text("Kalibrasyon · " + f.id) } footer: {
                Text("İlk tahmin korunur. Bu besin ve birim için gerçek ölçüm / ilk tahmin oranlarının medyanı kullanılır. Az ölçümle sonuç belirsizdir. Gerçek ölçüm her zaman önceliklidir.")
            }
            Section("Öğün taslağı") {
                DatePicker("Tüketim", selection: $date, displayedComponents: [.date, .hourAndMinute])
                if let amount {
                    let label = measured != nil ? "Ölçülen" : (adjusted != nil ? "Kalibre" : "Tahmini")
                    LabeledContent(label, value: num(amount) + " " + f.unit.symbol)
                    Text(JournalStyle.metric(f.nutrition(for: amount).kcal, missing: f.missing.contains("kcal")) + " kcal")
                }
                Button("Taslağa ekle") {
                    guard let amount else { return }
                    queue.append(DiaryEntry(date: date, food: f, amount: amount))
                    reset(); food = nil
                }.disabled(amount == nil)
            }
        }.disabled(running)
    }

    private func amountField(_ label: String, _ binding: Binding<String>, _ f: Food) -> some View {
        LabeledContent(label + " (" + f.unit.symbol + ")") {
            TextField("—", text: binding).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .onChange(of: binding.wrappedValue) { _, _ in recorded = false }
        }
    }
    private var basket: some View {
        Section("Taslak · \(queue.count)") {
            ForEach(queue) { e in
                Text(e.food.name + " · " + num(e.amount) + " " + e.food.unit.symbol)
            }.onDelete { queue.remove(atOffsets: $0) }
            Button("Önizle ve günlüğe aktar") { preview = true }
        }
    }
    private func loadModel() {
        model = provider.flatMap { UserDefaults.standard.string(forKey: "api.model." + $0.id) } ?? ""
    }
    private func reset() {
        prompt = ""; history = []; estimate = ""; actual = ""; note = ""
        recorded = false; notice = ""; imageItem = nil; photo = nil
    }
    private func preparePhoto() async {
        photo = nil
        guard let item = imageItem else { photoBusy = false; return }
        photoBusy = true
        defer { if !Task.isCancelled { photoBusy = false } }
        guard let bytes = try? await item.loadTransferable(type: Data.self), !Task.isCancelled,
              let src = CGImageSourceCreateWithData(bytes as CFData, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1536
              ] as CFDictionary), let jpg = UIImage(cgImage: thumb).jpegData(compressionQuality: 0.82) else {
            if !Task.isCancelled { notice = "Fotoğraf okunamadı." }
            return
        }
        photo = jpg
    }
    private func ask() {
        guard let api = provider, !model.isEmpty else { notice = "Önce üstten API ve model seç."; return }
        guard let key = api.auth == .none ? Optional("") : (try? KeyStore(provider: api).read()) else {
            notice = "API ayarlarından anahtarı kaydet."; return
        }
        let question = prompt.isEmpty ? "Fotoğraftaki besini ve porsiyonu tahmin et." : prompt
        var context = "Türkçe yanıtla. Besin ve porsiyon sorularında belirsizliği belirt. Kullanıcının düzeltmesi önceliklidir. Kod uydurma."
        if let f = food {
            context += "\nSeçili besin \(f.id) \(f.name) \(f.status). \(f.unit.basis) \(f.unit.symbol) için katalog: "
            context += f.extra.sorted { $0.key < $1.key }.map { $0.key + "=" + ($0.value.isEmpty ? "bilinmiyor" : $0.value) }.joined(separator: ", ")
            context += "\nPorsiyon tahmini istenirse yalnız bu besinin \(f.unit.symbol) cinsinden orta tahminini son satırda TAHMIN=123.45 biçiminde yaz. Veri yetersizse soru sor."
        }
        for pair in history.suffix(6) { context += "\nKullanıcı: \(pair.question)\nAsistan: \(pair.reply)" }
        context += "\nKullanıcı: " + question
        let image = photo
        let chosen = model
        running = true; notice = ""
        task = Task { @MainActor in
            defer { running = false }
            do {
                let result = try await api.send(key: key, question: (chosen, context), photo: image)
                try Task.checkCancellation()
                guard let answer = result.first else { throw AIProvider.Failure.response }
                history.append(Exchange(question: question, reply: answer))
                prompt = ""; imageItem = nil; photo = nil
                if food != nil && estimate.isEmpty, let n = PortionSample.prediction(answer) { estimate = num(n) }
            } catch let failure as AIProvider.Failure { notice = failure.localizedDescription }
            catch { if !Task.isCancelled { notice = "İstek tamamlanamadı. Bağlantıyı ve modelin görsel desteğini kontrol et." } }
        }
    }
}
