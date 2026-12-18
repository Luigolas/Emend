import AppKit
import Carbon.HIToolbox
import ServiceManagement

enum EngineKind: String, CaseIterable, Codable, Identifiable {
    case cloud, local, onDevice
    var id: String { rawValue }
    var label: String {
        switch self {
        case .cloud: "Cloud AI"
        case .local: "Local model"
        case .onDevice: "Apple on-device"
        }
    }
}

enum Provider: String, CaseIterable, Codable, Identifiable {
    case anthropic, openai, gemini, openrouter, ollama, chatgpt
    var id: String { rawValue }

    var label: String {
        switch self {
        case .anthropic: "Anthropic (Claude)"
        case .openai: "OpenAI"
        case .gemini: "Google Gemini"
        case .openrouter: "OpenRouter"
        case .ollama: "Ollama"
        case .chatgpt: "ChatGPT plan"
        }
    }

    /// One line under the picker.
    var blurb: String {
        switch self {
        case .anthropic: "Claude models. Get a key at console.anthropic.com."
        case .openai: "GPT models. Get a key at platform.openai.com."
        case .gemini: "Gemini models. Get a key at aistudio.google.com."
        case .openrouter: "One key for hundreds of models from many companies. Get a key at openrouter.ai."
        case .ollama: "Models running on this Mac in the Ollama app. No key needed; nothing leaves your Mac."
        case .chatgpt: "Uses your ChatGPT plan's allowance instead of a pay-per-token key. You sign in with ChatGPT in Settings → AI Engine."
        }
    }

    var needsKey: Bool { self != .ollama && self != .chatgpt }
    /// Signed in to in the browser, where the others take a key.
    var usesSignIn: Bool { self == .chatgpt }
    var isLocal: Bool { self == .ollama }

    var defaultCheckModel: String {
        switch self {
        case .anthropic: "claude-haiku-5-5"
        case .openai: "gpt-5-mini"
        case .gemini: "gemini-flash-latest"
        case .openrouter: "openrouter/auto"
        case .ollama, .chatgpt: ""
        }
    }

    var defaultChatModel: String {
        switch self {
        case .anthropic: "claude-opus-5-5"
        case .openai: "gpt-5"
        case .gemini: "gemini-pro-latest"
        case .openrouter: "openrouter/auto"
        case .ollama, .chatgpt: ""
        }
    }

    var keyPrefixHint: String {
        switch self {
        case .anthropic: "sk-ant-…"
        case .openai: "sk-…"
        case .gemini: "AIza…"
        case .openrouter: "sk-or-…"
        case .ollama, .chatgpt: ""
        }
    }
}

/// Which models to use with a provider: a fast one for live checks, a stronger one for chat.
struct ModelChoice: Codable, Equatable {
    var check: String
    var chat: String
}

/// The "improve selected text" shortcut: a key plus Carbon modifier flags (cmdKey, optionKey, controlKey, shiftKey).
struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    /// What the key shows as, e.g. "Space" or "I".
    var key: String

    static let `default` = Shortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey), key: "Space")

    var label: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return key.count > 1 ? s + " " + key : s + key
    }

    init(keyCode: UInt32, modifiers: UInt32, key: String) {
        self.keyCode = keyCode; self.modifiers = modifiers; self.key = key
    }

    private enum CodingKeys: String, CodingKey { case keyCode, modifiers, key }

    /// Also reads the fixed choices older versions saved ("optionSpace", …).
    init(from decoder: Decoder) throws {
        if let old = try? decoder.singleValueContainer().decode(String.self) {
            switch old {
            case "ctrlOptionSpace": self.init(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey), key: "Space")
            case "cmdShiftSpace": self.init(keyCode: UInt32(kVK_Space), modifiers: UInt32(cmdKey | shiftKey), key: "Space")
            case "ctrlOptionI": self.init(keyCode: UInt32(kVK_ANSI_I), modifiers: UInt32(controlKey | optionKey), key: "I")
            default: self = .default
            }
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(keyCode: try c.decode(UInt32.self, forKey: .keyCode), modifiers: try c.decode(UInt32.self, forKey: .modifiers),
                  key: try c.decode(String.self, forKey: .key))
    }

    /// Builds a shortcut from a key press. Needs ⌘, ⌥ or ⌃ (⇧ alone would block typing), except for F-keys.
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let code = Int(event.keyCode)
        let fKey = Self.fKeys[code]
        guard fKey != nil || !flags.intersection([.command, .option, .control]).isEmpty else { return nil }
        var mods = 0
        if flags.contains(.command) { mods |= cmdKey }
        if flags.contains(.option) { mods |= optionKey }
        if flags.contains(.control) { mods |= controlKey }
        if flags.contains(.shift) { mods |= shiftKey }
        let name = fKey ?? Self.named[code] ?? Self.character(for: event)
        guard let name, !name.isEmpty else { return nil }
        self.init(keyCode: UInt32(code), modifiers: UInt32(mods), key: name)
    }

    private static func character(for event: NSEvent) -> String? {
        // ⌥ changes the character ("π" for P), so read the key without modifiers.
        guard let c = event.charactersIgnoringModifiers?.uppercased(), let first = c.unicodeScalars.first,
              !CharacterSet.controlCharacters.contains(first) else { return nil }
        return c
    }

    private static let named: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "Return", kVK_Tab: "Tab", kVK_Delete: "Delete", kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "Page Up", kVK_PageDown: "Page Down",
    ]
    private static let fKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
    ]
}

