import AppKit
import NaturalLanguage

struct Sentence: Equatable {
    var range: NSRange   // UTF-16, in the field text
    var text: String
}

/// An issue found by the AI, located relative to its sentence so it survives edits elsewhere in the text.
struct LocalIssue: Codable, Equatable {
    var location: Int
    var length: Int
    var kind: IssueKind
    var original: String
    var replacement: String
    var explanation: String
}

enum TextTools {
    static func sentences(_ text: String) -> [Sentence] {
        guard !text.isEmpty else { return [] }
        let tok = NLTokenizer(unit: .sentence)
        tok.string = text
        var out: [Sentence] = []
        tok.enumerateTokens(in: text.startIndex..<text.endIndex) { r, _ in
            let ns = NSRange(r, in: text)
            let s = String(text[r])
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, trimmed.contains(where: \.isLetter) else { return true }
            let lead = s.prefix(while: { $0.isWhitespace || $0.isNewline }).utf16.count
            out.append(Sentence(range: NSRange(location: ns.location + lead, length: trimmed.utf16.count), text: trimmed))
            return true
        }
        return out
    }

    /// Words that are clearly not prose: links, handles, code, numbers, acronyms.
    static func isSkippable(_ word: String) -> Bool {
        if word.count < 2 { return true }
        if word.contains(where: { $0.isNumber || "@#/_\\.:<>{}[]=".contains($0) }) { return true }
        if word.count <= 6, word == word.uppercased() { return true }
        return false
    }

    /// Fast, offline spelling check with the macOS spell checker.
    @MainActor
    static func spelling(_ text: String, language: String, ignored: Set<String>) -> [Issue] {
        let checker = NSSpellChecker.shared
        // No dictionary for this language: checking against another one would flag every word.
        guard !language.isEmpty, checker.availableLanguages.contains(language) else { return [] }
        let ns = text as NSString
        var issues: [Issue] = []
        var start = 0
        while start < ns.length, issues.count < 200 {
            let r = checker.checkSpelling(of: text, startingAt: start, language: language, wrap: false,
                                          inSpellDocumentWithTag: 0, wordCount: nil)
            guard r.location != NSNotFound, r.length > 0, r.location >= start else { break }
            let word = ns.substring(with: r)
            if !ignored.contains(word.lowercased()), !isSkippable(word) {
                let fix = checker.correction(forWordRange: r, in: text, language: language, inSpellDocumentWithTag: 0)
                    ?? checker.guesses(forWordRange: r, in: text, language: language, inSpellDocumentWithTag: 0)?.first
                if let fix, fix != word {
                    issues.append(Issue(range: r, kind: .spelling, original: word, replacement: fix, explanation: ""))
                }
            }
            start = NSMaxRange(r)
        }
        return issues
    }

    private static let abbreviations: Set<String> = ["e.g.", "i.e.", "etc.", "vs.", "mr.", "mrs.", "ms.", "dr.", "st.", "no.", "approx.", "inc.", "ltd."]

    private static let questionStarts: Set<String> = ["what", "why", "how", "when", "where", "who", "whom", "whose", "which",
        "can", "could", "would", "will", "should", "shall", "do", "does", "did", "is", "are", "am", "was", "were", "have", "has", "may"]

    /// Local punctuation rules the AI tends to skip: a missing full stop / question mark at the end of a sentence and a
    /// lowercase first letter. `skip` says whether a range is still being typed.
    static func punctuation(_ sentences: [Sentence], skip: (NSRange) -> Bool) -> [Issue] {
        var out: [Issue] = []
        // A chat message usually ends without a full stop: only a missing question mark is asked for there. "Ends"
        // means the last real sentence; a link or a "Thanks" after it doesn't count.
        let lastProse = sentences.last { WordDiff.words($0.text).count >= 4 }?.range.location
        for s in sentences {
            let words = WordDiff.words(s.text)
            guard words.count >= 4, let first = words.first, let last = words.last else { continue }
            let endsText = s.range.location == lastProse
            // List items and quotes aren't held to sentence rules.
            if let c = first.word.first, "-*•>#".contains(c) || (first.word.dropLast().allSatisfy(\.isNumber) && ".)".contains(first.word.last!)) { continue }

            // End punctuation
            if let end = last.word.last, end.isLetter || end.isNumber {
                let range = NSRange(location: s.range.location + last.range.location, length: last.range.length)
                if !skip(NSRange(location: range.location, length: range.length + 1)) {
                    let question = questionStarts.contains(first.word.lowercased().trimmingCharacters(in: .punctuationCharacters))
                    if question || !endsText { out.append(Issue(range: range, kind: .punctuation, original: last.word, replacement: last.word + (question ? "?" : "."),
                                     explanation: question ? "This is a question, so end it with a question mark." : "End the sentence with a full stop.")) }
                }
            }

            // Capital letter at the start of each sentence, including ones the splitter missed ("done. we left").
            // Only plain lowercase words, so "iPhone" or "eBay" are left alone.
            for (k, word) in words.enumerated() {
                if k > 0 {
                    let prev = words[k - 1].word.lowercased()
                    guard let end = prev.last, ".!?".contains(end), !abbreviations.contains(prev),
                          !(prev.dropLast().contains(".")) else { continue }
                }
                let w = word.word
                if let c = w.first, c.isLowercase, c.isLetter, w.dropFirst().allSatisfy({ !$0.isUppercase }), w.count > 1 || c == "i", !ChatRules.isCasualOpener(w) {
                    let range = NSRange(location: s.range.location + word.range.location, length: word.range.length)
                    if !skip(range) {
                        out.append(Issue(range: range, kind: .capitalization, original: w, replacement: w.prefix(1).uppercased() + w.dropFirst(),
                                         explanation: "Start a sentence with a capital letter."))
                    }
                }
            }
        }
        return out
    }

    /// How many UTF-16 units of the punctuation that `wanted` ends with (and `have` lacks) already follow `range`.
    /// "place" → "place." with ". Love…" after it: 1.
    static func punctuationAlreadyThere(after range: NSRange, in text: NSString, wanted: String, have: String) -> Int {
        let marks = CharacterSet(charactersIn: ".!?,;:…")
        func tail(_ s: String) -> String { String(s.reversed().prefix(while: { $0.unicodeScalars.allSatisfy(marks.contains) }).reversed()) }
        let want = tail(wanted.trimmingCharacters(in: .whitespaces)), got = tail(have.trimmingCharacters(in: .whitespaces))
        guard want.count > got.count, want.hasSuffix(got) || got.isEmpty else { return 0 }
        let extra = String(want.dropLast(got.count))
        let end = NSMaxRange(range)
        let len = (extra as NSString).length
        guard end + len <= text.length else { return 0 }
        let next = text.substring(with: NSRange(location: end, length: len))
        // Any sentence end already there counts: don't add "." after "?" or "!".
        if next == extra || (".!?".contains(extra) && len == 1 && ".!?".contains(next)) { return len }
        return 0
    }

    /// A fix must not add punctuation the text already has right after it ("improveing" → "improving." before a ".").
    static func withoutDoubledPunctuation(_ issue: Issue, in text: NSString) -> Issue? {
        guard !issue.kind.isSentenceLevel, NSMaxRange(issue.range) <= text.length else { return issue }
        let n = punctuationAlreadyThere(after: issue.range, in: text, wanted: issue.replacement, have: issue.original)
        guard n > 0 else { return issue }
        var i = issue
        i.replacement = String(i.replacement.dropLast(n))
        return i.replacement == i.original ? nil : i
    }

    /// Where the quoted part of an email starts (UTF-16 offset): the "On … wrote:" line, a forwarded-message divider,
    /// an Outlook header block, or the first run of ">" lines. Text from there on was written by someone else and is
    /// not checked.
    static func quoteStart(_ text: String) -> Int? {
        let ns = text as NSString
        var found: Int?
        var offset = 0
        var quoteRun = 0, quoteRunStart = 0
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, range, enclosing, stop in
            let line = ns.substring(with: range).trimmingCharacters(in: .whitespaces)
            let lower = line.lowercased()
            offset = range.location
            let attribution = (lower.hasPrefix("on ") && (lower.hasSuffix("wrote:") || lower.hasSuffix("wrote :")) && line.count < 200)
                || lower.hasPrefix("-----original message") || lower.hasPrefix("begin forwarded message")
                || lower.hasPrefix("---------- forwarded message") || lower == "________________________________"
            if attribution, range.location > 0 { found = range.location; stop.pointee = true; return }
            // "From: … / Sent: … / To: …" block
            if lower.hasPrefix("from:"), range.location > 0 {
                let rest = ns.substring(from: NSMaxRange(enclosing)).prefix(300).lowercased()
                if rest.contains("sent:") || rest.contains("date:"), rest.contains("to:") || rest.contains("subject:") { found = range.location; stop.pointee = true; return }
            }
            if line.hasPrefix(">") {
                if quoteRun == 0 { quoteRunStart = range.location }
                quoteRun += 1
                if quoteRun >= 2, quoteRunStart > 0 { found = quoteRunStart; stop.pointee = true }
            } else if !line.isEmpty { quoteRun = 0 }
        }
        _ = offset
        return found
    }

    /// Finds `needle` in `haystack` (exact first, then ignoring case). UTF-16 range.
    static func locate(_ needle: String, in haystack: String) -> NSRange? {
        guard !needle.isEmpty else { return nil }
        let h = haystack as NSString
        var r = h.range(of: needle)
        if r.location == NSNotFound { r = h.range(of: needle, options: .caseInsensitive) }
        return r.location == NSNotFound ? nil : r
    }
}

