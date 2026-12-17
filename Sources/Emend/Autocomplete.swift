import AppKit
import ApplicationServices

enum CompletionLength: String, CaseIterable, Codable, Identifiable {
    case word, phrase, sentence
    var id: String { rawValue }
    var label: String {
        switch self {
        case .word: "Next word"
        case .phrase: "Short phrase"
        case .sentence: "Rest of sentence"
        }
    }
    var rule: String {
        switch self {
        case .word: "Only the next word (or the rest of the current word if it's unfinished)."
        case .phrase: "The next few words, at most 6."
        case .sentence: "The rest of the current sentence, at most 20 words."
        }
    }
}

/// Gray "ghost text" after the cursor predicting what the user will type next. Tab accepts it, → accepts one word,
/// Esc dismisses it. Keeps working while the user types the same letters ("type-through").
@MainActor
final class Autocomplete {
    static let shared = Autocomplete()

    /// Read by the keyboard tap, which runs outside the main actor's bookkeeping.
    nonisolated(unsafe) static var ghostVisible = false
    nonisolated(unsafe) static var cursorAtTextEnd = false
    /// What Tab and → take, copied from the settings for the keyboard tap: 0 nothing, 1 one word, 2 everything.
    nonisolated(unsafe) static var tabMode = 2
    nonisolated(unsafe) static var arrowMode = 1
    /// The extra accept key for the tap: a key code (-1 none), whether it is a modifier tapped alone, and for a custom
    /// shortcut the modifiers that must be held.
    nonisolated(unsafe) static var extraKey: Int64 = -1
    nonisolated(unsafe) static var extraIsModifier = false
    nonisolated(unsafe) static var extraMods: UInt64 = 0
    /// A modifier went down with the ghost showing and nothing else has been pressed since.
    nonisolated(unsafe) static var modifierArmed = false
    nonisolated(unsafe) private static var tapRef: CFMachPort?

    weak var overlay: OverlayController?
    private(set) var suggestion: String?
    private var prefix = ""              // text before the cursor when the suggestion was made / last advanced
    private var lastBefore = ""
    private var requested: String?
    private var element: AXUIElement?
    private var debounce: DispatchWorkItem?
    private var cache: [String: String] = [:]
    private var acceptedWords = 0
    /// When set, the ghost offers the right spelling of the word before the cursor instead of the next words.
    private var correction: (range: NSRange, wrong: String, fix: String)?
    private var screenCache: (at: Date, text: String) = (.distantPast, "")
    /// Dictionary completions for the word being typed, for the text they were looked up for.
    private var wordHint: (before: String, words: [String]) = ("", [])

    private var settings: AppSettings { AppSettings.shared }

    // MARK: Keyboard

