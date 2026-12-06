# Decisions

Newest last. Each entry: what, and why.

## 2026-11-28

**A new project, not a rebuild of V1.** V1's code is not carried over. Its lessons are:
silence looks exactly like broken (so every decision is visible and failures are audible);
calibrate on real data before going live; stream speech so the first word comes in about 2 s;
volume is what kills an announcer (V1 spoke a median 38 times a day against a 3 to 6 target).

**Architecture: one native Swift menu bar app, fed by thin Claude Code hooks.** The app is
the only process that owns audio: dictation, speech, one state machine (idle, recording,
transcribing, speaking) and a local Unix socket. The hooks only forward events to the app
(`Voice --hook`); if the app is not running the hook exits with an error that Claude Code
shows, never silence. A Claude Code plugin was planned for packaging the hooks; plain hooks
in `~/.claude/settings.json` turned out simpler. Why one app: one true state, no pid or flag
files, and dictation can hush speech trivially. Other clients (read the selection aloud,
answer a question by voice) can use the same socket later.

**When to speak: Claude Code's own events, switched on and off by you. No extra model calls,
no presence detection.** No tokens spent on Claude Code to produce a spoken version. Signals:
`Stop`, `StopFailure`, `PreToolUse` on `AskUserQuestion`, and the `permission_prompt`
notification (see "What speaks" below).

Presence detection (input idle time) was considered and dropped the same day: you work on
several things at once on the laptop, so the Mac always reads as active even when the
terminal is not what you are looking at. The control is a plain on/off you set yourself.

**English only for now.** Dictation and speech are both set up for English.

**V1 material stays out of the repo.** `reference/` is git-ignored: it holds a home path,
project names and transcript-derived numbers.

**No STT bake-off.** One was planned (record clips of the user's voice, score engines on
them) and a harness was built, then dropped the same day: accent recognition is not actually
a problem; Claude Code's `/voice` understands the user fine, it was Gemini dictation that
degraded. The harness is in commit `f937d28` if ever needed. Engine: **Apple
SpeechAnalyzer**, built into macOS: no model download, runs in-process in Swift, about 0.1 to
0.3 s per test clip.

**Dictation key: hold left Control.** A lone modifier collides least, and the user types
with right Option often. Holding it with any other key, a mouse button or a scroll cancels
(it was a chord, like Control+C or Control+click), and a tap under 0.25 s is ignored.

**Signing: a self-signed local identity, "Voice Local Signing", in the login keychain.**
macOS ties the Microphone, Input Monitoring and Accessibility grants to the signature; an
ad-hoc signature changes every build and the grants would be lost. Built with the Command
Line Tools and SwiftPM, no Xcode needed.

**`SpeechTranscriber` rather than `DictationTranscriber`.** Same engine family; on the same
clips it punctuated sentence ends correctly where the dictation variant did not, and the
dictation short-form presets returned nothing at all.

**Words typed live, into the app you are in.** Tried first: a floating preview panel at the
bottom of the screen, typing once on release. Dropped the same day: with a vertical screen
and the laptop in front of it, the bottom of the screen is out of sight. Now each recognised
word is typed as it settles (everything but the still-changing last word); if recognition
revises an earlier word, Voice backspaces to it and retypes. On release the text is corrected
to the exact final version. While speaking, only the last few words are corrected on
screen; a revision further back (a comma flipping in the first sentence) waits for the
release, and new words keep coming meanwhile. Keystrokes are posted directly, so the
clipboard is untouched.
"Type as I Speak" in the menu switches back to typing once on release, for any app that
copes badly with live typing.

**Filler removal: local, narrow, on by default.** Apple's transcriber has no option for it.
Only hesitation sounds go (um, uh, erm, hmm, with the commas they leave); words like "like"
or "you know" stay and nothing is reworded. Menu switch: "Remove um and uh".

