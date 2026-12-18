import Foundation

/// `--realtest`: the owner's own sentences, each with the text Grammarly turned it into. Every sentence goes through
/// the live `Checker` (its language detection, filters, spell checker and offline rules, with the owner's settings),
/// one message per request and timed, because that is what checking while typing looks like. It prints four results:
/// - old: the grammar pass as it was before `ChatRules.widerFixes`;
/// - filter: the same reply from the model, with the wider filter;
/// - new: what the app shows now (wider filter, and the prompt told the writer's first language);
/// - style: `new`, with the Clarity or tone rewrite accepted wherever the style pass offers one.
/// A local model is asked even when the app would find it too small for grammar.
/// `--realtest replay FILE` scores the replies saved in an earlier run's output again, without asking any model:
/// the way to see what a change to the filter does without sending the text anywhere a second time.
enum RealSet {
    struct Case {
        var text: String
        /// What it should become. The same as `text` for sentences that must be left alone.
        var want: String
        var language = "en-US"
        /// Where the expected answer comes from.
        var source = "Grammarly"
        /// Other answers that are just as right (Grammarly reworded a sentence that was already correct).
        var also: [String] = []
        /// 1: the sentences the fixes and prompts were worked out on. 2: added afterwards, to measure on text nothing was tuned to.
        var batch = 1
    }

    /// The sentences live outside the source, in a file that is not committed: they are the owner's own messages.
    /// By default `local/real-sentences.json` under the folder the test is run from; `--file PATH` names another.
    /// A `.json` file is a list of cases with the fields above (only `text` and `want` are needed). Any other file
    /// has one sentence per line: `text => what it should become`, or the text alone when it must be left as it is;
    /// lines starting with `#` are comments.
    nonisolated(unsafe) static var fromFile: [Case]?
    static let defaultFile = FileManager.default.currentDirectoryPath + "/local/real-sentences.json"
    static var cases: [Case] { fromFile ?? read(defaultFile) ?? [] }

