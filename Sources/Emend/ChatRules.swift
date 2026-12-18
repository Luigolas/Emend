import AppKit
import NaturalLanguage

/// Rules for the way people write in chat apps, where this fork is mostly used. Each one was checked against what
/// Grammarly does with the same text (see `RealSet`).
enum ChatRules {
    // MARK: - Casual openers

    /// Interjections and chat shorthand that open a sentence and are left in lowercase when typed that way:
    /// "ok, but how do I…", "oh ok, do the test", "lol yeah" and "nah bro, I think…" keep their small letter. Any other
    /// first word gets its capital. Grammarly was seen leaving "ok", "oh", "lol" and "nah" alone and capitalising
    /// "yeah" and the Spanish "vale", so those two are not here; the rest of the list is by analogy.
    static let casualOpeners: Set<String> = [
        "ok", "okay", "okey", "k", "kk", "nah", "hmm", "hm", "mmm", "oh", "ooh", "ah", "aha",
        "uh", "eh", "ugh", "oops", "lol", "lmao", "haha", "hehe", "jaja", "jeje",
    ]

    /// The same words written longer: "hahaha", "jajajaja", "hmmm", "ohh", "okk", "looool".
    private static let stretched = try! NSRegularExpression(pattern: "^(?:(?:ha|he|ja|je){2,}|hm+|m{3,}|o+h+|a+h+|u+h+|o+k+|lo+l)$")

    /// Whether `word` (as typed, with any punctuation stuck to it) is a casual opener written in lowercase.
    static func isCasualOpener(_ word: String) -> Bool {
        let core = word.trimmingCharacters(in: .punctuationCharacters)
        guard !core.isEmpty, core == core.lowercased() else { return false }
        return casualOpeners.contains(core) || stretched.firstMatch(in: core, range: NSRange(location: 0, length: (core as NSString).length)) != nil
    }

    // MARK: - Names the spell checker doesn't know

    /// Whether a spelling fix only cuts one word in two ("snapmaker" → "snap maker", "grammarly" → "gram-marly").
    static func isSplit(_ original: String, _ replacement: String) -> Bool {
        let joined = replacement.filter { $0 != " " && $0 != "-" }
        return joined.count < replacement.count && !original.contains(" ") && !original.contains("-") && joined.lowercased() == original.lowercased()
    }

    /// A split the spell checker is only guessing at. For a real run-together mistake ("alot", "everytime") it has
    /// a correction; for a name it doesn't know ("snapmaker", "deepseek") it has none and offers its first guess,
    /// which cuts the name in two. Such a guess is not shown while the AI is reading the text: the AI knows names.
    @MainActor
    static func isGuessedSplit(_ issue: Issue, in text: String, language: String) -> Bool {
        guard issue.kind == .spelling, isSplit(issue.original, issue.replacement) else { return false }
        return NSSpellChecker.shared.correction(forWordRange: issue.range, in: text, language: language, inSpellDocumentWithTag: 0) == nil
    }

    // MARK: - What counts as a correction

    /// Off: the grammar pass's filter works as it did before the rules below. For measuring one against the other
    /// (`--realtest`), and the way back if they turn out wrong.
    nonisolated(unsafe) static var widerFixes = true

