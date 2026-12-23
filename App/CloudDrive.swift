import Foundation

enum CloudDrive {
    static let identifier = "iCloud.com.zihnicankabukcu.integralnutrition"
    enum Issue: LocalizedError {
        case offline, account, conflict, damaged
        var errorDescription: String? {
            switch self {
            case .offline: return "iCloud Drive kullanılamıyor. Kayıtlar cihazda bekliyor."
            case .account: return "iCloud hesabı değişti. Eşitlemek için önceki hesaba dön."
            case .conflict: return "iCloud dosyasında sürüm çakışması var. Dosyanın üzerine yazılmadı."
            case .damaged: return "iCloud dosyası okunamadı. Dosyanın üzerine yazılmadı."
            }
        }
    }

    static func checkAccount() throws {
        guard let token = FileManager.default.ubiquityIdentityToken else { throw Issue.offline }
        let key = "IntegralDriveOwner"
        if let saved = UserDefaults.standard.data(forKey: key) {
            guard let owner = try NSKeyedUnarchiver.unarchiveTopLevelObjectWithData(saved) as? NSObject,
                  owner.isEqual(token) else { throw Issue.account }
        } else {
            let data = try NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: false)
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    // Keep the writer identity local so restoring a backup cannot clone it.
    private static func writerID() throws -> UUID {
        let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var url = folder.appendingPathComponent("DriveWriter")
        if FileManager.default.fileExists(atPath: url.path) {
            return try JSONDecoder().decode(UUID.self, from: Data(contentsOf: url))
        }
        let id = UUID()
        try JSONEncoder().encode(id).write(to: url, options: .atomic)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try url.setResourceValues(flags)
        return id
    }

    static func exchange(_ local: Replica) throws -> (Replica, String) {
        let fm = FileManager.default
        try checkAccount()
        guard let root = fm.url(forUbiquityContainerIdentifier: identifier) else { throw Issue.offline }
        let directory = root.appendingPathComponent("Documents", isDirectory: true)
        try checkAccount()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let device = try writerID()
        let own = directory.appendingPathComponent("Integral-\(device.uuidString).json")
        var merged = local
        var waiting = false
        var blocked = false
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for file in files {
            var name = file.lastPathComponent
            let placeholder = name.hasPrefix(".") && name.hasSuffix(".icloud")
            if placeholder { name = String(name.dropFirst().dropLast(7)) }
            guard name.hasPrefix("Integral-"), name.hasSuffix(".json"),
                  UUID(uuidString: String(name.dropFirst(9).dropLast(5))) != nil else { continue }
            let url = directory.appendingPathComponent(name)
            if placeholder || (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus) != .current {
                try fm.startDownloadingUbiquitousItem(at: url)
                waiting = true
                if name == own.lastPathComponent { blocked = true }
                continue
            }
            if name == own.lastPathComponent { continue }
            var error: NSError?
            var outcome: Result<Replica, Error>?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { target in
                outcome = Result { try read(target) }
            }
            if let error { throw error }
            guard let outcome else { throw Issue.damaged }
            try merged.merge(outcome.get())
        }

        // Re-read our file under the same exclusive coordination as the atomic write.
        if !blocked {
            var error: NSError?
            var outcome: Result<Replica, Error>?
            NSFileCoordinator().coordinate(writingItemAt: own, options: [], error: &error) { target in
                outcome = Result {
                    try checkAccount()
                    var next = merged
                    if fm.fileExists(atPath: target.path) {
                        let previous = try read(target)
                        try next.merge(previous)
                        if previous == next { return next }
                    }
                    let bytes = try JSONEncoder().encode(next.validated())
                    try checkAccount()
                    try bytes.write(to: target, options: .atomic)
                    return next
                }
            }
            if let error { throw error }
            guard let outcome else { throw Issue.damaged }
            merged = try outcome.get()
        }
        try checkAccount()
        if waiting { return (merged, "iCloud dosyaları indiriliyor. Tekrar denenecek.") }
        let state = try own.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey])
        if let error = state.ubiquitousItemUploadingError { throw error }
        return (merged, state.ubiquitousItemIsUploaded == true ? "Bu cihazın dosyası iCloud’a yüklendi." : "iCloud Drive’a yazıldı. Yükleme bekleniyor.")
    }

    private static func read(_ url: URL) throws -> Replica {
        try checkAccount()
        let meta = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .ubiquitousItemHasUnresolvedConflictsKey])
        guard meta.isRegularFile == true, meta.isSymbolicLink != true else { throw Issue.damaged }
        guard meta.ubiquitousItemHasUnresolvedConflicts != true else { throw Issue.conflict }
        do { return try JSONDecoder().decode(Replica.self, from: Data(contentsOf: url)).validated() }
        catch { throw Issue.damaged }
    }
}