// MARK: - AI prompt

enum CheckPrompt {
    static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "issues": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": [
                        "sentence": ["type": "integer"],
                        "kind": ["type": "string", "enum": IssueKind.allCases.map(\.rawValue)],
                        "original": ["type": "string"],
                        "replacement": ["type": "string"],
                        "explanation": ["type": "string"],
                    ],
                    "required": ["sentence", "kind", "original", "replacement", "explanation"],
                    "additionalProperties": false,
                ],
            ],
        ],
        "required": ["issues"],
        "additionalProperties": false,
    ]

    struct Options: Hashable {
        var languageName: String
        var tone: Tone
        var strictness: Strictness
        var toneCheck: Bool
        var dictionary: [String] = []
    }

    static func system(_ o: Options) -> String {
        var s = """
        You are the proofreader inside a Mac writing app. The user is typing in \(o.languageName). \
        You get numbered sentences and return the problems you find as JSON.

        Kinds:
        - "spelling": a misspelled word.
        - "grammar": a grammar, agreement, tense, article or word-form mistake.
        - "punctuation": a missing or wrong full stop, question mark, comma, apostrophe or other punctuation mark.
        - "capitalization": a missing capital letter (start of a sentence, names, "I") or a wrong one.
          For spelling, grammar, punctuation and capitalization, "original" is the shortest exact span that has to change (usually 1-3 words) and "replacement" is its fix.
        - "clarity": the whole sentence is awkward, confusing, wordy or could be clearly better. "original" is the entire sentence exactly as given and "replacement" is the improved sentence, with any spelling and grammar fixes included. At most one clarity issue per sentence.
        """
        if o.toneCheck {
            s += """

            - "tone": the sentence doesn't fit the wanted tone (for example it sounds rude, cold, pushy or too casual). "original" is the entire sentence and "replacement" a version in the wanted tone. At most one tone issue per sentence, and not on the same sentence as a clarity issue.
            """
        } else {
            s += "\nNever use the kind \"tone\"."
        }
        s += """


        Look closely for the mistakes good editors catch most often:
        - Commonly confused words: their/there/they're, its/it's, your/you're, then/than, affect/effect, lose/loose, \
        who's/whose, fewer/less (fewer with things you can count), a/an.
        - Subject-verb agreement ("the list of items are" → "is"), verb tense that shifts for no reason, wrong word forms.
        - Missing or extra articles ("I went to store" → "the store").
        - Commas: after an introductory phrase ("After lunch we left" → "After lunch, we left"), before "but", "so" or "and" \
        joining two full sentences, around a name you're addressing ("Thanks John" → "Thanks, John"). Comma splices and \
        run-on sentences: split them or join them properly.
        - Apostrophes in contractions and possessives ("dont" → "don't", "the teams results" → "the team's results").
        - For clarity: wordy phrases, needless passive voice, repeated words, and sentences over about 30 words that \
        read better split in two.

        Rules:
        - Copy "original" character for character from the sentence.
        - Only report a mistake you're sure about. A missed suggestion is better than a wrong one.
        - "explanation" is one short, plain sentence (at most 12 words) saying why, for example "Use 'its' for possession, not 'it's'."
        - Wanted tone: \(o.tone.label). \(o.tone.guidance)
        - How strict: \(o.strictness.guidance)
        - Don't flag names, brands, product terms, URLs, code, emoji, or slang that suits the tone.
        - Never suggest swapping a correct word for a synonym, and never change the meaning, facts, names or numbers.
        - Only suggest a clarity rewrite when it is clearly easier to read, shorter or more natural. Keep the writer's words where they work.\(o.dictionary.isEmpty ? "" : "\n- Never flag these words from the user's dictionary: " + o.dictionary.prefix(200).joined(separator: ", ") + ".")
        - Write replacements in the same language as the sentence.
        - Leave out sentences that have nothing to fix. An empty list is a fine answer.
        """
        return s
    }

    static func user(_ sentences: [(id: Int, text: String)]) -> String {
        let items = sentences.map { ["id": $0.id, "text": $0.text] as [String: Any] }
        let data = (try? JSONSerialization.data(withJSONObject: ["sentences": items], options: [.sortedKeys])) ?? Data()
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    struct Reply: Decodable {
        struct Item: Decodable {
            var sentence: Int
            var kind: String
            var original: String
            var replacement: String
            var explanation: String
        }
        var issues: [Item]
    }

    /// Models often label a rewording as spelling or grammar. The label is checked against what actually changes:
    /// spelling only when the word really is misspelled; a correctly spelled word swapped for a look-alike or another
    /// form ("then" → "than", "go" → "went") is grammar; a different phrase with the same meaning ("waiting for" →
    /// "looking forward to") is a clarity improvement.
    static func verifiedKind(_ kind: IssueKind, original: String, replacement: String) -> IssueKind {
        guard kind == .spelling || kind == .grammar || kind == .capitalization else { return kind }
        let a = WordDiff.words(original).map(\.word), b = WordDiff.words(replacement).map(\.word)
        let letters = { (s: String) in s.lowercased().filter(\.isLetter) }
        if kind == .capitalization { return letters(original) == letters(replacement) ? kind : verifiedKind(.spelling, original: original, replacement: replacement) }
        let misspelled = a.contains { !WordDiff.isWord($0) }
        if kind == .spelling, misspelled { return .spelling }
        // Same letters, other spacing or apostrophes ("alot" → "a lot", "its" → "it's"): a real fix, keep it.
        if letters(original) == letters(replacement) { return kind }
        let shared = Set(a.map { $0.lowercased() }).intersection(b.map { $0.lowercased() })
        let lookAlike = a.count == 1 && b.count == 1 && (WordDiff.sameRoot(a[0], b[0]) || editDistance(a[0].lowercased(), b[0].lowercased()) <= 2)
        if lookAlike || !shared.isEmpty || a.count == 1 && b.count == 1 && a[0].count <= 3 { return misspelled ? .spelling : .grammar }
        return .clarity
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var prev = row[0]; row[0] = i
            for j in 1...b.count {
                let cur = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (a[i - 1] == b[j - 1] ? 0 : 1))
                prev = cur
            }
        }
        return row[b.count]
    }

    /// Parses the reply and locates each issue in its sentence. Unlocatable or no-op issues are dropped.
    static func parse(_ raw: String, sentences: [Int: String]) -> [Int: [LocalIssue]]? {
        guard let data = extractJSONObject(raw), let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return nil }
        var out: [Int: [LocalIssue]] = [:]
        for id in sentences.keys { out[id] = [] }
        for item in reply.issues {
            guard let text = sentences[item.sentence], var kind = IssueKind(rawValue: item.kind) else { continue }
            let original = item.original, replacement = item.replacement
            guard original != replacement, var r = TextTools.locate(original, in: text) else { continue }
            // Models often copy a sentence without its final full stop but write the fix with one: take the
            // punctuation that's really there into the span, so the fix doesn't add a second one.
            r.length += TextTools.punctuationAlreadyThere(after: r, in: text as NSString, wanted: replacement, have: original)
            let explanation = item.explanation.trimmingCharacters(in: .whitespacesAndNewlines)
            let found = (text as NSString).substring(with: r)
            if !kind.isSentenceLevel { kind = verifiedKind(kind, original: found, replacement: replacement) }
            if kind.isSentenceLevel {
                let chunks = WordDiff.changes(from: found, to: replacement)
                if chunks.isEmpty { continue }
                // One word swapped for another: a different form of the same word ("are" → "is") is a grammar fix;
                // anything else ("help" → "assistance") is a synonym swap, not an improvement.
                if chunks.count == 1, let c = chunks.first, WordDiff.words(c.original).count == 1, WordDiff.words(c.replacement).count == 1,
                   c.original.lowercased() != c.replacement.lowercased(), WordDiff.isWord(c.original), WordDiff.isWord(c.replacement) {
                    guard WordDiff.sameRoot(c.original, c.replacement) else { continue }
                    out[item.sentence, default: []].append(LocalIssue(location: r.location + c.range.location, length: c.range.length, kind: .grammar,
                                                                      original: c.original, replacement: c.replacement, explanation: explanation))
                    continue
                }
            }
            if kind.isSentenceLevel || WordDiff.words(found).count <= 4 {
                out[item.sentence, default: []].append(LocalIssue(location: r.location, length: r.length, kind: kind,
                                                                  original: found, replacement: replacement, explanation: explanation))
                continue
            }
            // A "small" fix that spans a long stretch (some models send the whole sentence): split it into the words
            // that actually changed, or treat it as a sentence rewrite when too much changed.
            let chunks = WordDiff.changes(from: found, to: replacement)
            if !chunks.isEmpty, chunks.count <= 4, chunks.allSatisfy({ WordDiff.words($0.original).count <= 3 && WordDiff.words($0.replacement).count <= 3 }) {
                for c in chunks {
                    out[item.sentence, default: []].append(LocalIssue(location: r.location + c.range.location, length: c.range.length, kind: kind,
                                                                      original: c.original, replacement: c.replacement,
                                                                      explanation: chunks.count == 1 ? explanation : ""))
                }
            } else if !chunks.isEmpty {
                out[item.sentence, default: []].append(LocalIssue(location: r.location, length: r.length, kind: .clarity,
                                                                  original: found, replacement: replacement, explanation: explanation))
            }
        }
        // Don't stack two sentence-level suggestions on one sentence.
        for (id, list) in out {
            var seenSentenceLevel = false
            out[id] = list.filter { i in
                guard i.kind.isSentenceLevel else { return true }
                defer { seenSentenceLevel = true }
                return !seenSentenceLevel
            }
        }
        return out
    }
}

