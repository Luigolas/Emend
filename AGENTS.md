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
- Updates are off. Don't put a Sparkle feed back into `build.sh`: with upstream's feed the released app would install over this one.
- `scripts/release.sh`, `scripts/appcast.py`, `scripts/deploy_site.sh`, `site/` and `brand/` are upstream's release and website machinery. They aren't used here; leave them alone unless asked.

## Staying mergeable with upstream

Upstream is active, and its changes are brought in with `git fetch upstream && git merge upstream/main`. Prefer new files and small, local edits over reformatting or moving upstream's code, so those merges stay easy.