    /// Installs the keyboard tap (needs Accessibility). Safe to call again.
    func installKeyTap() {
        guard Self.tapRef == nil else { return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: { _, type, event, _ in
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = Autocomplete.tapRef { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let mods = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
            // A modifier key as the accept key: it counts when tapped on its own (down, then up, nothing between), so
            // Shift still makes capitals. These events are never swallowed.
            if type == .flagsChanged {
                if Autocomplete.modifierTapped(code: code, down: !mods.isEmpty) {
                    DispatchQueue.main.async { MainActor.assumeIsolated { Autocomplete.shared.accept(all: false) } }
                }
                return Unmanaged.passUnretained(event)
            }
            guard type == .keyDown else { return Unmanaged.passUnretained(event) }
            Autocomplete.modifierArmed = false
            // The extra accept key (Return, Space or a custom shortcut): one word per press.
            if Autocomplete.ghostVisible, !Autocomplete.extraIsModifier, code == Autocomplete.extraKey, mods.rawValue == Autocomplete.extraMods {
                DispatchQueue.main.async { MainActor.assumeIsolated { Autocomplete.shared.accept(all: false) } }
                return nil
            }
            guard mods.isEmpty else { return Unmanaged.passUnretained(event) }
            // The suggestion card is showing (the pointer is on an underline): Tab accepts, Esc ignores.
            if SuggestionCardController.keysActive {
                switch event.getIntegerValueField(.keyboardEventKeycode) {
                case 48:
                    DispatchQueue.main.async { MainActor.assumeIsolated { Coordinator.shared.cardAcceptKey() } }
                    return nil
                case 53:
                    DispatchQueue.main.async { MainActor.assumeIsolated { Coordinator.shared.cardDismissKey() } }
                    return nil
                default: break
                }
            }
            guard Autocomplete.ghostVisible else { return Unmanaged.passUnretained(event) }
            switch event.getIntegerValueField(.keyboardEventKeycode) {
            case 48 where Autocomplete.tabMode != 0:   // Tab
                let all = Autocomplete.tabMode == 2
                DispatchQueue.main.async { MainActor.assumeIsolated { Autocomplete.shared.accept(all: all) } }
                return nil
            case 124 where Autocomplete.cursorAtTextEnd && Autocomplete.arrowMode != 0:   // →
                let all = Autocomplete.arrowMode == 2
                DispatchQueue.main.async { MainActor.assumeIsolated { Autocomplete.shared.accept(all: all) } }
                return nil
            case 53:   // Esc: dismiss
                DispatchQueue.main.async { MainActor.assumeIsolated { Autocomplete.shared.dismiss() } }
                return nil
            default:
                return Unmanaged.passUnretained(event)
            }
        }, userInfo: nil) else { return }
        Self.tapRef = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    // MARK: Tracking

    /// Called on every focus tick with the field's current text and selection.
    func update(element el: AXUIElement, value: String, selection: NSRange?) {
        guard settings.autocomplete, settings.isActive, !settings.suggestionsPaused else { return dismiss(reset: true) }
        Self.tabMode = settings.tabAccepts == .all ? 2 : settings.tabAccepts == .word ? 1 : 0
        Self.arrowMode = settings.arrowAccepts == .all ? 2 : settings.arrowAccepts == .word ? 1 : 0
        Self.configureExtraKey(settings.extraAcceptKey, custom: settings.customAcceptShortcut)
        if element == nil || !CFEqual(element!, el) { dismiss(reset: true); element = el }
        guard let sel = selection, sel.length == 0 else { return dismiss() }

        let ns = value as NSString
        let c = min(sel.location, ns.length)
        let atLineEnd = c == ns.length || ns.character(at: c) == 10
        Self.cursorAtTextEnd = c == ns.length || ns.substring(from: c).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let before = ns.substring(to: c)

        if let s = suggestion {
            if before == prefix { return layout() }                     // nothing changed: keep it in place
            if correction == nil, before.hasPrefix(prefix) {
                let typed = String(before.dropFirst(prefix.count))
                if s.hasPrefix(typed), typed.count < s.count {           // typing the suggested letters
                    suggestion = String(s.dropFirst(typed.count))
                    prefix = before
                    return layout()
                }
            }
            dismiss()
        }

        guard before != lastBefore else { return }
        lastBefore = before
        debounce?.cancel()
        guard atLineEnd else { return }
        // A snippet code just typed: offer its text.
        if let sn = Self.snippetMatch(before, settings.snippets) {
            correction = (sn.range, sn.code, sn.text)
            let preview = sn.text.replacingOccurrences(of: "\n", with: " ⏎ ")
            return show("→ " + (preview.count > 48 ? String(preview.prefix(46)) + "…" : preview), for: before)
        }
        // A file path being typed: finish the name from the disk.
        if settings.suggestPaths, let rest = Self.pathCompletion(before) { return show(rest, for: before) }
        // A word typed in the user's other language: offer it in the language being written.
        if let other = WritingLanguage.all.first(where: { $0.code == settings.otherLanguageCode }),
           let f = Self.foreignWord(before, main: Coordinator.shared.checker.language, other: other) {
            let main = Coordinator.shared.checker.language
            Task { [weak self] in
                guard let client = try? AI.client(),
                      let word = await Self.translateWord(f.word, sentence: before, from: other.name, to: main.name, client: client),
                      let self, self.lastBefore == before, self.suggestion == nil else { return }
                self.correction = (f.range, f.word, word)
                self.show("→ " + word, for: before)
            }
            return
        }
        // A misspelled word just before the cursor: offer its spelling first.
        if settings.suggestSpelling, let fix = Self.spellingFix(before) {
            correction = fix
            return show("→ " + fix.fix, for: before)
        }
        guard Self.worthSuggesting(before) else { return }
        if let cached = cache[before], !cached.isEmpty { return show(cached, for: before) }
        // Mid-word: macOS's dictionary finishes the word at once (and gives the AI a hint), while the AI thinks.
        Task { [weak self] in
            let words = Self.partialWord(before).isEmpty ? [] : await Self.wordCompletions(before)
            guard let self, self.lastBefore == before else { return }
            self.wordHint = (before, words)
            if self.suggestion == nil, let local = Self.localWordSuggestion(before: before, completions: words) {
                self.show(local, for: before)
                if self.settings.completionLength == .word { return }   // the whole word is all that was asked for
            }
            if self.cache[before] != nil { return }
            let work = DispatchWorkItem { [weak self] in self?.request(before) }
            self.debounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }
    }

    /// Enough text to go on: not right after a line break, and not at the start of a new sentence (guesses there are
    /// mostly noise). The current sentence needs a couple of words, or the user is in the middle of a word.
    static func worthSuggesting(_ before: String) -> Bool {
        guard let last = before.last, last != "\n" else { return false }
        let trimmed = before.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 8, trimmed.contains(where: \.isLetter) else { return false }
        if let end = trimmed.last, ".!?".contains(end) { return false }
        if looksLikeList(trimmed) { return false }
        let sentence = trimmed.split(whereSeparator: { ".!?\n".contains($0) }).last.map(String.init) ?? trimmed
        let words = sentence.split(separator: " ")
        let midWord = last.isLetter && (words.last?.count ?? 0) >= 3
        return words.count >= 2 || midWord
    }

    func dismiss(reset: Bool = false) {
        debounce?.cancel()
        if suggestion != nil { suggestion = nil; overlay?.ghost = nil }
        correction = nil
        Self.ghostVisible = false
        if reset { lastBefore = ""; requested = nil; element = nil }
    }

    // MARK: Requesting

    private func request(_ before: String) {
        guard before == lastBefore, let client = try? AI.client(for: .complete), let el = element else { return }
        requested = before
        let after: String = {
            guard let v = AX.value(el) as NSString?, (before as NSString).length <= v.length else { return "" }
            return String(v.substring(from: (before as NSString).length).prefix(300))
        }()
        let app = Coordinator.shared.frontApp
        var ctx = Context(bundleID: app?.bundleIdentifier, app: app?.localizedName, window: AX.windowTitle(el), field: AX.fieldLabel(el), after: after)
        if settings.suggestionContext {
            // Walking the window is slow-ish: reuse it for a few seconds of typing.
            if Date().timeIntervalSince(screenCache.at) > 4 { screenCache = (Date(), AX.screenContext(around: el)) }
            ctx.screen = screenCache.text
        }
        ctx.instructions = settings.standingInstructions(bundleID: app?.bundleIdentifier, host: Coordinator.shared.host)
        ctx.memory = WritingMemory.shared.similar(to: before)
        if settings.clipboardContext, let clip = NSPasteboard.general.string(forType: .string) {
            ctx.clipboard = String(clip.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400))
        }
        let maxWords = settings.suggestionWords
        let user = Self.request(before: before, context: ctx, length: settings.completionLength,
                                tone: settings.tone(for: app?.bundleIdentifier), language: Coordinator.shared.checker.language.name,
                                wordHint: wordHint.before == before ? wordHint.words : [])
        let length = settings.completionLength
        Task { [weak self] in
            var s: String
            if let local = client as? LocalClient {
                s = await Self.localSuggestion(before: before, context: ctx, length: length, path: local.path(for: .complete))
            } else {
                guard let raw = try? await client.complete(system: Self.system, messages: [.init(role: .user, text: user)], jsonSchema: Self.schema, purpose: .complete)
                else { return }
                s = Self.pick(raw, after: before, length: length)
            }
            guard let self, self.requested == before, self.lastBefore == before else { return }
            s = Self.cap(s, words: maxWords)
            self.cache[before] = s
            if self.cache.count > 300 { self.cache.removeAll() }
            // They kept typing through a quick dictionary suggestion: leave it, this answer is for older text.
            if self.suggestion != nil, self.prefix != before { return }
            self.show(s, for: before)
        }
    }

    struct Context {
        /// Text on screen near the field (the conversation), when the user allows it.
        var screen = ""
        /// The user's own instructions for this app.
        var instructions = ""
        /// Past sentences of the user's that resemble this one (writing memory).
        var memory: [String] = []
        /// What's on the clipboard, when the user allows it.
        var clipboard = ""
        var bundleID: String?
        var app: String?
        var window: String?
        var field: String?
        var after: String = ""
    }

    static let schema: [String: Any] = [
        "type": "object",
        "properties": ["completion": ["type": "string"], "confidence": ["type": "integer"]],
        "required": ["completion", "confidence"],
        "additionalProperties": false,
    ]

    /// Only confident, clean, grounded suggestions survive.
    static func pick(_ raw: String, after before: String, length: CompletionLength) -> String {
        struct Reply: Decodable { var completion: String; var confidence: Int }
        guard let data = extractJSONObject(raw), let r = try? JSONDecoder().decode(Reply.self, from: data), r.confidence >= 4 else { return "" }
        let s = clean(r.completion, after: before, length: length)
        // Finishing a half-typed word must make a real word ("invo" + "ice"), not a new misspelling.
        let partial = partialWord(before)
        if partial.count >= 2, before.last?.isLetter == true, !isWord(partial) {
            guard let f = s.first, f.isLetter, isWord(partial + s.prefix(while: \.isLetter)) else { return "" }
        }
        // Longer guesses need to be near-certain; short ones can be "very likely".
        if r.confidence == 4, s.split(separator: " ").count > 3 { return "" }
        if isGrounded(s, in: before) { return s }
        return groundedPrefix(s, in: before)
    }

    /// The part of a suggestion before its first invented fact ("is scheduled for Tuesday." → "is scheduled"), without
    /// a dangling small word at the end. Empty when too little is left to be worth showing.
    static func groundedPrefix(_ s: String, in before: String) -> String {
        var words = s.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        while !words.isEmpty, !isGrounded(words.joined(separator: " "), in: before) { words.removeLast() }
        while let last = words.last, last.isEmpty || dangling.contains(last.lowercased()) { words.removeLast() }
        let out = words.joined(separator: " ")
        return out.split(separator: " ").count >= 2 ? out : ""
    }

    /// Rejects suggestions that bring in facts the user never wrote (numbers, names, links) or repeat what's there.
    static func isGrounded(_ s: String, in before: String) -> Bool {
        let lower = before.lowercased()
        let tokens = s.split(whereSeparator: { $0 == " " }).map(String.init)
        for (i, t) in tokens.enumerated() {
            let core = t.trimmingCharacters(in: .punctuationCharacters)
            if core.isEmpty { continue }
            if core.contains(where: \.isNumber), !before.contains(core) { return false }
            if t.contains("@") || t.contains("://") || t.hasPrefix("www.") { return false }
            // A capitalized word mid-sentence that isn't in the text is likely an invented name.
            let startsSentence = i == 0 ? (before.trimmingCharacters(in: .whitespaces).last.map { ".!?".contains($0) } ?? true)
                                        : tokens[i - 1].last.map { ".!?".contains($0) } ?? false
            if let f = core.first, f.isUppercase, core != "I", !startsSentence, !lower.contains(core.lowercased()) { return false }
        }
        let trimmed = s.trimmingCharacters(in: .whitespaces).lowercased()
        if tokens.count >= 3, lower.contains(trimmed) { return false }
        return true
    }

    private func show(_ s: String, for before: String) {
        guard !s.isEmpty, before == lastBefore else { return }
        suggestion = s
        prefix = before
        layout()
    }

    /// The fixed instructions. Everything that changes per request is in `request(...)`, so this part stays the same
    /// (and cacheable) across calls.
    static let system = """
    You are the inline autocomplete in a Mac writing app: the gray ghost text after the cursor that the user accepts \
    with Tab, like Smart Compose in Gmail. Predict, word for word, what this person is about to type next.

    A good suggestion is exactly what they were going to type, so accepting it feels like the app read their mind. \
    A wrong or odd suggestion is a distraction and costs trust. When you aren't sure, suggest nothing.

    You get a note on where they're writing and their text, with ⟦CURSOR⟧ marking the cursor.

    How to predict
    - Read all of the text first: who it's for, what it's about, the names and facts already given, and how they \
    write. The sentence the cursor is in matters most.
    - Finish their sentence the way they would: same person and tense, same spelling (US or UK), casing, punctuation \
    habits and formality. If they write casually in lowercase without full stops, so do you.
    - Choose the most common, expected words for this exact spot: set phrases ("as soon as possible", "let me know \
    if you have any questions") and the obvious next word. Never be creative, add a new idea or change direction.
    - Joined to their text, your words must be grammatical and make sense. Read their sentence with your words added \
    before you answer: "were taking too" → " long", never " slow".
    - Use only facts already in the text. Never invent names, numbers, dates, times, places, prices, topics or \
    details. If the next word would need a new fact ("due on" → a date, "a new approach to" → a topic), suggest nothing.
    - Lists and open-ended content ("Groceries: eggs, milk,") can't be predicted: suggest nothing.
    - If there is text after the cursor, your words go between the two and must flow into it. Don't repeat any of it.
    - Stop at a natural break: the end of the phrase or of the sentence. Never start a second sentence.

    The completion text
    - It's inserted exactly as written, at the cursor. Start exactly where their text stops and never repeat words \
    already written: "Let's ask" → " them", never "ask them".
    - Right after a space, don't start with a space. Right after a finished word or punctuation, start with a space.
    - Inside an unfinished word, start with the rest of that word and no space: "the late rep" → "ly". \
    Keep their spelling: after "colour", "prioriti" → "se".
    - Follow the length given with the text.

    Confidence
    - 5: nearly anyone would type exactly this here.
    - 4: the clear favourite; most people would.
    - 3 or less: plausible, but other words are about as likely. Then reply with confidence 1 and an empty completion.

    Reply with only JSON: {"completion": "...", "confidence": 1-5}

    Examples
    [email] I hope this email finds you⟦CURSOR⟧ → {"completion": " well.", "confidence": 5}
    [email] Let me know if you have any⟦CURSOR⟧ → {"completion": " questions.", "confidence": 5}
    [email] Sorry for the late rep⟦CURSOR⟧ → {"completion": "ly.", "confidence": 5}
    [email] Looking forward to ⟦CURSOR⟧ → {"completion": "hearing from you.", "confidence": 4}
    [email] I couldn't open the file you shared. Could you send me the⟦CURSOR⟧ → {"completion": " file again?", "confidence": 4}
    [email] The renewal is due on⟦CURSOR⟧ → {"completion": "", "confidence": 1}
    [chat] thanks so much!! you're the⟦CURSOR⟧ → {"completion": " best", "confidence": 5}
    [chat] running late, be there in⟦CURSOR⟧ → {"completion": "", "confidence": 1}
    [chat] We still don't know how they did it. Let's ask⟦CURSOR⟧ → {"completion": " them.", "confidence": 4}
    [chat] Could we ⟦CURSOR⟧ this to next week? → {"completion": "move", "confidence": 5}
    [document] We'll finalise the colour palette first, then prioriti⟦CURSOR⟧ → {"completion": "se", "confidence": 5}
    [document] The fix was simple, but it took us a long time to⟦CURSOR⟧ → {"completion": " find.", "confidence": 4}
    [document] There are three reasons this failed. The first is⟦CURSOR⟧ → {"completion": "", "confidence": 1}
    """

    /// The per-request message: where they're writing, the settings, and the text with the cursor marked.
    static func request(before: String, context: Context, length: CompletionLength, tone: Tone, language: String,
                        wordHint: [String] = []) -> String {
        let kind = WritingKind.detect(bundleID: context.bundleID, app: context.app, window: context.window)
        var whereLine = "Where: \(kind.label)"
        if let a = context.app { whereLine += " in \(a)" }
        var details: [String] = []
        if let w = context.window, !w.isEmpty { details.append("window “\(w.prefix(80))”") }
        if let f = context.field, !f.isEmpty { details.append("field “\(f.prefix(60))”") }
        if !details.isEmpty { whereLine += " (" + details.joined(separator: ", ") + ")" }

        var lines = [whereLine, "Style: \(kind.style)", "Language: \(language) · Tone: \(tone.label) (\(tone.guidance))",
                     "Length: \(length.rule)"]
        let partial = Self.partialWord(before)
        if !partial.isEmpty {
            let hint = wordHint.isEmpty ? "" : " Dictionary words that start this way: \(wordHint.prefix(4).joined(separator: ", "))."
            if partial.count > 1, isWord(partial) {
                lines.append("The cursor is right after “\(partial)”, which may be a finished word or the start of a longer one.\(hint)")
            } else {
                lines.append("The cursor is inside the unfinished word “\(partial)”.\(hint)")
            }
        }
        if !context.instructions.isEmpty { lines.append("The user's instructions for this app (follow them): \(context.instructions.prefix(300))") }
        if !context.memory.isEmpty { lines.append("How this user writes (their own earlier sentences; match the style, don't copy facts): " + context.memory.joined(separator: " | ")) }
        if !context.clipboard.isEmpty { lines.append("On their clipboard (they may be about to refer to it): \(context.clipboard)") }
        let text = String(before.suffix(1500)) + "⟦CURSOR⟧" + String(context.after.prefix(300))
        let screen = context.screen.isEmpty ? "" : "\n\nOn screen above the field (what they are replying to; use it for context, never copy from it):\n<<<\n\(context.screen.suffix(1200))\n>>>"
        return lines.joined(separator: "\n") + screen + "\n\nText:\n<<<\n" + text + "\n>>>"
    }

    // MARK: Local models: plain continuation

    /// Small local models can't follow an instruction prompt well, but they're very good at what they were trained on:
    /// continuing text. So the text is continued as is, and each word is kept only while the model is sure of it.
    static func localSuggestion(before: String, context: Context, length: CompletionLength, path: String) async -> String {
        // Plain continuation can't see text after the cursor: only suggest at the end of a line.
        let restOfLine = context.after.prefix(while: { $0 != "\n" })
        guard restOfLine.trimmingCharacters(in: .whitespaces).isEmpty else { return "" }
        let body = String(before.suffix(1500))
        let heal = Self.healPart(body)
        let lead = String(body.dropLast(heal.count))
        guard lead.contains(where: \.isLetter) else { return "" }
        var header = ""
        let kind = WritingKind.detect(bundleID: context.bundleID, app: context.app, window: context.window)
        if kind == .email, let w = context.window, !w.isEmpty, !["inbox", "gmail", "mail", "outlook"].contains(where: w.lowercased().contains) {
            header = "Subject: \(w.prefix(100))\n\n"
        }
        // The conversation comes first, as plain text, so the continuation answers it.
        if !context.screen.isEmpty { header = String(context.screen.suffix(700)) + "\n\n" + header }
        // The user's own earlier sentences first: plain text the model picks its style from.
        if !context.memory.isEmpty { header = context.memory.joined(separator: "\n") + "\n\n" + header }
        let maxTokens = length == .word ? 6 : length == .phrase ? 14 : 36
        let healCount = heal.count
        let steps = (try? await LlamaEngine.engine(for: path).continueText(path: path, prompt: header + lead, heal: heal, maxTokens: maxTokens) { text in
            Self.shouldStop(String(text.dropFirst(healCount)), length: length)
        }) ?? []
        return pickLocal(steps, heal: heal, before: before, length: length)
    }

    /// "Groceries: eggs, milk, bread," — the next item can't be predicted.
    static func looksLikeList(_ text: String) -> Bool {
        let line = text.split(separator: "\n").last.map(String.init) ?? text
        let tail = line.split(whereSeparator: { ".!?".contains($0) }).last.map(String.init) ?? line
        let items = tail.components(separatedBy: ",").dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }
        guard items.count >= 2 else { return false }
        return items.dropLast().allSatisfy { $0.split(separator: " ").count <= 2 }
    }

