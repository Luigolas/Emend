import Combine
import SwiftUI

/// What the cloud model costs. Every reply from a paid service says how many tokens it used, and OpenRouter also
/// says what it charged: those figures are added up per day here and shown in the menu bar and its panel.
/// Counts and amounts only: nothing of the text that was checked is kept.

/// Tokens and price of one request, as the service reported them.
struct Usage: Equatable {
    var input = 0
    var output = 0
    /// US dollars. Nil when the service gives no price and none is known for the model.
    var cost: Double?
    /// Paid for by a subscription (the ChatGPT plan): nothing is charged, and `cost` is what a pay-per-token key
    /// would have been charged for it.
    var plan = false
    /// Who answered: "openrouter:anthropic/claude-haiku-5.5", "chatgpt:gpt-6-luna". Empty when not known.
    var source = ""
    /// How long the request took.
    var seconds = 0.0

    /// OpenAI-compatible reply (OpenRouter, OpenAI). OpenRouter adds "cost", the amount it charged.
    static func openAI(_ json: [String: Any], model: String) -> Usage? {
        guard let u = json["usage"] as? [String: Any] else { return nil }
        var usage = Usage(input: u["prompt_tokens"] as? Int ?? 0, output: u["completion_tokens"] as? Int ?? 0)
        usage.cost = (u["cost"] as? NSNumber)?.doubleValue ?? listPrice(model, usage)
        return usage
    }

    /// Anthropic reply: no price in it, so the list price of the model is used.
    static func anthropic(_ json: [String: Any], model: String) -> Usage? {
        guard let u = json["usage"] as? [String: Any] else { return nil }
        let cached = (u["cache_read_input_tokens"] as? Int ?? 0) + (u["cache_creation_input_tokens"] as? Int ?? 0)
        var usage = Usage(input: (u["input_tokens"] as? Int ?? 0) + cached, output: u["output_tokens"] as? Int ?? 0)
        usage.cost = listPrice(model, usage)
        return usage
    }

    /// Gemini reply: tokens only.
    static func gemini(_ json: [String: Any]) -> Usage? {
        guard let u = json["usageMetadata"] as? [String: Any] else { return nil }
        let thoughts = u["thoughtsTokenCount"] as? Int ?? 0
        return Usage(input: u["promptTokenCount"] as? Int ?? 0, output: (u["candidatesTokenCount"] as? Int ?? 0) + thoughts)
    }

    /// Dollars per million tokens (input, output) for models whose replies carry no price: Claude with an Anthropic
    /// key, and the models of the ChatGPT plan. List prices of late 2026: an estimate, where OpenRouter's figure is
    /// the real charge.
    private static let prices: [(prefix: String, input: Double, output: Double)] = [
        ("claude-haiku-5-5", 0.10, 0.50), ("claude-haiku-4-5", 1, 5),
        ("claude-sonnet-5", 2, 10), ("claude-sonnet-4", 3, 15),
        ("claude-opus-5-5", 4, 20), ("claude-opus-5", 5, 25), ("claude-opus-4", 5, 25),
        ("claude-fable-5-2", 8, 40), ("claude-fable-5", 10, 50),
        ("gpt-6-luna", 0.10, 0.50), ("gpt-5.6-luna", 0.20, 1.20),
    ]

    static func listPrice(_ model: String, _ u: Usage) -> Double? {
        guard let p = prices.first(where: { model.hasPrefix($0.prefix) }) else { return nil }
        return (Double(u.input) * p.input + Double(u.output) * p.output) / 1_000_000
    }
}

/// Totals for one kind of request on one day.
struct SpendEntry: Codable, Equatable {
    var requests = 0
    var input = 0
    var output = 0
    /// US dollars.
    var cost = 0.0
    /// Requests whose price isn't known: counted here, and missing from `cost`.
    var unpriced = 0
    /// Requests a subscription paid for (the ChatGPT plan). They are in `requests` and the tokens, not in `cost`.
    var planRequests = 0
    /// What those would have cost with a pay-per-token key, where the model's list price is known.
    var planValue = 0.0
    /// The time the requests took, added up (counted since the service and model are: `timed` of them).
    var seconds = 0.0
    var timed = 0

    init() {}

