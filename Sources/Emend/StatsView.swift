import Charts
import SwiftUI

struct StatsPane: View {
    @ObservedObject var stats = Stats.shared
    @ObservedObject var settings = AppSettings.shared
    @Loc private var range: StatsRange = .week
    @Loc private var hovered: Date?
    @Loc private var confirmReset = false

    var body: some View {
        let s = stats.summary(range)
        Form {
            Section {
                Picker("Period", selection: $range) {
                    ForEach(StatsRange.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()

                HStack(spacing: 10) {
                    StatTile(title: "Words written", value: s.total.words, previous: s.previous.words, range: range)
                    StatTile(title: "Fixes accepted", value: s.total.fixedTotal, previous: s.previous.fixedTotal, range: range)
                    StatTile(title: "Rewrites", value: s.total.rewrites, previous: s.previous.rewrites, range: range)
                }
                .padding(.vertical, 4)
            }

            if range != .day {
                Section("Words written per day") {
                    wordsChart(s)
                }
            }

            Section("Fixes by type") {
                let kinds = IssueKind.allCases.filter { $0 != .tone || settings.toneCheck }
                let maxCount = max(kinds.map { s.total.fixed[$0.rawValue] ?? 0 }.max() ?? 0, 1)
                ForEach(kinds, id: \.self) { kind in
                    let n = s.total.fixed[kind.rawValue] ?? 0
                    HStack(spacing: 10) {
                        Text(kind.label).lineLimit(1).frame(width: 150, alignment: .leading)
                        GeometryReader { g in
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color(nsColor: kind.color))
                                .frame(width: max(n > 0 ? 6 : 0, g.size.width * CGFloat(n) / CGFloat(maxCount)))
                                .frame(maxHeight: .infinity)
                        }
                        .frame(height: 10)
                        Text("\(n)").monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                    }
                }
                if let rate = s.acceptRate {
                    LabeledContent("Suggestions you accepted", value: rate.formatted(.percent.precision(.fractionLength(0))))
                }
            }

            Section("Fixes by topic") {
                let maxCat = max(FixCategory.allCases.map { s.total.categories[$0.rawValue] ?? 0 }.max() ?? 0, 1)
                ForEach(FixCategory.allCases) { cat in
                    let n = s.total.categories[cat.rawValue] ?? 0
                    HStack(spacing: 10) {
                        Text(cat.label).lineLimit(1).frame(width: 150, alignment: .leading)
                        GeometryReader { g in
                            RoundedRectangle(cornerRadius: 4).fill(Theme.accent)
                                .frame(width: max(n > 0 ? 6 : 0, g.size.width * CGFloat(n) / CGFloat(maxCat)))
                                .frame(maxHeight: .infinity)
                        }
                        .frame(height: 10)
                        Text("\(n)").monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                    }
                }
                let style = (s.total.fixed[IssueKind.clarity.rawValue] ?? 0) + (s.total.fixed[IssueKind.tone.rawValue] ?? 0)
                if style > 0 {
                    LabeledContent("Changed wording that was already correct", value: "\(style)")
                }
            }

            Section("Mistakes you repeat") {
                if s.topMistakes.isEmpty {
                    Text("Nothing yet. Fixes you accept show up here.").foregroundStyle(.secondary)
                }
                ForEach(s.topMistakes, id: \.0) { m in
                    LabeledContent(m.0, value: "\(m.1)×")
                }
            }

            Section("Where you write") {
                if s.topApps.isEmpty {
                    Text("Nothing yet.").foregroundStyle(.secondary)
                }
                ForEach(s.topApps, id: \.0) { a in
                    LabeledContent(a.0, value: "\(a.1.formatted()) words")
                }
            }

            SpendSection()

            HistorySection()

            Section {
                Toggle(isOn: $settings.collectStats) {
                    Text("Keep writing stats")
                    Text("Counts only, stored on this Mac. Your text is never saved.")
                }
                Button("Reset stats…", role: .destructive) { confirmReset = true }
                    .confirmationDialog("Delete all writing stats?", isPresented: $confirmReset) {
                        Button("Delete stats", role: .destructive) { stats.reset() }
                    } message: { Text("This can't be undone.") }
            }
        }
    }

    private func wordsChart(_ s: StatsSummary) -> some View {
        let unit: Calendar.Component = .day
        return Chart {
            ForEach(s.perDay, id: \.date) { day in
                BarMark(x: .value("Day", day.date, unit: unit), y: .value("Words", day.stats.words), width: .ratio(0.6))
                    .foregroundStyle(Theme.accent.opacity(hovered == nil || hovered == day.date ? 1 : 0.45))
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
            }
            if let h = hovered, let day = s.perDay.first(where: { $0.date == h }) {
                RuleMark(x: .value("Day", h, unit: unit))
                    .foregroundStyle(.clear)
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(h.formatted(.dateTime.weekday(.abbreviated).month().day())).font(.caption2).foregroundStyle(.secondary)
                            Text("\(day.stats.words.formatted()) words").font(.caption.weight(.semibold))
                            Text("\(day.stats.fixedTotal) fixes").font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(6)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: s.perDay.count > 7 ? 5 : 1)) { _ in
                AxisValueLabel(format: s.perDay.count > 7 ? .dateTime.month(.abbreviated).day() : .dateTime.weekday(.abbreviated))
            }
        }
        .chartYAxis {
            AxisMarks { _ in
                AxisGridLine().foregroundStyle(.secondary.opacity(0.2))
                AxisValueLabel()
            }
        }
        .chartOverlay { proxy in
            GeometryReader { g in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let p):
                            guard let plot = proxy.plotFrame else { return }
                            let x = p.x - g[plot].origin.x
                            if let date: Date = proxy.value(atX: x) {
                                hovered = s.perDay.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }?.date
                            }
                        case .ended: hovered = nil
                        }
                    }
            }
        }
        .frame(height: 180)
        .padding(.vertical, 6)
    }
}