/// The grammar pass. The model only returns each sentence corrected; the app finds what changed and decides what kind
/// of fix each change is. Writing a corrected sentence is what language models do well, so small models stay accurate
/// here, where listing problems as structured data makes them invent mistakes.
enum CorrectPrompt {
    static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "sentences": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": ["id": ["type": "integer"], "text": ["type": "string"]],
                    "required": ["id", "text"],
                    "additionalProperties": false,
                ],
            ],
        ],
        "required": ["sentences"],
        "additionalProperties": false,
    ]

    /// `firstLanguage`: the writer's own language when the text is in another one. Nil leaves the prompt without it.
    /// `mixes`: the writer's other language when the text is in their main one: its words are mixed in on purpose.
    static func system(languageName: String, dictionary: [String] = [], preferences: String = "", firstLanguage: String? = nil, mixes: String? = nil) -> String {
        let prefs = preferences.trimmingCharacters(in: .whitespacesAndNewlines)
        let mixed = mixes.map { "\n- The writer mixes \($0) words into their \(languageName) on purpose. Leave every \($0) word exactly as it is: never translate it and never swap it for a \(languageName) word." } ?? ""
        let hint = firstLanguage.map { " The writer's first language is \($0): look for the mistakes its speakers typically make in \(languageName)." } ?? ""
        let carried = firstLanguage.map { "\n- A phrase carried over word for word from \($0) is a mistake: give it the usual wording and change only those words."
            + "\n- So is \($0) word order or article use where \(languageName) has another: put the word where a native speaker puts it (an adverb such as only, really, also, always or already goes before what it is about: \"it is a detail only\" → \"it is only a detail\"), or add or drop the article, and keep every other word as it is. A sentence that already reads like a native speaker's stays as it is."
            + "\n- A \($0) word the writer uses on purpose, as the name of something, stays as it is, with or without quotation marks: don't translate it and don't turn it into a similar \(languageName) word. A \(languageName) word spelled the \($0) way is still a spelling mistake." } ?? ""
        let learner = firstLanguage != nil && languageName.hasPrefix("English")
        return """
        You are a careful proofreader. You get numbered sentences written in \(languageName). Return each sentence \
        with only its real mistakes fixed: spelling, grammar, punctuation and capitalization.\(hint)

        Rules:
        - Change as few words as possible. Keep the writer's own words, meaning, tone and style.
        - Most sentences have no mistakes. Return a correct sentence exactly as it was given, character for character.
        - Never swap a correct word for a synonym. Never rephrase, shorten, lengthen or "improve" a sentence.\(carried)\(mixed)
        - Keep names, numbers, links, code, emoji and slang as they are. Only give a name (a person, place, product, brand or language) its capital letter when it was typed without one: "i use grammarly" → "I use Grammarly". A word you don't recognise is probably a name: never turn it into another word.\(dictionary.isEmpty ? "" : "\n- These words are correct, never change them: " + dictionary.prefix(200).joined(separator: ", ") + ".")
        - A statement that ends in a short question asking the reader to confirm it (right? no? correct? isn't it?) takes a comma before that question: "so I can print it right?" → "so I can print it, right?". Not when the word belongs to the sentence itself: "Did I set it right?" stays.
        - Don't add a full stop at the end of a sentence that has none: the writer may still be typing.\(prefs.isEmpty ? "" : "\n- The writer's standing preferences (follow the ones about spelling, grammar or punctuation; ignore the rest): " + String(prefs.prefix(300)))
        - Return every sentence, with the same id, as JSON.

        Example
        Input: {"sentences":[{"id":1,"text":"I has a apple and it are red."},{"id":2,"text":"John died."},{"id":3,"text":"Their going to the store tomorow"},{"id":4,"text":"She has been passed away last year."}\(learner ? ",{\"id\":5,\"text\":\"I did a mistake in the report and now is late.\"},{\"id\":6,\"text\":\"That was a detail only, so I used the settings of the printer as starting point.\"},{\"id\":7,\"text\":\"I only wanted a quick look, to be honest.\"}" : "")]}
        Output: {"sentences":[{"id":1,"text":"I have an apple and it is red."},{"id":2,"text":"John died."},{"id":3,"text":"They're going to the store tomorrow"},{"id":4,"text":"She passed away last year."}\(learner ? ",{\"id\":5,\"text\":\"I made a mistake in the report and now it is late.\"},{\"id\":6,\"text\":\"That was only a detail, so I used the printer settings as a starting point.\"},{\"id\":7,\"text\":\"I only wanted a quick look, to be honest.\"}" : "")]}
        """
    }

    struct Reply: Decodable {
        struct Item: Decodable { var id: Int; var text: String }
        var sentences: [Item]
    }

    /// Parses the reply into fixes per sentence. Sentences the model left out count as correct.
    static func parse(_ raw: String, sentences: [Int: String], spaceless: Bool = false) -> [Int: [LocalIssue]]? {
        guard let data = extractJSONObject(raw), let reply = try? JSONDecoder().decode(Reply.self, from: data) else { return nil }
        var out: [Int: [LocalIssue]] = [:]
        for id in sentences.keys { out[id] = [] }
        for item in reply.sentences {
            guard let original = sentences[item.id] else { continue }
            out[item.id] = spaceless ? spacelessIssues(from: original, to: item.text) : issues(from: original, to: item.text)
        }
        return out
    }

    /// For languages written without spaces (Chinese, Japanese, Thai): the changed runs of characters, found with a
    /// character-by-character comparison. Rejects the reply when too much changed to be a correction.
    static func spacelessIssues(from original: String, to correctedRaw: String) -> [LocalIssue] {
        var corrected = correctedRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        let enders = "。！？.!?"
        if let end = original.last, let cEnd = corrected.last {
            if !enders.contains(end), enders.contains(cEnd) { corrected = String(corrected.dropLast()) }
            else if enders.contains(end), !enders.contains(cEnd) { corrected.append(end) }
        }
        guard !corrected.isEmpty, corrected != original else { return [] }
        let a = Array(original), b = Array(corrected)
        guard a.count * b.count < 250_000 else { return [] }
        var dp = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                dp[i][j] = a[i] == b[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
            }
        }
        if 1 - Double(dp[0][0]) / Double(max(a.count, b.count, 1)) > 0.4 { return [] }
        var out: [LocalIssue] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, a[i] == b[j] { i += 1; j += 1; continue }
            var si = i
            let sj = j
            while (i < a.count || j < b.count) && !(i < a.count && j < b.count && a[i] == b[j]) {
                if j < b.count && (i >= a.count || dp[i][j + 1] >= dp[i + 1][j]) { j += 1 } else { i += 1 }
            }
            var added = String(b[sj..<j])
            // A pure insertion needs something to replace: take the character before it (or after, at the start).
            if i == si {
                if si > 0 { si -= 1; added = String(a[si]) + added } else if i < a.count { added += String(a[i]); i += 1; j += 1 } else { continue }
            }
            let before = String(a[0..<si]), old = String(a[si..<i])
            out.append(LocalIssue(location: (before as NSString).length, length: (old as NSString).length, kind: .grammar,
                                  original: old, replacement: added, explanation: ""))
        }
        return out
    }

    /// The fixes that turn `original` into `corrected`, one per changed group of words. Returns nothing when the model
    /// rewrote too much to be a correction, and leaves out changes that swap one correct word for another.
    static func issues(from original: String, to correctedRaw: String) -> [LocalIssue] {
        var corrected = correctedRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        if corrected.count >= 2, let f = corrected.first, let l = corrected.last, "\"“".contains(f), "\"”".contains(l), !original.hasPrefix(String(f)) {
            corrected = String(corrected.dropFirst().dropLast())
        }
        // Ending punctuation is the writer's call: none yet means they may still be typing (a local rule adds it once
        // they stop), and one that's there is never taken away.
        if let end = original.last, let cEnd = corrected.last {
            if end.isLetter || end.isNumber, ".!?".contains(cEnd) { corrected = String(corrected.dropLast()) }
            else if ".!?,;:".contains(end), cEnd.isLetter || cEnd.isNumber { corrected.append(end) }   // "Hi Sam," keeps its comma
        }
        guard !corrected.isEmpty, corrected != original else { return [] }

        let words = WordDiff.words(original)
        let raw = WordDiff.changes(from: original, to: corrected)
        guard !raw.isEmpty else { return [] }
        // A correction keeps most of the sentence. Much less kept than that is a rewrite, which this pass must not make.
        let core = { (w: String) in w.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        let a = words.map { core($0.word) }, b = WordDiff.words(corrected).map { core($0.word) }
        let kept = lcs(a, b)
        let lost = 1 - Double(kept) / Double(max(a.count, b.count, 1))
        if lost > (a.count >= 5 ? 0.45 : 0.67) { return [] }
        // Words the model moved are one change each before anything is judged: half a move is never a fix.
        let pieces = raw.flatMap { split($0, in: original) }
        let changes = ChatRules.widerFixes ? ChatRules.joinMoves(pieces, in: original) : pieces
        if ChatRules.widerFixes, ChatRules.rewrites(original: original, corrected: corrected, changes: changes) { return [] }

        var out: [LocalIssue] = []
        let polarity = ChatRules.flipsPolarity(original, corrected)
        let had = Set(a)
        let moved = ChatRules.widerFixes ? ChatRules.movedForms(raw, sentence: had) : []
        for c in changes where !ChatRules.touchesLink(c) && !ChatRules.dropsQuestion(c) {
            guard var c = withNeighbour(c, words: words, in: original) else { continue }
            // A casual opener keeps the writer's small letter ("ok, but…"); a comma the model added to it still counts.
            if ChatRules.isCasualOpener(c.original), c.replacement.lowercased() != c.replacement,
               c.replacement.filter(\.isLetter).lowercased() == c.original.filter(\.isLetter) {
                c = .init(range: c.range, original: c.original, replacement: c.replacement.lowercased())
                if c.replacement == c.original { continue }
            }
            if ChatRules.widerFixes, ChatRules.cutsName(c.original, c.replacement) || ChatRules.flipsMeaning(c.original, c.replacement, sentenceFlips: polarity)
                || ChatRules.changesNumber(c.original, c.replacement) || ChatRules.addsMeaning(c.original, c.replacement, sentence: had) || ChatRules.takesOut(moved, c.original) { continue }
            guard let kind = kind(of: c.original, to: c.replacement) ?? (ChatRules.widerFixes ? ChatRules.rescue(c.original, c.replacement) : nil) else { continue }
            out.append(LocalIssue(location: c.range.location, length: c.range.length, kind: kind, original: c.original,
                                  replacement: c.replacement, explanation: ""))
        }
        return ChatRules.widerFixes ? ChatRules.capitalisedStart(out, in: original) : out
    }

    /// A removed word leaves a double space behind: the word next to it is taken into the change. Nil when the
    /// sentence has no other word.
    static func withNeighbour(_ c: WordDiff.Change, words: [(word: String, range: NSRange)], in original: String) -> WordDiff.Change? {
        guard c.replacement.isEmpty else { return c }
        if let i = words.firstIndex(where: { $0.range.location == c.range.location }), i > 0 {
            let r = NSUnionRange(words[i - 1].range, c.range)
            return .init(range: r, original: (original as NSString).substring(with: r), replacement: words[i - 1].word)
        }
        if let i = words.firstIndex(where: { NSMaxRange($0.range) == NSMaxRange(c.range) }), i + 1 < words.count {
            let r = NSUnionRange(c.range, words[i + 1].range)
            return .init(range: r, original: (original as NSString).substring(with: r), replacement: words[i + 1].word)
        }
        return nil
    }

    /// "has a" → "have an" is two fixes, not one: same number of words on both sides are paired up.
    private static func split(_ c: WordDiff.Change, in original: String) -> [WordDiff.Change] {
        let o = WordDiff.words(c.original), r = WordDiff.words(c.replacement)
        guard o.count > 1, o.count == r.count else { return [c] }
        return zip(o, r).compactMap { ow, rw in
            ow.word == rw.word ? nil : WordDiff.Change(range: NSRange(location: c.range.location + ow.range.location, length: ow.range.length),
                                                       original: ow.word, replacement: rw.word)
        }
    }

    static func lcs(_ a: [String], _ b: [String]) -> Int {
        guard !a.isEmpty, !b.isEmpty, a.count * b.count < 40_000 else { return 0 }
        var row = Array(repeating: 0, count: b.count + 1)
        for x in a {
            var prev = 0
            for (j, y) in b.enumerated() {
                let cur = row[j + 1]
                row[j + 1] = x == y ? prev + 1 : max(row[j + 1], row[j])
                prev = cur
            }
        }
        return row[b.count]
    }

    /// What kind of fix a change is, judged from the words themselves. Nil when it isn't a correction at all (one
    /// correct word swapped for a different one, like "dead" → "deceased").
    static func kind(of original: String, to replacement: String) -> IssueKind? {
        let letters = { (s: String) in s.filter(\.isLetter) }
        if letters(original).lowercased() == letters(replacement).lowercased() {
            let noMarks = { (s: String) in s.filter { !".,;:!?".contains($0) } }
            if original.lowercased() == replacement.lowercased() || (letters(original) != letters(replacement) && noMarks(original).lowercased() == noMarks(replacement).lowercased()) {
                // "ok" → "OK" is a style choice, not a mistake; "i" → "I" and "monday" → "Monday" are.
                let r = letters(replacement)
                if r.count >= 2, r == r.uppercased(), letters(original) != r, WordDiff.isWord(original) { return nil }
                return .capitalization
            }
            if noMarks(original) == noMarks(replacement) { return .punctuation }
        }
        let core = { (w: String) in w.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        let a = WordDiff.words(original).map { core($0.word) }.filter { !$0.isEmpty }
        let b = WordDiff.words(replacement).map { core($0.word) }.filter { !$0.isEmpty }
        // "that that", "had had": real English, and the offline rules already catch true doubles.
        if a.count == 2, a[0] == a[1], b == [a[0]], realDoubles.contains(a[0]) { return nil }
        if WordDiff.words(original).contains(where: { !WordDiff.isWord($0.word) }) { return .spelling }
        if a.count == 1, b.count == 1 { return related(a[0], b[0]) ? .grammar : nil }
        // Longer changes: they share a word ("to" → "to the", "am living" → "have been living"), or only small
        // grammar words move ("would have" → "had").
        if !Set(a).intersection(b).isEmpty || (a + b).allSatisfy(functionWords.contains) { return .grammar }
        // Other languages: no word lists, so small words stand in for grammar words ("har gått" → "gick").
        if !isEnglish, (a + b).allSatisfy({ $0.count <= 5 }) { return .grammar }
        // Paired words that are each a form of the other ("informations are" → "information is" is split before this).
        return nil
    }

    /// Two single words where one can be a correction of the other: forms of one word, look-alikes, or small grammar
    /// words (prepositions, articles, helpers). Not two unrelated content words.
    /// The word lists below are English. Other languages get a rule that needs no list.
    static var isEnglish: Bool { WordDiff.language.map { $0.code.hasPrefix("en") } ?? true }

    static func related(_ x: String, _ y: String) -> Bool {
        if !isEnglish {
            // Grammar words and verb forms are short or start alike ("habe" → "bin", "tiene" → "tengo", "idzie" → "idę");
            // a swap of two long, unlike words is a synonym, not a correction.
            if WordDiff.sameRoot(x, y) || x.first == y.first || min(x.count, y.count) <= 4 { return true }
            return CheckPrompt.editDistance(x, y) <= max(2, max(x.count, y.count) / 3)
        }
        if functionWords.contains(x), functionWords.contains(y) { return true }
        if irregular.contains(where: { $0.contains(x) && $0.contains(y) }) { return true }
        if WordDiff.sameRoot(x, y) { return true }
        return min(x.count, y.count) >= 3 && CheckPrompt.editDistance(x, y) <= (max(x.count, y.count) >= 6 ? 2 : 1)
    }

    private static let realDoubles: Set<String> = ["that", "had", "is", "do", "very", "so", "no"]

    static let functionWords: Set<String> = [
        "a", "an", "the", "to", "with", "of", "in", "on", "at", "by", "for", "from", "about", "into", "onto", "over", "under", "between",
        "among", "through", "during", "before", "after", "since", "until", "as", "than", "then", "am", "is", "are", "was", "were", "be",
        "been", "being", "have", "has", "had", "do", "does", "did", "will", "would", "shall", "should", "can", "could", "may", "might",
        "must", "i", "me", "my", "mine", "you", "your", "yours", "he", "him", "his", "she", "her", "hers", "it", "its", "it's", "we", "us",
        "our", "ours", "they", "them", "their", "theirs", "there", "they're", "you're", "who", "whom", "whose", "who's", "which", "that",
        "this", "these", "those", "and", "or", "but", "so", "because", "if", "when", "while", "not", "no", "much", "many", "less", "fewer",
        "some", "any", "too", "don't", "doesn't", "didn't", "isn't", "aren't", "wasn't", "weren't", "haven't", "hasn't", "hadn't",
        "won't", "wouldn't", "can't", "couldn't", "shouldn't", "i'm", "i've", "i'll", "i'd", "we're", "we've", "he's", "she's",
    ]

    /// Two different forms of one irregular word: "teach" and "taught".
    static func irregularPair(_ x: String, _ y: String) -> Bool { x != y && irregular.contains { $0.contains(x) && $0.contains(y) } }

    private static let irregular: [Set<String>] = [
        "see saw seen sees", "go goes went gone", "eat ate eaten eats", "take took taken takes", "give gave given gives",
        "write wrote written writes", "speak spoke spoken speaks", "break broke broken breaks", "choose chose chosen chooses",
        "come came comes", "run ran runs", "begin began begun begins", "drink drank drunk drinks", "sing sang sung sings",
        "swim swam swum swims", "know knew known knows", "grow grew grown grows", "throw threw thrown throws", "fly flew flown flies",
        "drive drove driven drives", "ride rode ridden rides", "rise rose risen rises", "fall fell fallen falls",
        "forget forgot forgotten forgets", "get got gotten gets", "hide hid hidden hides", "bite bit bitten bites",
        "wear wore worn wears", "tear tore torn tears", "steal stole stolen steals", "freeze froze frozen freezes",
        "buy bought buys", "bring brought brings", "think thought thinks", "teach taught teaches", "catch caught catches",
        "fight fought fights", "seek sought seeks", "sell sold sells", "tell told tells", "find found finds", "feel felt feels",
        "keep kept keeps", "sleep slept sleeps", "leave left leaves", "meet met meets", "lose lost loses", "send sent sends",
        "spend spent spends", "build built builds", "lend lent lends", "make made makes", "say said says", "pay paid pays",
        "lay laid lays lie lay lain lies", "hear heard hears", "hold held holds", "stand stood stands", "sit sat sits", "win won wins",
        "become became becomes", "lead led leads", "mean meant means", "good well better best", "bad badly worse worst",
        "man men", "woman women", "child children", "person people persons", "foot feet", "tooth teeth", "mouse mice",
        "affect effect", "lose loose", "advice advise", "accept except", "quiet quite", "passed past", "weather whether",
        "principal principle", "breath breathe", "lie lay",
    ].map { Set($0.split(separator: " ").map(String.init)) }

    /// For the Explain button: one short reason for one fix.
    static func explainSystem(languageName: String) -> String {
        """
        You explain one correction in a writing app. Reply with one short, plain sentence (at most 16 words) in \
        \(languageName) that says why the change is right, pointing at the words. No preamble, no quotes around the reply.
        """
    }

    static func explainUser(sentence: String, original: String, replacement: String) -> String {
        "Sentence: \(sentence)\nChange: \"\(original)\" → \"\(replacement)\""
    }
}

/// Word-level diff, used to turn a rewritten span into the few words that changed.
enum WordDiff {
    struct Change: Equatable {
        var range: NSRange      // in the original text (UTF-16)
        var original: String
        var replacement: String
    }

    /// Words with their UTF-16 ranges (split on whitespace; punctuation stays attached).
    static func words(_ text: String) -> [(word: String, range: NSRange)] {
        let ns = text as NSString
        var out: [(String, NSRange)] = []
        var i = 0
        while i < ns.length {
            while i < ns.length, CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(ns.character(at: i)) ?? " ") { i += 1 }
            let start = i
            while i < ns.length, !CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(ns.character(at: i)) ?? " ") { i += 1 }
            if i > start { out.append((ns.substring(with: NSRange(location: start, length: i - start)), NSRange(location: start, length: i - start))) }
        }
        return out
    }

    /// The language being checked, so "is this a real word?" asks the right dictionary. Set by the checker.
    nonisolated(unsafe) static var language: WritingLanguage?

    static func isWord(_ w: String) -> Bool {
        let core = w.trimmingCharacters(in: .punctuationCharacters)
        guard !core.isEmpty else { return false }
        guard let language else { return NSSpellChecker.shared.checkSpelling(of: core, startingAt: 0).location == NSNotFound }
        // Without a dictionary nothing can be called misspelled.
        guard language.hasDictionary else { return true }
        return NSSpellChecker.shared.checkSpelling(of: core, startingAt: 0, language: language.spellCode, wrap: false,
                                                   inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
    }

    /// Same dictionary root ("are"/"is" → be, "has"/"have" → have), or an article swap (a/an/the).
    static func sameRoot(_ a: String, _ b: String) -> Bool {
        let x = a.lowercased().trimmingCharacters(in: .punctuationCharacters), y = b.lowercased().trimmingCharacters(in: .punctuationCharacters)
        let groups: [Set<String>] = [
            ["a", "an", "the"], ["am", "is", "are", "was", "were", "be", "been", "being"], ["has", "have", "had", "having"],
            ["do", "does", "did", "done"], ["its", "it's"], ["your", "you're"], ["there", "their", "they're"], ["then", "than"],
            ["to", "too"], ["whose", "who's"], ["affect", "effect"], ["lose", "loose"], ["this", "these"], ["that", "those"],
            ["much", "many"], ["less", "fewer"], ["who", "whom"], ["me", "i"], ["good", "well"], ["fell", "felt"],
        ]
        if groups.contains(where: { $0.contains(x) && $0.contains(y) }) { return true }
        if x.count > 3, y.count > 3, x.prefix(3) == y.prefix(3), abs(x.count - y.count) <= 3 { return true }   // go/goes, write/writes
        func lemma(_ w: String) -> String {
            let tagger = NLTagger(tagSchemes: [.lemma])
            tagger.string = w
            return tagger.tag(at: w.startIndex, unit: .word, scheme: .lemma).0?.rawValue.lowercased() ?? w
        }
        return lemma(x) == lemma(y)
    }

    enum SegmentKind { case same, removed, added }

    /// The whole change as runs of kept, removed and added words (for showing a rewrite).
    static func segments(from original: String, to replacement: String) -> [(kind: SegmentKind, text: String)] {
        let a = words(original).map(\.word), b = words(replacement).map(\.word)
        let n = a.count, m = b.count
        guard n * m < 40_000 else { return [(.removed, original), (.added, replacement)] }
        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                dp[i][j] = a[i] == b[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
            }
        }
        var out: [(SegmentKind, String)] = []
        func push(_ k: SegmentKind, _ w: String) {
            if let last = out.last, last.0 == k { out[out.count - 1].1 += " " + w } else { out.append((k, w)) }
        }
        var i = 0, j = 0
        while i < n || j < m {
            if i < n, j < m, a[i] == b[j] { push(.same, a[i]); i += 1; j += 1 }
            else if j < m && (i >= n || dp[i][j + 1] >= dp[i + 1][j]) { push(.added, b[j]); j += 1 }
            else { push(.removed, a[i]); i += 1 }
        }
        // Show removals before additions where they sit side by side.
        var k = 0
        while k + 1 < out.count {
            if out[k].0 == .added, out[k + 1].0 == .removed { out.swapAt(k, k + 1) }
            k += 1
        }
        return out.map { (kind: $0.0, text: $0.1) }
    }

    static func changes(from original: String, to replacement: String) -> [Change] {
        let a = words(original), b = words(replacement).map(\.word)
        let n = a.count, m = b.count
        guard n > 0, n * m < 40_000 else { return [] }
        // LCS table
        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                dp[i][j] = a[i].word == b[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
            }
        }
        var out: [Change] = []
        var i = 0, j = 0
        while i < n || j < m {
            if i < n, j < m, a[i].word == b[j] { i += 1; j += 1; continue }
            let si = i, sj = j
            while (i < n || j < m) && !(i < n && j < m && a[i].word == b[j]) {
                if j < m && (i >= n || dp[i][j + 1] >= dp[i + 1][j]) { j += 1 } else { i += 1 }
            }
            let added = b[sj..<j].joined(separator: " ")
            if i > si {
                let r = NSUnionRange(a[si].range, a[i - 1].range)
                out.append(Change(range: r, original: (original as NSString).substring(with: r), replacement: added))
            } else if si > 0 {
                // Pure insertion: attach it to the word before.
                let prev = a[si - 1]
                out.append(Change(range: prev.range, original: prev.word, replacement: prev.word + " " + added))
            } else {
                let first = a[0]
                out.append(Change(range: first.range, original: first.word, replacement: added + " " + first.word))
            }
        }
        return out.filter { $0.original != $0.replacement }
    }
}

