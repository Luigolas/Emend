import AppKit

/// The blue suggestions: wording a native speaker would put differently, offered one phrase at a time. The model
/// returns each sentence as a native speaker would write it; what changed is cut into phrases, and a reply that
/// changes most of the sentence is not shown at all. The grammar pass (`CorrectPrompt`) stays the judge of mistakes:
/// this pass never offers a punctuation or capital-letter change, and a suggestion that touches a marked mistake
/// waits until that mistake is dealt with.
enum NaturalPrompt {
    static let explanation = "Sounds more natural"

    /// `firstLanguage`: the writer's own language when the text is in another one.
    static func system(languageName: String, firstLanguage: String? = nil, dictionary: [String] = []) -> String {
        let hint = firstLanguage.map { " The writer's first language is \($0)." } ?? ""
        let carried = firstLanguage.map { ", or wording carried over from \($0)" } ?? ""
        let calques = firstLanguage.map { "\n- An expression translated word for word from \($0), which a native speaker understands but would never say, gets the expression they would use. Mind false friends: a word that looks like a \($0) word may mean something else in \(languageName)." } ?? ""
        let learner = firstLanguage != nil
        return """
        You help a writer sound like a native speaker of \(languageName) in chat messages.\(hint) You get numbered \
        sentences. Return each one the way a native speaker would naturally write that same message.

        Rules:
        - Most sentences already sound natural. Return those exactly as they were given, character for character.
        - Change only wording a native speaker would not use there: an unidiomatic phrase, a word that is not the usual \
        one next to its neighbours, a roundabout construction\(carried). Put the usual wording in its place and leave \
        every other word as it is.\(calques)
        - Small steps: change a phrase or two, never the whole sentence. A sentence that would need rewriting from start \
        to end is returned as it was given.
        - Say exactly the same thing: nothing added, nothing dropped, the same certainty, politeness and emphasis.
        - Keep the writer's voice. A casual message stays casual: keep slang, swearing, fillers ("bro", "lol", "to be \
        honest"), abbreviations, emoji and small letters. Never make it more formal, more polite or more complete.
        - A correct word is not swapped for a synonym, and a sentence that reads fine is not shortened or reordered. \
        "Nobody says it that way" is a reason to change something; "this is a bit better" is not.
        - Leave punctuation and capital letters as they are. Keep names, numbers, links, code and words from another \
        language.\(dictionary.isEmpty ? "" : "\n- These words are the writer's own terms, never change them: " + dictionary.prefix(200).joined(separator: ", ") + ".")
        - Return every sentence, with the same id, as JSON.

        Example
        Input: {"sentences":[{"id":1,"text":"ok bro, tell me if you have some doubt about the setup"},{"id":2,"text":"I'll take a look at it tomorrow morning."},{"id":3,"text":"We made a party for her birthday and it was very funny."},{"id":4,"text":"Could you put some order in this folder?"},{"id":5,"text":"The first layer came out really clean, so I'm happy with it."}\(learner ? ",{\"id\":6,\"text\":\"I have a lot of desire to see the result, it is the same to me if it takes long.\"}" : "")]}
        Output: {"sentences":[{"id":1,"text":"ok bro, let me know if you have any questions about the setup"},{"id":2,"text":"I'll take a look at it tomorrow morning."},{"id":3,"text":"We threw a party for her birthday and it was really fun."},{"id":4,"text":"Could you tidy up this folder?"},{"id":5,"text":"The first layer came out really clean, so I'm happy with it."}\(learner ? ",{\"id\":6,\"text\":\"I can't wait to see the result, I don't mind if it takes long.\"}" : "")]}
        """
    }

    /// Parses the reply into suggestions per sentence. A sentence the model left out has none.
    static func parse(_ raw: String, sentences: [Int: String]) -> [Int: [LocalIssue]]? {
        guard let data = extractJSONObject(raw), let reply = try? JSONDecoder().decode(CorrectPrompt.Reply.self, from: data) else { return nil }
        var out: [Int: [LocalIssue]] = [:]
        for id in sentences.keys { out[id] = [] }
        for item in reply.sentences {
            guard let original = sentences[item.id] else { continue }
            out[item.id] = issues(from: original, to: item.text)
        }
        return out
    }

    /// At most this many suggestions in one sentence: more than that is a rewrite handed over in pieces.
    static let most = 3

