import SwiftUI
import Security

private struct KeyStore {
    let provider: AIProvider
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.zihnicankabukcu.integralnutrition.provider",
         kSecAttrAccount as String: provider.id]
    }

    func read() throws -> String? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let code = SecItemCopyMatching(q as CFDictionary, &item)
        if code == errSecItemNotFound { return nil }
        guard code == errSecSuccess, let bytes = item as? Data,
              let key = String(data: bytes, encoding: .utf8) else { throw AIProvider.Failure.key }
        return key
    }

    func save(_ key: String) throws {
        _ = try provider.request(key: key)
        let attributes: [String: Any] = [
            kSecValueData as String: Data(key.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var code = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if code == errSecItemNotFound {
            code = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard code == errSecSuccess else { throw AIProvider.Failure.key }
    }

    func delete() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw AIProvider.Failure.key }
    }
}

struct APISettings: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("api.active") private var active = AIProvider.openai.rawValue
    var body: some View {
        NavigationStack {
            let provider = AIProvider(rawValue: active) ?? .openai
            ProviderForm(provider: provider, active: $active)
                .id(provider.id)
                .navigationTitle("Yapay zekâ API")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Bitti") { dismiss() }
                    }
                }
        }
    }
}

private struct ProviderForm: View {
    let provider: AIProvider
    @Binding var active: String
    @State private var draft = ""
    @State private var configured = false
    @State private var model = ""
    @State private var models: [String] = []
    @State private var prompt = ""
    @State private var answer = ""
    @State private var status = ""
    @State private var busy = false
    @State private var deleting = false
    @State private var task: Task<Void, Never>?

    private var store: KeyStore { KeyStore(provider: provider) }
    private var modelKey: String { "api.model." + provider.id }
    private var ready: Bool { configured && draft.isEmpty && !busy }
    private var selected: String { model.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var message: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Form {
            Section {
                Picker("Sağlayıcı", selection: $active) {
                    ForEach(AIProvider.allCases) { p in Text(p.rawValue).tag(p.rawValue) }
                }
                .disabled(busy)
                Text(verbatim: provider.id).font(.footnote).foregroundStyle(.secondary)
                SecureField(configured ? "Yeni API anahtarı" : "API anahtarı", text: $draft)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                Button(configured ? "Anahtarı güncelle" : "Anahtarı kaydet") {
                    do {
                        try store.save(draft.trimmingCharacters(in: .whitespacesAndNewlines))
                        draft = ""
                        configured = true
                        models = []
                        status = "Anahtar kaydedildi. Bağlantıyı sınayabilirsin."
                    } catch { status = "Anahtar kaydedilemedi. Biçimini ve cihaz kilidini kontrol et." }
                }.disabled(draft.isEmpty || busy)
                if configured {
                    Button("Kayıtlı anahtarı sil", role: .destructive) { deleting = true }.disabled(busy)
                }
            } header: {
                Label(configured ? "Anahtar kayıtlı" : "Bağlantı", systemImage: configured ? "lock.fill" : "key")
            } footer: {
                Text("Her sağlayıcının anahtarı bu cihazın Anahtar Zinciri’nde ayrı saklanır. Kaydetmeden sağlayıcı değiştirirsen girdiğin anahtar temizlenir.")
            }
            Section("Model") {
                Button("Bağlantıyı sına ve modelleri getir") { run(listing: true) }.disabled(!ready)
                if !models.isEmpty {
                    Picker("Listeden seç", selection: $model) {
                        if !models.contains(model) { Text(model.isEmpty ? "Model seç" : model).tag(model) }
                        ForEach(models, id: \.self) { name in Text(verbatim: name).tag(name) }
                    }.disabled(busy)
                }
                TextField("Model kimliğini elle gir", text: $model)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .disabled(busy)
                    .onChange(of: model) { _, value in
                        UserDefaults.standard.set(value.trimmingCharacters(in: .whitespacesAndNewlines), forKey: modelKey)
                    }
            }
            Section {
                TextField("Beslenme hakkında bir soru yaz", text: $prompt, axis: .vertical)
                    .lineLimit(2...8).disabled(busy)
                Button("\(provider.rawValue) ile sor") { run(listing: false) }
                    .disabled(!ready || selected.isEmpty || message.isEmpty)
            } header: { Text("Tek soru") } footer: {
                Text("Yalnızca yazdığın soru seçilen sağlayıcıya gönderilir. Günlük, katalog ve önceki yanıtlar eklenmez. API kullanımı ücretli olabilir.")
            }
            if busy { ProgressView("Yanıt bekleniyor…") }
            if !status.isEmpty { Text(status).font(.callout) }
            if !answer.isEmpty {
                Section("Yanıt") { Text(verbatim: answer).textSelection(.enabled) }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            model = UserDefaults.standard.string(forKey: modelKey) ?? ""
            do { configured = try store.read() != nil }
            catch { status = "Anahtar Zinciri okunamadı." }
        }
        .onDisappear { task?.cancel(); draft = "" }
        .confirmationDialog("Bu cihazdaki \(provider.rawValue) anahtarı silinsin mi?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Anahtarı sil", role: .destructive) {
                do {
                    try store.delete()
                    configured = false
                    draft = ""
                    models = []
                    status = "Anahtar bu cihazdan silindi."
                } catch { status = "Anahtar silinemedi." }
            }
            Button("Vazgeç", role: .cancel) {}
        }
    }

    private func run(listing: Bool) {
        guard ready, let key = try? store.read() else { status = "Kayıtlı anahtar okunamadı."; return }
        let question = (model: selected, text: message)
        status = ""
        busy = true
        if !listing { answer = "" }
        task = Task { @MainActor in
            defer { busy = false }
            do {
                let values = try await provider.send(key: key, question: listing ? nil : question)
                try Task.checkCancellation()
                if listing {
                    models = values
                    status = "Model listesi alındı. \(values.count) model döndü. Metin destekleyen bir model seç."
                } else { answer = values.first ?? "" }
            } catch let failure as AIProvider.Failure {
                status = failure.localizedDescription
            } catch {
                if !Task.isCancelled { status = "Bağlantı kurulamadı. İnternet erişimini kontrol et." }
            }
        }
    }
}
