import AppKit
import ApplicationServices
import Combine
import SwiftUI

/// Checks a whole text in one go (spelling, offline rules and the AI grammar pass), outside the live field checker.
/// Used by the editor window.
@MainActor
enum GrammarService {
    static func check(_ text: String) async -> [Issue] {
        let s = AppSettings.shared
        let language = s.language
        let quote = TextTools.quoteStart(text) ?? Int.max
        let sentences = TextTools.sentences(text).filter { $0.text.count >= 3 && $0.range.location < quote }
        var ai: [Issue] = []
        var read: [NSRange] = []
        WordDiff.language = language
        ChatRules.sync()

        let tooSmall = s.engine == .local && (ModelStore.shared.model(s.localModelID).map { !$0.checksGrammar } ?? false)
        if !tooSmall, let client = try? AI.client() {
            let size = s.engine == .cloud && !s.provider.isLocal ? 20 : 4
            let system = CorrectPrompt.system(languageName: language.name, dictionary: ChatRules.terms(in: text, checked: language).sorted() + s.dictionary, preferences: s.customInstructions, mixes: s.mixedLanguageName(checking: language))
            for start in stride(from: 0, to: sentences.count, by: size) {
                let batch = Array(sentences[start..<min(start + size, sentences.count)])
                var byID: [Int: String] = [:]
                for (i, sentence) in batch.enumerated() { byID[i + 1] = sentence.text }
                let user = CheckPrompt.user(byID.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
                guard let raw = try? await client.complete(system: system, messages: [.init(role: .user, text: user)], jsonSchema: CorrectPrompt.schema, purpose: .check),
                      let parsed = CorrectPrompt.parse(raw, sentences: byID, spaceless: language.isSpaceless) else { continue }
                read += batch.map(\.range)
                for (i, sentence) in batch.enumerated() {
                    for l in parsed[i + 1] ?? [] {
                        ai.append(Issue(range: NSRange(location: sentence.range.location + l.location, length: l.length), kind: l.kind,
                                        original: l.original, replacement: l.replacement, explanation: l.explanation))
                    }
                }
            }
        }
        return merge(ai: ai, in: text, language: language, quote: quote, read: read)
    }

    /// The AI's fixes plus the spell checker's and the offline rules' where they don't overlap.
    /// `read`: the sentences the AI has checked. There a name the spell checker would cut in two, or its guess for a
    /// word of the writer's other language, is left to the AI.
    static func merge(ai: [Issue], in text: String, language: WritingLanguage, quote: Int = .max, read: [NSRange] = []) -> [Issue] {
        let aiRead = { (r: NSRange) in read.contains { NSLocationInRange(r.location, $0) } }
        let s = AppSettings.shared
        let terms = ChatRules.forms(ChatRules.terms(in: text, checked: language))
        let dict = s.dictionarySet.union(terms)
        var all = ai.filter { !dict.contains($0.original.lowercased()) && !ChatRules.changesTerm($0.original, $0.replacement, terms) }
        func free(_ r: NSRange) -> Bool { !all.contains { NSIntersectionRange($0.range, r).length > 0 || $0.range.location == r.location } }
        for sp in TextTools.spelling(text, language: language.spellCode, ignored: dict)
        where free(sp.range) && !ChatRules.isFarBorrowedGuess(sp, checked: language) && !(aiRead(sp.range) && (ChatRules.isGuessedSplit(sp, in: text, language: language.spellCode) || ChatRules.isBorrowedGuess(sp, checked: language))) { all.append(sp) }
        for rule in LocalRules.find(text, languageCode: language.spellCode, includeConciseness: false) where free(rule.range) { all.append(rule) }
        let ns = text as NSString
        let links = ChatRules.links(in: text)
        return all.filter { !ChatRules.breaksLink($0, links: links, in: ns) }
            .filter { $0.range.location < quote && !s.disabledKinds.contains($0.kind) && !s.ignoredSuggestions.contains($0.dismissKey) }
            .compactMap { TextTools.withoutDoubledPunctuation($0, in: ns) }
            .sorted { $0.range.location < $1.range.location }
    }

    /// `text` with one fix applied.
    static func apply(_ issue: Issue, to text: String) -> String {
        let ns = text as NSString
        guard NSMaxRange(issue.range) <= ns.length, ns.substring(with: issue.range) == issue.original else { return text }
        return ns.replacingCharacters(in: issue.range, with: issue.replacement)
    }

    /// `text` with every fix applied, last to first.
    static func applyAll(_ issues: [Issue], to text: String) -> String {
        issues.sorted { $0.range.location > $1.range.location }.reduce(text) { apply($1, to: $0) }
    }
}

@MainActor
final class EditorModel: ObservableObject {
    @Published var text = ""
    @Published var fixes: [Issue] = []
    @Published var checking = false

