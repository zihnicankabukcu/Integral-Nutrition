import Foundation
import SQLite3

/// Reads a complete, validated snapshot. The caller only replaces its catalogue on success.
enum Catalogue {
    private struct Problem: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    private static let maxBytes = 16 * 1024 * 1024
    private static let maxCell = 16 * 1024
    private static let maxRows = 20_000
    private static let maxCols = 128
    private static let invalidHeader = Problem(
        "Başlıklar tanınmadı. G kodu, besin adı ve en az bir besin değeri sütunu gerekli."
    )

    static func read(_ url: URL) throws -> [Food] {
        guard url.isFileURL else { throw Problem("Yerel bir veri bankası dosyası seçin.") }
        var current = url
        current.removeAllCachedResourceValues()
        let info = try current.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true, let size = info.fileSize, size > 0, size <= maxBytes else {
            throw Problem("Veri bankası boş veya 16 MB sınırından büyük.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        // Darwin may return a short read even when more bytes are available.
        var data = Data()
        data.reserveCapacity(min(size, 64 * 1024))
        while data.count < maxBytes + 1 {
            let limit = min(64 * 1024, maxBytes + 1 - data.count)
            guard let chunk = try handle.read(upToCount: limit), !chunk.isEmpty else { break }
            data.append(chunk)
            if data.count >= 16 && data.starts(with: "SQLite format 3\0".utf8) {
                return try readDatabase(url)
            }
        }
        guard data.count == size else { throw Problem("Dosya boyutu okuma sırasında değişti. Lütfen tekrar deneyin.") }
        guard !data.contains(0), var text = String(data: data, encoding: .utf8) else {
            throw Problem("UTF-8 metin (TXT, TSV, CSV) veya SQLite dosyası seçin.")
        }
        if text.first == "\u{feff}" { text.removeFirst() }
        let separator = try delimiter(in: text)
        var table = Table()
        try parse(text, separator: separator) { row, index in
            try table.consume(row, number: index)
        }
        return try table.finish()
    }

    /// Match headings without Turkish case, punctuation or diacritic differences.
    private static func words(_ text: String) -> [String] {
        let folded = text.replacingOccurrences(of: "İ", with: "I")
            .folding(options: [.diacriticInsensitive, .caseInsensitive],
                                  locale: Locale(identifier: "en_US_POSIX")).lowercased()
            .replacingOccurrences(of: "ı", with: "i")
        return folded.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    private static func key(for raw: String) -> String? {
        let parts = words(raw)
        let label = parts.joined()
        switch label {
        case "g", "gkodu", "gkod", "gcode", "kod", "kodu", "id", "gid", "code", "foodid",
             "foodcode", "besinkodu", "besinkod", "gidakodu", "gidakod", "yemekkodu", "urunkodu",
             "gidano", "besinid", "gidaid", "yemekid", "gnumarasi", "gkodugxxxxx":
            return "id"
        case "yemekadiveriler", "ad", "adi", "isim", "ismi", "name", "nametr", "food", "foodname", "foodnametr",
             "besin", "besinadi", "besinismi", "gida", "gidaadi", "gidaismi", "yemek", "yemekadi",
             "yemekismi", "urun", "urunadi", "urunismi", "gidaismiaciklama", "besinadiaciklama":
            return "name"
        case "durum": return "status"
        case "kategori", "kategoriadi", "category", "categoryname", "tur", "type", "grup",
             "grubu", "besingrubu", "gidagrubu", "besinkategorisi", "foodgroup", "foodcategory":
            return "category"
        case "birim", "birimi", "unit", "units", "baseunit", "basis", "baz", "degerbaz",
             "besindegeribazi", "referansbirimi", "olcubirimi", "miktarbirimi", "servingunit",
             "porsiyonbirimi", "porsiyon", "referans", "per", "calculationbasis", "hesaplamabazi":
            return "unit"
        default: break
        }
        let ignored: Set<String> = ["per", "100", "100g", "100gr", "100ml", "g", "gr", "gram",
                                     "grams", "ml", "basina", "bazinda", "icin", "degeri", "deger"]
        let nutrient = parts.filter { !ignored.contains($0) }.joined()
        switch nutrient {
        case "kalori", "enerji", "kcal", "calories", "energy", "calorie", "kilokalori",
             "enerjikcal", "kalorikcal", "energykcal", "calorieskcal", "kcal100g", "kkal":
            return "kcal"
        case "protein", "proteinler", "proteins", "toplamprotein", "totalprotein": return "protein"
        case "karbonhidrat", "karbonhidratlar", "karbohidrat", "karb", "kh", "carbs", "carb",
             "carbohydrates", "carbohydrate", "totalcarbohydrate", "totalcarbohydrates", "toplamkarbonhidrat":
            return "carbs"
        case "yag", "yaglar", "toplamyag", "lipid", "lipit", "fat", "fats", "totalfat", "totallipid":
            return "fat"
        case "lif", "diyetlifi", "diyetlif", "posalif", "lifposa", "toplamlif", "posa", "besinlifi",
             "fiber", "fibre", "dietaryfiber", "dietaryfibre", "totalfiber":
            return "fiber"
        default: return nil
        }
    }

    private static func basis(_ raw: String) -> FoodUnit? {
        let tokens = Set(words(raw))
        if !tokens.isDisjoint(with: ["kapsul", "capsule", "tablet", "adet", "piece", "pcs", "biradet",
                                     "1adet", "1kapsul", "1tablet", "capsules"]) { return .piece }
        if !tokens.isDisjoint(with: ["ml", "100ml", "mililitre", "milliliter", "millilitre"]) { return .milliliter }
        if !tokens.isDisjoint(with: ["g", "100g", "100gr", "gr", "gram", "grams"]) { return .gram }
        return nil
    }

    private struct Header {
        let labels: [String]
        let columns: [String: Int]
        let defaultUnit: FoodUnit?
        var score: Int { columns.count }
        static let macros = ["kcal", "protein", "carbs", "fat", "fiber"]

        init?(_ row: [String]) throws {
            guard row.count >= 3, row.count <= maxCols else { return nil }
            var names = [String]()
            var used = Set<String>()
            var mapping = [String: Int]()
            var duplicates = Set<String>()
            var basisUnits = Set<FoodUnit>()
            for (i, label) in row.enumerated() {
                let base = label.isEmpty ? "Sütun \(i + 1)" : label
                var unique = base
                var counter = 2
                while !used.insert(unique).inserted {
                    unique = "\(base) (\(counter))"
                    counter += 1
                }
                names.append(unique)
                guard let key = Catalogue.key(for: label) else { continue }
                if let previous = mapping[key] {
                    // An integer SQLite primary key is often next to the actual G code.
                    let fallbackTitles = ["id", "foodid", "gidaid", "besinid", "yemekid", "g"]
                    if key == "id" {
                        let oldGeneric = fallbackTitles.contains(Catalogue.words(row[previous]).joined())
                        let newGeneric = fallbackTitles.contains(Catalogue.words(label).joined())
                        if newGeneric && !oldGeneric { continue }
                        if oldGeneric && !newGeneric { mapping[key] = i; continue }
                    }
                    if key == "category" { continue }
                    duplicates.insert(key)
                }
                mapping[key] = i
                if Self.macros.contains(key) {
                    let words = Set(Catalogue.words(label))
                    if words.contains("100") || !words.isDisjoint(with: ["100g", "100gr", "100ml"]) {
                        if let u = Catalogue.basis(label) { basisUnits.insert(u) }
                    }
                }
            }
            guard mapping["id"] != nil, mapping["name"] != nil,
                  Self.macros.contains(where: { mapping[$0] != nil }) else { return nil }
            guard duplicates.isEmpty else {
                throw Problem("Aynı anlama gelen birden çok başlık var. Kod, ad, birim ve her besin değeri tek sütunda olmalı.")
            }
            guard basisUnits.count <= 1 else { throw Problem("Başlıklardaki 100 g ve 100 ml birimleri çelişiyor.") }
            labels = names
            columns = mapping
            defaultUnit = basisUnits.first
        }

        func food(_ row: [String], number: Int) throws -> Food {
            guard row.count == labels.count else {
                throw Problem("\(number). satırda \(labels.count) yerine \(row.count) sütun bulundu.")
            }
            func field(_ key: String) -> String {
                guard let i = columns[key] else { return "" }
                return row[i].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let code = field("id").uppercased()
            guard code.utf8.count == 6, code.first == "G",
                  code.utf8.dropFirst().allSatisfy({ (48...57).contains($0) }) else {
                throw Problem("\(number). satırdaki besin kodu G00001 biçiminde olmalı.")
            }
            let name = field("name")
            guard !name.isEmpty else { throw Problem("\(code) için besin adı eksik.") }
            let unitText = field("unit")
            let category = field("category")
            let unit: FoodUnit
            if !unitText.isEmpty && !["-", "—", "–"].contains(unitText) {
                guard let parsed = Catalogue.basis(unitText) else {
                    throw Problem("\(code) için birimi kontrol edin. Gram, ml, adet veya kapsül olmalı.")
                }
                unit = parsed
            } else if Catalogue.words(field("status")).contains("bazinda"),
                      let override = Catalogue.basis(field("status")) {
                unit = override
            } else if let basisUnit = Catalogue.basis(category) {
                unit = basisUnit
            } else if Catalogue.words(name).contains("bazinda"), let basisUnit = Catalogue.basis(name) {
                unit = basisUnit
            } else if !Set(Catalogue.words(category)).isDisjoint(with: ["icecek", "icecekler", "sivi", "sivilar", "beverages", "drinks"]) {
                unit = .milliliter
            } else {
                unit = defaultUnit ?? .gram
            }
            var missing = Set<String>()
            func value(_ key: String) throws -> Double {
                var raw = field(key)
                if ["", "-", "—", "–", "?", "n/a", "na", "null", "bilinmiyor", "yok"].contains(raw.lowercased()) {
                    missing.insert(key)
                    return 0
                }
                if let comma = raw.lastIndex(of: ","), let point = raw.lastIndex(of: ".") {
                    let commaDecimal = comma > point
                    let group: Character = commaDecimal ? "." : ","
                    let decimal: Character = commaDecimal ? "," : "."
                    let parts = raw.split(separator: decimal, omittingEmptySubsequences: false)
                    let groups = parts[0].split(separator: group, omittingEmptySubsequences: false)
                    guard parts.count == 2, groups.count > 1, (1...3).contains(groups[0].count),
                          groups.dropFirst().allSatisfy({ $0.count == 3 && $0.allSatisfy(\.isNumber) }) else {
                        throw Problem("\(code) kaydında sayı biçimi geçersiz: \(raw.prefix(30))")
                    }
                    raw = groups.map(String.init).joined() + "." + String(parts[1])
                } else {
                    raw = raw.replacingOccurrences(of: ",", with: ".")
                }
                guard let n = Double(raw), n.isFinite, n >= 0, n <= 1_000_000 else {
                    let label = columns[key].map { labels[$0] } ?? key
                    throw Problem("\(code) için “\(label)” sayısal ve negatif olmayan bir değer olmalı.")
                }
                return n
            }
            let nutrients = try Nutrients(kcal: value("kcal"), protein: value("protein"),
                                          carbs: value("carbs"), fat: value("fat"), fiber: value("fiber"))
            var item = Food(id: code, name: name, unit: unit, nutrients: nutrients)
            item.extra = Dictionary(uniqueKeysWithValues: zip(labels, row))
            item.missing = missing
            return item
        }
    }

    private struct Table {
        var header: Header?
        var ids = Set<String>()
        var foods: [Food] = []
        var cells = 0
        var bytes = 0
        mutating func consume(_ row: [String], number: Int) throws {
            if row.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { return }
            if header == nil {
                guard number <= 32 else { throw invalidHeader }
                header = try Header(row)
                return
            }
            cells += row.count
            bytes += row.reduce(0) { $0 + $1.utf8.count }
            guard foods.count < maxRows, cells <= 600_000, bytes <= maxBytes else {
                throw Problem("Veri bankası çok büyük. En fazla 20.000 besin ve 600.000 hücre destekleniyor.")
            }
            guard let header else { throw invalidHeader }
            let item = try header.food(row, number: number)
            guard ids.insert(item.id).inserted else { throw Problem("Tekrarlanan besin kodu: \(item.id).") }
            foods.append(item)
        }
        func finish() throws -> [Food] {
            guard header != nil else { throw invalidHeader }
            guard !foods.isEmpty else { throw Problem("Veri bankasında besin kaydı yok.") }
            return foods
        }
    }

    private static func delimiter(in text: String) throws -> UInt8 {
        for line in text.split(maxSplits: 32, omittingEmptySubsequences: false, whereSeparator: \.isNewline).prefix(32) {
            guard line.utf8.count <= 65_536 else { throw invalidHeader }
            for (character, byte) in [("\t", UInt8(9)), (";", UInt8(59)), (",", UInt8(44))] {
                guard line.contains(character) else { continue }
                let fields = String(line).components(separatedBy: character)
                if try Header(fields) != nil { return byte }
            }
        }
        throw invalidHeader
    }

    /// Parses quoted delimiters, embedded line breaks, doubled quotes, CRLF and trailing empty cells.
    private static func parse(_ text: String, separator: UInt8, emit: ([String], Int) throws -> Void) throws {
        let bytes = Array(text.utf8)
        var row: [String] = []
        var cell = [UInt8]()
        var quoted = false
        var closedQuote = false
        var number = 1
        func endCell() throws {
            guard row.count < maxCols else { throw Problem("\(number). satırda 128’den fazla sütun var.") }
            row.append(String(decoding: cell, as: UTF8.self))
            cell.removeAll(keepingCapacity: true)
            closedQuote = false
        }
        func endRow() throws {
            try endCell()
            try emit(row, number)
            row.removeAll(keepingCapacity: true)
            number += 1
        }
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            i += 1
            if quoted {
                if b == 34 {
                    if i < bytes.count && bytes[i] == 34 {
                        cell.append(34)
                        i += 1
                    } else {
                        quoted = false
                        closedQuote = true
                    }
                } else {
                    cell.append(b)
                }
            } else if b == separator {
                try endCell()
            } else if b == 13 || b == 10 {
                if b == 13 && i < bytes.count && bytes[i] == 10 { i += 1 }
                try endRow()
            } else if closedQuote {
                guard b == 32 else { throw Problem("\(number). satırda tırnak sonrası ayırıcı bekleniyor.") }
            } else if cell.isEmpty && b == 34 {
                quoted = true
            } else {
                cell.append(b)
            }
            guard cell.count <= maxCell else { throw Problem("\(number). satırda 16 KB sınırını aşan hücre var.") }
        }
        guard !quoted else { throw Problem("\(number). satırda kapanmamış tırnak var.") }
        if !row.isEmpty || !cell.isEmpty || closedQuote { try endRow() }
    }

    private static let dbError = Problem("SQLite veri bankası okunamadı. Geçerli, tek dosyalı bir dışa aktarım seçin.")

    /// Open a read-only exported database without creating sidecars or running SQL supplied by the file.
    private static func readDatabase(_ url: URL) throws -> [Food] {
        guard var parts = URLComponents(url: url.standardizedFileURL, resolvingAgainstBaseURL: true) else { throw dbError }
        parts.query = "mode=ro&immutable=1"
        parts.fragment = nil
        guard let uri = parts.string else { throw dbError }
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(uri, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        defer { if let handle { sqlite3_close(handle) } }
        guard status == SQLITE_OK, let db = handle else { throw dbError }
        sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 2 * 1024 * 1024)
        sqlite3_limit(db, SQLITE_LIMIT_COLUMN, Int32(maxCols))
        sqlite3_limit(db, SQLITE_LIMIT_ATTACHED, 0)
        sqlite3_limit(db, SQLITE_LIMIT_EXPR_DEPTH, 64)
        guard sqlite3_exec(db, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON;", nil, nil, nil) == SQLITE_OK else {
            throw dbError
        }
        func query(_ sql: String) throws -> OpaquePointer {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw dbError }
            return stmt
        }
        func dataCell(_ stmt: OpaquePointer, _ col: Int32) throws -> String {
            if sqlite3_column_type(stmt, col) == SQLITE_NULL { return "" }
            guard sqlite3_column_type(stmt, col) != SQLITE_BLOB, let ptr = sqlite3_column_text(stmt, col) else {
                throw Problem("SQLite besin tablosunda desteklenmeyen ikili veri var.")
            }
            let count = Int(sqlite3_column_bytes(stmt, col))
            guard count <= maxCell,
                  let text = String(bytes: UnsafeBufferPointer(start: ptr, count: count), encoding: .utf8),
                  !text.utf8.contains(0) else { throw dbError }
            return text
        }
        func advance(_ stmt: OpaquePointer) throws -> Bool {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: return true
            case SQLITE_DONE: return false
            default: throw dbError
            }
        }
        let list = try query("PRAGMA main.table_list")
        defer { sqlite3_finalize(list) }
        var selected: (sql: String, header: Header)?
        var tied = false
        var tables = 0
        while try advance(list) {
            tables += 1
            guard tables <= 256 else { throw dbError }
            guard try dataCell(list, 2) == "table" else { continue }
            let name = try dataCell(list, 1)
            guard !name.lowercased().hasPrefix("sqlite_") else { continue }
            let escaped = name.replacingOccurrences(of: "\"", with: "\"\"")
            let sql = "SELECT * FROM main.\"\(escaped)\" LIMIT \(maxRows + 1)"
            let stmt = try query(sql)
            defer { sqlite3_finalize(stmt) }
            var labels = [String]()
            for j in 0..<sqlite3_column_count(stmt) {
                guard let p = sqlite3_column_name(stmt, j), let label = String(validatingUTF8: p) else { throw dbError }
                labels.append(label)
            }
            guard let header = try Header(labels) else { continue }
            if let prior = selected, prior.header.score >= header.score {
                if prior.header.score == header.score { tied = true }
                continue
            }
            selected = (sql, header)
            tied = false
        }
        guard let selected else { throw invalidHeader }
        guard !tied else { throw Problem("Birden fazla besin tablosu bulundu. Tek tabloyu dışa aktarın.") }
        let reader = try query(selected.sql)
        defer { sqlite3_finalize(reader) }
        var table = Table(header: selected.header)
        var index = 0
        while try advance(reader) {
            index += 1
            guard index <= maxRows else { throw Problem("En fazla 20.000 besin destekleniyor.") }
            var row = [String]()
            for j in 0..<sqlite3_column_count(reader) { row.append(try dataCell(reader, j)) }
            try table.consume(row, number: index)
        }
        return try table.finish()
    }
}