    /// Words a suggestion shouldn't end on: something has to follow them.
    static let dangling: Set<String> = ["for", "to", "the", "a", "an", "of", "and", "or", "but", "with", "on", "in", "at", "by", "from",
                                        "about", "as", "that", "your", "my", "our", "their", "his", "her", "its", "this", "these", "if", "so"]

    /// The trailing spaces and half-typed word, cut from the prompt so the model can choose a whole-word token.
    static func healPart(_ text: String) -> String {
        let word = text.reversed().prefix(while: { $0.isLetter || $0 == "'" || $0 == "’" })
        let spaces = text.dropLast(word.count).reversed().prefix(while: { $0 == " " || $0 == "\t" })
        return String(text.suffix(word.count + spaces.count))
    }

    nonisolated static func shouldStop(_ new: String, length: CompletionLength) -> Bool {
        if new.contains("\n") { return true }
        let words = new.split(whereSeparator: { $0 == " " }).count
        switch length {
        case .word:
            // A word is done once something other than a letter follows it.
            guard let i = new.firstIndex(where: \.isLetter) else { return false }
            return new[i...].contains { !$0.isLetter && $0 != "'" && $0 != "’" }
        case .phrase: return words > 6 || new.contains(where: { ".!?".contains($0) })
        case .sentence: return words > 20 || new.contains(where: { ".!?".contains($0) })
        }
    }

