import Foundation
import SQLite3

let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: temp) }
let csv = temp.appendingPathComponent("katalog.txt")
let fixture = "\u{feff}KOD;BESİN ADI;KATEGORİ;KALORİ (kcal);PROTEİN (g);KARBONHİDRAT;YAĞ;LİF;Not\r\nG00001;\"Test; elmalı\";Yiyecek;208,7;2;30;8;;\r\nG00002;Test;1 KAPSÜL BAZINDA;3;0;0;0;0;x"
try fixture.write(to: csv, atomically: true, encoding: .utf8)
let foods = try Catalogue.read(csv)
precondition(foods.count == 2)
precondition(foods[0].name == "Test; elmalı" && foods[0].missing == ["fiber"] && foods[0].extra["Not"] == "")
precondition(foods[0].nutrition(for: 50).kcal == 104.35)
precondition(foods[1].unit == .piece && foods[1].nutrition(for: 2).kcal == 6)
precondition(Food.normalize("YAĞSIZ ÇİĞ Şişli") == "yagsiz cig sisli")
for bad in [fixture.replacingOccurrences(of: "G00002", with: "G00001"),
            fixture.replacingOccurrences(of: "208,7", with: "-4"), "id,name,kcal\nG02001,incomplete"] {
    try bad.write(to: csv, atomically: true, encoding: .utf8)
    precondition((try? Catalogue.read(csv)) == nil)
}
let src = temp.appendingPathComponent("base.sqlite")
var handle: OpaquePointer?
precondition(sqlite3_open(src.path, &handle) == SQLITE_OK)
precondition(sqlite3_exec(handle, "CREATE TABLE foods (id TEXT, name TEXT, unit TEXT, kcal REAL, protein_g REAL); INSERT INTO foods VALUES ('G02001','Test','ml',10,NULL);", nil, nil, nil) == SQLITE_OK)
sqlite3_close(handle)
let drink = try Catalogue.read(src)[0]
precondition(drink.unit == .milliliter && drink.missing.contains("protein"))
precondition(drink.nutrition(for: 250).kcal == 25)
var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(secondsFromGMT: 0)!
let epoch = Date(timeIntervalSince1970: 0)
var item = DiaryEntry(date: epoch, food: drink, amount: 12.5)
var manual = item
manual.food.id = UUID().uuidString
precondition(NumbersExport.text([manual, item], calendar: cal) == "01.01.1970 00:00\tG02001\t12,50")
let url = temp.appendingPathComponent("diary.sqlite")
do {
    let db = try JournalDatabase(at: url)
    try db.upsert(item)
    item.amount = 173.38
    try db.upsert(item)
    manual.amount = -1
    precondition((try? db.upsert(manual)) == nil)
    try db.replaceCatalog(foods)
}
let db = try JournalDatabase(at: url)
let saved = try db.entries()
let imported = try db.catalog()
precondition(saved == [item] && imported == foods)
try db.remove(item.id)
let remaining = try db.entries()
precondition(remaining.isEmpty)
let schema = ["ID", "BESİN ADI", "KATEGORİ", "ENERJİ (kcal)", "PROTEİN (g)", "KARBONHİDRAT", "YAĞ", "LİF"] + (1...34).map { "Other\($0)" }
var text = schema.joined(separator: "\t") + "\n"
for id in 1...2300 {
    let fields = [String(format: "G%05d", id), "Synthetic", "100 g", "1", "2", "3", "4", "5"] + Array(repeating: "", count: 34)
    text += fields.joined(separator: "\t") + "\n"
}
try text.write(to: csv, atomically: true, encoding: .utf8)
let generated = try Catalogue.read(csv)
precondition(generated.count == 2300 && generated.last?.id == "G02300" && generated.allSatisfy { $0.extra.count == 42 })
print("PASS: local diary, corrections, export, Turkish headers, units, invalid data, SQLite and synthetic 2300 x 42 import")
for path in CommandLine.arguments.dropFirst() {
    let embedded = try Catalogue.read(URL(fileURLWithPath: path))
    precondition(embedded.count == 2300 && embedded.allSatisfy { $0.extra.count == 42 })
    let mapped = Dictionary(uniqueKeysWithValues: embedded.map { ($0.id, $0) })
    precondition((1...2300).allSatisfy { mapped[String(format: "G%05d", $0)] != nil })
    precondition(embedded.reduce(0) { $0 + $1.extra.values.filter { $0.isEmpty }.count } == 9888)
    precondition(mapped["G00099"]?.nutrients.protein == 30.94)
    precondition(mapped["G00099"]?.nutrition(for: 50).kcal == 79)
    precondition(mapped["G02001"]?.name == "SU")
    precondition(mapped["G01852"]?.unit == .piece && mapped["G01853"]?.unit == .piece)
    precondition(mapped["G01852"]?.missing.contains("kcal") == true)
    precondition(mapped["G01853"]?.status.contains("KAPSÜL") == true)
    print("Embedded catalog checked: \(embedded.count) records")
}