// MARK: - Checker

/// Keeps the list of issues for the field being typed in. Spelling is instant and offline; the AI pass runs after a
/// short pause and is cached per sentence, so editing one sentence doesn't re-check the others.
@MainActor
final class Checker: ObservableObject {
    enum Status: Equatable { case idle, checking, needsSetup, modelTooSmall, error(String) }

    @Published private(set) var issues: [Issue] = []
    @Published private(set) var status: Status = .idle

    private(set) var text = ""
    private var cursor: Int?
    /// The app being typed in, for its tone setting.
    var appBundleID: String?
    /// Language detected from the text itself (when auto-detect is on).
    @Published private(set) var detected: WritingLanguage?
    /// Grammar fixes per sentence (the corrected-sentence pass).
    private var cache: [String: [LocalIssue]] = [:]
    /// Clarity and tone rewrites per sentence (the optional style pass).
    private var styleCache: [String: [LocalIssue]] = [:]
    /// The self-test's stand-in for the settings that switch the natural-wording pass on.
    nonisolated(unsafe) static var naturalForTests: Bool?
    /// Natural-wording suggestions per sentence (`NaturalPrompt`): blue, a phrase each.
    private var naturalCache: [String: [LocalIssue]] = [:]

    /// Whether the natural-wording pass runs: switched on, and not for a language written without spaces (the
    /// suggestions are cut out word by word).
    var asksNatural: Bool {
        if let forced = Checker.naturalForTests { return forced }
        let s = AppSettings.shared
        return s.fluency && !s.disabledKinds.contains(.clarity) && !language.isSpaceless
    }
    private var inFlight = Set<String>()
    private var requesting = false
    private var rerunAfterRequest = false
    private var debounce: DispatchWorkItem?
    private var settle: DispatchWorkItem?
    /// True once the user has paused typing, so the word at the cursor gets checked too.
    private var cursorSettled = false
    var dismissed = Set<String>()

