# Voice

Local voice for the Mac, built around Claude Code. Everything runs on your Mac: no audio
and no text leave it.

- **Claude speaks its replies.** When a Claude Code turn ends, Voice reads Claude's final
  reply aloud, in full, with a natural local voice (Kokoro). It also speaks when Claude asks
  you a question, when a permission request has been waiting, and when a turn fails. Each
  project gets its own voice, so you can tell projects apart by ear.
- **Dictate into any app.** Hold left Control, speak, release. The words are typed at the
  cursor as you speak, in whatever app is in front. It uses Apple's on-device speech
  recognition.

It is one small menu bar app. The icon shows what it is doing: ready, listening, speaking.

## Requirements

- macOS 26 or later, on Apple silicon
- Xcode Command Line Tools (`xcode-select --install`); full Xcode is not needed
- [uv](https://docs.astral.sh/uv/) (`brew install uv`), for the speech worker's Python
- Claude Code, for the spoken replies
- About 500 MB of disk: the Kokoro model (350 MB) and its Python environment

## Install

```sh
git clone <this repository> voice && cd voice/app

./setup-signing.sh     # once: a local signing identity (asks for your password once)
./build.sh             # builds, installs ~/Applications/Voice.app, starts it
```

`build.sh` also installs the speech worker and downloads the Kokoro model into
`~/Library/Application Support/Voice/` on the first run. Run it again after any change; it
replaces the app and restarts it.

**Why the signing step:** macOS remembers the permissions below per app signature. With the
local identity they are granted once and survive every rebuild.

### Permissions

On first launch macOS asks for three. If a prompt is missed, the Voice menu lists what is
missing, with a button for each.

| Permission | Used for |
|---|---|
| Microphone | hearing you, only while you hold the key |
| Input Monitoring | noticing left Control being held |
| Accessibility | typing the text into the app in front |

Speech needs none of them.

### Connect Claude Code

Add these hooks to `~/.claude/settings.json` (merge them into an existing `"hooks"` object
if you have one). They cover every project.

```json
"hooks": {
  "Stop": [
    { "hooks": [ { "type": "command", "command": "\"$HOME/Applications/Voice.app/Contents/MacOS/Voice\" --hook", "timeout": 5 } ] }
  ],
  "StopFailure": [
    { "hooks": [ { "type": "command", "command": "\"$HOME/Applications/Voice.app/Contents/MacOS/Voice\" --hook", "timeout": 5 } ] }
  ],
  "PreToolUse": [
    { "matcher": "AskUserQuestion",
      "hooks": [ { "type": "command", "command": "\"$HOME/Applications/Voice.app/Contents/MacOS/Voice\" --hook", "timeout": 5 } ] }
  ],
  "Notification": [
    { "matcher": "permission_prompt",
      "hooks": [ { "type": "command", "command": "\"$HOME/Applications/Voice.app/Contents/MacOS/Voice\" --hook", "timeout": 5 } ] }
  ]
}
```

Then, in the Voice menu, turn on **Open at Login**. Voice has to be running for replies to
be spoken; if it is not, Claude Code shows a short hook error saying so.

## Use

**Spoken replies**

- **Speak Claude's Replies** in the menu turns speech on or off. That is the only switch.
- **Hush** stops the current reply and drops any waiting. Holding the dictation key also
  hushes.
- **Voices** lists each project heard from in the last 30 minutes, with its voice (1, 2 or
  3). Pick another one and Voice says a short sample in it. A project keeps its voice after
  it leaves the list. A new project gets the voice fewest recent projects use, so sessions
  open side by side sound different.
- A project is the git repository the Claude Code session started in. A session that moves
  into another folder keeps its project's voice.
- **Silent**, at the bottom of a project's voice choices, keeps that project quiet. Silent
  projects move under **Silent Projects** at the end of the Voices list; pick a voice there
  to bring one back.
- Only the final reply of a turn is read, never the notes Claude writes between tool calls.
  Code blocks, links and commit hashes are skipped, tables are read row by row, and file
  paths are shortened to their last name.
- Replies are read one at a time, in arrival order, never over each other.
- Scripted runs (`claude -p`) never speak and never appear under Voices.

**Dictation**

- Hold **left Control**, speak, release. Words appear at the cursor about one word behind
  your voice; on release the text is corrected to the final version, with punctuation.
- Holding left Control together with another key or a click (for example Control+C in a
  terminal, or Control+click) cancels dictation, so Control shortcuts still work. A quick
  tap does nothing.
- **Type as I Speak** off: the text is typed once, on release.
- **Remove um and uh** (on by default) removes hesitation sounds and the commas they leave.
  Nothing else is changed.
- Bluetooth headphones keep their full sound quality. When they connect, macOS makes them
  the Mac's input and anything listening (Siri, a browser tab) opens their mic, which drops
  them to phone quality. While Voice runs, it sets the Mac's input back to the built-in
  microphone whenever it lands on Bluetooth headphones, and dictation records from the
  built-in microphone. Any other input (USB, wired) is used as chosen in System Settings.
- Live typing does not touch the clipboard. Typing on release pastes, then puts your clipboard back.

**Show Log** opens `~/Library/Logs/Voice/voice.log`: one line per event, with timings and
lengths. It never contains what you said or what Claude wrote.

## How it works

```
Claude Code hook ──> Voice --hook ──> Unix socket ──> Voice.app ──> Kokoro worker ──> speakers
                     (forwards the event JSON)        queue, voice per project     (tts/worker.py)

left Control ──> Voice.app: mic ──> Apple SpeechAnalyzer ──> keystrokes into the front app
```

| Path | What |
|---|---|
| `app/` | Voice.app: Swift, built with SwiftPM, no dependencies |
| `app/build.sh` | build, sign, install, restart |
| `app/setup-signing.sh` | one-time local signing identity |
| `tts/worker.py` | Kokoro speech worker: Markdown to speech, sentence-streamed |
| `docs/decisions.md` | what was decided and why, including what was tried and dropped |

Memory: the app itself uses about 27 MB. The speech worker uses about 0.5 GB while speaking
and quits after 3 minutes without a reply. The first word of a reply comes about 0.7 s after
Claude finishes, under 2 s after a quiet spell. If the speech worker fails, Voice speaks with
the macOS `say` voice instead, so a failure is heard rather than silent.

## Troubleshooting

- **Claude Code shows "Voice is not running"**: open `~/Applications/Voice.app`, and turn on
  Open at Login.
- **Dictation hears you but types nothing**: Accessibility is not granted. The text is left
  on the clipboard; press Cmd-V. Then grant it from the Voice menu.
- **Nothing happens when holding left Control**: Input Monitoring is not granted.
- **Permissions asked again after a rebuild**: the build was not signed with
  "Voice Local Signing". Run `./setup-signing.sh`, then `./build.sh`.
- **Test the dictation engine without a mic**:
  `~/Applications/Voice.app/Contents/MacOS/Voice --transcribe file.wav`

## Uninstall

```sh
pkill -x Voice
rm -rf ~/Applications/Voice.app "$HOME/Library/Application Support/Voice" ~/Library/Logs/Voice
```

Remove the hooks from `~/.claude/settings.json`, and optionally the "Voice Local Signing"
certificate in Keychain Access.