    /// The phrases that differ between the sentence and the model's version of it, as blue suggestions.
    static func issues(from original: String, to naturalRaw: String) -> [LocalIssue] {
        var natural = naturalRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Ending punctuation is the writer's call, as in the grammar pass.
        if let end = original.last, let nEnd = natural.last {
            if end.isLetter || end.isNumber, ".!?".contains(nEnd) { natural = String(natural.dropLast()) }
            else if ".!?,;:".contains(end), nEnd.isLetter || nEnd.isNumber { natural.append(end) }
        }
        guard !natural.isEmpty, natural != original else { return [] }
        let words = WordDiff.words(original)
        let raw = WordDiff.changes(from: original, to: natural)
        guard !raw.isEmpty else { return [] }
        // A step keeps most of the sentence. Less than half kept is a new sentence, which this pass doesn't offer.
        let core = { (w: String) in w.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        let a = words.map { core($0.word) }, b = WordDiff.words(natural).map { core($0.word) }
        if 1 - Double(CorrectPrompt.lcs(a, b)) / Double(max(a.count, b.count, 1)) > 0.5 { return [] }

        let polarity = ChatRules.flipsPolarity(original, natural)
        let same = { (s: String) in s.lowercased().filter { $0.isLetter || $0.isNumber } }
        var out: [LocalIssue] = []
        for c in phrases(ChatRules.joinMoves(raw, in: original), in: original) where !ChatRules.touchesLink(c) && !ChatRules.dropsQuestion(c) {
            guard let c = CorrectPrompt.withNeighbour(c, words: words, in: original) else { continue }
            // Punctuation and capital letters belong to the grammar pass.
            if same(c.original) == same(c.replacement) || sameButContracted(c.original, c.replacement) { continue }
            if ChatRules.cutsName(c.original, c.replacement) || ChatRules.flipsMeaning(c.original, c.replacement, sentenceFlips: polarity)
                || ChatRules.changesNumber(c.original, c.replacement) { continue }
            out.append(LocalIssue(location: c.range.location, length: c.range.length, kind: .clarity, original: c.original,
                                  replacement: c.replacement, explanation: explanation))
        }
        return out.count > most ? [] : out
    }

    /// Changes with at most one unchanged word between them are one phrase: "In the actuality I" → "I currently"
    /// and not a removal followed by an addition, "I say you something" → "let you know" and not two halves that
    /// make no sense alone.
    static func phrases(_ changes: [WordDiff.Change], in original: String) -> [WordDiff.Change] {
        let ns = original as NSString
        var out: [WordDiff.Change] = []
        for c in changes.sorted(by: { $0.range.location < $1.range.location }) {
            if let last = out.last, c.range.location >= NSMaxRange(last.range) {
                let between = ns.substring(with: NSRange(location: NSMaxRange(last.range), length: c.range.location - NSMaxRange(last.range))).trimmingCharacters(in: .whitespaces)
                if WordDiff.words(between).count <= 1, !between.contains(where: { ".!?;:".contains($0) }) {
                    let r = NSUnionRange(last.range, c.range)
                    out[out.count - 1] = .init(range: r, original: ns.substring(with: r), replacement: [last.replacement, between, c.replacement].filter { !$0.isEmpty }.joined(separator: " "))
                    continue
                }
            }
            out.append(c)
        }
        return out
    }

    /// "I will" and "I'll" are the same wording: which one to write is the writer's choice.
    static func sameButContracted(_ a: String, _ b: String) -> Bool {
        let open = { (s: String) -> String in
            var t = " " + s.lowercased().replacingOccurrences(of: "’", with: "'") + " "
            for (short, long) in [("won't", "will not"), ("can't", "can not"), ("cannot", "can not"), ("n't", " not"), ("'ll", " will"), ("'re", " are"), ("'ve", " have"), ("'m", " am"), ("'d", " would"), ("'s", " is"),
                                  ("gonna", "going to"), ("wanna", "want to")] {
                t = t.replacingOccurrences(of: short, with: long)
            }
            return t.split(separator: " ").joined(separator: " ")
        }
        return open(a) == open(b)
    }

    /// Whether a suggestion takes away a word of the writer's other language: English put into a Spanish message, or
    /// the other way round, is how they write.
    @MainActor static func dropsBorrowedWord(_ issue: Issue, checked: WritingLanguage) -> Bool {
        let core = { (w: String) in w.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        let kept = Set(WordDiff.words(issue.replacement).map { core($0.word) })
        return WordDiff.words(issue.original).contains { !kept.contains(core($0.word)) && ChatRules.isBorrowed($0.word, checked: checked) }
    }
}

// MARK: - --naturaltest

/// `--naturaltest configured --file PATH`: runs sentences (one per line, `text => what it could become`, or the text
/// alone) through the grammar pass and the natural-wording pass with the saved settings, and prints what the app
/// would mark in blue for each. Nothing is scored: wording has no single right answer, the output is for reading.
enum NaturalSet {
    @MainActor
    static func run(_ client: LLMClient, label: String, cases: [RealSet.Case]) async {
        let settings = AppSettings.shared
        if let i = CommandLine.arguments.firstIndex(of: "--natural-effort"), i + 1 < CommandLine.arguments.count, let e = ChatGPTClient.efforts.firstIndex(of: CommandLine.arguments[i + 1]) {
            ChatGPTClient.wordingEffort = e
        }
        print("Natural wording, model: \(label)")
        var times: [Double] = [], offered = 0, total = 0
        for (n, c) in cases.enumerated() {
            let probe = Checker()
            probe.load(c.text)
            let language = probe.language
            let byID = RealSet.numbered(c.text)
            let hint = settings.firstLanguageName(checking: language)
            let terms = ChatRules.terms(in: c.text, checked: language).sorted() + settings.dictionary
            WordDiff.language = language
            let grammar = await RealSet.ask(byID, system: CorrectPrompt.system(languageName: language.name, dictionary: terms, preferences: settings.customInstructions, firstLanguage: hint),
                                            schema: CorrectPrompt.schema, client: client)
            let long = byID.filter { WordDiff.words($0.value).count >= 5 }
            let natural = long.isEmpty ? RealSet.Reply() : await RealSet.ask(long, system: NaturalPrompt.system(languageName: language.name, firstLanguage: hint, dictionary: terms),
                                                                             schema: CorrectPrompt.schema, client: client, purpose: .wording)
            if !long.isEmpty { times.append(natural.seconds) }
            let checker = Checker()
            checker.load(c.text)
            if let fixes = CorrectPrompt.parse(grammar.raw, sentences: byID) {
                let said = ChatRules.said(grammar.raw, sentences: byID)
                for (id, list) in fixes { if let s = byID[id] { checker.seed(sentence: s, fixes: list, said: said[id]) } }
            }
            if let parsed = NaturalPrompt.parse(natural.raw, sentences: long) {
                for (id, list) in parsed { if let s = long[id] { checker.seed(sentence: s, natural: list) } }
            }
            let red = checker.issues.filter { !$0.kind.isSentenceLevel }, blue = checker.issues.filter { $0.kind == .clarity }
            total += 1
            if !blue.isEmpty { offered += 1 }
            print("\n\(n + 1). wrote    \(c.text)")
            if c.want != c.text { print("   could be \(c.want)") }
            if let e = grammar.error ?? natural.error { print("   ERROR    \(e)") }
            print("   language \(language.name)\(checker.asksNatural ? "" : " (no natural-wording pass for this language)")")
            if !red.isEmpty { print("   red      " + red.map { "\($0.original) → \($0.replacement)" }.joined(separator: "  |  ")) }
            print("   blue     " + (blue.isEmpty ? "(nothing)" : blue.map { "\($0.original) → \($0.replacement)" }.joined(separator: "  |  ")))
            print(String(format: "   model    %.1fs  %@", natural.seconds, natural.text))
            // Everything accepted as the owner would: the red first. The sentence is then asked about again, as the
            // app does when a blue suggestion was held back by a red one, and the blue that shows is taken.
            var out = c.text
            for _ in 0..<3 {
                let reds = checker.issues.filter { !$0.kind.isSentenceLevel }
                if reds.isEmpty { break }
                out = GrammarService.applyAll(reds, to: out)
                checker.didAccept(reds)
                checker.load(out)
            }
            if out != c.text {
                let again = RealSet.numbered(out).filter { WordDiff.words($0.value).count >= 5 && !checker.hasNatural($0.value) }
                if !again.isEmpty {
                    let second = await RealSet.ask(again, system: NaturalPrompt.system(languageName: language.name, firstLanguage: hint, dictionary: terms), schema: CorrectPrompt.schema, client: client, purpose: .wording)
                    times.append(second.seconds)
                    if let parsed = NaturalPrompt.parse(second.raw, sentences: again) {
                        for (id, list) in parsed { if let s = again[id] { checker.seed(sentence: s, natural: list) } }
                    }
                }
                let later = checker.issues.filter { $0.kind == .clarity }
                print("   red in   \(out)")
                print("   blue     " + (later.isEmpty ? "(nothing)" : later.map { "\($0.original) → \($0.replacement)" }.joined(separator: "  |  ")))
            }
            let rest = checker.issues.filter { $0.kind == .clarity }
            if !rest.isEmpty { out = GrammarService.applyAll(rest, to: out) }
            print("   accepted \(out)")
        }
        let sorted = times.sorted()
        print(String(format: "\n%d of %d sentences got a blue suggestion. Natural-wording request: median %.1fs, slowest %.1fs.",
                     offered, total, sorted.isEmpty ? 0 : sorted[sorted.count / 2], sorted.last ?? 0))
    }
}