**Speech: Kokoro, three voices, one per project.** `af_heart`, `bf_isabella`, `bf_emma`,
chosen by ear. Each project's voice is saved in
`~/Library/Application Support/Voice/voices.json`, so projects can be told apart by ear. A new
project gets the voice fewest recent projects use (heard from in the last 30 minutes), so
sessions open side by side sound different; ties go to the voice fewest saved projects have.
The Voices menu lists recent projects only, by the clock: a voice is changed right after it is
heard, so what spoke recently is what the list needs. 30 minutes because about 94% of the gaps between two replies of one
project in the log are shorter (824 gaps, Nov 28 to Dec 6): a working session stays listed, a
closed one leaves. The clock is kept in memory, so after a relaunch the list fills again as
projects speak.
Project = the git repository of the folder the session started in, read from the first `cwd` in
the session's transcript. The hook's own `cwd` follows Claude when it changes directory, so a
session keeps its project's voice wherever its turns end. A project can be set to Silent in the
Voices menu: it never speaks, and it is listed apart under Silent Projects.

**What speaks: the full final reply, nothing in between.** Stop's `last_assistant_message`
is read in full, uncut, after Markdown is turned into speech (code blocks, links, hashes
dropped; tables read row by row; paths reduced to their last name). Also: AskUserQuestion
(question and options), the permission prompt (after ~6 s unanswered), StopFailure (the
error). Nothing else: no notes between tool calls, no idle or subagent events. Scripted runs
(`claude -p`, entrypoint `sdk-cli` on the transcript's first line) never speak and never join
the Voices list: they fire the same global hooks as a terminal session, and nobody is listening
to them.

**How: hooks in `~/.claude/settings.json` run `Voice --hook`**, which hands the event to the
running app over a Unix socket. The app keeps a queue (replies never talk over each other,
arrival order) and a resident Kokoro worker (`tts/worker.py`, its own venv in Application
Support), which quits after 3 idle minutes. First word: about 0.7 s warm, under 2 s cold.
Worker failure falls back to macOS `say`, so a failure is heard, not silent. Holding the
dictation key hushes speech. One switch in the menu: "Speak Claude's Replies".

**Parakeet and Whisper tried, then removed: Apple only for dictation.** Both were added
as engines (MLX, local) and tested by the user on their own dictation. Whisper did not
satisfy; Parakeet was better but not enough to keep a 1.3 to 1.9 GB worker. Found while
testing: MLX's buffer cache grew the Parakeet worker to an 11 GB footprint (capped, then
fixed), and its idle unload never fired (the timer was scheduled off the main thread). The
code, the worker's venv and the 3.8 GB of models were deleted. The code is recoverable from
commit 83671ce if wanted later. Dictation is Apple's built-in engine; the user dictates mostly
with Claude Code's own /voice anyway.

**A Bluetooth headset's mic is never used.** Opening it switches the headset to its call
profile, and everything playing drops to phone quality until the mic closes. macOS makes a
headset the system input the moment it connects, and Siri's listener (corespeechd) keeps
the system input open, so the headset arrived already in its call profile. Voice therefore
watches the system input and sets it to the built-in mic whenever it lands on a Bluetooth
device, at launch and on every change; a headset mic chosen by hand is reverted too while
Voice runs. Dictation records from the built-in mic in the same case; any other input is
kept. The choice is read at each key press. The mic is read through the device's own
IOProc, not AVAudioEngine: measured with Pixel Buds, the engine's input node attaches to
the system input the moment it exists, which switched the headset to 16 kHz mono before
any other device could be chosen, and pointing it elsewhere afterwards did not bring the
headset back. The IOProc opens only the chosen device; the headset stayed at 44.1 kHz
stereo while the built-in mic recorded. With the lid closed the built-in mic may be off:
untested.

**Memory now.** Voice.app about 27 MB, always. The Kokoro worker about 0.5 GB while
speaking, and it quits after 3 minutes without a reply.