    static func read(_ path: String) -> [Case]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        if path.hasSuffix(".json") {
            struct Row: Decodable { var text: String; var want: String?; var language: String?; var source: String?; var also: [String]?; var batch: Int? }
            guard let rows = try? JSONDecoder().decode([Row].self, from: data) else { return nil }
            return rows.map { Case(text: $0.text, want: $0.want ?? $0.text, language: $0.language ?? "en-US", source: $0.source ?? "Grammarly", also: $0.also ?? [], batch: $0.batch ?? 1) }
        }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }.map { line in
            let parts = line.components(separatedBy: " => ")
            return Case(text: parts[0], want: parts.count > 1 ? parts[1] : parts[0], source: "the file", batch: 3)
        }
    }

    /// How many requests had to be made a second time because the reply had no answer for a sentence.
    nonisolated(unsafe) static var asks = 0

    struct Reply {
        var raw = ""
        /// The sentences as the model returned them, in reading order.
        var text = ""
        var seconds = 0.0
        var error: String?
    }

    /// The sentences of `text` the live checker would send, numbered as it numbers them while typing: the one at
    /// the caret (the end) first.
    static func numbered(_ text: String) -> [Int: String] {
        let quote = TextTools.quoteStart(text) ?? Int.max
        let list = TextTools.sentences(text).filter { $0.text.count >= 3 && $0.range.location < quote }
        var byID: [Int: String] = [:]
        for (i, s) in list.reversed().enumerated() { byID[i + 1] = s.text }
        return byID
    }

    static func ask(_ byID: [Int: String], system: String, schema: [String: Any], client: LLMClient, purpose: AIPurpose = .check) async -> Reply {
        var r = Reply()
        guard !byID.isEmpty else { return r }
        let user = CheckPrompt.user(byID.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
        let start = Date()
        // As the app does: a reply with no answer for a sentence is asked for once more.
        for attempt in 0..<2 {
            do { r.raw = try await client.complete(system: system, messages: [.init(role: .user, text: user)], jsonSchema: schema, purpose: purpose) }
            catch { r.error = error.localizedDescription }
            // (A style reply has another shape and never reads as unanswered.)
            if r.error != nil || ChatRules.unanswered(r.raw, sentences: byID).isEmpty { break }
            if attempt == 0 { asks += 1 }
        }
        r.seconds = Date().timeIntervalSince(start)
        if let d = extractJSONObject(r.raw), let reply = try? JSONDecoder().decode(CorrectPrompt.Reply.self, from: d) {
            r.text = reply.sentences.sorted { $0.id > $1.id }.map(\.text).joined(separator: " ")
        }
        return r
    }

    /// The text after every fix the live checker would show for these replies is accepted.
    @MainActor
    static func shown(_ text: String, grammar: Reply, style: Reply? = nil, wider: Bool) -> (out: String, error: String?, styled: Int) {
        ChatRules.widerFixes = wider
        defer { ChatRules.widerFixes = true }
        let checker = Checker()
        checker.load(text)
        let byID = numbered(text)
        WordDiff.language = checker.language
        if let e = grammar.error { return (text, e, 0) }
        guard let parsed = CorrectPrompt.parse(grammar.raw, sentences: byID, spaceless: checker.language.isSpaceless) else { return (text, "unreadable reply", 0) }
        let said = ChatRules.said(grammar.raw, sentences: byID)
        for (id, fixes) in parsed { if let s = byID[id] { checker.seed(sentence: s, fixes: fixes, said: said[id]) } }
        var fromStyle = Set<String>()
        if let style, style.error == nil, let parsed = CheckPrompt.parse(style.raw, sentences: byID) {
            for (id, list) in parsed {
                guard let s = byID[id] else { continue }
                let rewrites = list.filter(\.kind.isSentenceLevel)
                fromStyle.formUnion(rewrites.map(\.replacement))
                checker.seed(sentence: s, style: rewrites)
            }
        }
        // Accept everything shown, as the owner does, then whatever shows next (a question mark the checker holds
        // back while its word has another fix), at most three rounds. A sentence rewrite replaces the word fixes
        // under it, and is only taken in the first round.
        var out = text, styled = 0
        for round in 0..<3 {
            let whole = round == 0 ? checker.issues.filter(\.kind.isSentenceLevel) : []
            let words = checker.issues.filter { i in !i.kind.isSentenceLevel && !whole.contains { NSIntersectionRange($0.range, i.range).length > 0 } }
            let accepted = whole + words
            if accepted.isEmpty { break }
            if round == 0 { styled = whole.filter { fromStyle.contains($0.replacement) }.count }
            out = GrammarService.applyAll(accepted, to: out)
            checker.didAccept(accepted)
            checker.load(out)
        }
        return (out, nil, styled)
    }

    /// The replies saved in the `RESULT` line of an earlier run, by sentence number.
    static func saved(in path: String) -> [Int: [String: Any]]? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8),
              let line = text.split(separator: "\n").last(where: { $0.hasPrefix("RESULT ") }),
              let json = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(7).utf8)) as? [String: Any],
              let rows = json["rows"] as? [[String: Any]] else { return nil }
        var out: [Int: [String: Any]] = [:]
        for r in rows { if let n = r["n"] as? Int { out[n] = r } }
        return out
    }

    /// A saved reply as the model sent it. Runs from before replies were saved whole only have the corrected text:
    /// that is cut back into sentences, which works when it has as many as the original.
    /// `language` and `hint` are today's: a reply saved for another language's prompt, or without today's hint, is not this run's.
    static func replayed(_ row: [String: Any]?, _ key: String, old: String? = nil, for byID: [Int: String], text: String, language: String, hint: String?) -> Reply? {
        guard let row, (row["text"] as? String) == text else { return Reply(error: "not in the saved run") }
        if let saved = row["language"] as? String, saved != language { return Reply(error: "saved for another language") }
        if key == "rawHint", let saved = row["hint"] as? String, saved != (hint ?? "") { return Reply(error: "saved for another prompt") }
        if let raw = row[key] as? String {
            let seconds = (row[key == "raw" ? "seconds" : key == "rawHint" ? "secondsHint" : "styleSeconds"] as? Double) ?? 0
            return raw.isEmpty ? nil : Reply(raw: raw, text: (row[key == "raw" ? "model" : "modelHint"] as? String) ?? "", seconds: seconds)
        }
        guard let old, let joined = row[old] as? String else { return nil }
        let parts = byID.count == 1 ? [joined] : TextTools.sentences(joined).map(\.text)
        guard parts.count == byID.count else { return Reply(error: "saved reply can't be cut into its sentences") }
        let items = parts.reversed().enumerated().map { ["id": $0.offset + 1, "text": $0.element] as [String: Any] }
        guard let data = try? JSONSerialization.data(withJSONObject: ["sentences": items]) else { return nil }
        return Reply(raw: String(data: data, encoding: .utf8) ?? "", text: joined)
    }

    @MainActor
    static func run(_ client: LLMClient?, label: String, replay: [Int: [String: Any]]? = nil) async {
        print("Real sentences, model: \(label)")
        let settings = AppSettings.shared
        let second = settings.otherLanguageCode.isEmpty ? "none" : WritingLanguage.find(settings.otherLanguageCode).name
        print("Settings: main language \(settings.language.name), second language \(second), strictness \(settings.strictness.rawValue), "
              + "clarity \(settings.fluency ? "on" : "off"), tone \(settings.toneCheck ? "on" : "off")")
        // How many sentences each result was measured on, per batch (a replayed file may not have every reply).
        let arms = ["old", "filter", "new", "style"]
        var rows: [[String: Any]] = []
        var totals: [Int: [String: Int]] = [:]
        var worse: [Int] = [], touchedKeep: [Int] = []
        var times: [Double] = [], styleTimes: [Double] = []
        // Grammarly curls quotes it touches; a model may or may not.
        func norm(_ s: String) -> String { EvalSet.normal(s).replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"") }
        func plain(_ s: String) -> String { norm(s).replacingOccurrences(of: ",", with: "") }
        let cases = cases
        guard !cases.isEmpty else { print("No sentences: put them in \(defaultFile) or name a file with --file."); return }
        for (n, c) in cases.enumerated() {
            // The language is the one the live checker settles on for this text, not the one the case is filed under.
            let probe = Checker()
            probe.load(c.text)
            let language = probe.language
            let byID = numbered(c.text)
            let hint = settings.firstLanguageName(checking: language)
            func system(_ first: String?) -> String {
                CorrectPrompt.system(languageName: language.name, dictionary: ChatRules.terms(in: c.text, checked: language).sorted() + settings.dictionary, preferences: settings.customInstructions, firstLanguage: first, mixes: settings.mixedLanguageName(checking: language))
            }
            var a = Reply(error: "no model"), b = a
            // The style pass, as `runAI` sends it once the grammar reply is in: sentences of five words or more.
            var style: Reply?
            let long = byID.filter { WordDiff.words($0.value).count >= 5 }
            if let replay {
                a = replayed(replay[n + 1], "raw", old: "todayModel", for: byID, text: c.text, language: language.code, hint: hint) ?? a
                // A file from before the first-language prompt has no reply to it: that column is not measured.
                b = hint == nil ? a : replayed(replay[n + 1], "rawHint", for: byID, text: c.text, language: language.code, hint: hint) ?? Reply(error: "not in this file")
                style = replayed(replay[n + 1], "rawStyle", for: byID, text: c.text, language: language.code, hint: hint)
            } else if let client {
                a = await ask(byID, system: system(nil), schema: CorrectPrompt.schema, client: client)
                b = hint == nil ? a : await ask(byID, system: system(hint), schema: CorrectPrompt.schema, client: client)
                if settings.fluency || settings.toneCheck, !long.isEmpty {
                    WordDiff.language = language
                    style = await ask(long, system: CheckPrompt.system(probe.options), schema: CheckPrompt.schema, client: client)
                }
            }
            let results = [shown(c.text, grammar: a, wider: false), shown(c.text, grammar: a, wider: true),
                           shown(c.text, grammar: b, wider: true), shown(c.text, grammar: b, style: style, wider: true)]
            let wants = [c.want] + c.also
            // Commas aside, because Grammarly adds more of them than most writers would. Not where a comma is the
            // whole point (or the text must be left alone): there only the exact answer counts.
            let commaOnly = plain(c.text) == plain(c.want)
            func exact(_ r: (out: String, error: String?, styled: Int)) -> Bool { r.error == nil && wants.map(norm).contains(norm(r.out)) }
            func good(_ r: (out: String, error: String?, styled: Int)) -> Bool {
                commaOnly ? exact(r) : r.error == nil && wants.map(plain).contains(plain(r.out))
            }
            func mark(_ r: (out: String, error: String?, styled: Int)) -> String { r.error != nil ? "ERR " : exact(r) ? "ok  " : good(r) ? "near" : "diff" }
            var sum = totals[c.batch] ?? ["n": 0]
            sum["n", default: 0] += 1
            // The style column only counts sentences the style pass was asked about and answered.
            let styleMeasured = style != nil && style?.error == nil
            for (arm, r) in zip(arms, results) where good(r) && (arm != "style" || styleMeasured) { sum[arm, default: 0] += 1 }
            for (arm, r) in zip(arms, results) where r.error == nil && (arm != "style" || styleMeasured) { sum["#" + arm, default: 0] += 1 }
            totals[c.batch] = sum
            if good(results[0]), results[2].error == nil, !good(results[2]) { worse.append(n + 1) }
            if c.text == c.want, results[3].styled > 0 { touchedKeep.append(n + 1) }
            times.append(b.seconds)
            if let style { styleTimes.append(style.seconds) }

            print("\n\(n + 1). wrote   \(c.text)")
            print("   want    \(c.want)")
            if language.code.prefix(2) != c.language.prefix(2) { print("   NOTE    the live checker reads this as \(language.name)") }
            print(String(format: "   old     %@ %5.1fs  %@", mark(results[0]), a.seconds, results[0].error ?? results[0].out))
            print(String(format: "   filter  %@         %@", mark(results[1]), results[1].error ?? results[1].out))
            print(String(format: "   new     %@ %5.1fs  %@", mark(results[2]), b.seconds, results[2].error ?? results[2].out))
            if a.error == nil { print("           the model said             \(a.text)") }
            if hint != nil, b.error == nil, b.text != a.text { print("           and with the first language \(b.text)") }
            if let style {
                print(String(format: "   style   %@ %5.1fs  %@", mark(results[3]), style.seconds,
                             style.error ?? (results[3].styled == 0 ? "(no rewrite offered)" : results[3].out)))
            }
            var row: [String: Any] = ["n": n + 1, "text": c.text, "want": c.want, "keep": c.text == c.want, "batch": c.batch,
                                      "language": language.code, "hint": hint ?? "", "model": a.text, "modelHint": b.text,
                                      "raw": a.raw, "rawHint": b.raw, "rawStyle": style?.raw ?? "",
                                      "seconds": a.seconds, "secondsHint": b.seconds, "styleSeconds": style?.seconds ?? 0, "styled": results[3].styled]
            for (arm, r) in zip(arms, results) { row[arm] = r.out; row[arm + "OK"] = good(r); row[arm + "Exact"] = exact(r); row[arm + "Error"] = r.error ?? "" }
            rows.append(row)
        }
        print("")
        func median(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.sorted()[v.count / 2] }
        for (batch, sum) in totals.sorted(by: { $0.key < $1.key }) {
            let parts = arms.map { arm -> String in
                let m = sum["#" + arm] ?? 0, n = sum["n"] ?? 0
                return "\(arm) " + (m == 0 ? "not measured" : m < n ? "\(sum[arm] ?? 0) (of the \(m) measured)" : String(sum[arm] ?? 0))
            }.joined(separator: ", ")
            print("Batch \(batch)\(batch == 1 ? " (tuned on)" : batch == 3 ? " (from the file)" : " (fresh)"), \(sum["n"] ?? 0) sentences, same as Grammarly (commas aside): \(parts)")
        }
        if asks > 0 { print("Replies with an empty sentence, asked for again: \(asks)") }
        print("Right with the old filter and not now: \(worse.isEmpty ? "none" : worse.map(String.init).joined(separator: ", "))")
        print("Correct sentences the style pass still rewrites: \(touchedKeep.isEmpty ? "none" : touchedKeep.map(String.init).joined(separator: ", "))")
        print(String(format: "Grammar request: median %.1fs, slowest %.1fs. Style request: median %.1fs, slowest %.1fs.",
                     median(times), times.max() ?? 0, median(styleTimes), styleTimes.max() ?? 0))
        if let json = try? JSONSerialization.data(withJSONObject: ["model": label, "rows": rows], options: [.sortedKeys]) {
            print("\nRESULT " + (String(data: json, encoding: .utf8) ?? ""))
        }
    }
}