    /// Where the text came from, so "Put back" can replace it.
    var element: AXUIElement?
    var range: NSRange?
    var app: NSRunningApplication?
    var source = ""
    var editable = false

    private var work: DispatchWorkItem?
    private var generation = 0

    func reset() {
        work?.cancel()
        generation += 1
        text = ""; fixes = []; checking = false
        element = nil; range = nil; app = nil; source = ""; editable = false
    }

    /// Called when the text changes: check again once typing pauses.
    func edited() {
        work?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.check() }
        work = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
    }

    func check() {
        generation += 1
        let gen = generation, snapshot = text
        guard !snapshot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { fixes = []; checking = false; return }
        checking = true
        Task {
            let found = await GrammarService.check(snapshot)
            guard gen == self.generation, snapshot == self.text else { return }
            self.fixes = found
            self.checking = false
        }
    }

    func apply(_ issue: Issue) {
        let delta = (issue.replacement as NSString).length - issue.range.length
        text = GrammarService.apply(issue, to: text)
        Stats.shared.fixed(issue)
        // The other fixes stay valid: move the ones after it.
        fixes = fixes.filter { $0.id != issue.id && NSIntersectionRange($0.range, issue.range).length == 0 }.map {
            var f = $0
            if f.range.location > issue.range.location { f.range.location += delta }
            return f
        }
    }

    func applyAll() {
        fixes.forEach { Stats.shared.fixed($0) }
        text = GrammarService.applyAll(fixes, to: text)
        fixes = []
    }
}

/// A window to check and fix text that Emend can't mark in place: open it with the selection, fix, put it back.
struct EditorView: View {
    @ObservedObject var model: EditorModel
    var putBack: () -> Void
    var copy: () -> Void
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                BrandGlyph(size: 16).foregroundStyle(Theme.accent).accessibilityHidden(true)
                Text("Emend editor").font(.headline)
                Spacer()
                if model.checking { ProgressView().controlSize(.small) }
                Button(action: close) { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary).font(.system(size: 15)) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("Close")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()

            TextEditor(text: $model.text)
                .font(.system(size: 14))
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(minHeight: 150, maxHeight: 260)
                .onChange(of: model.text) { _, _ in model.edited() }

            if !model.fixes.isEmpty {
                Divider()
                HStack {
                    Text("\(model.fixes.count) suggestion\(model.fixes.count == 1 ? "" : "s")").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Fix all") { model.applyAll() }.buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
                }
                .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 2)
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(model.fixes) { fix in
                            HStack(spacing: 8) {
                                Circle().fill(Color(nsColor: fix.kind.color)).frame(width: 7, height: 7)
                                Text(SuggestionText.make(fix)).font(.system(size: 12.5)).lineLimit(2)
                                Spacer(minLength: 6)
                                Button("Accept") { model.apply(fix) }.buttonStyle(SecondaryButtonStyle())
                            }
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                    .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 10)
                }
                // As tall as its rows, up to about four; more than that scrolls.
                .frame(height: min(CGFloat(model.fixes.count) * 39 + 12, 172))
            } else if !model.checking, !model.text.isEmpty {
                Divider()
                Label("No mistakes found", systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.green)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 10)
            }

            Divider()
            HStack(spacing: 8) {
                Button(action: putBack) {
                    HStack(spacing: 6) { Label(model.editable ? "Put back" : "Copy and close", systemImage: "arrow.uturn.backward"); KeyHint("⌘↩") }
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.return, modifiers: .command)
                Button(action: copy) { HStack(spacing: 6) { Label("Copy", systemImage: "doc.on.doc"); KeyHint("⇧⌘↩") } }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                ReadAloudButton(text: model.text)
                Spacer()
            }
            .padding(12)
        }
        .frame(width: 520)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.08)))
    }
}