    /// Keeps the longest run of whole words whose combined likelihood stays above the bar.
    static func pickLocal(_ steps: [LlamaEngine.Step], heal: String, before: String, length: CompletionLength, bar: Double = 0.3) -> String {
        var full = ""
        var p = 1.0
        var best = ""
        for (i, step) in steps.enumerated() {
            full += step.text
            p *= step.p
            guard p >= bar else { break }
            guard full.count > heal.count else { continue }
            var new = String(full.dropFirst(heal.count))
            if let nl = new.firstIndex(of: "\n") { new = String(new[..<nl]); if !new.isEmpty { best = new }; break }
            // A cut is only good at the end of a word.
            let next = i + 1 < steps.count ? steps[i + 1].text.first : nil
            let atWordEnd = next == nil || !(next!.isLetter || next!.isNumber || next == "'" || next == "’")
            // …and not on a word that needs more after it ("questions or", "invoice for the").
            let last = new.split(separator: " ").last.map { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) } ?? ""
            let firstWordOnly = !new.dropFirst().contains(" ")
            if atWordEnd, new.contains(where: \.isLetter), firstWordOnly || !Self.dangling.contains(last) { best = new }
        }
        // `.word` keeps just the first word (plus punctuation stuck to it).
        if length == .word { best = firstWord(of: best) }
        while let l = best.last, l.isWhitespace || ",;:".contains(l) { best.removeLast() }
        guard !best.trimmingCharacters(in: .whitespaces).isEmpty else { return "" }
        let partial = partialWord(before)
        if partial.count >= 2, before.last?.isLetter == true, !isWord(partial) {
            guard best.first?.isLetter == true, isWord(partial + best.prefix(while: \.isLetter)) else { return "" }
        }
        if isGrounded(best, in: before) { return best }
        return groundedPrefix(best, in: before)
    }

    /// Feeds one modifier-key change to the "tapped on its own" check. True when the accept key was just released
    /// with nothing pressed since it went down, while a suggestion is showing. Any other key in between (a capital
    /// letter, a shortcut) cancels it: the tap clears `modifierArmed` on every key press.
    nonisolated static func modifierTapped(code: Int64, down: Bool) -> Bool {
        guard extraIsModifier, code == extraKey, ghostVisible else { modifierArmed = false; return false }
        if down { modifierArmed = true; return false }
        let fire = modifierArmed
        modifierArmed = false
        return fire
    }

    /// The word right before the cursor (followed by one space) when it is not a word in the language being written
    /// but is one in the user's other language: "I need a cuchara " with Spanish as the other language.
    static func foreignWord(_ before: String, main: WritingLanguage, other: WritingLanguage) -> (range: NSRange, word: String)? {
        guard main.spellCode.prefix(2) != other.spellCode.prefix(2), before.hasSuffix(" "), !before.hasSuffix("  ") else { return nil }
        let body = before.dropLast()
        let word = String(body.reversed().prefix(while: { $0.isLetter }).reversed())
        // A capital usually means a name; German nouns are the exception.
        guard word.count >= 3, body.count > word.count, word.first?.isLowercase == true || other.spellCode.hasPrefix("de") else { return nil }
        let checker = NSSpellChecker.shared
        func known(_ code: String) -> Bool {
            checker.checkSpelling(of: word, startingAt: 0, language: code, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        }
        guard !known(main.spellCode), known(other.spellCode) else { return nil }
        let len = (word as NSString).length
        return (NSRange(location: (String(body) as NSString).length - len, length: len), word)
    }

    /// Asks the model for the word that belongs in the sentence in place of the foreign one.
    static func translateWord(_ word: String, sentence: String, from: String, to: String, client: LLMClient) async -> String? {
        let system = """
        One word in the user's sentence is in \(from); the rest is \(to). Reply with the \(to) word or short phrase that \
        belongs in its place, in the right form for the sentence. Reply with only that, in lowercase unless it is a name: \
        no quotes, no full stop, no explanation.
        """
        let user = "Sentence: \(sentence.suffix(300).trimmingCharacters(in: .whitespaces))\nWord to translate: \(word)"
        guard let raw = try? await client.complete(system: system, messages: [.init(role: .user, text: user)], jsonSchema: nil, purpose: .explain) else { return nil }
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let nl = t.firstIndex(of: "\n") { t = String(t[..<nl]) }
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'. "))
        return t.isEmpty || t.count > 40 || t.lowercased() == word.lowercased() || t.split(separator: " ").count > 3 ? nil : t
    }

    /// Copies the extra accept key into the values the keyboard tap reads.
    static func configureExtraKey(_ key: ExtraAcceptKey, custom: Shortcut) {
        switch key {
        case .none: extraKey = -1; extraIsModifier = false; extraMods = 0
        case .leftShift: extraKey = 56; extraIsModifier = true; extraMods = 0
        case .option: extraKey = 58; extraIsModifier = true; extraMods = 0
        case .control: extraKey = 59; extraIsModifier = true; extraMods = 0
        case .returnKey: extraKey = 36; extraIsModifier = false; extraMods = 0
        case .space: extraKey = 49; extraIsModifier = false; extraMods = 0
        case .custom:
            extraKey = Int64(custom.keyCode); extraIsModifier = false
            var f: CGEventFlags = []
            if custom.modifiers & 256 != 0 { f.insert(.maskCommand) }
            if custom.modifiers & 512 != 0 { f.insert(.maskShift) }
            if custom.modifiers & 2048 != 0 { f.insert(.maskAlternate) }
            if custom.modifiers & 4096 != 0 { f.insert(.maskControl) }
            extraMods = f.rawValue
        }
    }

    /// The snippet whose code the text ends with (at the start or after a space), and where the code is.
    static func snippetMatch(_ before: String, _ snippets: [Snippet]) -> (range: NSRange, code: String, text: String)? {
        for sn in snippets where sn.code.count >= 2 && !sn.text.isEmpty && before.hasSuffix(sn.code) {
            let lead = before.dropLast(sn.code.count)
            guard lead.isEmpty || lead.last!.isWhitespace else { continue }
            let len = (sn.code as NSString).length
            return (NSRange(location: (before as NSString).length - len, length: len), sn.code, sn.text)
        }
        return nil
    }

    /// The rest of a file or folder name for a path being typed after "~/" or "/": "~/Docu" → "ments/". Uses the
    /// longest unambiguous part when several names fit. Paths with spaces aren't followed.
    static func pathCompletion(_ before: String, fileManager: FileManager = .default) -> String? {
        guard let token = before.split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace).last.map(String.init),
              token.hasPrefix("~/") || token.hasPrefix("/"), token.count >= 2, let slash = token.lastIndex(of: "/") else { return nil }
        let dirPart = String(token[...slash]), partial = String(token[token.index(after: slash)...])
        let dir = (dirPart as NSString).expandingTildeInPath
        guard let names = try? fileManager.contentsOfDirectory(atPath: dir) else { return nil }
        let fits = names.filter { ($0.hasPrefix(".") == partial.hasPrefix(".")) && $0.lowercased().hasPrefix(partial.lowercased()) && !$0.contains(" ") }.sorted()
        guard let first = fits.first, !(partial.isEmpty && fits.count > 12) else { return nil }
        var name = first
        if fits.count > 1 {
            // Several fit: only as far as they agree.
            name = fits.dropFirst().reduce(first) { String($0.commonPrefix(with: $1, options: .caseInsensitive)) }
        }
        guard name.count > partial.count else { return nil }
        var rest = String(name.dropFirst(partial.count))
        var isDir: ObjCBool = false
        if fits.count == 1, fileManager.fileExists(atPath: (dir as NSString).appendingPathComponent(name), isDirectory: &isDir), isDir.boolValue { rest += "/" }
        return rest
    }

    /// At most `n` words of a suggestion (a leading space and the rest of a half-typed word don't use one up).
    static func cap(_ s: String, words n: Int) -> String {
        guard n > 0, !s.isEmpty else { return s }
        let lead = s.prefix(while: { $0 == " " })
        let parts = s.dropFirst(lead.count).split(separator: " ", omittingEmptySubsequences: false)
        return parts.count <= n ? s : lead + parts.prefix(n).joined(separator: " ")
    }

    /// The word right before the cursor (followed by one space) when it's misspelled and the dictionary has one clear,
    /// close answer: "I will recieve " → receive. Not while the word is still being typed.
    static func spellingFix(_ before: String) -> (range: NSRange, wrong: String, fix: String)? {
        guard before.hasSuffix(" "), !before.hasSuffix("  ") else { return nil }
        let body = before.dropLast()
        let word = String(body.reversed().prefix(while: \.isLetter).reversed())
        guard word.count >= 4, body.count > word.count, word.first?.isLowercase == true || body.dropLast(word.count).last == " " else { return nil }
        let checker = NSSpellChecker.shared
        guard checker.checkSpelling(of: word, startingAt: 0).location != NSNotFound,
              let guess = checker.correction(forWordRange: NSRange(location: 0, length: (word as NSString).length), in: word, language: checker.language(), inSpellDocumentWithTag: 0)
                ?? checker.guesses(forWordRange: NSRange(location: 0, length: (word as NSString).length), in: word, language: nil, inSpellDocumentWithTag: 0)?.first,
              guess != word, !guess.contains(" "), CheckPrompt.editDistance(guess.lowercased(), word.lowercased()) <= 2 else { return nil }
        let start = (String(body) as NSString).length - (word as NSString).length
        return (NSRange(location: start, length: (word as NSString).length), word, guess)
    }

    /// The letters typed so far of the word at the end of `before` ("" after a space or punctuation).
    static func partialWord(_ before: String) -> String {
        String(before.reversed().prefix(while: { $0.isLetter || $0 == "'" || $0 == "’" }).reversed())
            .trimmingCharacters(in: CharacterSet(charactersIn: "'’"))
    }

    /// Dictionary completions of the word being typed, most common first, from macOS's own predictive text.
    static func wordCompletions(_ before: String) async -> [String] {
        let partial = partialWord(before)
        guard partial.count >= 2 else { return [] }
        let ns = before as NSString
        return await withCheckedContinuation { cont in
            let sc = NSSpellChecker.shared
            sc.requestCandidates(forSelectedRange: NSRange(location: ns.length, length: 0), in: before,
                                 types: NSTextCheckingResult.CheckingType.correction.rawValue | NSTextCheckingAllSystemTypes,
                                 options: nil, inSpellDocumentWithTag: 0) { _, results in
                let lower = partial.lowercased()
                var seen = Set<String>()
                let words = results.compactMap { r -> String? in
                    guard let w = r.replacementString?.trimmingCharacters(in: .whitespaces), w.count > partial.count,
                          w.lowercased().hasPrefix(lower), !w.contains(" "), seen.insert(w.lowercased()).inserted else { return nil }
                    return partial + w.dropFirst(partial.count)   // keep the case they typed
                }
                cont.resume(returning: words)
            }
        }
    }

    /// The rest of the current word to show at once, without waiting for the AI: only when what's typed isn't a word
    /// yet, so "ask" doesn't become "asking", but "invo" becomes "invoice".
    static func localWordSuggestion(before: String, completions: [String]) -> String? {
        let partial = partialWord(before)
        guard partial.count >= 3, before.last?.isLetter == true, !isWord(partial), let top = completions.first else { return nil }
        return String(top.dropFirst(partial.count))
    }

    /// Models often restart from the last whole word(s) ("Let's ask" → "ask them"). Drops the longest run of the text's
    /// final words that the reply opens with, so only the new part ("them") is left.
    static func stripEcho(_ s: String, after before: String) -> String {
        let body = s.drop(while: { $0 == " " })
        let tailWords = before.split(whereSeparator: { $0 == " " || $0 == "\n" }).suffix(6).map(String.init)
        guard !tailWords.isEmpty, !body.isEmpty else { return s }
        func norm(_ w: Substring) -> String { w.trimmingCharacters(in: .punctuationCharacters).lowercased() }
        let replyWords = body.split(separator: " ", omittingEmptySubsequences: false)
        // Words that really do repeat in normal writing ("had had", "that that") only count as an echo with company.
        let doubles: Set<String> = ["had", "that", "is", "very", "so", "really", "no", "bye", "ha"]
        for n in stride(from: min(tailWords.count, replyWords.count), through: 1, by: -1) {
            let tail = tailWords.suffix(n).map { norm(Substring($0)) }
            let head = replyWords.prefix(n).map(norm)
            guard tail == head, !tail.contains("") else { continue }
            if n == 1, doubles.contains(tail[0]) { continue }
            // Ends exactly at a word boundary: drop those words (and the space after them).
            let dropped = replyWords.prefix(n).map(\.count).reduce(0, +) + (n - 1)
            var rest = String(body.dropFirst(dropped))
            if rest.isEmpty { return "" }
            // The cursor sits right after a letter: the next word needs its space back.
            if before.last?.isLetter == true, rest.first?.isLetter == true { rest = " " + rest }
            return rest
        }
        return s
    }

    /// Tidies a reply into text that can be inserted after `before`.
    static func clean(_ raw: String, after before: String, length: CompletionLength) -> String {
        var s = raw.replacingOccurrences(of: "\r", with: "")
        if let nl = s.firstIndex(of: "\n") { s = String(s[..<nl]) }              // one line only
        for wrap in ["\"", "“", "”", "<<<", ">>>", "`"] where s.trimmingCharacters(in: .whitespaces).hasPrefix(wrap) {
            s = s.replacingOccurrences(of: wrap, with: "")
        }
        // The model sometimes repeats the end of the text before continuing.
        let tail = String(before.suffix(40))
        if let r = s.range(of: tail), r.lowerBound == s.startIndex { s = String(s[r.upperBound...]) }
        s = stripEcho(s, after: before)
        if before.last?.isWhitespace == true { s = String(s.drop(while: { $0 == " " })) }
        // Half-typed word: models often send the whole word ("m" → "model") instead of the rest ("odel").
        if let last = before.last, last.isLetter {
            let partial = String(before.reversed().prefix(while: \.isLetter).reversed())
            let body = s.drop(while: { $0 == " " })
            let hadSpace = body.count != s.count
            let partialIsWord = partial.count == 1 ? ["a", "i"].contains(partial.lowercased()) : isWord(partial)
            if body.lowercased().hasPrefix(partial.lowercased()), body.count > partial.count, !hadSpace || !partialIsWord {
                s = String(body.dropFirst(partial.count))
            }
        }
        if let last = before.last, ".,!?;:".contains(last), let first = s.first, first.isLetter { s = " " + s }
        // Models often forget the space before a new word. Joining is right only when it finishes a real word
        // ("Thank" + "s"); otherwise ("the" + "file") a space is missing.
        if let last = before.last, last.isLetter, let first = s.first, first.isLetter {
            let word = String(before.reversed().prefix(while: \.isLetter).reversed())
            let start = String(s.prefix(while: \.isLetter))
            // Two whole words ("to" + "email") are a new word even when the spell checker accepts the join.
            let twoWords = word.count >= 2 && start.count >= 3 && isWord(word) && isWord(start) && !dictionaryFinishes(word, with: start)
            if !isWord(word + start) || twoWords { s = " " + s }
        }
        s = String(s.prefix(length == .sentence ? 160 : 80))
        while s.last?.isWhitespace == true { s.removeLast() }
        return s.trimmingCharacters(in: .whitespaces).isEmpty ? "" : s
    }

    // MARK: Showing

    private func layout() {
        guard let el = element, let s = suggestion, !prefix.isEmpty else { return dismiss() }
        let idx = (prefix as NSString).length
        guard let caret = AX.bounds(el, NSRange(location: idx - 1, length: 1)), caret.height > 2 else { return dismiss() }
        let field = AX.frame(el)
        let width = max(0, (field?.maxX ?? caret.maxX + 400) - caret.maxX - 6)
        guard width > 20 else { return dismiss() }
        let size = AX.fontSize(el, at: idx - 1) ?? max(11, caret.height * 0.78)
        let rect = CGRect(x: caret.maxX, y: caret.minY, width: width, height: caret.height).flippedToCocoa
        let extra = settings.extraAcceptKey == .custom ? settings.customAcceptShortcut.label : settings.extraAcceptKey.hint
        let hint = correction != nil || Self.tabMode != 0 ? "tab" : !extra.isEmpty ? extra : Self.arrowMode != 0 ? "→" : ""
        overlay?.ghost = Ghost(text: s, rect: rect, fontSize: size, hint: hint)
        Self.ghostVisible = true
    }

    // MARK: Accepting

    func accept(all: Bool) {
        guard let el = element, let s = suggestion else { return }
        if let fix = correction {
            // Swap the misspelled word together with what was typed after it (the space), so the cursor ends up
            // where it was without being moved afterwards: a letter typed meanwhile would land before the space.
            let typed = prefix as NSString
            let tail = NSMaxRange(fix.range) <= typed.length ? typed.substring(from: NSMaxRange(fix.range)) : ""
            let range = NSRange(location: fix.range.location, length: fix.range.length + (tail as NSString).length)
            dismiss()
            Task { _ = await Replacer.replace(in: el, range: range, expected: fix.wrong + tail, with: fix.fix + tail) }
            return
        }
        let text = all ? s : Self.firstWord(of: s)
        let before = AX.value(el)
        let ok = AX.setSelectedText(el, text)
        let remainder = all ? "" : String(s.dropFirst(text.count))
        prefix += text
        lastBefore = prefix
        suggestion = remainder.isEmpty ? nil : remainder
        if suggestion == nil { overlay?.ghost = nil; Self.ghostVisible = false }
        acceptedWords += Stats.wordCount(text)
        Task {
            try? await Task.sleep(nanoseconds: 60_000_000)
            // Some apps ignore setting the text through Accessibility: type it with a paste instead.
            if !ok || AX.value(el) == before { await Replacer.paste(text) }
            self.layout()
        }
    }

    /// True when the dictionary lists `word + rest` as a completion of `word` ("upd" → "update", but not "to" → "toemail").
    static func dictionaryFinishes(_ word: String, with rest: String) -> Bool {
        let joined = (word + rest).lowercased()
        let list = NSSpellChecker.shared.completions(forPartialWordRange: NSRange(location: 0, length: (word as NSString).length),
                                                     in: word, language: nil, inSpellDocumentWithTag: 0) ?? []
        return list.contains { $0.lowercased() == joined }
    }

    static func isWord(_ w: String) -> Bool {
        NSSpellChecker.shared.checkSpelling(of: w, startingAt: 0).location == NSNotFound
    }

    /// Leading spaces plus the first word (and punctuation stuck to it).
    static func firstWord(of s: String) -> String {
        let lead = s.prefix(while: { $0 == " " })
        let rest = s.dropFirst(lead.count)
        return String(lead) + String(rest.prefix(while: { $0 != " " }))
    }
}

