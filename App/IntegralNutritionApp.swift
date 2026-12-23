import SwiftUI

@main
struct IntegralNutritionApp: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var store = DiaryStore()
    var body: some Scene {
        WindowGroup {
            DashboardView()
                .environmentObject(store)
                .task(id: phase) {
                    guard phase == .active else { return }
                    while !Task.isCancelled {
                        store.syncDrive()
                        do { try await Task.sleep(for: .seconds(45)) } catch { return }
                    }
                }
                .overlay {
                    if store.importing {
                        ProgressView("Besinler okunuyor…")
                            .padding(22)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                    }
                }
                .alert("İşlem tamamlanamadı", isPresented: Binding(get: { store.errorMessage != nil },
                    set: { if !$0 { store.errorMessage = nil } })) {
                    Button("Tamam") { store.errorMessage = nil }
                } message: { Text(store.errorMessage ?? "") }
                .alert("Besin listesi", isPresented: Binding(get: { store.importSummary != nil },
                    set: { if !$0 { store.importSummary = nil } })) {
                    Button("Tamam") { store.importSummary = nil }
                } message: { Text(store.importSummary ?? "") }
        }
    }
}