/// An extra key for accepting suggestions. Modifier keys count when tapped on their own.
enum ExtraAcceptKey: String, CaseIterable, Codable, Identifiable {
    case none, leftShift, option, control, returnKey, space, custom
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: "None"
        case .leftShift: "Left Shift ⇧"
        case .option: "Option ⌥"
        case .control: "Control ⌃"
        case .returnKey: "Return ↩"
        case .space: "Space"
        case .custom: "Custom shortcut"
        }
    }
    /// What the ghost text shows as the key.
    var hint: String {
        switch self {
        case .none, .custom: ""
        case .leftShift: "shift"
        case .option: "option"
        case .control: "control"
        case .returnKey: "return"
        case .space: "space"
        }
    }
}

/// A short code and the text it stands for.
struct Snippet: Codable, Identifiable, Equatable {
    var id = UUID()
    var code: String
    var text: String
}

/// What one key press takes from a next-word suggestion.
enum AcceptAmount: String, CaseIterable, Codable, Identifiable {
    case all, word, nothing
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: "Everything"
        case .word: "One word"
        case .nothing: "Nothing"
        }
    }
}

/// All user settings, saved in UserDefaults as they change.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let d = UserDefaults.standard

    // General
    @Published var enabled: Bool { didSet { save("enabled", enabled) } }
    @Published var pausedUntil: Date? { didSet { save("pausedUntil", pausedUntil) } }
    @Published var hotkey: Shortcut { didSet { save("hotkey", hotkey) } }
    @Published var checkDelay: Double { didSet { save("checkDelay", checkDelay) } }
    @Published var onboarded: Bool { didSet { save("onboarded", onboarded) } }

    // Writing
    @Published var languageCode: String { didSet { save("languageCode", languageCode) } }
    @Published var tone: Tone { didSet { save("tone", tone) } }
    /// Tones the user made. Shown after the built-in ones everywhere a tone can be picked.
    @Published var customTones: [CustomTone] {
        didSet {
            ToneRegistry.custom = customTones
            save("customTones", customTones)
            // A deleted tone falls back to Natural wherever it was used.
            if !tone.exists { tone = .natural }
            let stale = appTones.filter { !$0.value.exists }.map(\.key)
            if !stale.isEmpty { for k in stale { appTones[k] = nil } }
        }
    }
    @Published var autoDetectLanguage: Bool { didSet { save("autoDetectLanguage", autoDetectLanguage) } }
    @Published var strictness: Strictness { didSet { save("strictness", strictness) } }
    @Published var showExplanations: Bool { didSet { save("showExplanations", showExplanations) } }
    /// Blue "could be clearer" rewrites of whole sentences. Off by default: most people want mistakes only.
    @Published var fluency: Bool { didSet { save("fluency", fluency) } }
    /// Purple line when a sentence doesn't fit the tone.
    @Published var toneCheck: Bool { didSet { save("toneCheck", toneCheck) } }
    /// The user's own chat prompts, shown as chips in the chat panel.
    @Published var savedPrompts: [SavedPrompt] { didSet { save("savedPrompts", savedPrompts) } }
    @Published var collectStats: Bool { didSet { save("collectStats", collectStats) } }
    /// This month's AI cost next to the menu bar icon (Spend.swift).
    @Published var showSpendInMenuBar: Bool { didSet { save("showSpendInMenuBar", showSpendInMenuBar) } }
    /// Dollars a month the owner measures Emend's cost against: what the alternative, a subscription, would cost.
    @Published var costYardstick: Double { didSet { save("costYardstick", costYardstick) } }
    /// The one-time "You're using your ChatGPT plan" notice has been read.
    @Published var chatGPTNoticeSeen: Bool { didSet { save("chatGPTNoticeSeen", chatGPTNoticeSeen) } }
    /// When the ChatGPT plan can't answer, use the pay-per-token key the owner has set up (`PlanFallback`).
    @Published var planFallback: Bool { didSet { save("planFallback", planFallback) } }
    /// Gray next-word suggestions after the cursor.
    @Published var autocomplete: Bool { didSet { save("autocomplete", autocomplete) } }
    /// Longest suggestion, in words (1, 2, 4, 7, 10 or 15).
    @Published var suggestionWords: Int { didSet { save("suggestionWords", suggestionWords) } }
    /// How much the model is asked for, from the word limit.
    var completionLength: CompletionLength { suggestionWords <= 1 ? .word : suggestionWords <= 7 ? .phrase : .sentence }
    /// What Tab and → take from a suggestion.
    @Published var tabAccepts: AcceptAmount { didSet { save("tabAccepts", tabAccepts) } }
    @Published var arrowAccepts: AcceptAmount { didSet { save("arrowAccepts", arrowAccepts) } }
    /// Lets suggestions read the text on screen near the field (the message being replied to). Off by default.
    @Published var suggestionContext: Bool { didSet { save("suggestionContext", suggestionContext) } }
    /// Offers the right spelling for a misspelled word just before the cursor.
    @Published var suggestSpelling: Bool { didSet { save("suggestSpelling", suggestSpelling) } }
    /// Suggestions (only) are off until this time.
    @Published var suggestionsPausedUntil: Date? { didSet { save("suggestionsPausedUntil", suggestionsPausedUntil) } }
    /// The user's own instructions per app (bundle identifier), for suggestions and rewrites: "Keep it short in Slack."
    @Published var appInstructions: [String: String] { didSet { save("appInstructions", appInstructions) } }
    /// Apps (bundle identifiers) where only one half of Emend is off.
    @Published var noGrammarApps: Set<String> { didSet { save("noGrammarApps", noGrammarApps) } }
    @Published var noSuggestionApps: Set<String> { didSet { save("noSuggestionApps", noSuggestionApps) } }
    /// Opens the editor window, for text Emend can't change in place.
    @Published var editorHotkey: Shortcut { didSet { save("editorHotkey", editorHotkey) } }
    /// Keeps the fixes you accept (with the words before and after), encrypted on this Mac, for history and practice.
    @Published var keepHistory: Bool { didSet { save("keepHistory", keepHistory) } }
    /// Days a history entry is kept: 7, 30, or 0 for no limit.
    @Published var historyDays: Int { didSet { save("historyDays", historyDays) } }
    /// Remembers sentences you write (encrypted on this Mac) so suggestions sound like you.
    @Published var writingMemory: Bool {
        didSet {
            save("writingMemory", writingMemory)
            // Turning it off forgets what was learned.
            if !writingMemory { WritingMemory.shared.clear() }
        }
    }
    @Published var memoryExcludedApps: Set<String> { didSet { save("memoryExcludedApps", memoryExcludedApps) } }
    /// Standing instructions for every app: "Use British spelling."
    @Published var customInstructions: String { didSet { save("customInstructions", customInstructions) } }
    /// Lets suggestions see what's on the clipboard.
    @Published var clipboardContext: Bool { didSet { save("clipboardContext", clipboardContext) } }
    /// Completes file and folder names after "~/" or "/".
    @Published var suggestPaths: Bool { didSet { save("suggestPaths", suggestPaths) } }
    /// Short codes that expand into saved text (";sig" → your signature).
    @Published var snippets: [Snippet] { didSet { save("snippets", snippets) } }
    /// Local models for one task each; empty means "the same as checking".
    @Published var suggestionModelID: String { didSet { save("suggestionModelID", suggestionModelID) } }
    @Published var rewriteModelID: String { didSet { save("rewriteModelID", rewriteModelID) } }
    @Published var explainModelID: String { didSet { save("explainModelID", explainModelID) } }
    /// With a cloud or Apple engine, still run next-word suggestions on a downloaded local model.
    @Published var localSuggestions: Bool { didSet { save("localSuggestions", localSuggestions) } }
    /// The user's other language (a WritingLanguage code): a word typed in it gets its translation as a suggestion.
    @Published var otherLanguageCode: String { didSet { save("otherLanguageCode", otherLanguageCode) } }
    /// One more key that accepts a suggestion, one word per press.
    @Published var extraAcceptKey: ExtraAcceptKey { didSet { save("extraAcceptKey", extraAcceptKey) } }
    @Published var customAcceptShortcut: Shortcut { didSet { save("customAcceptShortcut", customAcceptShortcut) } }
    /// The language explanations are written in; empty means the language being checked.
    @Published var explainLanguageCode: String { didSet { save("explainLanguageCode", explainLanguageCode) } }
    @Published var memoryExcludedSites: Set<String> { didSet { save("memoryExcludedSites", memoryExcludedSites) } }
    /// Websites the user added to give them their own settings, without switching Emend off there.
    @Published var listedSites: Set<String> { didSet { save("listedSites", listedSites) } }
    /// Instructions per website (host), like the ones per app.
    @Published var siteInstructions: [String: String] { didSet { save("siteInstructions", siteInstructions) } }
    /// Built-in actions (by title) hidden from the Improve panel.
    @Published var hiddenActions: Set<String> { didSet { save("hiddenActions", hiddenActions) } }
    /// Shows a small Emend button in the corner of the field being typed in.
    @Published var fieldButton: Bool { didSet { save("fieldButton", fieldButton) } }
    @Published var noFieldButtonApps: Set<String> { didSet { save("noFieldButtonApps", noFieldButtonApps) } }
    /// Shows synonyms when one word is selected.
    @Published var synonyms: Bool { didSet { save("synonyms", synonyms) } }
    var suggestionsPaused: Bool { suggestionsPausedUntil.map { $0 > Date() } ?? false }

    // Apps & privacy
    /// Tone per app, by bundle identifier. Apps not listed use `tone`.
    @Published var appTones: [String: Tone] { didSet { save("appTones", appTones) } }
    @Published var disabledApps: Set<String> { didSet { save("disabledApps", disabledApps) } }
    @Published var disabledSites: Set<String> { didSet { save("disabledSites", disabledSites) } }
    /// Words never flagged (names, slang, product terms).
    @Published var dictionary: [String] { didSet { save("dictionary", dictionary) } }
    /// Suggestions the user chose to always ignore ("original→replacement", lowercased).
    @Published var ignoredSuggestions: [String] { didSet { save("ignoredSuggestions", ignoredSuggestions) } }
    /// Kinds of suggestion the user turned off.
    @Published var disabledKinds: Set<IssueKind> { didSet { save("disabledKinds", disabledKinds) } }

    // AI
    @Published var engine: EngineKind { didSet { save("engine", engine) } }
    @Published var provider: Provider { didSet { save("provider", provider) } }
    /// Model choices per provider, so switching back and forth keeps them.
    @Published var modelChoices: [String: ModelChoice] { didSet { save("modelChoices", modelChoices) } }
    /// Address of the Ollama server.
    @Published var ollamaURL: String { didSet { save("ollamaURL", ollamaURL) } }

    var checkModel: String {
        get { modelChoices[provider.rawValue]?.check ?? provider.defaultCheckModel }
        set { modelChoices[provider.rawValue, default: ModelChoice(check: provider.defaultCheckModel, chat: provider.defaultChatModel)].check = newValue }
    }
    var chatModel: String {
        get { modelChoices[provider.rawValue]?.chat ?? provider.defaultChatModel }
        set { modelChoices[provider.rawValue, default: ModelChoice(check: provider.defaultCheckModel, chat: provider.defaultChatModel)].chat = newValue }
    }
    /// The downloaded model in use (catalog id or "hf:owner/repo/file").
    @Published var localModelID: String? { didSet { save("localModelID", localModelID) } }
    /// Models added from Hugging Face by the user.
    @Published var customModels: [LocalModel] { didSet { save("customModels", customModels) } }

    private init() {
        func load<T: Decodable>(_ key: String, _ def: T) -> T {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let v = try? JSONDecoder().decode(T.self, from: data) else { return def }
            return v
        }
        enabled = load("enabled", true)
        pausedUntil = load("pausedUntil", nil as Date?)
        hotkey = load("hotkey", Shortcut.default)
        checkDelay = load("checkDelay", 0.7)
        onboarded = load("onboarded", false)
        languageCode = load("languageCode", Self.defaultLanguage())
        let customs = load("customTones", [CustomTone]())
        ToneRegistry.custom = customs
        customTones = customs
        let savedTone = load("tone", Tone.natural)
        tone = savedTone.exists ? savedTone : .natural
        autoDetectLanguage = load("autoDetectLanguage", true)
        strictness = load("strictness", .standard)
        showExplanations = load("showExplanations", true)
        fluency = load("fluency", false)
        toneCheck = load("toneCheck", true)
        savedPrompts = load("savedPrompts", SavedPrompt.defaults)
        collectStats = load("collectStats", true)
        showSpendInMenuBar = load("showSpendInMenuBar", true)
        costYardstick = load("costYardstick", 12)
        chatGPTNoticeSeen = load("chatGPTNoticeSeen", false)
        planFallback = load("planFallback", true)
        autocomplete = load("autocomplete", true)
        // Older versions stored a length name instead of a word count.
        let oldLength = load("completionLength", CompletionLength.phrase)
        suggestionWords = load("suggestionWords", oldLength == .word ? 1 : oldLength == .sentence ? 15 : 7)
        tabAccepts = load("tabAccepts", .all)
        arrowAccepts = load("arrowAccepts", .word)
        suggestionContext = load("suggestionContext", false)
        suggestSpelling = load("suggestSpelling", true)
        suggestionsPausedUntil = load("suggestionsPausedUntil", nil as Date?)
        appInstructions = load("appInstructions", [:])
        extraAcceptKey = load("extraAcceptKey", .none)
        customAcceptShortcut = load("customAcceptShortcut", Shortcut(keyCode: UInt32(kVK_ANSI_Grave), modifiers: UInt32(controlKey), key: "`"))
        explainLanguageCode = load("explainLanguageCode", "")
        memoryExcludedSites = load("memoryExcludedSites", [])
        listedSites = load("listedSites", [])
        siteInstructions = load("siteInstructions", [:])
        hiddenActions = load("hiddenActions", [])
        fieldButton = load("fieldButton", false)
        noFieldButtonApps = load("noFieldButtonApps", [])
        synonyms = load("synonyms", true)
        keepHistory = load("keepHistory", false)
        historyDays = load("historyDays", 30)
        writingMemory = load("writingMemory", false)
        memoryExcludedApps = load("memoryExcludedApps", [])
        customInstructions = load("customInstructions", "")
        clipboardContext = load("clipboardContext", false)
        suggestPaths = load("suggestPaths", false)
        snippets = load("snippets", [])
        suggestionModelID = load("suggestionModelID", "")
        rewriteModelID = load("rewriteModelID", "")
        explainModelID = load("explainModelID", "")
        localSuggestions = load("localSuggestions", false)
        otherLanguageCode = load("otherLanguageCode", "")
        noGrammarApps = load("noGrammarApps", [])
        noSuggestionApps = load("noSuggestionApps", [])
        editorHotkey = load("editorHotkey", Shortcut(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey), key: "Space"))
        appTones = load("appTones", [:])
        disabledApps = load("disabledApps", Self.defaultDisabledApps)
        disabledSites = load("disabledSites", [])
        dictionary = load("dictionary", [])
        ignoredSuggestions = load("ignoredSuggestions", [])
        disabledKinds = load("disabledKinds", [])
        engine = load("engine", .cloud)
        provider = load("provider", .anthropic)
        var choices = load("modelChoices", [String: ModelChoice]())
        // Settings from before per-provider choices: keep the models picked for the current provider.
        if choices.isEmpty, let check = UserDefaults.standard.data(forKey: "checkModel").flatMap({ try? JSONDecoder().decode(String.self, from: $0) }),
           let chat = UserDefaults.standard.data(forKey: "chatModel").flatMap({ try? JSONDecoder().decode(String.self, from: $0) }) {
            choices[load("provider", Provider.anthropic).rawValue] = ModelChoice(check: check, chat: chat)
        }
        modelChoices = choices
        ollamaURL = load("ollamaURL", "http://localhost:11434")
        localModelID = load("localModelID", nil as String?)
        customModels = load("customModels", [])
    }

    private func save<T: Encodable>(_ key: String, _ value: T) {
        d.set(try? JSONEncoder().encode(value), forKey: key)
    }

    /// Password managers and terminals are off by default.
    static let defaultDisabledApps: Set<String> = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.apple.keychainaccess",
        "com.apple.Passwords", "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
    ]

    private static func defaultLanguage() -> String {
        let pref = Locale.preferredLanguages.first ?? "en-US"
        if let exact = WritingLanguage.all.first(where: { $0.code == pref }) { return exact.code }
        let base = String(pref.prefix(2))
        return WritingLanguage.all.first(where: { $0.code.hasPrefix(base) })?.code ?? "en-US"
    }

    // MARK: Derived

    var isPaused: Bool { (pausedUntil ?? .distantPast) > Date() }
    /// True when Emend should check text right now.
    var isActive: Bool { enabled && !isPaused }
    var language: WritingLanguage { WritingLanguage.find(languageCode) }

    func tone(for bundleID: String?) -> Tone { bundleID.flatMap { appTones[$0] }.flatMap { $0.exists ? $0 : nil } ?? tone }

    func isDisabled(app bundleID: String?, host: String?) -> Bool {
        if let b = bundleID, disabledApps.contains(b) { return true }
        if let h = host?.lowercased() {
            return disabledSites.contains { h == $0 || h.hasSuffix("." + $0) }
        }
        return false
    }

    func addToDictionary(_ word: String) {
        let w = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty, !dictionary.contains(where: { $0.caseInsensitiveCompare(w) == .orderedSame }) else { return }
        dictionary.append(w)
        NSSpellChecker.shared.learnWord(w)
    }

    var dictionarySet: Set<String> { Set(dictionary.map { $0.lowercased() }) }

    func pause(for seconds: TimeInterval) { pausedUntil = Date().addingTimeInterval(seconds) }
    func pauseUntilTomorrow() {
        let cal = Calendar.current
        pausedUntil = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: Date()))
    }
    func resume() { pausedUntil = nil; enabled = true }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { NSLog("Emend: launch at login failed: \(error)") }
        }
    }
}