    /// Files written before plan use was counted have no plan fields.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requests = try c.decodeIfPresent(Int.self, forKey: .requests) ?? 0
        input = try c.decodeIfPresent(Int.self, forKey: .input) ?? 0
        output = try c.decodeIfPresent(Int.self, forKey: .output) ?? 0
        cost = try c.decodeIfPresent(Double.self, forKey: .cost) ?? 0
        unpriced = try c.decodeIfPresent(Int.self, forKey: .unpriced) ?? 0
        planRequests = try c.decodeIfPresent(Int.self, forKey: .planRequests) ?? 0
        planValue = try c.decodeIfPresent(Double.self, forKey: .planValue) ?? 0
        seconds = try c.decodeIfPresent(Double.self, forKey: .seconds) ?? 0
        timed = try c.decodeIfPresent(Int.self, forKey: .timed) ?? 0
    }

    /// Requests that were charged for (or had no known price), as opposed to those a plan paid for.
    var paidRequests: Int { requests - planRequests }
    var tokens: Int { input + output }

    mutating func add(_ u: Usage) {
        requests += 1; input += u.input; output += u.output
        if u.plan { planRequests += 1; planValue += u.cost ?? 0 }
        else if let c = u.cost { cost += c } else { unpriced += 1 }
        if u.seconds > 0 { seconds += u.seconds; timed += 1 }
    }

    mutating func add(_ o: SpendEntry) {
        requests += o.requests; input += o.input; output += o.output; cost += o.cost; unpriced += o.unpriced
        planRequests += o.planRequests; planValue += o.planValue
        seconds += o.seconds; timed += o.timed
    }

    /// "1,240 requests · worth about $0.31": what the plan paid for, and what a pay-per-token key would have been
    /// charged for it. Nil when the plan paid for nothing.
    var planLine: String? {
        guard planRequests > 0 else { return nil }
        let worth = planValue > 0 ? " · worth about \(Spend.money(planValue))" : ""
        return "\(planRequests.formatted()) \(planRequests == 1 ? "request" : "requests")\(worth)"
    }
}

/// What a request was for, as the totals are split.
enum SpendKind: String, CaseIterable {
    case check, wording, complete, chat, explain, test

    var label: String {
        switch self {
        case .check: "Checking"
        case .wording: "Natural wording"
        case .complete: "Next words"
        case .chat: "Rewrites"
        case .explain: "Explanations"
        case .test: "Test runs"
        }
    }

    init(_ purpose: AIPurpose) {
        switch purpose {
        case .check: self = .check
        case .wording: self = .wording
        case .complete: self = .complete
        case .chat: self = .chat
        case .explain: self = .explain
        }
    }
}

struct SpendSummary: Equatable {
    var today = SpendEntry()
    var month = SpendEntry()
    var lastMonth = SpendEntry()
    var allTime = SpendEntry()
    /// This month's totals by kind, largest first.
    var kinds: [SpendKind: SpendEntry] = [:]
    /// What a month costs at the rate of the days counted so far this month. Nil with nothing counted.
    var monthlyRate: Double?
    /// The first day anything was counted.
    var since: String?
}

/// The stretch of time the Costs pane shows.
enum SpendPeriod: String, CaseIterable, Identifiable {
    case today, week, month, lastMonth, all
    var id: String { rawValue }
    var label: String {
        switch self {
        case .today: "Today"
        case .week: "7 days"
        case .month: "This month"
        case .lastMonth: "Last month"
        case .all: "All time"
        }
    }
    /// What the period before is called, for the comparison under a figure.
    var before: String? {
        switch self {
        case .today: "yesterday"
        case .week: "the 7 days before"
        case .month: "last month"
        case .lastMonth: "the month before"
        case .all: nil
        }
    }
}

/// One period, taken apart every way the Costs pane shows it.
struct SpendReport: Equatable {
    struct Row: Equatable, Identifiable {
        var id: String
        var entry: SpendEntry
    }
    var total = SpendEntry()
    /// The period before this one. Empty for all time.
    var previous = SpendEntry()
    /// By kind of request (`SpendKind` raw values), most requests first.
    var kinds: [Row] = []
    /// By service and model ("openrouter:anthropic/claude-haiku-5.5"; "" for requests from before that was kept).
    var sources: [Row] = []
    /// Every day of the period, oldest first, days without requests included.
    var days: [Row] = []
}

