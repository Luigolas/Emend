import Charts
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Costs: what Emend's AI requests cost and how many there were, for a chosen period: in total, day by
/// day, by kind of request and by service and model. Money that was really charged is kept apart from requests the
/// ChatGPT plan paid for, which are counted and valued at list price. The figures come from `Spend`.
struct CostsPane: View {
    @ObservedObject var spend = Spend.shared
    @ObservedObject var settings = AppSettings.shared
    @Loc private var period: SpendPeriod = .month
    @Loc private var metric: CostMetric = .requests
    @Loc private var confirmReset = false
    @Loc private var tests = true

    var body: some View {
        let r = spend.book.report(period, tests: tests)
        Form {
            Section {
                Picker("Period", selection: $period) {
                    ForEach(SpendPeriod.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                HStack(spacing: 10) {
                    CostTile(title: "Charged", value: Spend.money(r.total.cost),
                             detail: period.before.map { "\($0): \(Spend.money(r.previous.cost))" } ?? "since you started")
                    CostTile(title: "Requests", value: Spend.count(r.total.requests),
                             detail: "\(Spend.count(r.total.paidRequests)) paid · \(Spend.count(r.total.planRequests)) on plan")
                    CostTile(title: "On your plan", value: Spend.count(r.total.planRequests),
                             detail: r.total.planValue > 0 ? "no charge · worth \(Spend.money(r.total.planValue))" : "no charge")
                    CostTile(title: "Per paid request", value: r.total.paidRequests > 0 ? Spend.fine(r.total.cost / Double(r.total.paidRequests)) : "–",
                             detail: r.total.requests > 0 ? "\(Spend.count(r.total.tokens / r.total.requests)) tokens each" : "nothing counted")
                }
                .padding(.vertical, 4)
                Toggle(isOn: $tests) {
                    Text("Count test runs")
                    Text("Scoring and test runs started from the command line. They are charged like any request; switch this off to see only what your own typing used.")
                }
            }

            yardstick

            if r.days.count > 1 {
                Section("Day by day") {
                    Picker("Show", selection: $metric) {
                        ForEach(CostMetric.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 300)
                    chart(r)
                }
            }

            Section("By kind of request") {
                if r.kinds.isEmpty { Text("No requests in this period.").foregroundStyle(.secondary) } else {
                    Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 7) {
                        GridRow {
                            Text("").gridColumnAlignment(.leading)
                            Text("Requests"); Text("Paid"); Text("On plan"); Text("Tokens"); Text("Charged"); Text("Plan's worth")
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        ForEach(r.kinds) { row in
                            GridRow {
                                Text(SpendKind(rawValue: row.id)?.label ?? row.id).frame(maxWidth: .infinity, alignment: .leading).gridColumnAlignment(.leading)
                                Text(Spend.count(row.entry.requests))
                                Text(Spend.count(row.entry.paidRequests))
                                Text(Spend.count(row.entry.planRequests))
                                Text(Spend.thousands(row.entry.tokens))
                                Text(Spend.money(row.entry.cost))
                                Text(row.entry.planValue > 0 ? Spend.money(row.entry.planValue) : "–").foregroundStyle(.secondary)
                            }
                            .monospacedDigit()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Section {
                if r.sources.isEmpty { Text("No requests in this period.").foregroundStyle(.secondary) } else {
                    Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 7) {
                        GridRow {
                            Text("").gridColumnAlignment(.leading)
                            Text("Requests"); Text("Time each"); Text("Tokens each"); Text("Charged"); Text("Price per 1,000")
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        ForEach(r.sources) { row in
                            let e = row.entry
                            let name = Spend.sourceName(row.id)
                            GridRow {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(name.service)
                                    if !name.model.isEmpty { Text(name.model).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading).gridColumnAlignment(.leading)
                                Text(Spend.count(e.requests))
                                Text(e.timed > 0 ? String(format: "%.1f s", e.seconds / Double(e.timed)) : "–")
                                Text(e.requests > 0 ? Spend.count(e.tokens / e.requests) : "–")
                                Text(e.planRequests == e.requests && e.requests > 0 ? "plan" : Spend.money(e.cost))
                                Text(e.requests - e.unpriced > 0 ? Spend.money((e.cost + e.planValue) / Double(e.requests - e.unpriced) * 1000) : "–").foregroundStyle(.secondary)
                            }
                            .monospacedDigit()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } header: {
                Text("By service and model")
            } footer: {
                Text("Price per 1,000 is what a thousand requests like these cost at pay-per-token prices, so a plan model and a paid one can be compared. Requests counted before this pane existed have no service, model or time.")
                    .frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
            }

            Section {
                if let why = PlanFallback.notice {
                    Label("ChatGPT plan: \(why). Emend is using your pay-per-token key, which is charged.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                Toggle(isOn: $settings.showSpendInMenuBar) {
                    Text("Show this month's cost in the menu bar")
                    Text("Only what was charged: requests on your ChatGPT plan never raise it.")
                }
                if spend.book.report(.all).total.planRequests > 0 {
                    LabeledContent("ChatGPT plan allowance") { Link("Manage usage", destination: URL(string: ChatGPTPlan.usageSettings)!) }
                }
                HStack {
                    Button("Export as CSV…") { export() }
                    Spacer()
                    Button("Reset cost…", role: .destructive) { confirmReset = true }
                        .confirmationDialog("Delete the recorded AI cost?", isPresented: $confirmReset) {
                            Button("Delete", role: .destructive) { spend.reset() }
                        } message: { Text("This can't be undone.") }
                }
            } footer: {
                Text("Charged is the amount the service reported (OpenRouter) or the model's list price (an Anthropic key). Requests on your ChatGPT plan cost nothing extra; their worth is what a pay-per-token key would have been charged. Models that run on this Mac cost nothing and are not counted. Command-line test runs are counted as test runs. Counts and amounts only: nothing of your text is kept.")
                    .frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
            }
        }
        .onAppear { spend.reload() }
    }

    /// This month's charge and where it is heading, against what the owner would pay for the alternative.
    @ViewBuilder
    private var yardstick: some View {
        let s = spend.book.summary()
        Section("This month against your yardstick") {
            LabeledContent("Charged so far", value: Spend.money(s.month.cost))
            let heading = s.monthlyRate ?? s.month.cost
            LabeledContent("At this rate", value: "about \(Spend.money(heading)) a month")
            LabeledContent("Yardstick") {
                HStack(spacing: 6) {
                    TextField("", value: $settings.costYardstick, format: .currency(code: "USD").locale(Spend.figures)).labelsHidden().frame(width: 80).multilineTextAlignment(.trailing)
                    Text("a month").foregroundStyle(.secondary)
                }
            }
            if settings.costYardstick > 0 {
                let share = heading / settings.costYardstick
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: min(share, 1)).tint(share > 1 ? .red : share > 0.5 ? .orange : .green)
                    Text(share > 1 ? "Over the yardstick by \(Spend.money(heading - settings.costYardstick)) a month."
                         : "\(share.formatted(.percent.precision(.fractionLength(share < 0.1 ? 1 : 0)).locale(Spend.figures))) of the yardstick.")
                        .font(.caption).foregroundStyle(share > 1 ? .red : .secondary)
                }
            }
            if s.month.planRequests > 0 {
                Text("Your ChatGPT plan answered \(Spend.count(s.month.planRequests)) requests this month\(s.month.planValue > 0 ? ", worth about \(Spend.money(s.month.planValue)) at pay-per-token prices" : ""). They are not in the amounts above.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("The yardstick is what the alternative would cost you a month, a writing-assistant subscription for example.").font(.caption).foregroundStyle(.tertiary)
        }
    }

    private func chart(_ r: SpendReport) -> some View {
        let points: [CostPoint] = r.days.flatMap { d -> [CostPoint] in
            guard let date = CostPoint.date(d.id) else { return [] }
            let e = d.entry
            switch metric {
            case .requests: return [.init(date: date, series: "Paid", value: Double(e.paidRequests)), .init(date: date, series: "On your plan", value: Double(e.planRequests))]
            case .charged: return [.init(date: date, series: "Charged", value: e.cost), .init(date: date, series: "Plan's worth", value: e.planValue)]
            case .tokens: return [.init(date: date, series: "Sent", value: Double(e.input)), .init(date: date, series: "Received", value: Double(e.output))]
            }
        }
        return Chart(points) { p in
            BarMark(x: .value("Day", p.date, unit: .day), y: .value(metric.label, p.value))
                .foregroundStyle(by: .value("Series", p.series))
        }
        .chartForegroundStyleScale(metric.scale)
        .chartYAxis {
            AxisMarks { v in
                AxisGridLine()
                AxisValueLabel {
                    if let n = v.as(Double.self) { Text(metric == .charged ? Spend.money(n) : metric == .tokens ? Spend.thousands(Int(n)) : Spend.count(Int(n))) }
                }
            }
        }
        .frame(height: 170)
        .padding(.vertical, 4)
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "emend-costs.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        if panel.runModal() == .OK, let url = panel.url { try? spend.book.csv().write(to: url, atomically: true, encoding: .utf8) }
    }
}

/// What the day-by-day chart counts.
enum CostMetric: String, CaseIterable, Identifiable {
    case requests, charged, tokens
    var id: String { rawValue }
    var label: String {
        switch self {
        case .requests: "Requests"
        case .charged: "Cost"
        case .tokens: "Tokens"
        }
    }
    /// Paid in orange, the plan in green: the same in every chart that has both.
    var scale: KeyValuePairs<String, Color> {
        switch self {
        case .requests: ["Paid": .orange, "On your plan": .green]
        case .charged: ["Charged": .orange, "Plan's worth": .green]
        case .tokens: ["Sent": .blue, "Received": .teal]
        }
    }
}

struct CostPoint: Identifiable {
    var date: Date
    var series: String
    var value: Double
    var id: String { "\(date.timeIntervalSince1970)|\(series)" }

    static func date(_ day: String) -> Date? {
        let p = day.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }
}

struct CostTile: View {
    var title: String
    var value: String
    var detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(detail).font(.caption2).foregroundStyle(.tertiary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
        .padding(12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

extension Spend {
    /// Amounts are written the US way everywhere in the app ("$0.42"): counts next to them follow, whatever the Mac's region.
    static let figures = Locale(identifier: "en_US")
    static func count(_ n: Int) -> String { n.formatted(.number.locale(figures)) }

    /// A small amount with enough digits to compare: "$0.00013".
    static func fine(_ v: Double) -> String {
        if v <= 0 { return "$0.00" }
        if v >= 0.01 { return String(format: "$%.2f", v) }
        return String(format: v < 0.001 ? "$%.5f" : "$%.4f", v)
    }

    /// "12.4k", "1.3M".
    static func thousands(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 10_000 { return "\(n / 1000)k" }
        if n >= 1000 { return String(format: "%.1fk", Double(n) / 1000) }
        return "\(n)"
    }

    /// "openrouter:anthropic/claude-haiku-5.5" → ("OpenRouter", "anthropic/claude-haiku-5.5").
    static func sourceName(_ id: String) -> (service: String, model: String) {
        guard !id.isEmpty else { return ("Not recorded", "") }
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        let service = Provider(rawValue: parts[0])?.label ?? parts[0]
        return (service, parts.count > 1 ? parts[1] : "")
    }
}
