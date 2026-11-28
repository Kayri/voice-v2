# Decisions

Newest last. Each entry: what, and why.

## 2026-11-28

**A new project, not a rebuild of V1.** V1's code is not carried over. Its lessons are:
silence looks exactly like broken (so every decision is visible and failures are audible);
calibrate on real data before going live; stream speech so the first word comes in about 2 s;
volume is what kills an announcer (V1 spoke a median 38 times a day against a 3 to 6 target).

**Architecture: one native Swift menu bar app plus a thin Claude Code plugin.** The app is
the only process that owns audio: STT (model resident, since dictation needs it warm at key
release), TTS, one state machine (idle, speaking, recording, transcribing, muted) and a local
socket API. The plugin's hooks only forward events to the app; if the app is not running they
fall back to a system notification, never silence. Why: one process means one true state,
no pid or flag files, and dictation can hush speech trivially. Other clients (read the
selection aloud, answer a question by voice) can use the same API later.

**When to speak: Claude Code's own events, switched on and off by you. No extra model calls,
no presence detection.** No tokens spent on Claude Code to produce a spoken version. Signals:
`Notification` types (`permission_prompt`, `idle_prompt`, ...), `StopFailure`, `Stop`. The
detail is designed with TTS, after the bake-off.

Presence detection (input idle time) was considered and dropped the same day: you work on
several things at once on the laptop, so the Mac always reads as active even when the
terminal is not what you are looking at. The control is a plain on/off you set yourself.

**English only for now.** Opens English-only models (Parakeet TDT 0.6B v2) to the bake-off.

**V1 material stays out of the repo.** `reference/` is git-ignored: it holds a home path,
project names and transcript-derived numbers. Bake-off clips, references and `terms.txt` are
git-ignored too.

**First phase: the STT bake-off** (`bakeoff/`). Six engine setups, each with and without a
vocabulary hint, scored on your own clips with a held-out test set. Choose the engine on
evidence, then pick the Swift runtime that can host it.

**Not yet set up, needed for the app phase:** full Xcode (only the Command Line Tools are
installed) and a stable code-signing identity. macOS ties microphone, Accessibility and Input
Monitoring permissions to the signature; an ad-hoc signature changes every build and macOS
forgets the grants.