@MainActor
final class EditorController {
    static let shared = EditorController()
    private let panel = FloatingPanel(allowKey: true)
    let model = EditorModel()

    private var bag = Set<AnyCancellable>()

    private init() {
        panel.isMovableByWindowBackground = true
        panel.host(EditorView(model: model, putBack: { [weak self] in self?.putBack() }, copy: { [weak self] in self?.copy() },
                              close: { [weak self] in self?.close() }))
        // The window is sized to its content, so it has to follow when suggestions come and go.
        model.$fixes.map(\.count).removeDuplicates().combineLatest(model.$checking.removeDuplicates())
            .sink { [weak self] _ in DispatchQueue.main.async { self?.panel.fit() } }
            .store(in: &bag)
    }

    var isOpen: Bool { panel.isVisible }

    /// Opens the editor with the selected text, or with the whole field when nothing is selected.
    func open() {
        if isOpen { close(); return }
        guard AX.isTrusted else { AppDelegate.shared?.showOnboarding(); return }
        StatusMenu.shared.close()
        let front = NSWorkspace.shared.frontmostApplication
        model.reset()
        model.app = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        let el = AX.focusedElement()
        Task {
            var text = ""
            if let el, !AX.isSecure(el), model.app != nil {
                model.element = el
                let sel = AX.selectedRange(el)
                text = AX.selectedText(el) ?? ""
                if text.isEmpty, let sel, sel.length > 0, let v = AX.value(el) as NSString?, NSMaxRange(sel) <= v.length { text = v.substring(with: sel) }
                if !text.isEmpty, let sel {
                    model.range = sel
                } else if let v = AX.value(el), !v.isEmpty, AX.isEditableText(el) {
                    // Nothing selected: take the whole field.
                    text = v
                    model.range = NSRange(location: 0, length: (v as NSString).length)
                } else if text.isEmpty {
                    text = await Replacer.copySelection() ?? ""
                }
                model.editable = AX.isEditableText(el) && model.range != nil
            } else if model.app != nil {
                text = await Replacer.copySelection() ?? ""
            }
            model.source = text
            model.text = text
            show()
            model.check()
        }
    }

    private func show() {
        panel.fit(keepTop: false)
        if let s = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            panel.setFrameOrigin(CGPoint(x: s.visibleFrame.midX - panel.frame.width / 2, y: s.visibleFrame.midY - panel.frame.height / 2 + 60))
        }
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self] in self?.panel.fit() }
    }

    func close() {
        Speaker.shared.stop()
        model.reset()
        panel.orderOut(nil)
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.text, forType: .string)
        Toast.shared.show("Copied.", duration: 2)
    }

    /// Puts the edited text where it came from; when that isn't possible, copies it and says so.
    private func putBack() {
        let result = model.text, el = model.element, range = model.range, source = model.source, app = model.app, editable = model.editable
        panel.orderOut(nil)
        Task {
            app?.activate()
            try? await Task.sleep(nanoseconds: 150_000_000)
            var done = false
            if editable, let el, let range, result != source {
                done = await Replacer.replace(in: el, range: range, expected: source, with: result) != .failed
            } else if result == source {
                done = true
            }
            if !done {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(result, forType: .string)
                Toast.shared.show("Copied. Paste it with ⌘V.", duration: 4)
            }
            model.reset()
        }
    }
}