/// Gray suggested text drawn after the cursor.
struct Ghost: Equatable {
    var text: String
    var rect: CGRect      // Cocoa screen coordinates: from the cursor to the field's right edge, one line tall
    var fontSize: CGFloat
    /// The key that accepts it ("tab", "→"), shown as a small label after the text.
    var hint = "tab"
}

/// What kind of writing the field holds, from the app and window title. Steers style: a chat reply is short and
/// casual, an email complete and polite.
enum WritingKind {
    case email, chat, document, social, code, other

    var label: String {
        switch self {
        case .email: "an email"
        case .chat: "a chat message"
        case .document: "a document or notes"
        case .social: "a social media post"
        case .code: "a code editor (comments, commit messages, docs)"
        case .other: "a text field"
        }
    }

    var style: String {
        switch self {
        case .email: "complete, polite sentences; common email phrases are very predictable."
        case .chat: "short and casual; copy their own style (lowercase, emoji, no full stop) exactly."
        case .document: "clear, complete sentences; don't add new ideas or content."
        case .social: "short and natural; don't add hashtags or new claims."
        case .code: "plain technical English; reuse the identifiers already in the text."
        case .other: "match their text."
        }
    }

    static func detect(bundleID: String?, app: String?, window: String?) -> WritingKind {
        let id = (bundleID ?? "").lowercased()
        let byApp: [(WritingKind, [String])] = [
            (.email, ["com.apple.mail", "com.microsoft.outlook", "com.readdle.smartemail", "com.superhuman", "com.mimestream", "it.bloop.airmail", "com.freron.mailmate", "com.hey"]),
            (.chat, ["com.tinyspeck.slackmacgap", "com.apple.mobilesms", "com.hnc.discord", "net.whatsapp", "ru.keepcoder.telegram", "org.telegram",
                     "com.microsoft.teams", "com.facebook.archon", "org.whispersystems.signal", "com.apple.facetime", "us.zoom.xos", "com.linear"]),
            (.code, ["com.microsoft.vscode", "com.apple.dt.xcode", "dev.zed", "com.todesktop.230313mzl4w4u92", "com.jetbrains", "com.sublimetext", "com.panic.nova", "com.github.githubclient", "com.git-tower"]),
            (.document, ["com.apple.notes", "com.apple.iwork.pages", "com.microsoft.word", "md.obsidian", "notion.id", "com.apple.textedit", "net.shinyfrog.bear",
                         "com.ulyssesapp", "pro.writer", "com.craft", "com.apple.freeform", "com.microsoft.powerpoint", "com.apple.iwork.keynote"]),
        ]
        for (kind, ids) in byApp where ids.contains(where: { id.hasPrefix($0) }) { return kind }
        // Browsers and other apps: the window title usually names the site.
        let t = (window ?? "").lowercased() + " " + (app ?? "").lowercased()
        let byTitle: [(WritingKind, [String])] = [
            (.email, ["gmail", "outlook", "inbox", "mail", "proton", "fastmail", "superhuman", "compose"]),
            (.chat, ["slack", "discord", "whatsapp", "messenger", "telegram", "teams", "messages", "chat", "intercom"]),
            (.social, ["twitter", " x ", "/ x", "linkedin", "reddit", "facebook", "threads", "bluesky", "mastodon", "instagram"]),
            (.code, ["github", "gitlab", "pull request", "stack overflow", "jira", "bitbucket"]),
            (.document, ["docs", "notion", "confluence", "document", "word", "medium", "substack", "wordpress", "dropbox paper", "quip", "coda"]),
        ]
        for (kind, words) in byTitle where words.contains(where: { t.contains($0) }) { return kind }
        return .other
    }
}