struct SavedPrompt: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var instruction: String

    static let defaults: [SavedPrompt] = [
        .init(title: "Polite no", instruction: "Turn this into a polite, friendly way of saying no."),
        .init(title: "Bullet points", instruction: "Turn this into short, clear bullet points."),
        .init(title: "Explain simply", instruction: "Rewrite this so anyone could understand it, without jargon."),
    ]
}

extension AppSettings {
    /// The site key a host is stored under: without "www.", lowercased.
    static func siteKey(_ host: String?) -> String? {
        guard var h = host?.lowercased(), !h.isEmpty else { return nil }
        if h.hasPrefix("www.") { h = String(h.dropFirst(4)) }
        return h
    }

    /// The value stored for this host or the site it is a subdomain of.
    func siteValue<T>(_ table: [String: T], host: String?) -> T? {
        guard let h = Self.siteKey(host) else { return nil }
        return table.first { h == $0.key || h.hasSuffix("." + $0.key) }?.value
    }

    func isMemoryExcluded(bundleID: String?, host: String?) -> Bool {
        if memoryExcludedApps.contains(bundleID ?? "") { return true }
        guard let h = Self.siteKey(host) else { return false }
        return memoryExcludedSites.contains { h == $0 || h.hasSuffix("." + $0) }
    }

