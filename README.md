> **A personal fork** of [jaiedsabid/Emend](https://github.com/jaiedsabid/Emend). Builds from this repository have their own identity and don't update themselves; see [docs/development.md](docs/development.md#this-fork). The rest of this page describes the original app, and its download links point there.

<p align="center">
  <img src="images/banner.png" alt="Emend: grammar fixes, rewrites and next-word suggestions in every Mac app" width="100%">
</p>

<p align="center">
  <a href="https://github.com/jaiedsabid/Emend/releases/latest"><img src="images/download-macos-badge.svg" alt="Download for macOS" width="132" height="40"></a>
  <br>
  <sub>Free and open source · macOS 15 or later · Apple silicon · <a href="https://jaiedsabid.github.io/Emend/">Website</a></sub>
</p>

<p align="center">
  <a href="https://github.com/jaiedsabid/Emend/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/jaiedsabid/Emend?label=release&color=3446E0"></a>
  <img alt="macOS 15 or later" src="https://img.shields.io/badge/macOS-15%2B-lightgrey">
  <img alt="Apple silicon" src="https://img.shields.io/badge/Apple%20silicon-M1%20and%20later-lightgrey">
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-lightgrey"></a>
</p>

<p align="center">
  <a href="images/hero.png"><img src="images/hero.png" alt="Emend underlining mistakes in an email, with its suggestion card and menu bar panel" width="100%"></a>
</p>

## Why Emend

You write in a dozen apps a day. Emend checks all of them from the menu bar, fixes what's wrong in place, and helps you say it better, without sending your writing anywhere you didn't choose.

- ✅ **Works where you write.** Mail, Slack, Notes, Messages, browsers, Google Docs, Notion, Discord and most other Mac apps, plus an editor window for the few that hide their text.
- ✅ **Fixes in place.** Hover an underline, press **Tab**, and the sentence is fixed right in the app. Undo is one click away.
- ✅ **Marks mistakes, not opinions.** A correct word is never swapped for a synonym, and a sentence you fixed isn't flagged again.
- ✅ **Rewrite anything.** Select text, press **⌥ Space**, and ask for any change: shorter, friendlier, more professional, translated, another word, or a reply.
- ✅ **Finishes your sentences.** Gray next-word suggestions you accept with **Tab**, shown only when Emend is sure, and able to fit the message you're replying to.
- ✅ **41 languages** in 63 regional varieties.
- ✅ **Your AI, your choice.** A free local model that runs on your Mac, Apple's on-device model, or your own key for Claude, OpenAI, Gemini, OpenRouter or Ollama.
- ✅ **Private by design.** No account, no analytics, no tracking. Spelling works offline, password fields are never read, and with a local model nothing you write leaves your Mac.
- ✅ **Native and light.** A small Swift app that sits in the menu bar.
- ✅ **Free and open source.** MIT licensed.

## Underlines that explain themselves

Mistakes get a line under them as you type. Hover to see the fix, why it's better, and the words around it.

- **Red wavy line:** spelling or grammar.
- **Blue line:** a sentence that could be clearer or shorter (optional, off by default).
- **Purple dashed line:** a sentence that doesn't fit your tone (optional).

<p align="center">
  <a href="images/card-word.png"><img src="images/card-word.png" alt="The suggestion card showing a whole sentence with two fixes, Accept all, This one and Ignore" width="420"></a>
  <br><br>
  <a href="images/card-sentence.png"><img src="images/card-sentence.png" alt="A clarity suggestion that rewrites a wordy sentence" width="360"></a>
</p>

The card shows the whole sentence with every fix in it. Press **Tab** to accept (all the fixes in the sentence, or pick "This one"), **Esc** to ignore, and **Explain** to see why. There's also **Fix all** for the whole field, **Add to dictionary**, and a **•••** menu to turn off a kind of suggestion. In a reply, the quoted email below your text isn't checked. Spelling, a/an, doubled words, commonly confused words, spacing and wordy phrases are caught instantly, even without AI.

## Improve selected text

Select text in any app and press **⌥ Space** (you can change the shortcut). Ask for what you want in your own words, refine it as many times as you like, then press **Accept** to put it back where it was.

<p align="center">
  <a href="images/chat.png"><img src="images/chat.png" alt="The Improve panel turning a casual message into a professional one" width="480"></a>
</p>

- One-click actions: **Fix grammar**, **Shorter**, **Longer**, **Simpler**, **Friendlier**, **Professional**, **Confident**.
- **Translate** into any of 41 languages, or **Draft a reply** to a message you selected.
- **Synonyms on selection:** select a single word in any app and a card offers other words grouped by meaning. Click one to swap it in.
- **Alternatives** for a selected word or short phrase: pick another way to say it.

<p align="center">
  <a href="images/chat-alternatives.png"><img src="images/chat-alternatives.png" alt="Alternatives for the words very happy, shown as chips to pick from" width="480"></a>
</p>

- **Refresh** for a different version, **Discard** to close without changes.
- Save your own prompts as chips, give every app or each app standing instructions, and have a result read aloud.
- **Snippets:** type a short code such as `;sig` in any app and Tab swaps in your saved text.
- With nothing selected, it writes new text at the cursor.

## Next-word suggestions

As you type, Emend suggests the next few words in gray. Press **Tab** to accept, **→** to take one word, **Esc** to dismiss; you can change what each key takes. Suggestions only show when they're very likely, never invent names, numbers or dates, and match the way you write in that app, whether that's an email or a chat message.

<p align="center">
  <a href="images/ghost-dark.png"><img src="images/ghost-dark.png" alt="A gray next-word suggestion in dark mode" width="560"></a>
  <br>
  <a href="images/ghost-light.png"><img src="images/ghost-light.png" alt="A gray next-word suggestion in light mode" width="560"></a>
</p>

Choose the longest suggestion, from 1 to 15 words. With a local model, Emend reads the model's own confidence for every word and stops where it's unsure.

More that suggestions can do, each a switch in Settings → Writing:

- **Fit the conversation:** read the message you're replying to, so the suggestion answers it.
- **Fix the word you just misspelled:** after a misspelled word, the suggestion is its right spelling.
- **My other language:** type a word in your other language mid-sentence ("pass me the *cuchara*") and get it in the language you're writing.
- **Learn how I write:** remember your finished sentences, encrypted on your Mac, so suggestions sound like you.
- **Snippets, file paths and the clipboard:** expand `;sig` into saved text, finish a path after `~/`, or let suggestions see what you copied.
- **Your keys:** choose what Tab and → take, and add Left Shift, Option, Control, Return, Space or your own shortcut.

## The editor, for apps that hide their text

A few apps don't let Emend read or change their text in place. Press **⌃⌥ Space** to open the editor with your selection (or the whole field), fix everything there, and press **⌘↩** to put it back.

<p align="center">
  <a href="images/editor.png"><img src="images/editor.png" alt="The editor window listing three suggestions with Accept buttons and Fix all" width="520"></a>
</p>

Prefer clicking? Turn on the **Emend button** (Settings → General) for a small button in the corner of the field you're typing in: rewrite, translate or open the editor from its menu.

## Tones and languages

Pick a default tone (Natural, Casual, Professional, Friendly, Confident, Academic or Concise), make your own like *"Warm but brief"*, and set a different tone for each app: casual in Slack, professional in Mail. Emend checks 41 languages in 63 regional varieties (Swiss German, Canadian French, Mexican Spanish and more) and can detect the one you're writing in. Spelling is checked where macOS has a dictionary; grammar is checked by your AI in all of them, most accurately in English.

<p align="center">
  <a href="images/settings-writing.png"><img src="images/settings-writing.png" alt="Writing settings with language detection and tone choices" width="100%"></a>
</p>

## The menu bar

Everything you change often is one click away: turn Emend off everywhere, pause it for 30 minutes, an hour or until tomorrow, switch it off for the current app or website, change the tone there, and see today's numbers.

<p align="center">
  <a href="images/menu.png"><img src="images/menu.png" alt="The menu bar panel in dark mode" width="300"></a>
  &nbsp;&nbsp;
  <a href="images/menu-light.png"><img src="images/menu-light.png" alt="The menu bar panel in light mode" width="300"></a>
</p>

## Writing stats

Words written, fixes accepted by topic, rewrites, the mistakes you repeat and where you write most, for today, 7 days or 30 days. Turn on the fix history to search what you fixed and to practise with questions made from your own mistakes. Everything stays on your Mac.

<p align="center">
  <a href="images/stats.png"><img src="images/stats.png" alt="Writing stats: words per day, fixes by type and by topic, and the mistakes you repeat" width="560"></a>
</p>

## Choose your AI

Spelling and the instant checks work with no AI at all. For grammar, clarity, rewrites and suggestions, pick one:

| Engine | Cost | Where your text goes |
|---|---|---|
| **Local model** (Gemma 4, Qwen 3.5, Llama 3.x, or any GGUF from Hugging Face) | Free | Nowhere. Runs on your Mac with the bundled llama.cpp. Emend recommends a model for your Mac's memory. |
| **Apple on-device** (macOS 26 with Apple Intelligence) | Free | Nowhere. |
| **Ollama** | Free | Nowhere, if Ollama runs on your Mac. |
| **Anthropic, OpenAI, Google Gemini, OpenRouter** | Your own API key | To the provider you chose, under their terms. Keys are stored in the macOS Keychain. |

Pick a local model of about 2 GB or more for grammar (Emend recommends one for your Mac); smaller ones only do next-word suggestions. With several models downloaded you can give suggestions, rewrites and explanations a model each, and keep suggestions on a local model even when a cloud AI does the checks.

## Install

**Requirements:** a Mac with Apple silicon (M1 or later) running macOS 15 (Sequoia) or later.

1. Download `Emend-<version>.dmg` from the [latest release](https://github.com/jaiedsabid/Emend/releases/latest).
2. Open it and drag **Emend** to **Applications**.
3. Open Emend. It lives in your menu bar.
4. macOS may say it can't verify the app, because releases are not yet notarized by Apple. You confirm once:
   - **macOS 15 (Sequoia) or later:** double-click Emend and click **Done**. Then open **System Settings → Privacy & Security**, scroll to **Security**, click **Open Anyway** next to "Emend was blocked", and confirm with your password or Touch ID.
   - **Any version, from Terminal:** `xattr -dr com.apple.quarantine /Applications/Emend.app`
5. The welcome window walks you through allowing Emend under **System Settings → Privacy & Security → Accessibility**. That is what lets it read the field you're typing in and apply fixes.
6. Pick an AI in **Settings → AI Engine**. The local model Emend recommends is a good start.

**Don't see the menu bar icon?** On a MacBook with a notch, macOS hides menu bar icons when the app in front has a long menu row. Open Emend again from Applications or Spotlight to bring up its settings, or switch to an app with fewer menus.

### Updates

Emend checks for a new version once a day and asks before installing anything. To check now, open **Settings → General → Check for Updates…**; you can also switch automatic checks off there. Updates are signed, and Emend verifies the signature before installing. Your settings, dictionary and models are kept, and so is the Accessibility permission.

Emend was called Inkwell up to version 0.3.0. If you have Inkwell, the update renames it for you and keeps everything.

### Uninstall

Quit Emend from its menu, drag it from Applications to the Trash, and if you like remove its data: `~/Library/Application Support/Emend` (downloaded models and stats), `~/Library/Preferences/app.inkwell.mac.plist` and `~/Library/Logs/Emend.log`. API keys are in Keychain Access under "app.inkwell.mac.apikey".

## Privacy

- Emend reads the text field you're typing in through the macOS Accessibility API. **Password fields are never read**, and password managers and terminals are switched off by default. You can switch Emend off for any app or website.
- Spelling and the instant checks run offline. With a local model, Apple's on-device model or a local Ollama, nothing you write leaves your Mac.
- With a cloud provider, the sentences being checked or rewritten are sent to that provider with your key, and nothing else.
- No analytics, no crash reporting, no account, no ads. The only other network use is downloading a model from Hugging Face when you ask for one, and the update check: once a day, a request for the update feed on GitHub (switch it off in Settings → General).
- Settings, your dictionary and writing stats (counts, plus the short "wrong → right" pairs you fixed) stay in your user folder. API keys are kept in the Keychain.
- Three features that read more are **off until you turn them on**: the fix history and "Learn how I write" (both kept encrypted on your Mac, and deleted when you turn them off), and using the conversation on screen or the clipboard for suggestions. With a local model none of that leaves your Mac; with a cloud AI the context is sent with your text.
- Accepting a fix doesn't go through your clipboard, so clipboard managers don't fill up with Emend's edits.

## Build from source

Needs only the Command Line Tools (no Xcode) on macOS 15 or later. `build.sh` downloads the pinned llama.cpp framework (checked by SHA-256) into `Vendor/` the first time.

```bash
./build.sh                       # dist/Emend.app and dist/Emend.dmg
SKIP_DMG=1 ./build.sh            # the app only
.build/release/Emend --selftest
.build/release/Emend --evaltest gemma4-e2b                 # scores grammar fixes and suggestions on sentences with known answers
.build/debug/Emend --snapshot /tmp/emend-shots           # renders the main screens to PNG
dist/Emend.app/Contents/MacOS/Emend --localtest gemma4-e2b   # downloads a model and runs checks and suggestions
```

Run `scripts/signing_identity.sh create` once so every build has the same signature; otherwise macOS asks for Accessibility again after each build. More in [docs/development.md](docs/development.md). Releases are made with `scripts/release.sh` (see [CHANGELOG.md](CHANGELOG.md)): it builds the DMG, signs it for [Sparkle](https://sparkle-project.org) with the update key in the Keychain, and attaches `appcast.xml` to the GitHub release, where the app looks for updates.

## Support

- **Something wrong?** [Open an issue](https://github.com/jaiedsabid/Emend/issues/new/choose) with your Emend and macOS versions and the app you were writing in.
- **Idea?** Open an issue too. Requests are read and answered.
- **Security or privacy problem?** Email instead of opening a public issue. See [SECURITY.md](SECURITY.md).
- Pull requests are welcome. For anything big, open an issue first so we can agree on the approach.

---

<p align="center"><sub>© 2026 Emend · <a href="LICENSE">MIT License</a></sub></p>
