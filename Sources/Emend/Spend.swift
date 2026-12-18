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
    }

    mutating func add(_ u: Usage) {
        requests += 1; input += u.input; output += u.output
        if u.plan { planRequests += 1; planValue += u.cost ?? 0 }
        else if let c = u.cost { cost += c } else { unpriced += 1 }
    }

    mutating func add(_ o: SpendEntry) {
        requests += o.requests; input += o.input; output += o.output; cost += o.cost; unpriced += o.unpriced
        planRequests += o.planRequests; planValue += o.planValue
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

/// Every day's totals by kind of request.
struct SpendBook: Codable, Equatable {
    /// "2026-12-17" → kind → totals.
    var days: [String: [String: SpendEntry]] = [:]

    static func day(_ date: Date, _ calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    mutating func add(_ u: Usage, kind: SpendKind, on day: String) {
        days[day, default: [:]][kind.rawValue, default: SpendEntry()].add(u)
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
                    if let k = SpendKind(rawValue: kind) { s.kinds[k, default: SpendEntry()].add(e) }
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
    static func record(_ usage: Usage?, purpose: AIPurpose) {
        guard let usage, usage.input + usage.output > 0 else { return }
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

    /// For `--snapshot`: shows totals without writing them.
    func preview(_ sample: SpendBook) { book = sample }

    /// Picks up what another process (a test run) wrote.
    func reload() {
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
            .accessibilityElement(children: .combine)
            .help("What the AI service charged for Emend's requests. OpenRouter reports the amount with every reply; with an Anthropic key it is worked out from list prices. Requests on your ChatGPT plan cost nothing extra: they count against the plan's allowance.")
        }
    }
}

// MARK: - In Settings → Writing Stats

struct SpendSection: View {
    @ObservedObject var spend = Spend.shared
    @ObservedObject var settings = AppSettings.shared
    @Loc private var confirmReset = false

    var body: some View {
        let s = spend.book.summary()
        Section("AI cost") {
            LabeledContent("Today", value: Spend.money(s.today.cost))
            LabeledContent("This month", value: Spend.money(s.month.cost) + (s.monthlyRate.map { "  (about \(Spend.money($0)) a month at this rate)" } ?? ""))
            LabeledContent("Last month", value: Spend.money(s.lastMonth.cost))
            LabeledContent(s.since.map { "Since \($0)" } ?? "In total", value: "\(Spend.money(s.allTime.cost)) · \(s.allTime.requests.formatted()) requests")
            ForEach(SpendKind.allCases.filter { (s.kinds[$0]?.requests ?? 0) > 0 }, id: \.self) { k in
                let e = s.kinds[k] ?? SpendEntry()
                LabeledContent("This month: \(k.label.lowercased())", value: "\(Spend.money(e.cost)) · \(e.requests.formatted()) requests · \(((e.input + e.output) / 1000).formatted())k tokens")
                    .foregroundStyle(.secondary)
            }
            if s.allTime.unpriced > 0 {
                Text("\(s.allTime.unpriced) requests had no price (the service didn't report one) and are not in these totals.").font(.caption).foregroundStyle(.orange)
            }
            if s.allTime.planRequests > 0 {
                LabeledContent("ChatGPT plan, this month") {
                    HStack {
                        Text(s.month.planLine ?? "No requests")
                        Link("Manage usage", destination: URL(string: ChatGPTPlan.usageSettings)!)
                    }
                }
                Text("Requests on your ChatGPT plan cost nothing extra and are not in the amounts above; \"worth\" is what a pay-per-token key would have been charged for them. They use the plan's allowance, and ChatGPT shows how much is left.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle(isOn: $settings.showSpendInMenuBar) {
                Text("Show this month's cost in the menu bar")
                Text("The amount the AI service reported for Emend's requests, next to the icon.")
            }
            Button("Reset cost…", role: .destructive) { confirmReset = true }
                .confirmationDialog("Delete the recorded AI cost?", isPresented: $confirmReset) {
                    Button("Delete", role: .destructive) { spend.reset() }
                } message: { Text("This can't be undone.") }
        }
    }
}
