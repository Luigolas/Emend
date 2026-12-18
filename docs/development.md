# Developing Emend

How to build, run and test Emend, and how the code fits together.

## This fork

This is a personal fork of [jaiedsabid/Emend](https://github.com/jaiedsabid/Emend) (the `upstream` remote). It is set up so a local build can't be mistaken for the released app or replaced by it:

- **Its own bundle identifier**, `io.github.luigolas.emend` (`BUNDLE_ID` in `build.sh`, `AppIdentity.swift` for bare binaries). macOS keeps its settings and its Accessibility permission apart from the released Emend's (`app.inkwell.mac`), so both can be installed on one Mac. Run only one at a time: two would both mark the same text and compete for the shortcuts.
- **Its own data folder**, `~/Library/Application Support/io.github.luigolas.emend`. It never reads or moves the released app's folder (`~/Library/Application Support/Emend`).
- **The same Keychain items** as the released app (`app.inkwell.mac.apikey`, `app.inkwell.mac.vault`), so API keys and the encrypted history carry over. macOS asks once to let this build read them: choose Always Allow.
- **No updates.** `build.sh` leaves the Sparkle feed out of `Info.plist` unless `EMEND_FEED_URL` and `EMEND_FEED_KEY` are set, so Sparkle never starts and Settings has no Updates section. With upstream's feed, Sparkle would offer to install the released Emend over this build.
- **A signing identity made on this Mac** with `scripts/signing_identity.sh create`. It keeps the upstream name, "Inkwell Signing", so the scripts are unchanged, but it is a different certificate from the one upstream's releases are signed with.

To bring in upstream's changes: `git fetch upstream && git merge upstream/main`. The fork is free to change upstream's code where its owner needs it, so expect conflicts in the files it has reworked (`Checker.swift`, `Coordinator.swift`, the menu bar) and resolve them in the fork's favour.

## Requirements

- A Mac with Apple silicon on macOS 15 or later.
- The Command Line Tools (`xcode-select --install`). Xcode is not needed.
- Google Chrome, only to re-render the icons and README images.
- The GitHub CLI (`gh`), only to publish releases.

## Build and run

```bash
./build.sh                  # dist/Emend.app and dist/Emend.dmg (release build)
SKIP_DMG=1 ./build.sh       # the app only, faster
open dist/Emend.app
swift build                 # debug build in .build/debug, for the command-line tools below
```

`build.sh` does the following:

1. It runs `scripts/fetch_llama.sh`. That downloads the pinned llama.cpp framework (version and SHA-256 at the top of the script) into `Vendor/`, which is not committed.
2. It runs `swift build -c release`. SwiftPM also fetches Sparkle, pinned in `Package.swift` and `Package.resolved`.
3. It assembles `dist/Emend.app`: the binary, `llama.framework`, `Sparkle.framework` (without its XPC services, since the app isn't sandboxed), the icons, and an `Info.plist` written by the script. The version comes from `VERSION`, or from `EMEND_VERSION` and `EMEND_BUILD` when they're set.
4. It signs everything inside out (Sparkle's helpers, the frameworks, then the app) with the **Inkwell Signing** identity. If that identity doesn't exist, it signs ad hoc.
5. Unless `SKIP_DMG=1` is set, `scripts/make_dmg.sh` makes `dist/Emend.dmg`: the app and an Applications shortcut on a background (`Resources/dmg-background.tiff`, drawn from `brand/dmg-background.html`). Finder sets the window layout; without Automation permission the image is still made, with a plain window.
6. With `NOTARY_PROFILE` set (and `SIGN_IDENTITY` a Developer ID certificate, `HARDENED=1`), it notarizes and staples the image. This needs an Apple Developer ID and has not been run yet.

**Use the fixed signing identity.** With an ad hoc signature, macOS treats every build as a new app and asks for Accessibility again. Run `scripts/signing_identity.sh create` once on a new Mac, or import your backup of the identity.

After a rebuild, `scripts/install.sh` quits the running copy, puts the new build in `/Applications/Emend.app` and starts it. It refuses to replace an app with another bundle identifier, such as the released Emend. To try a build without installing it: `pkill -x Emend; open dist/Emend.app`.

## Command-line tools

The same binary has a few development modes. Run them from `.build/debug/Emend` or `dist/Emend.app/Contents/MacOS/Emend`; the bundled one is needed where it says so.

| Command | What it does |
|---|---|
| `--selftest` | Runs the built-in tests (rules, suggestions, parsing, settings). Prints `All passed` or the failures. Run it before every commit. |
| `--snapshot DIR` | Renders the main screens to PNG files in DIR: suggestion cards, the Improve panel, the menu, settings panes, onboarding and stats. Run it from the bundled app to get the real icon in the images. |
| `--localtest MODEL_ID` | Downloads a local model if needed (for example `gemma4-e2b`, `llama32-1b`), then runs a grammar check, a rewrite and about 20 realistic next-word cases through both suggestion paths. |
| `EMEND_CHECK_TEXT="…" … --localtest MODEL_ID` | Checks your own text instead and prints the model's raw reply, to see why a suggestion appears. |
| `--evaltest MODEL_ID` | Scores the grammar pipeline on 60 sentences with mistakes and 30 correct ones (`EvalSet.swift`), then next-word suggestions on 26 cases. Use `configured` for the engine set in Settings. Run it after any change to a prompt or a safety check; it exits non-zero under 85% fixed, 95% kept or 80% right. Add `--first-language Spanish` to score the prompt as it is sent when the writer's main language is another one. |
| `--realtest MODEL_ID` | Runs the owner's own sentences (kept out of the repository, in `local/real-sentences.json`), each with the text Grammarly turned it into, through the live `Checker` with the saved settings, one message per request. For each it prints four results: `old` (the filter without `ChatRules.widerFixes`), `filter` (the same reply, wider filter), `new` (what the app shows now, with the first-language prompt) and `style` (the Clarity or tone rewrite accepted too). Use `configured` for the engine set in Settings. `--realtest replay FILE` scores the replies saved in an earlier run's output again without asking a model: use it to see what a filter change does. `--realtest configured --file PATH` runs the sentences in a file instead (one per line, `text => what it should become`, or the text alone when it must stay as it is). |
| `--naturaltest configured --file PATH` | What the app would mark in blue (natural wording) for the sentences in a file, one per line: the grammar pass and the natural-wording pass with the saved settings, the red and blue suggestions for each sentence, and the text with everything accepted. Nothing is scored: read the output. Add `-disabledKinds '<5b5d>'` when Wording is switched off in Settings, and `--chatgpt-model MODEL` to run through the ChatGPT plan. |
| `--aitest` | Runs a check and a rewrite against the AI engine set up in Settings. Cloud engines use your key and cost a little. |
| `EMEND_SPEND_FILE=FILE … --spendtest URL` | Sends one request to an OpenAI-compatible server at URL (a local stand-in is enough) and prints what the cost tracker counted for it. Needs no key and pays nothing. `EMEND_SPEND_FILE` keeps the run out of the real `spend.json`. |
| `--chatgpt login`, `status`, `models`, `test [MODEL]`, `logout` | The ChatGPT plan from the command line: sign in (opens the browser), show whether a sign-in is saved, list the models the account may use, send one invented sentence with and without a reply schema and print the time each took, sign out. Never prints a token. |
| `--chatgpt selftest http://127.0.0.1:PORT` | Runs the sign-in, renewal, model list, requests, the refusals and sign-out against a stand-in service on this Mac (`python3 scripts/chatgpt-standin.py DIR` writes its port to `DIR/port`), with a folder of its own. No browser, no account, nothing sent to OpenAI. |
| `--evaltest configured --chatgpt-model MODEL`, `--realtest … --chatgpt-model MODEL` | The scoring runs through the ChatGPT plan with MODEL, whatever engine Settings name. Needs a saved sign-in. |
| `--snapshot DIR --only-plan` | Only the ChatGPT sign-in states, the cost box with plan use in it, and the Costs pane on three weeks of invented use. Changes no setting and reads no key. |
| `--snapshot DIR --only-wording` | Only the card for a natural-wording suggestion. Changes no setting and reads no key. |
| `--models PROVIDER` | Lists the models a provider offers with your key (`anthropic`, `openai`, `gemini`, `openrouter`, `ollama`). |

To try another model or engine for one run without touching the saved settings, pass the setting as an argument. Settings are stored as JSON inside data values, so the value is the hex of the JSON in angle brackets: `-engine '<226f6e44657669636522>'` is `"onDevice"`. A plain string is ignored without an error.

## Logs and settings

- **Diagnostic log:** `~/Library/Logs/Emend.log`. It records the app in front, the field type, issue counts and underline positions. It must never contain the user's text.
- **Settings:** `defaults read io.github.luigolas.emend`. Values are JSON-encoded, so string values appear as hex bytes.
- **Data:** `~/Library/Application Support/io.github.luigolas.emend`, holding `Models/` (downloaded GGUF files), `stats.json`, `spend.json` (what the cloud model cost per day and kind of request; amounts and counts only) and `chatgpt/` (the ChatGPT sign-in: tokens, the client ID OpenAI issued this app, and a made-up ID for this Mac; never to be committed, copied or logged).
- **API keys:** login Keychain, service `app.inkwell.mac.apikey`, one item per provider (shared with the released app).

## How the code fits together

All sources are in `Sources/Emend`.

| File | Role |
|---|---|
| `EmendApp.swift` | App start-up, the command-line modes, the Settings and onboarding windows, and the Dock icon while a window is open. |
| `Coordinator.swift` | The heart. Polls the focused text field four times a second through Accessibility, feeds the text to the checker and the autocomplete, lays out underlines, and handles hover, accept, fix all and undo. |
| `AX.swift` | Accessibility helpers: focused element, value, selection, word bounds, secure-field and search-field detection, and the Chromium/Electron switches. |
| `Checker.swift` | Splits text into sentences and caches AI results per sentence. The grammar pass (`CorrectPrompt`) asks the model for each sentence corrected, diffs it into fixes and applies the safety checks; the optional style pass (`CheckPrompt`) adds clarity and tone rewrites. Merges spelling, local rules, punctuation rules and AI fixes, skips quoted email text, and remembers accepted fixes so a fixed sentence isn't checked again. |
| `EditorPanel.swift` | The editor window for text Emend can't mark in place, and `GrammarService`, which checks a whole text in one go. |
| `Vault.swift` | Encrypted local files (AES-GCM, key in the Keychain) for the opt-in fix history and writing memory; the fix topics; read aloud. |
| `EvalSet.swift` | The sentences and cases with known answers behind `--evaltest`. |
| `RealSet.swift` | `--realtest`: runs the owner's sentences (read from `local/real-sentences.json`, which is not committed) through the live checker and compares with Grammarly's answers. |
| `Natural.swift` | The blue suggestions (`NaturalPrompt`): a third request, after the grammar pass, asks for each sentence as a native speaker would write it; what differs is cut into phrases of kind `clarity` (shown as "Wording"), at most three a sentence, never punctuation, capitals, contractions, numbers, links or a word of the writer's other language. Switched on with Settings → "Suggest more natural wording" and Wording under What to check (`Checker.asksNatural`). A suggestion that touches a marked mistake is held back until the mistake is dealt with (`Checker.recompute`). Also `--naturaltest`. |
| `ChatRules.swift` | Rules for chat writing, checked against Grammarly. Casual openers ("ok", "nah") keep their small letter. A name the spell checker would cut in two is left to the AI. `widerFixes` lets the grammar pass keep corrections its filter used to drop ("said me" → "told me"), refuses a reply that changes a number, adds a phrase, cuts a name down or swaps a word for its opposite, and gives a fix on a sentence's first word its capital. A short message is placed in one of the writer's two languages (main and second). The grammar prompt is told the writer's first language when the text is in another one. In a message in the writer's main language, a fix that translates a word of their other language is dropped (`translatesBorrowedWord`), and the prompt is told the words are mixed in on purpose. |
| `WebText.swift` | Where words are on screen in web-based fields (Chrome, and Electron apps such as Claude, Slack, Codex), whose text area doesn't answer for a range itself: asks the pieces of text inside the field, then text markers. Used by `Coordinator.layout()` when the field gives no position, so those apps get underlines and not only the count badge. Logs one `web text:` line per look at a field. |
| `Spend.swift` | AI cost. Reads the token counts, and with OpenRouter the amount charged, from every reply of a paid service (`Spend.record`, called by the clients in `AIEngine.swift`), keeps daily totals by kind of request, service and model in `spend.json` (with the time the requests took), and shows this month's total next to the menu bar icon and in the panel. `SpendBook.report` takes a period apart for the Costs pane and `csv()` exports everything kept. Requests made by `--evaltest` and the other test modes are counted as test runs. |
| `CostsView.swift` | Settings → Costs: for a chosen period, what was charged, how many requests there were and how many the plan paid for; this month against a yardstick the owner sets (`costYardstick`); a chart by day; tables by kind of request and by service and model; and the CSV export. |
| `ChatGPTPlan.swift` | Checking with the owner's ChatGPT plan, by OpenAI's documented route for open-source apps that run on the user's machine (developers.openai.com/siwc/token-sharing-open-source): the browser sign-in with a one-request listener on 127.0.0.1 (`Loopback`), the check of the ID token, token renewal, the model list, and `ChatGPTClient`, which sends to `api.openai.com/v1/responses` and reads the streamed reply (`ResponseStream`). It never calls ChatGPT's own backend addresses and never reads another tool's sign-in. Tokens are in `chatgpt/credentials.json`, readable by the owner only, and are never logged. Plan requests go through `Spend.record` marked as plan use: counted and valued at list price, not charged. `PlanWithFallback` hands a request to a pay-per-token key the owner has saved when the plan can't answer (usage limit, sign-in gone, service down; never for a request the service called wrong), rests the plan for a while, and says so in the cost panel (`PlanFallback.notice`). Settings → AI Engine has the switch (`planFallback`, on by default). |
| `ChatGPTSettings.swift` | The ChatGPT plan in Settings → AI Engine: `ChatGPTAccount` (what is on screen: signed out, waiting for the browser, signed in) and `ChatGPTSection` (the Continue with ChatGPT button, who is signed in, Manage usage, sign out, the one-time notice). |
| `Rules.swift` | Instant offline English rules: doubled words, a/an, confused words, spacing, intro commas, wordy phrases. |
| `Autocomplete.swift` | Next-word suggestions. With local models it continues the text directly and scores each word by probability; with cloud and Apple models it uses an instruction prompt. Also handles macOS word completions, the Tab, → and Esc key tap, and accepting. |
| `LlamaEngine.swift` | llama.cpp wrapper: loading models, chat formatting, grammar-constrained JSON, plain continuation with token healing, and reusing the prompt prefix between requests. |
| `AIEngine.swift` | Clients for Anthropic, OpenAI-compatible APIs (OpenAI, OpenRouter, Ollama), Gemini and Apple's on-device model. |
| `LocalModels.swift`, `LocalModelsView.swift` | The model catalog, downloads from Hugging Face, the memory-based recommendation, and the list UI. |
| `Replacer.swift` | Puts text into the other app: Accessibility first, then typed key presses for short text, then a paste marked transient so clipboard managers skip it. |
| `ChatPanel.swift` | The Improve selected text panel (⌥ Space). |
| `SuggestionCard.swift` | The hover card and its controller, which stays open while its ••• menu is in use. |
| `Overlay.swift` | Transparent click-through windows that draw the underlines and the gray suggestion text. |
| `MenuBar.swift`, `StatusMenu.swift` | The menu bar panel and the status item. |
| `SettingsView.swift`, `Settings.swift` | Settings UI and storage (`AppSettings`), including the shortcut recorder. |
| `Hotkey.swift` | The global shortcut (Carbon), and warnings when another app may hold it. |
| `AppUpdater.swift` | Sparkle updates. |
| `Onboarding.swift`, `Stats.swift`, `StatsView.swift`, `Models.swift`, `Log.swift`, `Keychain.swift`, `Loc.swift` | Onboarding, writing stats, shared types and theme, the log, Keychain access, and a small `@State` replacement. |
| `SelfTest.swift`, `Snapshot.swift` | `--selftest`, `--localtest`, `--aitest` and `--snapshot`. |

### Things to know

- **No `@State` in SwiftUI views.** The Command Line Tools have no SwiftUI macro plugin, so `@State` doesn't compile. Use `@Loc` (in `Loc.swift`) or an `ObservableObject` held with `@StateObject`.
- **Published state in the 4×-a-second loop.** In `Coordinator.tick()`, only assign a `@Published` property when the value really changes. Otherwise every view redraws four times a second and idle CPU rises from under 1% to about 6%.
- **The log never gets user text.** Log kinds, counts and positions only.
- **Small local models.** Llama 3.2 1B is too small for grammar checks and invents mistakes. Gemma 4 E2B is the recommended minimum. Next-word suggestions work well even with 1B.
- **Shortcut clashes.** macOS gives a global shortcut to whichever app registered it first and doesn't tell the other. `Hotkey.knownOptionSpaceApps` lists apps that commonly use ⌥ Space.

## Brand assets

- `brand/app-icon.svg` is the master icon. `brand/glyph-*.svg` are the glyphs, and `glyph-menubar.svg` is the menu bar template.
- `scripts/make_icons.sh` renders `Resources/AppIcon.icns`, `Resources/MenuIcon*.png` and `brand/app-icon-1024.png` with headless Chrome.
- `brand/brand-guide.html` covers colours, type, voice and usage.
- The website is `site/` (one static page, with assets copied from `images/`). `scripts/deploy_site.sh` publishes it to the `gh-pages` branch, which GitHub Pages serves at https://jaiedsabid.github.io/Emend/.
- README images live in `images/`. The banner and hero image were rendered from HTML with headless Chrome; the other screenshots come from `--snapshot`.