/// Every day's totals by kind of request, and since the Costs pane by service and model too.
struct SpendBook: Codable, Equatable {
    /// "2026-12-17" → "check@openrouter:anthropic/claude-haiku-5.5" → totals. Older entries have the kind alone.
    var days: [String: [String: SpendEntry]] = [:]

    /// The kind and the source of a key of `days`.
    static func parts(_ key: String) -> (kind: String, source: String) {
        guard let at = key.firstIndex(of: "@") else { return (key, "") }
        return (String(key[..<at]), String(key[key.index(after: at)...]))
    }

    /// The days of a period as "yyyy-MM-dd", oldest first. For all time: from the first day anything was counted.
    func span(_ period: SpendPeriod, now: Date = Date(), calendar: Calendar = .current) -> [String] {
        let today = calendar.startOfDay(for: now)
        func run(from: Date, to: Date) -> [String] {
            var out: [String] = [], d = from
            while d <= to, out.count < 800 { out.append(Self.day(d, calendar)); d = calendar.date(byAdding: .day, value: 1, to: d) ?? to.addingTimeInterval(86_400) }
            return out
        }
        let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: today)) ?? today
        switch period {
        case .today: return [Self.day(today, calendar)]
        case .week: return run(from: calendar.date(byAdding: .day, value: -6, to: today) ?? today, to: today)
        case .month: return run(from: monthStart, to: today)
        case .lastMonth:
            let start = calendar.date(byAdding: .month, value: -1, to: monthStart) ?? monthStart
            return run(from: start, to: calendar.date(byAdding: .day, value: -1, to: monthStart) ?? start)
        case .all:
            let formatter = DateFormatter()
            formatter.calendar = calendar; formatter.timeZone = calendar.timeZone; formatter.dateFormat = "yyyy-MM-dd"
            guard let first = days.keys.min().flatMap({ formatter.date(from: $0) }) else { return [Self.day(today, calendar)] }
            return run(from: calendar.startOfDay(for: first), to: today)
        }
    }

    /// The days of the period before `period`, for the comparison.
    private func spanBefore(_ period: SpendPeriod, now: Date, calendar: Calendar) -> [String] {
        let today = calendar.startOfDay(for: now)
        switch period {
        case .today: return span(.today, now: calendar.date(byAdding: .day, value: -1, to: today) ?? today, calendar: calendar)
        case .week: return span(.week, now: calendar.date(byAdding: .day, value: -7, to: today) ?? today, calendar: calendar)
        case .month: return span(.lastMonth, now: now, calendar: calendar)
        case .lastMonth: return span(.lastMonth, now: calendar.date(byAdding: .month, value: -1, to: today) ?? today, calendar: calendar)
        case .all: return []
        }
    }

    /// `tests`: whether the command-line test runs are counted in.
    func report(_ period: SpendPeriod, tests: Bool = true, now: Date = Date(), calendar: Calendar = .current) -> SpendReport {
        var r = SpendReport()
        var kinds: [String: SpendEntry] = [:], sources: [String: SpendEntry] = [:]
        let counted = { (key: String) in tests || Self.parts(key).kind != SpendKind.test.rawValue }
        for day in span(period, now: now, calendar: calendar) {
            var total = SpendEntry()
            for (key, e) in days[day] ?? [:] where counted(key) {
                let p = Self.parts(key)
                total.add(e)
                kinds[p.kind, default: SpendEntry()].add(e)
                sources[p.source, default: SpendEntry()].add(e)
            }
            r.total.add(total)
            r.days.append(.init(id: day, entry: total))
        }
        for day in spanBefore(period, now: now, calendar: calendar) { for (key, e) in days[day] ?? [:] where counted(key) { r.previous.add(e) } }
        let ordered = { (d: [String: SpendEntry]) in d.map { SpendReport.Row(id: $0.key, entry: $0.value) }.sorted { ($0.entry.requests, $0.id) > ($1.entry.requests, $1.id) } }
        r.kinds = ordered(kinds)
        r.sources = ordered(sources)
        return r
    }

    /// Everything that is kept, one line per day, kind, service and model: for a spreadsheet.
    func csv() -> String {
        var lines = ["day,kind,service,model,requests,paid_requests,plan_requests,input_tokens,output_tokens,charged_usd,plan_worth_usd,requests_without_price,seconds,timed_requests"]
        for day in days.keys.sorted() {
            for key in (days[day] ?? [:]).keys.sorted() {
                guard let e = days[day]?[key] else { continue }
                let p = Self.parts(key)
                let service = p.source.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
                let model = p.source.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
                let quoted = { (s: String) in s.contains(",") || s.contains("\"") ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
                lines.append([day, p.kind, quoted(service), quoted(model), "\(e.requests)", "\(e.paidRequests)", "\(e.planRequests)", "\(e.input)", "\(e.output)",
                              String(format: "%.6f", e.cost), String(format: "%.6f", e.planValue), "\(e.unpriced)", String(format: "%.1f", e.seconds), "\(e.timed)"].joined(separator: ","))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func day(_ date: Date, _ calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    mutating func add(_ u: Usage, kind: SpendKind, on day: String) {
        days[day, default: [:]][u.source.isEmpty ? kind.rawValue : kind.rawValue + "@" + u.source, default: SpendEntry()].add(u)
        // A little over a year is kept.
        if days.count > 400 { for old in days.keys.sorted().prefix(days.count - 400) { days[old] = nil } }
    }

    func summary(now: Date = Date(), calendar: Calendar = .current) -> SpendSummary {
        var s = SpendSummary()
        let today = Self.day(now, calendar)
        let month = String(today.prefix(7))
        let last = calendar.date(byAdding: .month, value: -1, to: now).map { String(Self.day($0, calendar).prefix(7)) } ?? ""
        for (day, kinds) in days {
            for (kind, e) in kinds {
                s.allTime.add(e)
                if day == today { s.today.add(e) }
                if day.hasPrefix(last) { s.lastMonth.add(e) }
                if day.hasPrefix(month) {
                    s.month.add(e)
                    if let k = SpendKind(rawValue: Self.parts(kind).kind) { s.kinds[k, default: SpendEntry()].add(e) }
                }
            }
        }
        s.since = days.keys.min()
        // Counting may have started in the middle of the month: the rate is over the days since then.
        if s.month.cost > 0, let first = days.keys.filter({ $0.hasPrefix(month) }).min(),
           let from = Int(first.suffix(2)), let to = Int(today.suffix(2)), to >= from {
            s.monthlyRate = s.month.cost / Double(to - from + 1) * 30
        }
        return s
    }
}

final class Spend: ObservableObject {
    static let shared = Spend()

    @Published private(set) var book = SpendBook()

    /// `EMEND_SPEND_FILE` points a test run at a file of its own.
    private let url = ProcessInfo.processInfo.environment["EMEND_SPEND_FILE"].map { URL(fileURLWithPath: $0) }
        ?? AppFolder.support.appendingPathComponent("spend.json")
    private let queue = DispatchQueue(label: "emend.spend")
    /// The scoring and test runs from the command line pay for their requests too: they are counted apart.
    private static let isTestRun = CommandLine.arguments.dropFirst().contains { ["--evaltest", "--realtest", "--naturaltest", "--aitest", "--localtest", "--spendtest", "--chatgpt"].contains($0) }

    private init() { book = read() }

    private func read() -> SpendBook {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SpendBook.self, from: $0) } ?? SpendBook()
    }

    /// Called by the clients after every reply from a paid service, from any thread.
    /// `source`: the service and model that answered ("openrouter:anthropic/claude-haiku-5.5"); `started`: when the
    /// request was sent.
    static func record(_ usage: Usage?, purpose: AIPurpose, source: String = "", started: Date? = nil) {
        guard var usage, usage.input + usage.output > 0 else { return }
        if usage.source.isEmpty { usage.source = source }
        if let started, usage.seconds == 0 { usage.seconds = Date().timeIntervalSince(started) }
        shared.add(usage, kind: isTestRun ? .test : SpendKind(purpose))
    }

    private func add(_ usage: Usage, kind: SpendKind) {
        queue.async {
            // The file is read again each time: a test run and the app can both be writing to it.
            var book = self.read()
            book.add(usage, kind: kind, on: SpendBook.day(Date()))
            if let data = try? JSONEncoder().encode(book) { try? data.write(to: self.url, options: .atomic) }
            DispatchQueue.main.async { if book != self.book { self.book = book } }
        }
    }

    /// `--spendtest URL`: sends one request to an OpenAI-compatible server at URL (a local stand-in) and prints what
    /// was counted for it, to check the path from a reply to the totals without a key or a paid request.
    static func selfCheck(baseURL: String) async -> Bool {
        let client = OpenAIClient(baseURL: baseURL, key: "test", checkModel: "test/model", chatModel: "test/model")
        let before = shared.read().summary().allTime
        _ = try? await client.complete(system: "s", messages: [.init(role: .user, text: "u")], jsonSchema: nil, purpose: .check)
        try? await Task.sleep(nanoseconds: 300_000_000)
        let after = shared.read().summary()
        print("requests \(after.allTime.requests - before.requests), tokens in \(after.allTime.input - before.input) out \(after.allTime.output - before.output), cost \(after.allTime.cost - before.cost), shown as \(money(after.month.cost)), kinds \(after.kinds.keys.map(\.rawValue).sorted())")
        return after.allTime.requests == before.requests + 1
    }

    /// For `--snapshot`: shows totals without writing them. `showing` keeps a pane from reading the real ones back.
    func preview(_ sample: SpendBook, showing: Bool = false) { previewing = showing; book = sample }
    private var previewing = false

    /// Picks up what another process (a test run) wrote.
    func reload() {
        guard !previewing else { return }
        queue.async {
            let book = self.read()
            DispatchQueue.main.async { if book != self.book { self.book = book } }
        }
    }

    func reset() {
        queue.async {
            try? FileManager.default.removeItem(at: self.url)
            DispatchQueue.main.async { self.book = SpendBook() }
        }
    }

    /// "$0.42"; three decimals under a cent, so a few requests don't read as nothing.
    static func money(_ v: Double) -> String {
        if v <= 0 { return "$0.00" }
        if v < 0.0005 { return "<$0.001" }
        return String(format: v < 0.01 ? "$%.3f" : "$%.2f", v)
    }
}

// MARK: - In the menu bar panel

/// This month's cost, today's, and what a month comes to at this rate.
struct SpendPanel: View {
    @ObservedObject var spend = Spend.shared

    var body: some View {
        let s = spend.book.summary()
        if s.allTime.requests > 0 {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("AI cost this month").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    Spacer()
                    Text(Spend.money(s.month.cost)).font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
                }
                HStack(spacing: 0) {
                    Text("Today \(Spend.money(s.today.cost))")
                    if let rate = s.monthlyRate { Text("  ·  about \(Spend.money(rate)) a month at this rate") }
                }
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                let parts = SpendKind.allCases.compactMap { k in s.kinds[k].map { (k, $0) } }.filter { $0.1.cost > 0 }.sorted { $0.1.cost > $1.1.cost }
                if parts.count > 1 {
                    Text(parts.map { "\($0.0.label) \(Spend.money($0.1.cost))" }.joined(separator: "  ·  "))
                        .font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1).minimumScaleFactor(0.7)
                }
                if s.month.unpriced > 0 {
                    Text("\(s.month.unpriced) requests had no price and are not in the total.")
                        .font(.system(size: 10.5)).foregroundStyle(.orange)
                }
                if let why = PlanFallback.notice {
                    Text("ChatGPT plan: \(why). Using your pay-per-token key, which is charged.")
                        .font(.system(size: 10.5)).foregroundStyle(.orange).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                if let plan = s.month.planLine {
                    HStack(spacing: 6) {
                        Text("ChatGPT plan: " + plan).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                        Spacer(minLength: 0)
                        Link("Manage usage", destination: URL(string: ChatGPTPlan.usageSettings)!)
                    }
                    .font(.system(size: 10.5))
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { AppDelegate.shared?.showSettings(.costs) }
            .accessibilityElement(children: .combine)
            .help("What the AI service charged for Emend's requests. OpenRouter reports the amount with every reply; with an Anthropic key it is worked out from list prices. Requests on your ChatGPT plan cost nothing extra: they count against the plan's allowance.")
        }
    }
}