precondition(Set(AIProvider.allCases.map(\.id)).count == 6)
for provider in AIProvider.allCases {
    let key = "offline-test-only"
    let list = try provider.request(key: key)
    precondition(list.url?.scheme == "https" && list.url?.host == provider.id && list.url?.lastPathComponent == "models")
    precondition(list.httpBody == nil && list.url?.query == nil)
    let q = try provider.request(key: key, question: ("example", "Merhaba"))
    let claude = provider == .claude
    precondition(q.httpMethod == "POST" && q.url?.path.hasSuffix(claude ? "/messages" : "/chat/completions") == true)
    precondition(q.value(forHTTPHeaderField: claude ? "x-api-key" : "Authorization") == (claude ? key : "Bearer " + key))
    let body = try JSONSerialization.jsonObject(with: q.httpBody!) as! [String:Any]
    precondition(body.count == (claude ? 3 : 2) && body["model"] as? String == "example")
    precondition(body["messages"] as? [[String:String]] == [["role":"user","content":"Merhaba"]])
    let parsed = try provider.parse(Data(#"{"data":[{"id":"b"},{"id":"a"},{"id":"b"}]}"#.utf8), listing: true)
    precondition(parsed == ["a","b"])
    let answer = try provider.parse(Data((claude ? #"{"content":[{"text":"ok"}]}"# : #"{"choices":[{"message":{"content":"ok"}}]}"#).utf8), listing:false)
    precondition(answer == ["ok"])
    precondition((try? provider.request(key:"invalid\nkey")) == nil)
    precondition((try? provider.parse(Data(), listing:false)) == nil)
}
print("PASS: six provider request and response formats, offline")

for format in AIProvider.Format.allCases {
    for auth in AIProvider.Auth.allCases {
        let item = AIProvider.Profile(id: UUID(), name: "Özel", address: "https://example.org:8443/proxy/v1/" + format.path, format: format, auth: auth)
        let api = AIProvider(item)!
        let key = auth == .none ? "" : "test-only"
        let req = try api.request(key: key, question: ("test","hello"))
        let list = try api.request(key: key)
        precondition(req.url?.absoluteString == item.address)
        precondition(list.url?.absoluteString == "https://example.org:8443/proxy/v1/models")
        if auth == .none { precondition(req.value(forHTTPHeaderField: "Authorization") == nil) }
        else if auth != .bearer { precondition(req.value(forHTTPHeaderField: auth.rawValue) == key) }
        if format == .responses {
            let result = try api.parse(Data(#"{"output":[{"content":[{"text":"ok"}]}]}"#.utf8), listing: false)
            precondition(result == ["ok"])
        }
    }
}
for bad in ["http://example.org", "https://example.org?key=bad", "https://key@example.org", "https://example.org#test", "https://example.org/messages"] {
    precondition(AIProvider(.init(id: UUID(), name: "Test", address: bad, format: .chat, auth: .bearer)) == nil)
}
print("PASS: custom hosts, protocols, credentials and URL validation")

let pasted = "01.01.1970 00:00\tG02001\t12,50\r\n02.01.1970 23:59  g02001  14.25\n"
let importedBatch = MealBatch(pasted, foods: [drink], existing: [], calendar: cal)
precondition(importedBatch.items.map(\.amount) == [12.5,14.25] && importedBatch.errors.isEmpty)
let back = MealBatch(NumbersExport.text(importedBatch.items, calendar: cal), foods: [drink], existing: importedBatch.items, calendar: cal)
precondition(back.items.isEmpty && back.repeats == 2)
let repeated = MealBatch(pasted + pasted, foods: [drink], existing: [], calendar: cal, allowRepeats: true)
precondition(repeated.items.count == 4 && repeated.repeats == 2)
let malformed = MealBatch("31.02.2026 23:00 G02001 1\n01.01.2026 24:60 G02001 3\n01.01.2026 00:00 G99999 4\n01.01.2026 00:00 G02001 -1\nincomplete", foods: [drink], existing: [], calendar: cal)
precondition(malformed.errors.count == 5 && malformed.items.isEmpty)
let atomic = try JournalDatabase(at: temp.appendingPathComponent("atomic.sqlite"))
precondition((try? atomic.insertBatch([item, manual])) == nil)
let unchanged = try atomic.entries()
precondition(unchanged.isEmpty)
try atomic.insertBatch(importedBatch.items)
let persisted = try atomic.entries()
precondition(persisted.count == 2)
let example = PortionSample(code: drink.id, unit: drink.unit, estimate: 100, actual: 120, note: "test")
try atomic.addSample(example)
let readBack = try atomic.samples()
precondition(readBack.first?.id == example.id)
let ex2 = PortionSample(code: drink.id, unit: drink.unit, estimate: 100, actual: 80, note: "")
let other = PortionSample(code: "G99999", unit: drink.unit, estimate: 100, actual: 200, note: "")
precondition(PortionSample.adjusted(200, samples: [example,other], food: drink) == 240)
precondition(PortionSample.adjusted(200, samples: [example,ex2,other], food: drink) == 200)
precondition(PortionSample.prediction("Örnek\nTAHMIN=123,45") == 123.45)
try atomic.removeSample(example.id)
let forgotten = try atomic.samples()
precondition(forgotten.isEmpty)
for kind in AIProvider.Format.allCases {
    let service = AIProvider(.init(id: UUID(), name: "Unit", address: "https://example.org/v1", format: kind, auth: .none))!
    let imageRequest = try service.request(key: "", question: ("test","sample"), photo: Data([1,2,3]))
    let payload = try JSONSerialization.jsonObject(with: imageRequest.httpBody!) as! [String:Any]
    let messages = payload[kind == .responses ? "input" : "messages"] as! [[String:Any]]
    let parts = messages[0]["content"] as! [[String:Any]]
    precondition(parts.count == 2 && parts.last?["text"] as? String == "sample")
}
print("PASS: paste, duplicates, rollback, calibration persistence, image formats")

let leftDB = try JournalDatabase(at: temp.appendingPathComponent("left.sqlite"))
let rightDB = try JournalDatabase(at: temp.appendingPathComponent("right.sqlite"))
try leftDB.upsert(item)
try leftDB.addSample(example)
try rightDB.replaceCatalog(foods)
var otherEntry = item
otherEntry.id = UUID()
try rightDB.upsert(otherEntry)
var combined = try leftDB.replica()
try combined.merge(rightDB.replica())
_ = try leftDB.apply(combined)
_ = try rightDB.apply(combined)
let leftFoods = try leftDB.catalog()
let rightEntries = try rightDB.entries()
let rightSamples = try rightDB.samples()
precondition(leftFoods == foods && rightEntries.count == 2 && rightSamples.count == 1)
let oldCopy = try rightDB.replica()
try leftDB.remove(item.id)
try leftDB.removeSample(example.id)
otherEntry.amount = 222
try rightDB.upsert(otherEntry)
var merged = try leftDB.replica()
try merged.merge(rightDB.replica())
try merged.merge(oldCopy)
let wire = try JSONEncoder().encode(merged)
let restored = try JSONDecoder().decode(Replica.self, from: wire)
_ = try rightDB.apply(restored)
_ = try leftDB.apply(restored)
let finalLeft = try leftDB.entries()
let finalRight = try rightDB.entries()
let finalSamples = try rightDB.samples()
precondition(finalLeft == [otherEntry] && finalLeft == finalRight && finalSamples.isEmpty)
let lcopy = try leftDB.replica()
let rcopy = try rightDB.replica()
precondition(lcopy == rcopy)
let reapply = try rightDB.apply(oldCopy)
precondition(reapply.isEmpty)
var malformedReplica = merged
malformedReplica.values["j" + UUID().uuidString] = .init(stamp: 10, tie: "x", data: Data([0,1]))
precondition((try? leftDB.apply(malformedReplica)) == nil)
print("PASS: offline additions, shared catalog, edits, deletion, calibration, replay, corrupted file")
do {
    try leftDB.upsert(item)
    fatalError("A stale open editor restored a deleted row")
} catch JournalFailure.write { }

// Upgrade a database with the pre-Drive schema and no tracking metadata.
let priorURL = temp.appendingPathComponent("legacy.sqlite")
var legacy: OpaquePointer?
precondition(sqlite3_open(priorURL.path, &legacy) == SQLITE_OK)
func hexData<T: Encodable>(_ value: T) throws -> String {
    try JSONEncoder().encode(value).map { String(format: "%02x", $0) }.joined()
}
let legacySQL = """
CREATE TABLE journal (id TEXT PRIMARY KEY, entry BLOB NOT NULL);
CREATE TABLE portion_examples (id TEXT PRIMARY KEY, payload BLOB NOT NULL);
CREATE TABLE catalog (id INTEGER PRIMARY KEY, payload BLOB NOT NULL);
INSERT INTO journal VALUES('\(item.id.uuidString)',X'\(try hexData(item))');
INSERT INTO portion_examples VALUES('\(example.id.uuidString)',X'\(try hexData(example))');
INSERT INTO catalog VALUES(1,X'\(try hexData(foods))');
"""
precondition(sqlite3_exec(legacy, legacySQL, nil, nil, nil) == SQLITE_OK)
sqlite3_close(legacy)
let migrated = try JournalDatabase(at: priorURL).replica().validated()
let reopened = try JournalDatabase(at: priorURL).replica()
precondition(migrated == reopened && migrated.values.count == 3)
print("PASS: legacy diary, calibration and catalog migration, stale editor rejection")

var tea = item
tea.food.extra["KAFEİN (g/100 g)"] = "0,02"
tea.food.extra["ŞEKER (g/100 g)"] = "1.5"
tea.amount = 400
precondition(HealthField.caffeine.value(tea) == 0.08 && HealthField.sugar.value(tea) == 6)
precondition(HealthField.water.value(tea) == nil && HealthField.protein.value(tea) == nil)
let keyBefore = HealthField.kcal.key(tea.id)
tea.amount = 200
precondition(HealthField.kcal.value(tea) == 20 && keyBefore == HealthField.kcal.key(tea.id))
precondition(HealthField.water.key(tea.id) != keyBefore)
tea.food.name = "SU"
precondition(HealthField.water.value(tea) == 200)
tea.food.missing.insert("kcal")
precondition(HealthField.kcal.value(tea) == nil)
print("PASS: Health values, missing data, portion scaling, water, caffeine and stable sync keys")
