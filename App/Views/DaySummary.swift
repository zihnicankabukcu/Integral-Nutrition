import SwiftUI

enum JournalStyle {
    static let accent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.33, green: 0.87, blue: 0.76, alpha: 1)
            : UIColor(red: 0, green: 0.41, blue: 0.36, alpha: 1)
    })
    static let page = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let locale = Locale(identifier: "tr_TR")
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        calendar.firstWeekday = 2
        return calendar
    }

    static func number(_ value: Double, digits: Int = 2) -> String {
        value.formatted(.number.locale(locale).precision(.fractionLength(0...digits)).grouping(.never))
    }

    static func metric(_ value: Double, digits: Int = 2, missing: Bool) -> String {
        guard !missing, value.isFinite else { return "—" }
        let text = number(value, digits: digits)
        if value != 0, text == "0" {
            return value.formatted(.number.locale(locale).precision(.significantDigits(1...4)).grouping(.never))
        }
        return text
    }

    static func clock(_ date: Date) -> String {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}

struct DayNavigator: View {
    @Binding var selection: Date
    let loggedDays: Set<Date>
    @State private var showingCalendar = false
    @Environment(\.dynamicTypeSize) private var typeSize

    private var calendar: Calendar { JournalStyle.calendar }
    private var week: [Date] {
        guard let start = calendar.dateInterval(of: .weekOfYear, for: selection)?.start else { return [] }
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                arrow(-1)
                Spacer(minLength: 0)
                Button {
                    showingCalendar = true
                } label: {
                    HStack(spacing: 6) {
                        Text(selection, format: .dateTime.day().month(.wide).year().locale(JournalStyle.locale))
                            .font(.headline)
                            .multilineTextAlignment(.center)
                        Image(systemName: "chevron.down").font(.caption.bold())
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityHint("Takvimi aç")
                Spacer(minLength: 0)
                arrow(1)
            }
            if !typeSize.isAccessibilitySize {
                HStack(spacing: 2) {
                    ForEach(week, id: \.self) { day in
                        let selected = calendar.isDate(day, inSameDayAs: selection)
                        Button { selection = day } label: {
                            VStack(spacing: 4) {
                                Text(day, format: .dateTime.weekday(.abbreviated).locale(JournalStyle.locale))
                                    .font(.caption2.weight(.medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                                Text(day, format: .dateTime.day().locale(JournalStyle.locale))
                                    .font(.body.bold().monospacedDigit())
                                Circle().frame(width: 4, height: 4)
                                    .opacity(loggedDays.contains(calendar.startOfDay(for: day)) ? 1 : 0)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: 14).fill(Color(red: 0, green: 0.39, blue: 0.34))
                                } else if calendar.isDateInToday(day) {
                                    RoundedRectangle(cornerRadius: 14).strokeBorder(JournalStyle.accent, lineWidth: 1)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(JournalStyle.locale)))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showingCalendar) {
            NavigationStack {
                DatePicker("Gün seç", selection: $selection, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .padding(.horizontal)
                    .navigationTitle("Tarih")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Tamam") { showingCalendar = false }
                        }
                    }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func arrow(_ direction: Int) -> some View {
        Button {
            let offset = typeSize.isAccessibilitySize ? direction : 7 * direction
            selection = calendar.date(byAdding: .day, value: offset, to: selection) ?? selection
        } label: {
            Image(systemName: direction < 0 ? "chevron.left" : "chevron.right")
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel((direction < 0 ? "Önceki " : "Sonraki ") + (typeSize.isAccessibilitySize ? "gün" : "hafta"))
    }
}

struct DailyTotalCard: View {
    let nutrients: Nutrients
    let missing: Set<String>
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Label("Günlük toplam", systemImage: "sum")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color(red: 0.66, green: 0.93, blue: 0.86))
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(JournalStyle.metric(nutrients.kcal, digits: 1, missing: missing.contains("kcal")))
                        .font(.system(size: 42, weight: .semibold, design: .rounded))
                        .minimumScaleFactor(0.55)
                        .lineLimit(1)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("kcal").font(.headline).foregroundStyle(.white.opacity(0.75))
                }
            }
            .accessibilityElement(children: .combine)
            Rectangle().fill(.white.opacity(0.2)).frame(height: 1)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading),
                                     count: typeSize.isAccessibilitySize ? 1 : 2), alignment: .leading, spacing: 14) {
                macro("Protein", "protein", nutrients.protein, Color(red: 0.46, green: 0.96, blue: 0.81))
                macro("Karbonhidrat", "carbs", nutrients.carbs, Color(red: 1, green: 0.79, blue: 0.47))
                macro("Yağ", "fat", nutrients.fat, Color(red: 0.98, green: 0.64, blue: 0.57))
                macro("Lif", "fiber", nutrients.fiber, Color(red: 0.68, green: 0.81, blue: 1))
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white)
        .background {
            LinearGradient(colors: [Color(red: 0.04, green: 0.33, blue: 0.30),
                                    Color(red: 0.025, green: 0.18, blue: 0.21)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
    }

    private func macro(_ name: String, _ key: String, _ grams: Double, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(name).font(.caption).foregroundStyle(.white.opacity(0.88))
            }
            Text("\(JournalStyle.metric(grams, missing: missing.contains(key))) g")
                .monospacedDigit()
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .accessibilityElement(children: .combine)
    }
}