    /// Letters and digits only, lowercase: "let's" and "lets", "any way" and "anyway" are the same.
    static func bare(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// Verbs that learners of English mix up because their own language has one word for both. One swapped for the
    /// other is a correction, not a synonym.
    private static let confusables: [Set<String>] = [
        "say says said saying tell tells told telling", "do does did doing done make makes made making",
        "lend lends lent lending borrow borrows borrowed borrowing", "win wins won winning earn earns earned earning",
        "remember remembers remembered remembering remind reminds reminded reminding",
        "teach teaches taught teaching learn learns learned learnt learning",
        "how what",   // "this is how it looks like", "how is it called"
    ].map { Set($0.split(separator: " ").map(String.init)) }

    /// A second look at a change `CorrectPrompt.kind` refused. Nil: still not a correction.
    static func rescue(_ original: String, _ replacement: String) -> IssueKind? {
        // Only a change of capitals (with or without a comma: "btw" → "BTW,"), or a doubled word made single:
        // `kind` refused those on purpose.
        let unmarked = { (s: String) in s.lowercased().filter { !".,;:!?".contains($0) } }
        guard unmarked(original) != unmarked(replacement) else { return nil }
        let a = WordDiff.words(original).map { bare($0.word) }.filter { !$0.isEmpty }
        let b = WordDiff.words(replacement).map { bare($0.word) }.filter { !$0.isEmpty }
        guard !a.isEmpty, !b.isEmpty, !(a.count == 2 && a[0] == a[1] && b == [a[0]]) else { return nil }
        // Only spaces, apostrophes or hyphens moved: "anyway" → "any way", "every day" → "everyday". Not another
        // symbol: "$5" → "€5" is a different amount.
        let joined = { (s: String) in s.lowercased().filter { !" '’-".contains($0) } }
        if bare(original) == bare(replacement), joined(original) == joined(replacement) {
            return WordDiff.words(original).contains { !WordDiff.isWord($0.word) } ? .spelling : .grammar
        }
        if a == b { return nil }
        // A word kept, give or take an apostrophe, while small words around it go: "lets do" → "let's".
        if a.count + b.count > 2, !Set(a).intersection(b).isEmpty { return .grammar }
        guard CorrectPrompt.isEnglish else { return nil }
        if a.count == 1, b.count == 1, confusables.contains(where: { $0.contains(a[0]) && $0.contains(b[0]) }) { return .grammar }
        // A verb put in the right tense with its helper: "work" → "have worked", "lives" → "has lived".
        let verbA = a.filter { !helpers.contains($0) }, verbB = b.filter { !helpers.contains($0) }
        if a.count <= 3, b.count <= 3, verbA.count == 1, verbB.count == 1, CorrectPrompt.related(verbA[0], verbB[0]) { return .grammar }
        return nil
    }
    private static let helpers: Set<String> = ["am", "is", "are", "was", "were", "be", "been", "being", "have", "has", "had", "do", "does", "did", "will", "would", "to"]

    private static func isEnglishWord(_ w: String) -> Bool {
        NSSpellChecker.shared.checkSpelling(of: w.trimmingCharacters(in: .punctuationCharacters), startingAt: 0, language: "en", wrap: false,
                                            inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
    }

    /// A name the model doesn't know, cut down to the common word inside it: "grammarly" → "grammar".
    static func cutsName(_ original: String, _ replacement: String) -> Bool {
        let x = bare(original), y = bare(replacement)
        guard !original.contains(" "), !replacement.contains(" "), x.count - y.count >= 2, y.count >= 3, x.hasPrefix(y) || x.hasSuffix(y),
              !WordDiff.isWord(original), WordDiff.isWord(replacement) || isEnglishWord(replacement) else { return false }
        // A made-up form of a real word is a mistake, not a name ("oftenly" → "often", "hurted" → "hurt"), unless
        // the dictionary knows the name with its capital ("Grammarly").
        let tail = x.hasPrefix(y) ? String(x.dropFirst(y.count)) : ""
        let doubled = tail.first == y.last ? String(tail.dropFirst()) : ""   // "putten", "runned"
        let ending = CorrectPrompt.isEnglish && (["ed", "ly", "ing", "er", "est", "es"].contains(tail) || ["ed", "en", "ing"].contains(doubled))
        let typed = original.trimmingCharacters(in: .punctuationCharacters)
        return !ending || WordDiff.isWord(typed.prefix(1).uppercased() + typed.dropFirst().lowercased())
    }

    /// Not he/she or his/her: a Spanish speaker mixes those up ("su"), so that swap is a correction.
    private static let opposites: [Set<String>] = [
        ["before", "after"], ["since", "until"], ["over", "under"], ["more", "less"], ["more", "fewer"], ["with", "without"], ["always", "never"],
        ["antes", "después"], ["con", "sin"], ["más", "menos"], ["siempre", "nunca"], ["sí", "no"], ["desde", "hasta"],
    ]
    private static let negations: Set<String> = [
        "not", "no", "never", "cannot", "nobody", "nothing", "nowhere", "none", "neither", "nor",
        "dont", "doesnt", "didnt", "isnt", "arent", "wasnt", "werent", "cant", "wont", "wouldnt", "shouldnt", "couldnt", "havent", "hasnt", "hadnt",
        "nunca", "jamás", "tampoco", "nadie", "nada", "ningún", "ninguno", "ninguna", "ni",
    ]
    private static func negatives(_ text: String) -> Int {
        WordDiff.words(text).filter {
            let w = $0.word.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .punctuationCharacters)
            return negations.contains(w) || w.hasSuffix("n't")
        }.count
    }

    /// Whether exactly one of the two sentences has a negative in it: the model turned a yes into a no, or back.
    /// A second negative taken out ("has not never" → "has never") or put in (Spanish "Tengo nada" → "No tengo
    /// nada") is a correction and doesn't count.
    static func flipsPolarity(_ original: String, _ corrected: String) -> Bool {
        (negatives(original) == 0) != (negatives(corrected) == 0)
    }

    /// One word swapped for its opposite or its negative ("before" → "after", "can" → "can't"), or a negative added
    /// or taken away ("will" → "will not", "walk" → "didn't walk"). These are small grammar words, so the filter would take the change for a
    /// correction; it says something else.
    /// `sentenceFlips`: `flipsPolarity` for the sentence the change is in.
    static func flipsMeaning(_ original: String, _ replacement: String, sentenceFlips: Bool) -> Bool {
        let core = { (w: String) in w.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .punctuationCharacters) }
        // The change that adds or removes the sentence's only negative. Not a negative that was there all along,
        // run together or misspelled: "Sino llegas" → "Si no llegas", "canot" → "cannot", "jamas" → "jamás".
        let fold = { (s: String) in bare(s).folding(options: .diacriticInsensitive, locale: nil) }
        // One letter off, or two letters swapped, is a typo that happens to be a word: "no my way" → "on my way".
        let x0 = core(original), y0 = core(replacement)
        let typo = !x0.contains(" ") && !y0.contains(" ") && (CheckPrompt.editDistance(x0, y0) <= 1 || x0.sorted() == y0.sorted())
        let respelled = typo || CheckPrompt.editDistance(fold(original), fold(replacement)) <= 1
            || (!original.contains(" ") && !WordDiff.isWord(original) && CheckPrompt.editDistance(bare(original), bare(replacement)) <= 2)
        if sentenceFlips, !respelled, negatives(original) != negatives(replacement) { return true }
        let x = core(original), y = core(replacement)
        guard !x.contains(" "), !y.contains(" "), x != y else { return false }
        if opposites.contains([x, y]) { return true }
        let negative = { (a: String, b: String) in b == a + "n't" || b == a + "not" || (a == "can" && b == "can't") || (a == "will" && b == "won't") }
        return negative(x, y) || negative(y, x)
    }