    /// Everything the user asked for in standing instructions: for all apps, this app and this website.
    func standingInstructions(bundleID: String?, host: String?) -> String {
        [customInstructions, bundleID.flatMap { appInstructions[$0] } ?? "", siteValue(siteInstructions, host: host) ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: Export / import (a way to move settings between Macs without an account)

    /// Keys that belong to this Mac or to other systems, not to the user's choices.
    private static func isPortable(_ key: String) -> Bool {
        !(key.hasPrefix("NS") || key.hasPrefix("SU") || key.hasPrefix("Apple") || key.hasPrefix("com.apple")
          || ["onboarded", "logFormat", "offeredLoginItem", "hotkeyClashDismissed", "pausedUntil", "suggestionsPausedUntil"].contains(key))
    }

    /// Every setting as a property list. API keys aren't in it: they stay in the Keychain.
    static func exportData() -> Data? {
        guard let all = UserDefaults.standard.persistentDomain(forName: AppIdentity.bundleID) else { return nil }
        let portable = all.filter { isPortable($0.key) }
        return try? PropertyListSerialization.data(fromPropertyList: ["inkwellSettings": 1, "values": portable], format: .xml, options: 0)
    }

    /// Applies an exported file. Returns how many settings were set; the app must be restarted to load them.
    @discardableResult
    static func importData(_ data: Data) -> Int? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["inkwellSettings"] != nil, let values = plist["values"] as? [String: Any] else { return nil }
        var n = 0
        for (k, v) in values where isPortable(k) { UserDefaults.standard.set(v, forKey: k); n += 1 }
        return n
    }
}
