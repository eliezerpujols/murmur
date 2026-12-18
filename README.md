<p align="center">
  <img src="Icon/icon-1024.png" width="160" alt="Murmur icon">
</p>

<h1 align="center">Murmur</h1>

<p align="center">Dictation for macOS. Press a key, talk, press it again: your words land in whatever text field you're typing in.</p>

---

Murmur is a small menu bar app. It transcribes your speech **on your Mac** with Apple's built-in speech model. It can then polish the text with the **Claude Code** or **Codex** CLI you already have installed and signed in. No API keys, no cloud speech service, no subscription.

## What it does

- **Tap right ⌥ (Option)** to start recording, and tap it again to stop. No need to hold it. You can also hover over the pill and click its stop button.
- **⌃⌥Space** does the same, as a fallback.
- You can change both shortcuts in Settings (see [Settings](#settings)).
- While you talk, a small black pill at the bottom of the screen shows a live waveform. It shows a spinner while Murmur works on the text.
- When it's done:
  - **If a text field is focused,** the text is pasted into it. Your clipboard is restored right after.
  - **If nothing editable is focused,** the text is copied to the clipboard and the pill says **Copied**.
- **Menu bar menu:** Start/Stop Dictation, your 5 latest dictations (click one to copy it), and a **History** submenu with the last 7 days grouped by day. Hold ⌥ to turn an entry into Delete.
- **Cleanup (optional):** removes filler words ("um", "uh", "like") and false starts, fixes punctuation, and applies spoken corrections ("at 3, no, at 4" becomes "at 4"). It never answers or acts on what you said.

## Requirements

- **macOS 26 (Tahoe) or later.** Murmur uses `SpeechAnalyzer`/`SpeechTranscriber`, which are new in macOS 26.
- **Xcode 26 or the Swift 6.2+ toolchain** to build it.
- Optional, for cleanup:
  - [Claude Code](https://docs.claude.com/en/docs/claude-code), signed in (`claude` in `~/.local/bin`, `/opt/homebrew/bin` or `/usr/local/bin`)
  - [Codex CLI](https://github.com/openai/codex), signed in (`codex` in the same places)

## Build and run

```sh
git clone https://github.com/eliezerpujols/murmur.git
cd murmur
./build.sh
```

`build.sh` does the following:

1. Compiles a release build with Swift Package Manager.
2. Wraps it into `Murmur.app`.
3. Signs it with your **Apple Development** certificate, if you have one, or ad-hoc otherwise.
4. Installs it to `~/Applications/Murmur.app` and launches it.

Run it again after any code change. It stops the running copy first.

To start Murmur automatically, turn on **Open at login** in Settings (menu bar icon → Settings…).

## Permissions

macOS asks for these the first time you use Murmur:

| Permission | Why | Without it |
|---|---|---|
| **Microphone** | To hear you while the key is held. The mic is only on while you're dictating. | Nothing works. |
| **Accessibility** (System Settings → Privacy & Security → Accessibility) | To detect the right ⌥ key system-wide, to check whether the focused element is a text field, and to paste with a simulated ⌘V. | Only ⌃⌥Space works, and text always goes to the clipboard instead of being pasted. |

The first time you use it, macOS also downloads the on-device speech model for your language (a one-time download that Apple manages).

> **Signing tip:** macOS ties permissions to the app's code signature. With an Apple Development certificate, permissions survive rebuilds. With ad-hoc signing (no certificate), you may have to re-enable Accessibility after each rebuild: remove Murmur from the list and add it again.

## Settings

Menu bar icon → **Settings…** opens a standard macOS settings window:

- **Shortcut**
  - **Key:** a modifier tapped on its own: right ⌥ (default), right ⌘, right ⌃, right ⇧, fn/🌐, or none. If you use fn, set System Settings → Keyboard → "Press 🌐 key to" to **Do Nothing**.
  - **Combination:** ⌃⌥Space by default. Click it, then press the new combination; Esc stops listening. It needs ⌘, ⌃ or ⌥, or an F-key. The ⓧ button removes it.
  - At least one of the two always stays on.
- **Transcript → Clean up with:** Off (raw transcript, the fastest), Claude Haiku (about 2 seconds, the default) or Codex (about 8 seconds).
- **General:** Open at login, Grant Access for Accessibility (shown only while the permission is missing), and Clear History (asks first).

If the chosen CLI isn't installed, fails or takes too long, Murmur pastes the raw transcript instead.

## How it works

```
 press ─► mic on ─► SpeechAnalyzer (on-device) ─► press again ─► final text
                                                                      │
                           claude -p / codex exec (optional) ◄────────┘
                                       │
            focused element is a text field? ── yes ─► paste (⌘V), restore clipboard
                                       └─────── no ──► copy to clipboard, show "Copied"
```

| File | What it does |
|---|---|
| `Hotkeys.swift` | Watches modifier keys system-wide for the single key tapped on its own. It tells right and left keys apart using the device-specific modifier bits. The single key fires on release, and only after a quick tap (under 0.6 s) with no other key or click in between, so ⌥E or ⌘-click never start a recording. The key combination is registered as a regular hotkey and fires on press. Each trigger toggles: the first starts recording, the next stops it. |
| `Shortcut.swift` | The shortcut settings, saved in UserDefaults. |
| `Settings.swift` | The settings window, including the key-combination recorder. |
| `Transcriber.swift` | Starts `AVAudioEngine` and converts each chunk of mic audio to the format the speech model wants (16 kHz mono). It streams the audio into `SpeechAnalyzer` with a `SpeechTranscriber`. The mic starts before the analyzer, so your first words aren't lost. It also reports loudness for the waveform. |
| `Cleanup.swift` | Runs `claude -p --model haiku` or `codex exec` in the background, with strict instructions to clean up and never respond. Your MCP servers, hooks, tools and settings are turned off for this call to keep it fast. Short dictations (two words or fewer) skip cleanup. |
| `Inserter.swift` | Asks the Accessibility API what's focused in the frontmost app: a text field or area, web content you can type into, or an Electron app (which it asks to expose its UI). Terminals always count as typeable. To paste, it saves your clipboard, puts the text on it, sends ⌘V, then restores the clipboard. It also marks the text as transient so clipboard managers skip it. |
| `Overlay.swift` | The floating pill: a click-through window on every desktop, bottom center of the screen your mouse is on. |
| `History.swift` | The 7-day history, saved to `~/Library/Application Support/Murmur/history.json`. |
| `App.swift` | Toggles between states on each shortcut press (idle → recording → processing), builds the menu bar menu (rebuilt each time it opens), applies setting changes, and refuses to run a second copy, which would paste everything twice. |
| `Icon/fit.swift` | Fits icon artwork to the exact macOS rounded-square shape, so macOS 26 shows it full size instead of shrinking it into a gray tile: `swift Icon/fit.swift artwork.png Icon/icon-1024.png`. |

## Privacy

- Speech recognition runs entirely on your Mac.
- If you turn cleanup on, the **text** of your transcript (never audio) goes to Anthropic or OpenAI through your own signed-in `claude` or `codex` CLI.
- History stays on your Mac and is deleted after 7 days. **Clear History…** (in the History submenu or Settings) deletes it immediately.

## Troubleshooting

- **Text is pasted twice:** two copies of Murmur are running (for example, one opened from a build folder). Quit both and open `~/Applications/Murmur.app`. Current versions refuse to run twice.
- **Right ⌥ does nothing:** Accessibility isn't granted, or it was granted to an older build. Toggle Murmur off and on in Privacy & Security → Accessibility.
- **It copies instead of pasting in an app:** that app doesn't report its text field to the Accessibility API. Add its bundle ID to `Inserter.terminals` to always paste there.
- **The menu bar icon is missing:** on Macs with a notch, macOS hides icons that don't fit. ⌘-drag other icons out of the way.

## Credits

Menu icons are from [Hugeicons](https://hugeicons.com) (stroke rounded, free set, MIT license), in `Resources/MenuIcons`.
