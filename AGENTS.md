# Emend (personal fork)

A macOS menu bar app that checks grammar in any app's text field through the Accessibility API, with AI rewrites and next-word suggestions. This is a personal fork of [jaiedsabid/Emend](https://github.com/jaiedsabid/Emend) (the `upstream` remote), used as its owner's daily writing tool and being grown toward a Grammarly-like experience.

Read [docs/development.md](docs/development.md) first: it has the file-by-file map of `Sources/Emend`, the command-line modes, and where settings, data and logs live.

## Build and test

Swift Package Manager with the Command Line Tools only. There is no Xcode project.

```bash
swift build                                    # debug build, for the checks below
.build/debug/Emend --selftest                  # must print "All passed" before any commit
SKIP_DMG=1 ./build.sh && scripts/install.sh    # release build, installed to /Applications and restarted
```

- Tests live inside the binary: add checks to `SelfTest.swift`, not a separate test target.
- After changing a prompt or one of the safety checks in `Checker.swift`, also run `--evaltest configured` from the installed app (`/Applications/Emend.app/Contents/MacOS/Emend`). It uses the owner's AI engine and, with a cloud engine, costs a little.
- Only the installed, signed app has Accessibility permission. A bare `.build` binary can run the command-line modes but can't read other apps' text.

## Rules that aren't obvious from the code

- **No `@State` in SwiftUI views.** The Command Line Tools have no SwiftUI macro plugin, so it doesn't compile. Use `@Loc` (`Loc.swift`) or an `ObservableObject` held with `@StateObject`.
- **`Coordinator.tick()` runs four times a second.** Assign a `@Published` property there only when its value really changes, or every view redraws on each tick and idle CPU climbs.
- **The log never holds the user's text.** `Log.write` gets kinds, counts and positions only.
- **The grammar pass must not rewrite.** A fix is a correction of a real mistake: never a synonym swap, never a rephrasing. Sentence rewrites belong to the separate, optional style pass.
- **Suggestions never invent facts** (names, numbers, dates) and only show when the model is confident.

## Fork identity: leave it as it is

Details are in the "This fork" section of `docs/development.md`. In short:

- The bundle identifier is `io.github.luigolas.emend` (`build.sh`, and `AppIdentity.swift` for bare binaries). Changing it, or the "Inkwell Signing" identity builds are signed with, makes macOS forget the Accessibility permission and the settings.
- The Keychain service names stay `app.inkwell.mac.apikey` and `app.inkwell.mac.vault`: the owner's API key and history encryption key are stored under them.
- The ChatGPT plan is used only through OpenAI's documented sign-in for open-source apps (`ChatGPTPlan.swift`). Never call ChatGPT's backend addresses, and never read another tool's saved sign-in (Codex, opencode).
- Updates are off. Don't put a Sparkle feed back into `build.sh`: with upstream's feed the released app would install over this one.
- `scripts/release.sh`, `scripts/appcast.py`, `scripts/deploy_site.sh`, `site/` and `brand/` are upstream's release and website machinery. They aren't used here; leave them alone unless asked.

## Where this fork is going

This is the owner's own tool, shaped for how they write: short chat messages, in English and Spanish, by a Spanish speaker. Grammarly Desktop is the reference for how it should feel: hover a marked phrase, see the small change, one click to accept.

- **Change what needs changing.** Upstream's code can be rewritten, renamed or removed when that serves the owner. Being easy to merge with upstream is no longer a goal that limits a change. Upstream can still be merged (`git fetch upstream && git merge upstream/main`), and a conflict there is an accepted cost. Don't reformat or move code for no reason, though: that is churn here as anywhere.
- **Red is for real mistakes, blue is for better wording.** The grammar pass stays strict (see the rule above). The blue suggestions (`Natural.swift`, shown as "Wording") make a sentence sound more natural and native without changing what it says, a phrase at a time and never as a whole-sentence rewrite. They keep the writer's voice: casual stays casual, and words of their other language mixed into a message stay. After changing that prompt or its filters, read a `--naturaltest` run on invented sentences: there is no score for wording.
- **Cost stays visible.** Every paid request is counted in `Spend.swift` and shown in the menu bar. A new client, or a new kind of request, must report its usage through `Spend.record`, with the service and model that answered, so that Settings → Costs can show it. Requests on the owner's ChatGPT plan are reported too, marked as plan use: they are counted and valued at list price, and not added to the cost. The yardstick is the price of a Grammarly subscription: a change that raises the monthly cost needs to say by how much.
- **The owner's own sentences are private.** They live in `local/`, which git ignores; the fork on GitHub is public. Tests and commit messages use invented sentences.