    /// A change that leaves different digits behind: "34" → "43", "3" → "three". How a number is written may change
    /// ("1000" → "1,000"); the number may not.
    static func changesNumber(_ original: String, _ replacement: String) -> Bool {
        original.compactMap(\.wholeNumberValue) != replacement.compactMap(\.wholeNumberValue)
    }

    /// Whether the model's sentence is no longer the writer's: a change the filter would show adds a phrase. Then
    /// none of its fixes are shown, because half of a rewrite can say something neither of them meant ("I have 34
    /// years" → "I have been here for 34 years"). A long change the filter drops anyway takes nothing else with it.
    static func rewrites(original: String, corrected: String, changes: [WordDiff.Change]) -> Bool {
        changes.contains { c in
            WordDiff.words(c.replacement).count - WordDiff.words(c.original).count > 2
                && (CorrectPrompt.kind(of: c.original, to: c.replacement) ?? rescue(c.original, c.replacement)) != nil
        }
    }

    /// A change that brings in a word with a meaning of its own that the writer never used ("34 years" → "34 years
    /// of experience"), or one half of a word the model moved and changed ("What means this word" → "… this word
    /// mean"). Only that change is dropped. Small words are let through: "woke" → "woke up", "the red" → "the red one".
    /// `had`: the sentence's words, lowercase, without the punctuation around them.
    static func addsMeaning(_ original: String, _ replacement: String, sentence had: Set<String>) -> Bool {
        guard CorrectPrompt.isEnglish, bare(original) != bare(replacement) else { return false }
        let core = { (w: String) in w.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .punctuationCharacters) }
        let from = WordDiff.words(original).map { core($0.word) }.filter { !$0.isEmpty }
        let to = WordDiff.words(replacement).map { core($0.word) }.filter { !$0.isEmpty }
        guard to.count > from.count else { return false }
        let typed = bare(original)
        // A run-together word with a typo in it: "ofcorse" → "of course".
        if from.count == 1, !WordDiff.isWord(original), CheckPrompt.editDistance(typed, bare(replacement)) <= 2 { return false }
        let small = { (w: String) in CorrectPrompt.functionWords.contains(w) || CorrectPrompt.functionWords.contains(String(w.prefix { $0 != "'" })) }
        return to.contains { w in
            // Already there, a grammar word ("that's", "we'll" too), a word that moved, or the corrected form of a
            // word it replaces ("sysyem" → "the system", "eachother" → "each other").
            if from.contains(w) || small(w) || had.contains(w) || (w.count >= 3 && typed.contains(bare(w))) { return false }
            if from.contains(where: { CorrectPrompt.related($0, w) || CheckPrompt.editDistance($0, w) <= 2 }) { return false }
            if had.contains(where: { $0.count >= 3 && !small($0) && WordDiff.sameRoot($0, w) }) { return true }
            return bare(w).count >= 5
        }
    }

    /// The words of the sentence that the model moved and changed at once ("What means this word" → "What does this
    /// word mean": "means"). The change that takes such a word out goes with the one that would put it back in, so
    /// that neither half is applied alone.
    static func movedForms(_ changes: [WordDiff.Change], sentence had: Set<String>) -> Set<String> {
        guard CorrectPrompt.isEnglish else { return [] }
        let core = { (w: String) in w.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .punctuationCharacters) }
        var out = Set<String>()
        for c in changes {
            let from = Set(WordDiff.words(c.original).map { core($0.word) })
            for w in WordDiff.words(c.replacement).map({ core($0.word) }) where w.count >= 3 && !from.contains(w) && !had.contains(w) && !CorrectPrompt.functionWords.contains(w) {
                if from.contains(where: { CorrectPrompt.related($0, w) }) { continue }
                out.formUnion(had.filter { $0.count >= 3 && !from.contains($0) && !CorrectPrompt.functionWords.contains($0) && WordDiff.sameRoot($0, w) })
            }
        }
        return out
    }
    static func takesOut(_ moved: Set<String>, _ original: String) -> Bool {
        !moved.isEmpty && WordDiff.words(original).contains { moved.contains($0.word.lowercased().trimmingCharacters(in: .punctuationCharacters)) }
    }

    /// Both have a fix for a misspelled word, and the spell checker's is the smaller change. It wins, unless the
    /// AI, which read the whole sentence, has the better claim.
    static func spellCheckerWins(_ sp: Issue, over ai: Issue) -> Bool {
        let core = { (s: String) in s.trimmingCharacters(in: .punctuationCharacters).lowercased() }
        let fix = core(sp.replacement), typed = bare(sp.original)
        if ai.original.contains(" ") || ai.replacement.contains(" ") {
            // More than a spelling fix ("sysyem" → "the system") stays while the word is still in it: corrected the
            // spell checker's way, as typed (a name: "the grammarly" → "Grammarly"), or as a close word of the
            // model's own ("fiel" → "the file", where the spell checker guesses "feel"). Without it the model
            // dropped or swapped the writer's word ("will definately" → "will").
            let kept = ai.replacement.lowercased()
            if kept.contains(fix) || kept.contains(core(sp.original)) || CheckPrompt.editDistance(bare(ai.original), bare(ai.replacement)) <= 2 { return false }
            return !WordDiff.words(ai.replacement).contains { CheckPrompt.editDistance(typed, bare($0.word)) <= 2 && !WordDiff.sameRoot(fix, $0.word) }
        }
        // One word for one word. Another form of the same word is the spell checker's to settle ("improveing" →
        // "improving", not "improve"). A different word stays the AI's when it is a likely spelling of what was
        // typed ("fiel" → "file", not "feel"), or the real form of a made-up one ("teached" → "taught", not "reached").
        let said = bare(ai.replacement)
        if CorrectPrompt.isEnglish {
            var stems = ["ed", "d", "es", "s"].filter { typed.hasSuffix($0) }.map { String(typed.dropLast($0.count)) }
            if typed.hasSuffix("ed"), typed.count > 4, Array(typed)[typed.count - 3] == Array(typed)[typed.count - 4] { stems.append(String(typed.dropLast(3))) }   // "runned"
            if stems.contains(where: { CorrectPrompt.irregularPair($0, said) }) { return false }
        }
        return WordDiff.sameRoot(fix, core(ai.replacement)) || CheckPrompt.editDistance(bare(ai.original), said) > 2
    }

    /// Whether a fix on a sentence's first word may bring the sentence's capital with it: not for a writer who
    /// turned capital letters off or checks at the relaxed level. Set from the settings before replies are read.
    nonisolated(unsafe) static var capitalStarts = true

    @MainActor
    static func sync() {
        let s = AppSettings.shared
        capitalStarts = s.strictness != .relaxed && !s.disabledKinds.contains(.capitalization)
    }

    /// The fix that replaces a sentence's first word starts with a capital when that word had one or should have:
    /// "haber si viene" → "A ver si viene". The local rule can't add it, because the AI's fix sits on that word.
    static func capitalisedStart(_ fixes: [LocalIssue], in original: String) -> [LocalIssue] {
        let words = WordDiff.words(original)
        guard capitalStarts, let first = words.first, let o = first.word.first(where: \.isLetter), !"-*•>#".contains(first.word.first!) else { return fixes }
        // As in `TextTools.punctuation`: a lowercase start is only held to the rule in a real sentence.
        guard o.isUppercase || (words.count >= 4 && !isCasualOpener(first.word)) else { return fixes }
        return fixes.map { f in
            guard f.location == first.range.location, let c = f.replacement.first, c.isLowercase,
                  let w = WordDiff.words(f.replacement).first?.word, !isCasualOpener(w), w.dropFirst().allSatisfy({ !$0.isUppercase }) else { return f }
            // A fix that is only about the capital is the model's call: "Npm" → "npm".
            if f.original.lowercased() == f.replacement.lowercased() { return f }
            var f = f
            f.replacement = c.uppercased() + f.replacement.dropFirst()
            return f
        }
    }

    // MARK: - A moved word

    /// Words the model moved come out of the diff as separate changes, added in one place and taken out in another
    /// ("that was my goal really" → "that was really my goal"; "opened on the browser the page" → "opened the page
    /// in the browser"). Changes that belong to one move are joined into one change over the words in between,
    /// together with any change next to them, so that it is one suggestion and can't be half applied. A move over
    /// more than `reach` words, or across a line, is dropped whole: one half alone would repeat words or lose them.
    static func joinMoves(_ changes: [WordDiff.Change], in original: String, reach: Int = 10) -> [WordDiff.Change] {
        guard changes.count >= 2 else { return changes }
        let core = { (w: String) in w.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        let bag = { (s: String) in WordDiff.words(s).map { core($0.word) }.filter { !$0.isEmpty } }
        let small = { (w: String) in CorrectPrompt.functionWords.contains(w) }
        // What each change adds and takes out, as words.
        let moved = changes.map { c -> (added: [String], removed: [String]) in
            var from = bag(c.original), added: [String] = []
            for w in bag(c.replacement) { if let i = from.firstIndex(of: w) { from.remove(at: i) } else { added.append(w) } }
            return (added, from)
        }
        // Which changes belong together.
        var group = Array(changes.indices)
        func root(_ i: Int) -> Int { var i = i; while group[i] != i { i = group[i] }; return i }
        func link(_ i: Int, _ j: Int) { group[root(i)] = root(j) }
        var paired = Set<Int>()
        for i in changes.indices {
            for j in changes.indices where j != i {
                // A word with a meaning of its own that one change puts in and the other takes out.
                if moved[i].added.contains(where: { !small($0) && moved[j].removed.contains($0) }) { link(i, j) }
            }
            // Small words only ("really", "only", an article): the two ends must match, one to one.
            guard !paired.contains(i), (1...3).contains(moved[i].added.count), moved[i].removed.isEmpty else { continue }
            if let j = changes.indices.first(where: { j in
                guard j != i, !paired.contains(j), moved[j].added.isEmpty else { return false }
                var rest = moved[j].removed
                for w in moved[i].added { guard let k = rest.firstIndex(of: w) else { return false }; rest.remove(at: k) }
                return rest.allSatisfy(small)
            }) { paired.insert(i); paired.insert(j); link(i, j) }
        }
        // A word taken out here that a change which also swaps a word puts in there: "how is it called" → "what it is called".
        for j in changes.indices where !paired.contains(j) && moved[j].added.isEmpty && !moved[j].removed.isEmpty {
            if let i = changes.indices.first(where: { $0 != j && !paired.contains($0) && !moved[$0].removed.isEmpty && moved[j].removed.allSatisfy(moved[$0].added.contains) }) {
                paired.insert(i); paired.insert(j); link(i, j)
            }
        }
        let roots = Set(changes.indices.filter { i in changes.indices.contains { $0 != i && root($0) == root(i) } }.map(root))
        guard !roots.isEmpty else { return changes }

        let words = WordDiff.words(original), ns = original as NSString
        var out: [WordDiff.Change] = [], gone = Set<Int>()
        for r in roots.sorted() {
            var lo = Int.max, hi = 0
            for i in changes.indices where root(i) == r { lo = min(lo, changes[i].range.location); hi = max(hi, NSMaxRange(changes[i].range)) }
            // Changes inside the span, and those within two words of it, go in with it.
            var inside: [Int] = []
            while true {
                let first = words.lastIndex { $0.range.location <= lo } ?? 0, last = words.firstIndex { NSMaxRange($0.range) >= hi } ?? words.count - 1
                let from = words[max(0, first - 2)].range.location, to = NSMaxRange(words[min(words.count - 1, last + 2)].range)
                let near = changes.indices.filter { changes[$0].range.location >= from && NSMaxRange(changes[$0].range) <= to }
                let nlo = near.map { changes[$0].range.location }.min() ?? lo, nhi = near.map { NSMaxRange(changes[$0].range) }.max() ?? hi
                inside = near
                if min(nlo, lo) == lo && max(nhi, hi) == hi { break }
                lo = min(nlo, lo); hi = max(nhi, hi)
            }
            guard inside.allSatisfy({ !gone.contains($0) }) else { continue }
            gone.formUnion(inside)
            let span = words.filter { $0.range.location >= lo && NSMaxRange($0.range) <= hi }
            let text = ns.substring(with: NSRange(location: lo, length: hi - lo))
            guard span.count <= reach, !text.contains(where: \.isNewline), !text.contains("  "), inside.allSatisfy({ changes[$0].range.length > 0 }) else { continue }
            // Each word of the span, or what a change turns it into.
            var parts: [String] = []
            for w in span {
                if let k = inside.first(where: { NSIntersectionRange(changes[$0].range, w.range).length > 0 }) {
                    if changes[k].range.location == w.range.location { parts += WordDiff.words(changes[k].replacement).map(\.word) }
                } else { parts.append(w.word) }
            }
            out.append(.init(range: NSRange(location: lo, length: hi - lo), original: text, replacement: parts.joined(separator: " ")))
        }
        return (out + changes.indices.filter { !gone.contains($0) }.map { changes[$0] }).sorted { $0.range.location < $1.range.location }
    }

    /// A question the writer asked stays a question: "The answer was correct?" is not corrected to "…correct."
    static func dropsQuestion(_ c: WordDiff.Change) -> Bool {
        c.original.hasSuffix("?") && !c.replacement.contains("?")
    }

    // MARK: - Links

    /// A link, an e-mail address or a file path: something that stops working when a letter in it changes.
    static func isLink(_ w: Substring) -> Bool {
        if w.contains("://") || w.lowercased().hasPrefix("www.") { return true }
        guard w.contains("/") || w.contains("@") else { return false }
        // A dot inside it, with a letter or a digit after: "example.com/guide", "ana@example.com", "src/main.swift".
        return zip(w, w.dropFirst()).contains { $0 == "." && ($1.isLetter || $1.isNumber) }
    }

    /// A change inside a link or an address is never a correction: the model capitalises a word in a URL as it does
    /// in the sentence ("…/pla_and_petg" → "…/PLA_and_PETG"), and the link stops working.
    static func touchesLink(_ c: WordDiff.Change) -> Bool {
        let link = { (s: String) in s.split(whereSeparator: \.isWhitespace).contains(where: isLink) }
        return c.original != c.replacement && (link(c.original) || link(c.replacement))
    }

    /// Where the links of a text are, each one the whole run of characters between two spaces.
    static func links(in text: String) -> [NSRange] {
        guard text.contains("/") || text.contains("@") || text.lowercased().contains("www.") else { return [] }
        let ns = text as NSString
        var out: [NSRange] = []
        var start = -1
        for i in 0...ns.length {
            let space = i == ns.length || (Unicode.Scalar(ns.character(at: i)).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false)
            if space {
                if start >= 0, isLink(Substring(ns.substring(with: NSRange(location: start, length: i - start)))) { out.append(NSRange(location: start, length: i - start)) }
                start = -1
            } else if start < 0 { start = i }
        }
        return out
    }

    /// A fix from any of the checks that would change a link: one that reaches into it, or one that covers it and
    /// doesn't give it back exactly as it was (a full stop added to the end of a URL becomes part of the link).
    static func breaksLink(_ issue: Issue, links: [NSRange], in text: NSString) -> Bool {
        links.contains { l in
            guard NSIntersectionRange(l, issue.range).length > 0 else { return false }
            guard l.location >= issue.range.location, NSMaxRange(l) <= NSMaxRange(issue.range) else { return true }
            return !issue.replacement.split(whereSeparator: \.isWhitespace).contains(Substring(text.substring(with: l)))
        }
    }

    // MARK: - Several fixes in one edit

    /// Fixes that sit close together, joined into one edit each, so that "Accept all" changes the text in one go
    /// and not word by word. Only across plain words: the text between two fixes is typed again with them, and a
    /// mention, a link, code or a line break would not survive that. In reading order.
    static func joined(_ fixes: [Issue], in text: String) -> [(edit: Issue, parts: [Issue])] {
        let ns = text as NSString
        let plain = { (gap: String) -> Bool in
            gap.utf16.count <= 120 && gap.allSatisfy { $0.isLetter || $0.isNumber || $0 == " " || ".,;!?'’\"“”-–—()¿¡".contains($0) }
        }
        var out: [(edit: Issue, parts: [Issue])] = []
        for f in fixes.sorted(by: { $0.range.location < $1.range.location }) {
            guard NSMaxRange(f.range) <= ns.length, ns.substring(with: f.range) == f.original else { out.append((f, [f])); continue }
            if let last = out.last, last.parts.count >= 1, NSMaxRange(last.edit.range) <= f.range.location, !last.edit.kind.isSentenceLevel, !f.kind.isSentenceLevel,
               NSMaxRange(last.edit.range) <= ns.length, ns.substring(with: last.edit.range) == last.edit.original {
                let gap = ns.substring(with: NSRange(location: NSMaxRange(last.edit.range), length: f.range.location - NSMaxRange(last.edit.range)))
                let range = NSUnionRange(last.edit.range, f.range)
                if plain(gap), range.length <= 380 {
                    let edit = Issue(range: range, kind: last.edit.kind, original: ns.substring(with: range),
                                     replacement: last.edit.replacement + gap + f.replacement, explanation: "")
                    out[out.count - 1] = (edit, last.parts + [f])
                    continue
                }
            }
            out.append((f, [f]))
        }
        return out
    }

    // MARK: - Words from the writer's other language

    nonisolated(unsafe) private static var borrowed: [String: Bool] = [:]
    /// The self-test's stand-in for the writer's languages: setting them in `AppSettings` would save them.
    nonisolated(unsafe) static var ownForTests: [WritingLanguage]?

    /// The writer's own languages other than the one being checked.
    @MainActor static func otherLanguages(than checked: WritingLanguage) -> [WritingLanguage] {
        let s = AppSettings.shared
        let own = ownForTests ?? [s.language] + (s.otherLanguageCode.isEmpty ? [] : [WritingLanguage.find(s.otherLanguageCode)])
        return own.filter { $0.spellCode.prefix(2) != checked.spellCode.prefix(2) }
    }

    /// Whether the checked language is the writer's main one.
    @MainActor static func isMain(_ checked: WritingLanguage) -> Bool {
        (ownForTests?.first ?? AppSettings.shared.language).spellCode.prefix(2) == checked.spellCode.prefix(2)
    }

    /// A fix that takes a word of the writer's other language out of a message in their main one, or turns it into
    /// a word of the main one: "así easy" → "así de fácil". In their own language they mix the other in on purpose.
    /// A fix that keeps the word but for a letter or its accents is still a correction.
    @MainActor static func translatesBorrowedWord(_ issue: Issue, checked: WritingLanguage) -> Bool {
        guard isMain(checked) else { return false }
        let core = { (w: String) in w.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        let now = WordDiff.words(issue.replacement).map { core($0.word) }
        return WordDiff.words(issue.original).contains { w in
            let c = core(w.word)
            return isBorrowed(w.word, checked: checked) && !now.contains { CheckPrompt.editDistance($0, c) <= 1 }
        }
    }

    /// Whether `word` is no word of the checked language but one of the writer's other language, typed with or
    /// without its accents: "autonomo" in an English message.
    @MainActor static func isBorrowed(_ word: String, checked: WritingLanguage, from others: [WritingLanguage]? = nil) -> Bool {
        let w = word.trimmingCharacters(in: .punctuationCharacters)
        let others = others ?? otherLanguages(than: checked)
        guard w.count >= 3, w.allSatisfy(\.isLetter), !others.isEmpty else { return false }
        let key = checked.spellCode + ">" + others.map(\.spellCode).joined(separator: ",") + "|" + w.lowercased()
        if let known = borrowed[key] { return known }
        let sc = NSSpellChecker.shared
        func knows(_ code: String) -> Bool {
            sc.checkSpelling(of: w, startingAt: 0, language: code, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        }
        let fold = { (s: String) in s.lowercased().folding(options: .diacriticInsensitive, locale: nil) }
        var found = false
        if sc.availableLanguages.contains(checked.spellCode), !knows(checked.spellCode) {
            found = others.contains { o in
                guard sc.availableLanguages.contains(o.spellCode) else { return false }
                if knows(o.spellCode) { return true }
                let all = NSRange(location: 0, length: (w as NSString).length)
                return (sc.guesses(forWordRange: all, in: w, language: o.spellCode, inSpellDocumentWithTag: 0) ?? []).contains { fold($0) == fold(w) }
            }
        }
        borrowed[key] = found
        return found
    }

    private static let quoted = try! NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])[\"“”«»‘’']([\\p{L}]{3,})[.,;:!?…]?[\"“”«»‘’'](?![\\p{L}\\p{N}])")

    /// The words of their other language that the writer put in quotation marks: terms used on purpose (my activity
    /// as "autonomo"). Such a word is left alone everywhere in the text, quoted or not. Lowercase.
    @MainActor static func terms(in text: String, checked: WritingLanguage, from others: [WritingLanguage]? = nil) -> Set<String> {
        guard text.contains(where: { "\"“”«»‘’'".contains($0) }) else { return [] }
        let ns = text as NSString
        var out = Set<String>()
        for m in quoted.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let w = ns.substring(with: m.range(at: 1))
            if isBorrowed(w, checked: checked, from: others) { out.insert(w.lowercased()) }
        }
        return out
    }

    /// A term with its plural and possessive: "autonomos", "autonomo's".
    static func forms(_ terms: Set<String>) -> Set<String> {
        Set(terms.flatMap { t in [t, t + "s", t + "es"].flatMap { [$0, $0 + "'s", $0 + "’s"] } })
    }

    /// Whether a fix takes one of those terms away or turns it into another word.
    static func changesTerm(_ original: String, _ replacement: String, _ terms: Set<String>) -> Bool {
        guard !terms.isEmpty else { return false }
        let count = { (s: String) in WordDiff.words(s).reduce(into: [String: Int]()) { $0[$1.word.lowercased().trimmingCharacters(in: .punctuationCharacters), default: 0] += 1 } }
        let kept = count(replacement)
        return count(original).contains { terms.contains($0.key) && kept[$0.key, default: 0] < $0.value }
    }

    /// The words of the model's reply for each sentence it answered. The spell checker's guess for a word of the
    /// writer's other language is only shown when the model's reply has that same word (its own change was dropped
    /// for another reason), or when the model gave no answer for the sentence.
    static func said(_ raw: String, sentences: [Int: String]) -> [Int: Set<String>] {
        guard let data = extractJSONObject(raw), let reply = try? JSONDecoder().decode(CorrectPrompt.Reply.self, from: data) else { return [:] }
        var out: [Int: Set<String>] = [:]
        for r in reply.sentences where sentences[r.id] != nil && !r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out[r.id] = Set(WordDiff.words(r.text).map { $0.word.lowercased().trimmingCharacters(in: .punctuationCharacters) })
        }
        return out
    }

    /// The sentences the model's reply left out or returned empty: no answer, which is not the same as "correct".
    static func unanswered(_ raw: String, sentences: [Int: String]) -> Set<Int> {
        guard let data = extractJSONObject(raw), let reply = try? JSONDecoder().decode(CorrectPrompt.Reply.self, from: data) else { return [] }
        let answered = Set(reply.sentences.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map(\.id))
        return Set(sentences.keys).subtracting(answered)
    }

    /// A spell checker guess for a word of the writer's other language ("autonomo" → "autonomy"). The spell checker
    /// can't tell a term used on purpose from a misspelling ("posible"): while the AI reads the text, it decides.
    @MainActor static func isBorrowedGuess(_ issue: Issue, checked: WritingLanguage) -> Bool {
        issue.kind == .spelling && isBorrowed(issue.original, checked: checked)
    }

    /// A guess that turns a word of the writer's other language into another word altogether: "easy" → "esa" in a
    /// Spanish message. People mix their two languages in chat; such a guess is never shown, with or without the AI.
    /// A guess a letter or so away ("posible" → "possible", "diferente" → "different") may be the misspelling it
    /// looks like, and is judged by `isBorrowedGuess`.
    @MainActor static func isFarBorrowedGuess(_ issue: Issue, checked: WritingLanguage) -> Bool {
        guard issue.kind == .spelling, isBorrowed(issue.original, checked: checked) else { return false }
        let core = { (s: String) in s.trimmingCharacters(in: .punctuationCharacters).lowercased() }
        let (from, to) = (core(issue.original), core(issue.replacement))
        return CheckPrompt.editDistance(from, to) > max(1, from.count / 4)
    }

    // MARK: - Which language a short message is in

    nonisolated(unsafe) private static var recognised: [NLLanguage: Bool] = [:]
    private static func recognises(_ l: NLLanguage) -> Bool {
        if let known = recognised[l] { return known }
        let rec = NLLanguageRecognizer()
        rec.languageConstraints = [l]
        rec.processString("a b c d e")
        let known = !rec.languageHypotheses(withMaximum: 1).isEmpty
        recognised[l] = known
        return known
    }

    /// For a text too short, or too mixed, for the open-ended detector: which of the writer's own two languages it
    /// is. Nil when even that isn't clear.
    static func ownLanguage(of text: String, main: WritingLanguage, other: WritingLanguage?) -> WritingLanguage? {
        guard let other, text.filter(\.isLetter).count >= 8 else { return nil }
        let a = NLLanguage(String(main.code.prefix(2))), b = NLLanguage(String(other.code.prefix(2)))
        // A language the recognizer doesn't know would lose every time to the one it does.
        guard a != b, recognises(a), recognises(b) else { return nil }
        let rec = NLLanguageRecognizer()
        rec.languageConstraints = [a, b]
        rec.processString(String(text.suffix(2000)))
        guard let best = rec.languageHypotheses(withMaximum: 1).first, best.value > 0.75 else { return nil }
        return best.key == a ? main : best.key == b ? other : nil
    }
}

extension AppSettings {
    /// The writer's first language, when the text being checked is in another one: the main language set in
    /// Settings. The grammar prompt uses it to read an odd phrase as a literal translation.
    /// Only for the writer's own second language, when one is set: a text detected as a third language may be a
    /// misreading of the first, and the hint would then call the writer's own wording a mistake.
    /// The writer's other language, when the text being checked is in their main one.
    func mixedLanguageName(checking: WritingLanguage) -> String? {
        guard !otherLanguageCode.isEmpty, language.code.prefix(2) == checking.code.prefix(2), otherLanguageCode.prefix(2) != checking.code.prefix(2) else { return nil }
        return WritingLanguage.find(otherLanguageCode).name
    }

    func firstLanguageName(checking: WritingLanguage) -> String? {
        let base = checking.code.prefix(2)
        guard language.code.prefix(2) != base, otherLanguageCode.isEmpty || otherLanguageCode.prefix(2) == base else { return nil }
        return language.name
    }
}