struct StatTile: View {
    var title: String
    var value: Int
    var previous: Int
    var range: StatsRange

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value.formatted()).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit()
            trend.font(.caption2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private var trend: some View {
        let label = range == .day ? "yesterday" : "previous \(range.days) days"
        if range == .all {
            Text("since you started").foregroundStyle(.tertiary)
        } else if previous == 0 {
            Text(value == 0 ? " " : "New vs \(label)").foregroundStyle(.tertiary)
        } else {
            let change = Double(value - previous) / Double(previous)
            HStack(spacing: 2) {
                Image(systemName: change >= 0 ? "arrow.up.right" : "arrow.down.right")
                Text("\(abs(change).formatted(.percent.precision(.fractionLength(0)))) vs \(label)")
            }
            .foregroundStyle(.secondary)
        }
    }
}

/// The fixes you accepted, to search and to practise from. Only exists when the user turned history on.
struct HistorySection: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var history = FixHistory.shared
    @Loc private var query = ""
    @Loc private var category: FixCategory? = nil
    @Loc private var confirmClear = false
    @Loc private var quiz: FixHistory.Entry? = nil
    @Loc private var answer: String? = nil
    @Loc private var flipped = false

    private var shown: [FixHistory.Entry] {
        history.entries.reversed().filter { e in
            (category == nil || e.category == category) &&
                (query.isEmpty || [e.original, e.replacement, e.app, e.before, e.after].contains { $0.localizedCaseInsensitiveContains(query) })
        }
    }

    var body: some View {
        Section {
            Toggle(isOn: $settings.keepHistory) {
                Text("Keep a history of my fixes")
                Text("Saves each fix you accept, with a few words around it, encrypted on this Mac. It is never sent anywhere. Off, only counts are kept.")
            }
            if settings.keepHistory {
                Picker("Keep entries for", selection: $settings.historyDays) {
                    Text("7 days").tag(7); Text("30 days").tag(30); Text("No limit").tag(0)
                }
                .onChange(of: settings.historyDays) { _, _ in history.prune() }
                if !history.entries.isEmpty {
                    LabeledContent {
                        if history.sorting { ProgressView().controlSize(.small) }
                        else { Button("Sort with AI") { Task { await history.sortWithAI() } }.disabled(history.unsortedCount == 0 || !AI.isConfigured) }
                    } label: {
                        Text("Sort fixes into topics")
                        Text(history.unsortedCount == 0 ? "Every fix is sorted." : "\(history.unsortedCount) fixes were sorted by simple rules. Your AI can sort them more exactly.")
                    }
                    Button("Clear history…", role: .destructive) { confirmClear = true }
                        .confirmationDialog("Delete the history of your fixes?", isPresented: $confirmClear) {
                            Button("Delete history", role: .destructive) { history.clear() }
                        } message: { Text("Counts in your stats stay. This can't be undone.") }
                }
            }
        } header: { Text("History") }
        .onChange(of: settings.keepHistory) { _, on in if !on { history.clear() } }

        if settings.keepHistory {
            Section("Practice") {
                if let q = quiz {
                    let options = flipped ? [q.replacement, q.original] : [q.original, q.replacement]
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Which is right?").font(.callout.weight(.medium))
                        Text("\(q.before) ____ \(q.after)").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            ForEach(options, id: \.self) { o in
                                Button(o) { answer = o }
                                    .buttonStyle(.bordered)
                                    .tint(answer == nil ? nil : o == q.replacement ? .green : answer == o ? .red : nil)
                                    .disabled(answer != nil)
                            }
                            Spacer()
                            if answer != nil { Button("Next") { next() } }
                        }
                        if let answer {
                            Text(answer == q.replacement ? "Right." : "Not quite: it's “\(q.replacement)”.")
                                .font(.callout).foregroundStyle(answer == q.replacement ? .green : .orange)
                        }
                    }
                } else if history.practice.isEmpty {
                    Text("Accept a few fixes first. Questions are made from your own mistakes.").foregroundStyle(.secondary)
                } else {
                    Button("Start practice (\(history.practice.count) questions)") { next() }
                }
            }
            Section("Fixes you accepted") {
                HStack {
                    TextField("Search", text: $query).textFieldStyle(.roundedBorder)
                    Picker("", selection: $category) {
                        Text("All topics").tag(FixCategory?.none)
                        ForEach(FixCategory.allCases) { Text($0.label).tag(FixCategory?.some($0)) }
                    }
                    .labelsHidden().fixedSize()
                }
                if shown.isEmpty { Text(history.entries.isEmpty ? "Nothing yet." : "No matches.").foregroundStyle(.secondary) }
                ForEach(shown.prefix(50)) { e in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(e.original) → \(e.replacement)").lineLimit(2)
                            Text("\(e.category.label) · \(e.app) · \(e.date.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
                if shown.count > 50 { Text("Showing the newest 50 of \(shown.count). Search to narrow it down.").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func next() {
        answer = nil
        flipped = Bool.random()
        quiz = history.practice.filter { $0.id != quiz?.id }.randomElement() ?? history.practice.randomElement()
    }
}