    /// Called when the text changes. Updates marks right away, then schedules an AI pass.
    func textChanged(_ newText: String, cursor: Int?) {
        text = newText
        self.cursor = cursor
        detectLanguage()
        cursorSettled = false
        recompute()
        // A short pause after typing is enough to check the word under the cursor (no space needed).
        settle?.cancel()
        let s = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.cursorSettled = true
            self.recompute()
        }
        settle = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: s)
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.runAI() }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + AppSettings.shared.checkDelay, execute: work)
    }

    func reset() {
        debounce?.cancel()
        settle?.cancel()
        text = ""
        cursor = nil
        detected = nil
        if !issues.isEmpty { issues = [] }
    }

    func dismiss(_ issue: Issue) {
        dismissed.insert(issue.dismissKey)
        recompute()
    }

    /// Call right after the user accepts fixes (before the text is read again). Each sentence as it will be gets the
    /// fixes that are left, so it isn't sent to the model again: a model that keeps "improving" its own output can't
    /// lead the user in circles, and a fully fixed sentence stays quiet.
    /// `before`: the text as it was when the fixes were picked. The field is read again while they are being typed
    /// in, so by now `text` may already hold some of them.
    func didAccept(_ accepted: [Issue], in before: String? = nil) {
        for s in TextTools.sentences(before ?? text) {
            let mine = accepted.filter { NSIntersectionRange(s.range, $0.range).length > 0 }.sorted { $0.range.location < $1.range.location }
            guard !mine.isEmpty else { continue }
            var ns = s.text as NSString
            let local = mine.map { (range: NSRange(location: $0.range.location - s.range.location, length: $0.range.length), text: $0.replacement) }
            guard local.allSatisfy({ $0.range.location >= 0 && NSMaxRange($0.range) <= ns.length }) else { continue }
            for l in local.reversed() { ns = ns.replacingCharacters(in: l.range, with: l.text) as NSString }
            // A rewrite of the whole sentence (tone) replaces everything under it; a blue phrase is one change like any other.
            let rewritten = mine.contains { $0.kind.isSentenceLevel && $0.range.length * 5 >= s.range.length * 4 }
            let moved = { (l: LocalIssue) -> LocalIssue? in
                let lr = NSRange(location: l.location, length: l.length)
                if local.contains(where: { NSIntersectionRange($0.range, lr).length > 0 || $0.range.location == lr.location }) { return nil }
                var l = l
                l.location += local.filter { $0.range.location < lr.location }.reduce(0) { $0 + ($1.text as NSString).length - $1.range.length }
                return l
            }
            let rest: [LocalIssue] = rewritten ? [] : (cache[key(s.text)] ?? []).compactMap(moved)
            // The blue suggestions still to take stay where they are. One that touched an accepted fix was held back
            // by it: the sentence is asked about again.
            var blue: [LocalIssue]? = rewritten ? [] : nil
            if !rewritten, let had = naturalCache[key(s.text)] {
                let open = had.filter { h in !local.contains { $0.range == NSRange(location: h.location, length: h.length) && $0.text == h.replacement } }
                let kept = open.compactMap(moved)
                if kept.count == open.count { blue = kept }
            }
            // A capital accepted after a full stop can turn one sentence into two: each piece keeps its own fixes,
            // or the ones still to accept would vanish until the model had answered again.
            let pieces = TextTools.sentences(ns as String)
            if pieces.count > 1 {
                for p in pieces {
                    cache[key(p.text)] = rest.filter { $0.location >= p.range.location && $0.location + $0.length <= NSMaxRange(p.range) }
                        .map { l in var l = l; l.location -= p.range.location; return l }
                    styleCache[key(p.text)] = []
                    if rewritten { naturalCache[key(p.text)] = [] }
                    modelSaid[key(p.text)] = modelSaid[key(s.text)]
                }
                continue
            }
            let nk = key((ns as String).trimmingCharacters(in: .whitespacesAndNewlines))
            cache[nk] = rest
            styleCache[nk] = []
            naturalCache[nk] = blue
            modelSaid[nk] = modelSaid[key(s.text)]
        }
    }

    /// For tests and `--realtest`: takes a text as if it had been typed and then left alone, without asking the model.
    func load(_ newText: String) {
        text = newText
        cursor = nil
        detectLanguage()
        cursorSettled = true
        recompute()
    }

    /// For tests: gives a sentence its grammar result as if the model had answered.
    func seed(sentence: String, corrected: String) {
        cache[key(sentence)] = CorrectPrompt.issues(from: sentence, to: corrected)
        recompute()
    }

    /// For `--realtest`: stores a parsed reply for a sentence, as `runAI` does.
    func seed(sentence: String, fixes: [LocalIssue]? = nil, style: [LocalIssue]? = nil, natural: [LocalIssue]? = nil, said: Set<String>? = nil) {
        if let fixes { cache[key(sentence)] = fixes; modelSaid[key(sentence)] = said }
        if let style { styleCache[key(sentence)] = style }
        if let natural { naturalCache[key(sentence)] = natural }
        recompute()
    }

    /// For `--naturaltest`: whether the sentence already has its natural-wording result.
    func hasNatural(_ sentence: String) -> Bool { naturalCache[key(sentence)] != nil }

    /// True when the sentence already has a grammar result (so it won't be sent to the model).
    func isChecked(_ sentence: String) -> Bool { cache[key(sentence)] != nil }

    /// The word-level fixes in the same sentence as `issue` (including it), in reading order, and that sentence.
    func sentenceFixes(for issue: Issue) -> (sentence: Sentence?, issues: [Issue]) {
        guard !issue.kind.isSentenceLevel,
              let s = TextTools.sentences(text).first(where: { NSIntersectionRange($0.range, issue.range).length > 0 }) else { return (nil, [issue]) }
        let list = issues.filter { !$0.kind.isSentenceLevel && NSIntersectionRange(s.range, $0.range).length > 0 }
        return (s, list.isEmpty ? [issue] : list)
    }

    /// One short reason for a fix, asked for with the card's Explain button.
    func explain(_ issue: Issue) async -> String? {
        guard let client = try? AI.client() else { return nil }
        let sentence = TextTools.sentences(text).first { NSIntersectionRange($0.range, issue.range).length > 0 }?.text
            ?? (issue.before + issue.original + issue.after)
        let s = AppSettings.shared
        let explainIn = WritingLanguage.all.first { $0.code == s.explainLanguageCode }?.name ?? language.name
        let raw = try? await client.complete(system: CorrectPrompt.explainSystem(languageName: explainIn),
                                             messages: [.init(role: .user, text: CorrectPrompt.explainUser(sentence: sentence, original: issue.original, replacement: issue.replacement))],
                                             jsonSchema: nil, purpose: .explain)
        guard var t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        if let nl = t.firstIndex(of: "\n") { t = String(t[..<nl]) }
        return t.trimmingCharacters(in: CharacterSet(charactersIn: "\"“” "))
    }

    /// Drops cached AI results, e.g. after the tone or language changed.
    func invalidate() {
        cache.removeAll()
        styleCache.removeAll()
        naturalCache.removeAll()
        recompute()
        runAI()
    }

    /// The language being checked: detected from the text, or the user's main language.
    var language: WritingLanguage {
        let s = AppSettings.shared
        return (s.autoDetectLanguage ? detected : nil) ?? s.language
    }

    var options: CheckPrompt.Options {
        let s = AppSettings.shared
        return .init(languageName: language.name, tone: s.tone(for: appBundleID), strictness: s.strictness,
                     toneCheck: s.toneCheck, dictionary: s.dictionary)
    }

    /// Short or mixed text the open-ended detector can't place: at least tell the writer's own two languages apart.
    private func detectOwnLanguage() {
        let s = AppSettings.shared
        let other = s.otherLanguageCode.isEmpty ? nil : WritingLanguage.find(s.otherLanguageCode)
        if let found = ChatRules.ownLanguage(of: text, main: s.language, other: other), found != detected { detected = found }
    }

    private func detectLanguage() {
        guard AppSettings.shared.autoDetectLanguage else { return }
        guard text.filter(\.isLetter).count >= 25 else { detectOwnLanguage(); return }
        let rec = NLLanguageRecognizer()
        rec.processString(String(text.suffix(2000)))
        guard let lang = rec.dominantLanguage?.rawValue,
              let conf = rec.languageHypotheses(withMaximum: 1).first?.value, conf > 0.6 else { detectOwnLanguage(); return }
        let base = String(lang.prefix(2))
        let s = AppSettings.shared, main = s.language
        let other = s.otherLanguageCode.isEmpty ? nil : WritingLanguage.find(s.otherLanguageCode)
        let own = main.code.hasPrefix(base) ? main : (other?.code.hasPrefix(base) == true ? other : nil)
        // A language that is neither of the writer's two needs a surer reading: Spanish typed without its accents
        // can look like Catalan.
        guard own != nil || other == nil || conf > 0.85 else { detectOwnLanguage(); return }
        let found: WritingLanguage? = own ?? WritingLanguage.all.first { $0.code.hasPrefix(base) }
        if found != detected { detected = found }
    }

    /// The words of the model's reply per sentence; none for a sentence it gave no answer for.
    private var modelSaid: [String: Set<String>] = [:]
    /// The sentences that were sent a second time because the first reply had no answer for them.
    private var askedAgain = Set<String>()
    private var lastTerms = Set<String>()
    /// For tests: the model's reply as it came, refused or not.
    func seedReply(sentence: String, corrected: String?) {
        let raw = corrected.map { String(data: try! JSONSerialization.data(withJSONObject: ["sentences": [["id": 1, "text": $0]]]), encoding: .utf8)! } ?? "{\"sentences\":[]}"
        cache[key(sentence)] = CorrectPrompt.parse(raw, sentences: [1: sentence])?[1] ?? []
        modelSaid[key(sentence)] = ChatRules.said(raw, sentences: [1: sentence])[1]
        recompute()
    }
    private func key(_ sentence: String) -> String {
        let o = options
        return "\(AppSettings.shared.customInstructions.hashValue)|\(o.languageName)|\(o.tone.id)|\(o.tone.guidance.hashValue)|\(o.strictness.rawValue)|\(o.toneCheck)|\(sentence)"
    }

    func recompute() {
        WordDiff.language = language
        ChatRules.sync()
        let quote = TextTools.quoteStart(text) ?? Int.max
        let sentences = TextTools.sentences(text).filter { $0.range.location < quote }
        // A word that starts or stops being a term: the sentences with it were read under the other rule.
        let terms = ChatRules.widerFixes ? ChatRules.terms(in: text, checked: language) : []
        if terms != lastTerms {
            let changed = terms.symmetricDifference(lastTerms)
            for s in sentences where WordDiff.words(s.text).contains(where: { changed.contains($0.word.lowercased().trimmingCharacters(in: .punctuationCharacters)) }) {
                cache[key(s.text)] = nil
                styleCache[key(s.text)] = nil
                naturalCache[key(s.text)] = nil
            }
            lastTerms = terms
        }
        var ai: [Issue] = []
        let natural = asksNatural
        for s in sentences {
            let k = key(s.text)
            // The style pass is asked for tone only: blue comes from the natural-wording pass.
            let style = AppSettings.shared.toneCheck ? (styleCache[k] ?? []).filter { $0.kind == .tone } : []
            for l in (cache[k] ?? []) + style + (natural ? naturalCache[k] ?? [] : []) {
                ai.append(Issue(range: NSRange(location: s.range.location + l.location, length: l.length),
                                kind: l.kind, original: l.original, replacement: l.replacement, explanation: l.explanation))
            }
        }
        // A word of the writer's other language that they put in quotation marks counts as a dictionary word.
        let forms = ChatRules.forms(terms)
        let dict = AppSettings.shared.dictionarySet.union(forms)
        let aiReads = AppSettings.shared.isActive && (status == .idle || status == .checking)
        // Whether the model's reply settles this word: it kept it, or turned it into something other than the
        // spell checker's guess. Not when the reply has that same guess, or has no answer for the sentence.
        let settled = { (sp: Issue) -> Bool in
            guard let k = sentences.first(where: { NSLocationInRange(sp.range.location, $0.range) }).map({ self.key($0.text) }), self.cache[k] != nil else { return true }
            guard let said = self.modelSaid[k] else { return false }
            return !said.contains(sp.replacement.lowercased().trimmingCharacters(in: .punctuationCharacters))
        }
        let borrowedGuess = { (sp: Issue) -> Bool in aiReads && ChatRules.widerFixes && ChatRules.isBorrowedGuess(sp, checked: self.language) }
        ai.removeAll { ChatRules.changesTerm($0.original, $0.replacement, forms) || (!$0.kind.isSentenceLevel && dict.contains($0.original.lowercased())) }
        if ChatRules.widerFixes { ai.removeAll { ChatRules.translatesBorrowedWord($0, checked: language) } }
        let spellAll = TextTools.spelling(text, language: language.spellCode, ignored: dict)
        // A spelling fix should be the closest real word: "improveing" → "improving" (spell checker) beats
        // "improve" (a small model). The AI keeps fixes that change more than spelling.
        ai.removeAll { a in
            guard a.kind == .spelling else { return false }
            let core = { (s: String) in s.trimmingCharacters(in: .punctuationCharacters).lowercased() }
            return spellAll.contains { sp in
                NSIntersectionRange(sp.range, a.range).length > 0
                    && CheckPrompt.editDistance(core(sp.original), core(sp.replacement)) < CheckPrompt.editDistance(core(a.original), core(a.replacement))
                    && (!ChatRules.widerFixes || ChatRules.spellCheckerWins(sp, over: a))
                    && !borrowedGuess(sp)
            }
        }
        let wordLevelAI = ai.filter { !$0.kind.isSentenceLevel }
        let spell = spellAll
            .filter { sp in
                // The AI's own fix wins where both found something.
                !wordLevelAI.contains { NSIntersectionRange($0.range, sp.range).length > 0 }
            }
            // An unknown name the spell checker would cut in two ("snapmaker" → "snap maker") is left to the AI.
            .filter { !isBeingTyped($0.range) }
            .filter { !(aiReads && ChatRules.isGuessedSplit($0, in: text, language: language.spellCode)) }
            .filter { !(borrowedGuess($0) && settled($0)) }
            .filter { !(ChatRules.widerFixes && ChatRules.isFarBorrowedGuess($0, checked: language)) }
        var local = spell
        // Instant rules (doubled words, a/an, spacing, confused words, wordy phrases). The AI's and the spell
        // checker's fixes come first where they overlap; wordy phrases wait if the AI rewrote that sentence.
        let sentenceAI = ai.filter { $0.kind.isSentenceLevel }
        let ruleTaken = wordLevelAI + spell
        local += LocalRules.find(text, languageCode: language.spellCode, includeConciseness: AppSettings.shared.strictness != .relaxed)
            .filter { r in
                !isBeingTyped(r.range)
                    && !ruleTaken.contains { NSIntersectionRange($0.range, r.range).length > 0 }
                    && !(r.kind == .clarity && sentenceAI.contains { NSIntersectionRange($0.range, r.range).length > 0 })
            }
        if AppSettings.shared.strictness != .relaxed {
            let taken = ai.filter { !$0.kind.isSentenceLevel } + local
            local += TextTools.punctuation(sentences, skip: { isBeingTyped($0) })
                .filter { p in
                    // The AI's or spell checker's fix for the same word comes first; this one shows once that's fixed.
                    !taken.contains { NSIntersectionRange($0.range, p.range).length > 0 || $0.range.location == p.range.location }
                }
        }
        let s = AppSettings.shared
        let links = ChatRules.links(in: text)
        // Red first: a blue suggestion that touches a marked mistake waits until the mistake is dealt with. And the
        // writer's other language, mixed into this one, is how they write.
        let red = (ai + local).filter { !$0.kind.isSentenceLevel }
        let merged = (ai + local)
            .filter { b in b.kind != .clarity || !(red.contains { NSIntersectionRange($0.range, b.range).length > 0 } || NaturalPrompt.dropsBorrowedWord(b, checked: language)) }
            .filter { $0.range.location < quote && !ChatRules.breaksLink($0, links: links, in: text as NSString) }
            .filter { !dismissed.contains($0.dismissKey) && !s.ignoredSuggestions.contains($0.dismissKey) && !s.disabledKinds.contains($0.kind) }
            .sorted { $0.range.location < $1.range.location }
        let withContext = merged.compactMap { TextTools.withoutDoubledPunctuation($0, in: text as NSString) }
            .map { Self.addContext($0, in: text as NSString) }
        if withContext != issues { issues = withContext }
    }

    /// Up to ~6 words on each side of the issue, within its line.
    static func addContext(_ issue: Issue, in text: NSString) -> Issue {
        var i = issue
        guard NSMaxRange(issue.range) <= text.length else { return i }
        let lineRange = text.lineRange(for: issue.range)
        let beforeRange = NSRange(location: lineRange.location, length: issue.range.location - lineRange.location)
        let afterStart = NSMaxRange(issue.range)
        let afterRange = NSRange(location: afterStart, length: max(0, NSMaxRange(lineRange) - afterStart))
        let beforeWords = text.substring(with: beforeRange).split(separator: " ", omittingEmptySubsequences: false)
        let afterText = text.substring(with: afterRange).trimmingCharacters(in: .newlines)
        let afterWords = afterText.split(separator: " ", omittingEmptySubsequences: false)
        i.before = (beforeWords.count > 6 ? "…" : "") + beforeWords.suffix(6).joined(separator: " ")
        i.after = afterWords.prefix(6).joined(separator: " ") + (afterWords.count > 6 ? "…" : "")
        return i
    }

    /// Don't flag the word the cursor is still in.
    private func isBeingTyped(_ r: NSRange) -> Bool {
        guard !cursorSettled, let c = cursor else { return false }
        return c >= r.location && c <= NSMaxRange(r)
    }

    private func runAI() {
        guard AppSettings.shared.isActive, !text.isEmpty else { return }
        if requesting { rerunAfterRequest = true; return }
        let s = AppSettings.shared
        // A model too small for grammar would invent mistakes: spelling and the offline rules only.
        if s.engine == .local, let m = ModelStore.shared.model(s.localModelID), !m.checksGrammar {
            if status != .modelTooSmall { status = .modelTooSmall; recompute() }
            return
        }

        if status == .modelTooSmall { status = .idle }

        let quote = TextTools.quoteStart(text) ?? Int.max
        let sentences = TextTools.sentences(text).filter { $0.text.count >= 3 && $0.range.location < quote }
        // Grammar first. Once every sentence has that, the optional passes: natural wording (blue), then tone.
        // Neither is asked for when its result is switched off under "What to check".
        enum Pass: String { case grammar = "", natural = "natural|", tone = "style|" }
        var pass = Pass.grammar
        var pending = sentences.filter { cache[key($0.text)] == nil && !inFlight.contains(key($0.text)) }
        let long = { (x: Sentence) in WordDiff.words(x.text).count >= 5 }
        if pending.isEmpty, asksNatural {
            pass = .natural
            pending = sentences.filter { naturalCache[key($0.text)] == nil && !inFlight.contains(Pass.natural.rawValue + key($0.text)) && long($0) }
        }
        if pending.isEmpty, s.toneCheck, !s.disabledKinds.contains(.tone) {
            pass = .tone
            pending = sentences.filter { styleCache[key($0.text)] == nil && !inFlight.contains(Pass.tone.rawValue + key($0.text)) && long($0) }
        }
        let style = pass == .tone
        guard !pending.isEmpty else { if status == .checking { status = .idle }; return }
        // Closest to the cursor first; cap the batch so replies stay fast.
        if let c = cursor {
            pending.sort { abs($0.range.location - c) < abs($1.range.location - c) }
        }
        // Models on this Mac are slower: small batches, nearest sentences first.
        pending = Array(pending.prefix(s.engine == .cloud && !s.provider.isLocal ? 20 : 4))

        let client: LLMClient
        do { client = try AI.client() } catch {
            status = (error as? AIError).map {
                switch $0 { case .noKey, .noModel, .noLocalModel, .signIn: return .needsSetup; default: return .error($0.localizedDescription) }
            } ?? .error(error.localizedDescription)
            recompute()   // no AI will read this text: the spell checker's guesses are shown again
            return
        }

        var byID: [Int: String] = [:]
        var keys: [Int: String] = [:]
        for (i, s) in pending.enumerated() { byID[i + 1] = s.text; keys[i + 1] = key(s.text) }
        let flightKeys = Set(keys.values.map { pass.rawValue + $0 })
        inFlight.formUnion(flightKeys)
        requesting = true
        status = .checking
        let terms = ChatRules.terms(in: text, checked: language).sorted() + s.dictionary
        let first = s.firstLanguageName(checking: language)
        let system = switch pass {
        case .tone: CheckPrompt.system(options)
        case .natural: NaturalPrompt.system(languageName: language.name, firstLanguage: first, dictionary: terms)
        case .grammar: CorrectPrompt.system(languageName: language.name, dictionary: terms, preferences: s.customInstructions, firstLanguage: first, mixes: s.mixedLanguageName(checking: language))
        }
        let spaceless = language.isSpaceless
        WordDiff.language = language
        ChatRules.sync()
        let user = CheckPrompt.user(byID.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
        let schema = style ? CheckPrompt.schema : CorrectPrompt.schema

        Task { [weak self] in
            var result: [Int: [LocalIssue]]?
            var failure: String?
            var said: [Int: Set<String>] = [:]
            var unanswered = Set<Int>()
            do {
                let raw = try await client.complete(system: system, messages: [.init(role: .user, text: user)], jsonSchema: schema, purpose: pass == .natural ? .wording : .check)
                result = switch pass {
                case .tone: CheckPrompt.parse(raw, sentences: byID)?.mapValues { $0.filter { $0.kind == .tone } }
                case .natural: NaturalPrompt.parse(raw, sentences: byID)
                case .grammar: CorrectPrompt.parse(raw, sentences: byID, spaceless: spaceless)
                }
                if pass == .grammar, !spaceless, result != nil { said = ChatRules.said(raw, sentences: byID) }
                if pass == .grammar, result != nil { unanswered = ChatRules.unanswered(raw, sentences: byID) }
                if result == nil {
                    failure = AIError.badResponse.localizedDescription
                    Log.write("unreadable AI reply (\(raw.count) chars, starts \(raw.prefix(1) == "{" ? "with {" : "without {"))", key: "ai")
                }
            } catch {
                failure = error.localizedDescription
            }
            guard let self else { return }
            if let result {
                var again = 0
                for (id, list) in result {
                    guard let k = keys[id] else { continue }
                    // A sentence that came back empty, or not at all, is asked about once more before it counts as read.
                    if unanswered.contains(id), self.askedAgain.insert(k).inserted { again += 1; continue }
                    switch pass {
                    case .tone: self.styleCache[k] = list
                    case .natural: self.naturalCache[k] = list
                    case .grammar: self.cache[k] = list; self.modelSaid[k] = said[id]
                    }
                }
                if again > 0 { Log.write("AI reply left \(again) of \(result.count) sentences unanswered: asking once more", key: "ai-unanswered") }
                if self.askedAgain.count > 3000 { self.askedAgain.removeAll() }
                if self.modelSaid.count > 3000 { self.modelSaid.removeAll() }
                if self.cache.count > 3000 { self.cache.removeAll() }
                if self.styleCache.count > 3000 { self.styleCache.removeAll() }
                if self.naturalCache.count > 3000 { self.naturalCache.removeAll() }
            }
            self.inFlight.subtract(flightKeys)
            self.requesting = false
            self.status = failure.map { .error($0) } ?? .idle
            self.recompute()
            self.rerunAfterRequest = false
            // More sentences, or the style pass, may be waiting. Not after a failure: that would retry forever.
            if failure == nil { self.runAI() }
        }
    }
}
