import AppKit
import Combine
import SwiftUI

@main
struct EmendApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        // The menu bar icon and panel are AppKit (StatusMenu); SwiftUI only needs a scene here.
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var bag = Set<AnyCancellable>()
    private var pauseTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        if AppFolder.adoptNewName() { exit(0) }
        if CommandLine.arguments.contains("--selftest") { exit(SelfTest.run() ? 0 : 1) }
        if let i = CommandLine.arguments.firstIndex(of: "--localtest"), i + 1 < CommandLine.arguments.count {
            let id = CommandLine.arguments[i + 1]
            Task { let ok = await SelfTest.localTest(id); LlamaEngine.shutdownAll(); exit(ok ? 0 : 1) }; return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--models"), i + 1 < CommandLine.arguments.count, let p = Provider(rawValue: CommandLine.arguments[i + 1]) {
            Task {
                let list = await ModelLister.fetch(p, key: Keychain.get(p), ollamaURL: AppSettings.shared.ollamaURL)
                print("\(p.label): \(list.count) models"); list.prefix(8).forEach { print("  \($0)") }
                exit(0)
            }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--evaltest"), i + 1 < CommandLine.arguments.count {
            // Scores the grammar pipeline on EvalSet: a local model id, or "configured" for the engine set in Settings.
            let id = CommandLine.arguments[i + 1]
            Task {
                var client: LLMClient?
                if id == "configured" { client = try? AI.client() }
                else if let m = ModelStore.shared.model(id), ModelStore.shared.installed.contains(id) { client = LocalClient(model: m, path: ModelStore.shared.path(m).path) }
                guard let client else { print("No such installed model: \(id)"); exit(1) }
                // `--first-language Spanish` scores the prompt as it is sent for a writer whose main language is another one.
                let first = CommandLine.arguments.firstIndex(of: "--first-language").flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
                let r = await EvalSet.run(client, firstLanguage: first)
                var ok = r.fixed >= 0.85 && r.kept >= 0.95
                if let local = client as? LocalClient {
                    let sug = await EvalSet.runSuggestions(path: local.path)
                    ok = ok && sug.right >= 0.8
                }
                do {
                    ok = await EvalSet.runForeign(client) >= 0.8 && ok
                    // Reported, not required: small models are weaker outside English.
                    _ = await EvalSet.runMultilingual(client)
                }
                LlamaEngine.shutdownAll()
                exit(ok ? 0 : 2)
            }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--naturaltest"), i + 1 < CommandLine.arguments.count, CommandLine.arguments[i + 1] == "configured" {
            // What the app would mark in blue (natural wording) for the sentences in a file. See `NaturalSet`.
            if Bundle.main.bundleIdentifier == nil { UserDefaults.standard.addSuite(named: AppIdentity.fallbackID) }
            guard let f = CommandLine.arguments.firstIndex(of: "--file"), f + 1 < CommandLine.arguments.count, let cases = RealSet.read(CommandLine.arguments[f + 1]) else {
                print("Name a readable file of sentences with --file."); exit(1)
            }
            Task {
                guard let client = try? AI.client() else { print("No AI set up."); exit(1) }
                let s = AppSettings.shared
                await NaturalSet.run(client, label: s.engine == .cloud ? "\(ChatGPTPlan.forcedModel.map { "chatgpt: " + $0 } ?? "\(s.provider.rawValue): \(s.checkModel)")" : s.engine.rawValue, cases: cases)
                exit(0)
            }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--realtest"), i + 1 < CommandLine.arguments.count {
            // The owner's own sentences against Grammarly's answers (RealSet): a local model id, or "configured".
            let id = CommandLine.arguments[i + 1]
            // A bare binary has its own, empty settings: read the app's, so the run is checked as the owner's text is.
            if Bundle.main.bundleIdentifier == nil { UserDefaults.standard.addSuite(named: AppIdentity.fallbackID) }
            if let f = CommandLine.arguments.firstIndex(of: "--file"), f + 1 < CommandLine.arguments.count {
                guard let read = RealSet.read(CommandLine.arguments[f + 1]) else { print("Can't read \(CommandLine.arguments[f + 1])"); exit(1) }
                RealSet.fromFile = read
            }
            Task {
                var client: LLMClient?
                var label = id
                if id == "replay", i + 2 < CommandLine.arguments.count, let rows = RealSet.saved(in: CommandLine.arguments[i + 2]) {
                    await RealSet.run(nil, label: "replies saved in \((CommandLine.arguments[i + 2] as NSString).lastPathComponent)", replay: rows)
                    exit(0)
                }
                if id == "configured" {
                    client = try? AI.client()
                    let s = AppSettings.shared
                    label = s.engine == .cloud ? "\(s.provider.rawValue): \(s.checkModel)" : s.engine.rawValue
                } else if let m = ModelStore.shared.model(id), ModelStore.shared.installed.contains(id) {
                    client = LocalClient(model: m, path: ModelStore.shared.path(m).path)
                    label = "local: \(m.name)"
                }
                guard let client else { print("No such installed model, or no AI set up: \(id)"); exit(1) }
                await RealSet.run(client, label: label)
                LlamaEngine.shutdownAll()
                exit(0)
            }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--synonyms"), i + 2 < CommandLine.arguments.count {
            // --synonyms WORD "SENTENCE": prints what the configured AI offers for a word, to tune the prompt.
            let word = CommandLine.arguments[i + 1], sentence = CommandLine.arguments[i + 2]
            Task {
                // The engine from Settings when run from the app; a downloaded local model otherwise (a bare binary has no settings).
                guard let client = (try? AI.client()) ?? AI.localClient(preferring: "gemma4-e2b") else { print("No AI set up"); exit(1) }
                let start = Date()
                var steps = 0
                await Synonyms.lookup(word: word, sentence: sentence, languageName: "English (US)", client: client) { senses in
                    steps += 1
                    print(String(format: "after step %d (%.1fs): %d meanings, %d synonyms", steps, Date().timeIntervalSince(start), senses.count, senses.reduce(0) { $0 + $1.synonyms.count }))
                    if steps == 2 || senses.isEmpty { for (n, s) in senses.enumerated() { print("  \(n + 1). \(s.meaning): \(s.synonyms.joined(separator: ", "))") } }
                    return true
                }
                LlamaEngine.shutdownAll()
                exit(0)
            }
            return
        }
        if CommandLine.arguments.contains("--aitest") { Task { exit(await SelfTest.aiTest() ? 0 : 1) }; return }
        if let i = CommandLine.arguments.firstIndex(of: "--spendtest"), i + 1 < CommandLine.arguments.count {
            let url = CommandLine.arguments[i + 1]
            Task { exit(await Spend.selfCheck(baseURL: url) ? 0 : 1) }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--chatgpt") {
            let rest = Array(CommandLine.arguments[(i + 1)...].prefix { !$0.hasPrefix("-") })
            Task { exit(await ChatGPTPlan.command(rest) ? 0 : 1) }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            Snapshot.run(to: CommandLine.arguments[i + 1]); exit(0)
        }

        Log.removeOldFormat()
        _ = AppUpdater.shared   // starts Sparkle's scheduled checks
        let settings = AppSettings.shared
        StatusMenu.shared.install()
        Coordinator.shared.start()
        Hotkey.shared.action = { ChatController.shared.open() }
        settings.$hotkey.sink { Hotkey.shared.register($0) }.store(in: &bag)
        Hotkey.editor.action = { EditorController.shared.open() }
        settings.$editorHotkey.sink { Hotkey.editor.register($0) }.store(in: &bag)

        // Clear an expired pause so the menu bar icon updates.
        pauseTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            MainActor.assumeIsolated {
                if let p = settings.pausedUntil, p <= Date() { settings.pausedUntil = nil }
                // The app holding the shortcut may have quit: try again.
                if Hotkey.shared.taken { Hotkey.shared.resume() }
            }
        }

        if !settings.onboarded || !AX.isTrusted { showOnboarding() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        LlamaEngine.shutdownAll()
        Stats.shared.save()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    func showSettings(_ pane: SettingsPane? = nil) {
        if let pane { SettingsNav.shared.pane = pane }
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "Emend Settings"
            w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            w.toolbarStyle = .unified
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 760, height: 540))
            settingsWindow = w
        }
        // Centered on the screen with the mouse (where the menu bar icon was clicked), unless already open.
        if let w = settingsWindow, !w.isVisible { center(w) }
        present(settingsWindow!)
    }

    /// Settings → Writing with the tone editor open.
    func showNewTone() {
        showSettings(.writing)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            SettingsNav.shared.editingTone = CustomTone(name: "", guidance: "")
        }
    }

    func showOnboarding() {
        if onboardingWindow == nil {
            let view = OnboardingView(finish: { [weak self] in self?.onboardingWindow?.close() })
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.title = "Welcome to Emend"
            w.styleMask = [.titled, .closable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 600, height: 500))
            onboardingWindow = w
        }
        if let w = onboardingWindow, !w.isVisible { center(w) }
        present(onboardingWindow!)
    }

    private func center(_ w: NSWindow) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let vis = screen?.visibleFrame else { w.center(); return }
        let size = w.frame.size
        // A little above the middle, like system windows.
        w.setFrameOrigin(CGPoint(x: vis.midX - size.width / 2, y: vis.midY - size.height / 2 + vis.height * 0.08))
    }

    private func present(_ w: NSWindow) {
        StatusMenu.shared.close()
        // While a window is open, show in the Dock and ⌘Tab like a normal app; back to menu bar only once it closes.
        NSApp.setActivationPolicy(.regular)
        watchClose(w)
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
    }

    private var watched = Set<ObjectIdentifier>()

    private func watchClose(_ w: NSWindow) {
        guard watched.insert(ObjectIdentifier(w)).inserted else { return }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowClosed(w) }
        }
    }

    private func windowClosed(_ closing: NSWindow) {
        let others = [settingsWindow, onboardingWindow].compactMap { $0 }.filter { $0 !== closing && ($0.isVisible || $0.isMiniaturized) }
        guard others.isEmpty else { return }
        NSApp.setActivationPolicy(.accessory)
    }
}
