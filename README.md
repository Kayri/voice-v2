# Voice

Local, private voice for the Mac: Claude Code speaks when it needs you, and you dictate into
any app by holding a key. Nothing leaves the machine.

A new project. V1 (an announcer built on another laptop) is reference material only, kept
locally in `reference/` and git-ignored.

## Layout

| Path | What |
|---|---|
| `docs/decisions.md` | Decisions taken, with the reason for each |
| `app/` | Voice.app, the menu bar app. `app/build.sh` builds, signs, installs and launches it |

## Status

Dictation works: hold right Option, speak, release. Speaking (TTS) is next.

Building needs the local signing identity "Voice Local Signing" in the login keychain;
macOS ties the app's permissions to it, so keep the same one across builds.
