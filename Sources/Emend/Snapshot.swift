import AppKit
import SwiftUI

/// `Emend --snapshot DIR`: renders the main screens to PNG files, for checking the UI without clicking around.
@MainActor
enum Snapshot {
    static func run(to dir: String) {
        let url = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if CommandLine.arguments.contains("--only-plan") { plan(to: url); print("Snapshots written to \(dir)"); return }
        if CommandLine.arguments.contains("--only-wording") { wording(to: url); print("Snapshots written to \(dir)"); return }

        let card = CardModel()
        card.issues = [
            Issue(range: NSRange(location: 2, length: 3), kind: .grammar, original: "has", replacement: "have", explanation: "Use 'have' with 'I'."),
            Issue(range: NSRange(location: 38, length: 7), kind: .spelling, original: "recieve", replacement: "receive", explanation: ""),
        ]
        let sentence = CardModel()
        sentence.issues = [Issue(range: NSRange(location: 0, length: 40), kind: .clarity, original: "The meeting that we had yesterday was a meeting where many things were discussed.",
                                 replacement: "In yesterday's meeting we discussed many things.", explanation: "Shorter and more direct.")]
        let chat = ChatModel()
        chat.source = "hey can u send me the report by tmrw, its kind of urgent because the client keep asking about it"
        chat.turns = [ChatModel.Turn(prompt: "make it professional", result: "Could you please send me the report by tomorrow? It's fairly urgent, as the client keeps asking about it."),
                      ChatModel.Turn(prompt: "shorter", result: "Could you send me the report by tomorrow? The client keeps asking.")]

        card.issues = card.issues.map { Checker.addContext($0, in: "I has a few notes on the draft, and I recieve the new numbers." as NSString) }
        card.sentence = Sentence(range: NSRange(location: 0, length: 62), text: "I has a few notes on the draft, and I recieve the new numbers.")
        card.explanations[card.issues[1].id] = "The spelling is “receive”: i before e, except after c."
        render(SuggestionCardView(model: card, actions: .init(accept: { _ in }, dismiss: { _ in })), "card-word", url)
        render(SuggestionCardView(model: card, actions: .init(accept: { _ in }, dismiss: { _ in })).environment(\.colorScheme, .light), "card-word-light", url)
        let one = CardModel()
        one.issues = [card.issues[0]]
        one.sentence = card.sentence
        one.issues[0].explanation = ""
        render(SuggestionCardView(model: one, actions: .init(accept: { _ in }, dismiss: { _ in })), "card-single", url)
        render(SuggestionCardView(model: sentence, actions: .init(accept: { _ in }, dismiss: { _ in })), "card-sentence", url)
        let light = CardModel()
        light.issues = [Issue(range: NSRange(location: 0, length: 10), kind: .clarity, original: "We will be able to start the work on the project next week.",
                              replacement: "We can start the project next week.", explanation: "Shorter, same meaning.")]
        render(SuggestionCardView(model: light, actions: .init(accept: { _ in }, dismiss: { _ in })), "card-sentence-light", url)
        render(ChatView(model: chat, accept: {}, close: {}), "chat", url)
        let syn = SynonymModel()
        syn.word = "happy"
        syn.senses = [SynonymSense(meaning: "Feeling that one's needs or wishes have been met", synonyms: ["content", "pleased", "satisfied", "comfortable"]),
                      SynonymSense(meaning: "Feeling pleasure or delight", synonyms: ["glad", "delighted", "cheerful", "joyful", "elated"]),
                      SynonymSense(meaning: "Lucky or well timed", synonyms: ["fortunate", "lucky", "timely"])]
        render(SynonymCardView(model: syn, pick: { _ in }), "synonyms", url)
        render(SynonymCardView(model: syn, pick: { _ in }).environment(\.colorScheme, .light), "synonyms-light", url)
        let alt = ChatModel()
        alt.source = "very happy"
        alt.turns = [ChatModel.Turn(prompt: "Alternatives", isAlternatives: true, result: "delighted\nthrilled\noverjoyed\nreally pleased\nglad\nover the moon")]
        render(ChatView(model: alt, accept: {}, close: {}), "chat-alternatives", url)
        let ed = EditorModel()
        ed.text = "Hi Maya, I has a few notes on the draft and I recieve the new numbers. Their is one more thing to discuss."
        ed.fixes = GrammarService.merge(ai: [Issue(range: NSRange(location: 11, length: 3), kind: .grammar, original: "has", replacement: "have", explanation: "")], in: ed.text, language: WritingLanguage.all[0])
        ed.editable = true
        render(EditorView(model: ed, putBack: {}, copy: {}, close: {}), "editor", url)
        render(ToneEditor(draft: CustomTone(name: "Warm but brief", guidance: "Warm but brief.", symbol: "heart")).background(Color(nsColor: .windowBackgroundColor)), "tone-editor", url)
        let punct = CardModel()
        punct.issues = [Checker.addContext(Issue(range: NSRange(location: 21, length: 4), kind: .punctuation, original: "soon", replacement: "soon.", explanation: "End the sentence with a full stop."), in: "We should meet again soon" as NSString)]
        render(SuggestionCardView(model: punct, actions: .init(accept: { _ in }, dismiss: { _ in })), "card-punctuation", url)

        // The real hover-card panel, opened the way hovering opens it.
        let ctl = SuggestionCardController()
        ctl.configure(actions: .init(accept: { _ in }, dismiss: { _ in }))
        ctl.model.fixAllCount = 3
        ctl.model.appName = "Notes"
        ctl.show([card.issues[0]], anchor: CGRect(x: 200, y: 600, width: 40, height: 14))
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        print("card panel size: \(ctl.frame.size)")
        if let v = NSApp.windows.first(where: { $0.frame == ctl.frame })?.contentView,
           let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url.appendingPathComponent("card-panel.png"))
        }
        ctl.hide()
        let st = AppSettings.shared
        let (savedEnabled, savedPause) = (st.enabled, st.pausedUntil)
        Coordinator.shared.previewFrontApp(NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").first
                                           ?? NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first, host: "docs.google.com")
        render(MenuRoot(onSize: { _ in }).padding(20).background(Color(nsColor: .systemTeal).opacity(0.4)), "menu-panel", url)
        render(MenuContent().background(Color(nsColor: .windowBackgroundColor)), "menu", url)
        render(MenuContent().background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light), "menu-light", url)
        st.pausedUntil = Date().addingTimeInterval(3600)
        render(MenuContent().background(Color(nsColor: .windowBackgroundColor)), "menu-paused", url)
        st.pausedUntil = nil
        st.enabled = false
        render(MenuContent().background(Color(nsColor: .windowBackgroundColor)), "menu-off", url)
        st.enabled = savedEnabled
        st.pausedUntil = savedPause
        Coordinator.shared.previewFrontApp(nil)
        render(OnboardingView(finish: {}).background(Color(nsColor: .windowBackgroundColor)), "onboarding", url)
        var sample: [String: DayStats] = [:]
        for i in 0..<30 {
            let date = Calendar.current.date(byAdding: .day, value: -i, to: Date())!
            var d = DayStats()
            d.words = [820, 1240, 460, 0, 1580, 990, 1310][i % 7] + i * 7
            d.fixed = ["spelling": 6 + i % 4, "grammar": 4 + i % 3, "clarity": 2 + i % 2, "tone": i % 2]
            d.found = ["spelling": 9, "grammar": 7, "clarity": 5, "tone": 2]
            d.rewrites = i % 5
            d.mistakes = ["recieve → receive": 2, "its → it's": 1, "alot → a lot": i % 2]
            d.categories = ["grammar": 4 + i % 3, "spelling": 6 + i % 4, "structure": i % 2, "wording": 2 + i % 2, "other": i % 2]
            d.apps = ["Slack": d.words / 2, "Google Chrome": d.words / 3, "Mail": d.words / 6]
            sample[Stats.key(date)] = d
        }
        Stats.shared.preview(sample)
        let savedEngine = AppSettings.shared.engine
        SettingsNav.shared.pane = .ai
        AppSettings.shared.engine = .local
        render(SettingsView(), "settings-local", url)
        AppSettings.shared.engine = savedEngine
        // The whole stats pane, taller than the settings window, to see the sections below the fold.
        render(StatsPane().formStyle(.grouped).frame(width: 560, height: 1500).background(Color(nsColor: .windowBackgroundColor)), "stats-full", url)
        for pane in SettingsPane.allCases {
            SettingsNav.shared.pane = pane
            render(SettingsView(), "settings-\(pane.rawValue)", url)
        }
        plan(to: url)
        // Next-word suggestion as drawn over a text field
        for (name, bg, fg) in [("ghost-light", NSColor.white, NSColor.black), ("ghost-dark", NSColor(white: 0.12, alpha: 1), NSColor.white)] {
            let typed = "Thanks so much for your help with the" as NSString
            let font = NSFont.systemFont(ofSize: 14)
            let typedW = typed.size(withAttributes: [.font: font]).width
            let canvas = OverlayCanvas(frame: CGRect(x: 0, y: 0, width: 560, height: 44))
            canvas.set(segments: [], badge: nil, hovered: nil, origin: .zero)
            canvas.ghost = Ghost(text: " file organization project", rect: CGRect(x: 16 + typedW, y: 13, width: 560 - 22 - typedW, height: 18), fontSize: 14)
            let img = NSImage(size: canvas.bounds.size)
            img.lockFocus()
            bg.setFill(); canvas.bounds.fill()
            typed.draw(at: CGPoint(x: 16, y: 13 + (18 - typed.size(withAttributes: [.font: font]).height) / 2), withAttributes: [.font: font, .foregroundColor: fg])
            canvas.draw(canvas.bounds)
            img.unlockFocus()
            if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                try? rep.representation(using: .png, properties: [:])?.write(to: url.appendingPathComponent("\(name).png"))
            }
        }
        print("Snapshots written to \(dir)")
    }

    /// The card for a natural-wording suggestion (blue, a phrase), dark and light. `--snapshot DIR --only-wording`
    /// renders just these: they change no setting and read no key.
    static func wording(to url: URL) {
        let text = "Could you put some order in this folder? It is a bit chaotic right now."
        let phrase = (text as NSString).range(of: "put some order in")
        let model = CardModel()
        model.issues = [Checker.addContext(Issue(range: phrase, kind: .clarity, original: "put some order in", replacement: "tidy up", explanation: NaturalPrompt.explanation), in: text as NSString)]
        model.sentence = Sentence(range: NSRange(location: 0, length: 40), text: "Could you put some order in this folder?")
        render(SuggestionCardView(model: model, actions: .init(accept: { _ in }, dismiss: { _ in })), "card-wording", url)
        render(SuggestionCardView(model: model, actions: .init(accept: { _ in }, dismiss: { _ in })).environment(\.colorScheme, .light), "card-wording-light", url)
    }

    /// The ChatGPT plan: the sign-in in Settings → AI Engine, and plan use next to the paid cost. `--snapshot DIR
    /// --only-plan` renders just these: they change no setting and read no key.
    static func plan(to url: URL) {
        for (name, state) in [("chatgpt-signed-out", ChatGPTAccount.State.signedOut), ("chatgpt-signing-in", .signingIn),
                              ("chatgpt-signed-in", .signedIn(email: "you@example.com", plan: true)), ("chatgpt-no-plan", .signedIn(email: "you@example.com", plan: false)),
                              ("chatgpt-failed", .failed(ChatGPTPlan.Failure.declined.localizedDescription))] {
            ChatGPTAccount.shared.preview(state)
            render(Form { Section("Provider") { ChatGPTSection() } }.formStyle(.grouped).frame(width: 560).background(Color(nsColor: .windowBackgroundColor)), name, url)
        }
        ChatGPTAccount.shared.preview(nil)
        let realBook = Spend.shared.book
        var planBook = SpendBook()
        let today = SpendBook.day(Date())
        planBook.add(Usage(input: 900, output: 100, cost: 0.42), kind: .check, on: today)
        for _ in 0..<1240 { planBook.add(Usage(input: 1300, output: 180, cost: 0.00022, plan: true), kind: .check, on: today) }
        Spend.shared.preview(planBook)
        render(SpendPanel().frame(width: 300).padding(10).background(Color(nsColor: .windowBackgroundColor)), "spend-with-plan", url)
        // Three weeks of use for the Costs pane: mostly the plan, a paid key before it and on two days after.
        var month = SpendBook()
        let calendar = Calendar.current
        for back in 0..<21 {
            guard let date = calendar.date(byAdding: .day, value: -back, to: Date()) else { continue }
            let day = SpendBook.day(date)
            let busy = 20 + (back * 37) % 60
            let paid = back > 13 || back == 4 || back == 5
            for i in 0..<busy {
                let kind: SpendKind = i % 9 == 0 ? .wording : i % 14 == 0 ? .complete : i % 31 == 0 ? .chat : .check
                month.add(paid ? Usage(input: 1250, output: 140, cost: 0.000195, source: "openrouter:anthropic/claude-haiku-5.5", seconds: 1.0)
                               : Usage(input: 1300, output: 160, cost: 0.00021, plan: true, source: "chatgpt:gpt-6-luna", seconds: 1.6), kind: kind, on: day)
            }
        }
        month.add(Usage(input: 9000, output: 800, cost: 0.004), kind: .test, on: SpendBook.day(Date()))
        Spend.shared.preview(month, showing: true)
        render(CostsPane().formStyle(.grouped).frame(width: 640, height: 1180).background(Color(nsColor: .windowBackgroundColor)), "costs", url)
        Spend.shared.preview(realBook)
    }

    private static func render<V: View>(_ view: V, _ name: String, _ dir: URL) {
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -10000, y: -10000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = hosting
        window.backgroundColor = NSColor(white: 0.5, alpha: 1)
        window.orderFrontRegardless()
        hosting.frame = CGRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name).png"))
        window.orderOut(nil)
    }
}
