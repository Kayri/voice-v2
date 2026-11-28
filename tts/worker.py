#!/usr/bin/env python3
"""Kokoro speech worker for Voice.app.

Voice.app starts this once and keeps it running, so the model loads once. Protocol, one JSON
object per line:

  stdin   {"cmd": "speak", "id": 7, "text": "...", "voice": "af_heart", "speed": 1.0}
          {"cmd": "stop"}                        cut off what is speaking now
  stdout  {"event": "ready"}
          {"event": "started", "id": 7, "first_sound": 0.41}
          {"event": "done", "id": 7, "stopped": false}
          {"event": "error", "id": 7, "message": "..."}

One reply at a time: the app owns the queue. Speech streams sentence by sentence, so the first
sound comes in well under a second whatever the length: chunk N plays while N+1 synthesises.

    python worker.py --say "text" [--voice bf_emma]    speak once and exit (for testing)
    python worker.py --clean < reply.md                print the speakable text and exit
"""

import argparse
import json
import os
import queue
import re
import sys
import threading
import time
from pathlib import Path

MODELS = Path(os.environ.get("VOICE_MODELS",
                             Path.home() / "Library/Application Support/Voice/models"))
FIRST_CHUNK = 120      # characters: small, so the first sound is fast
CHUNK = 320
LOOKAHEAD = 2          # synthesised chunks waiting to play


# ---------------------------------------------------------------------------- cleaning

_FENCE = re.compile(r"^\s*(```|~~~).*?^\s*\1[^\n]*$", re.S | re.M)
_TABLE_RULE = re.compile(r"^\s*\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?\s*$")
_LINK = re.compile(r"\[([^\]]+)\]\([^)]+\)")
_URL = re.compile(r"<?https?://\S+?>?(?=[\s)\],.;!?]|$)")
_SHA = re.compile(r"\b(?=[0-9a-f]*\d)(?=[0-9a-f]*[a-f])[0-9a-f]{7,40}\b")
_INLINE = re.compile(r"`([^`]+)`")
_BOLD = re.compile(r"(\*\*|__)(.+?)\1")
_ITALIC = re.compile(r"(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])")
_LINEREF = re.compile(r"(\w):\d+(?:-\d+)?\b")
_PATH = re.compile(r"(?:~|\.{1,2})?(?:/[\w.@~+-]+)+/?|\b[\w.-]+(?:/[\w.@+-]+)+/?")


def _path_word(match):
    """A path keeps its noun: /a/b/ttslab/ -> 'ttslab', docs/decisions.md -> 'decisions'."""
    parts = [p for p in match.group(0).split("/") if p and p not in ("~", ".", "..")]
    if not parts:
        return ""
    name = parts[-1]
    stem = name.rsplit(".", 1)[0] if "." in name[1:] else name
    return stem or name


def _code(match):
    inner = match.group(1).strip()
    if "/" in inner and " " not in inner:
        return _PATH.sub(_path_word, inner)
    return inner


def _words(text):
    """snake_case and camelCase read as words."""
    text = re.sub(r"(?<=[a-z0-9])_(?=[a-zA-Z0-9])", " ", text)
    return re.sub(r"(?<=[a-z])(?=[A-Z][a-z])", " ", text)


def _end(line):
    line = line.rstrip()
    return line if not line or line[-1] in ".!?:;," else line + "."


def clean(markdown):
    """Markdown reply -> prose that reads aloud in the same order as the screen.

    Removed: code blocks, URLs, commit hashes, line numbers, markdown symbols.
    Kept: every sentence. Table rows are read cell by cell; paths collapse to their last name.
    """
    text = _FENCE.sub("", markdown.replace("\r\n", "\n"))
    out = []
    in_table = False
    for raw in text.split("\n"):
        line = raw.strip()
        if not line:
            in_table = False
            out.append("")
            continue
        if line.startswith("|"):
            if _TABLE_RULE.match(line):
                in_table = True
                continue
            if not in_table:
                continue           # header row, before the rule: column names, not content
            cells = [c.strip() for c in line.strip("|").split("|")]
            out.append(_end(", ".join(c for c in cells if c)))
            continue
        in_table = False
        line = re.sub(r"^#{1,6}\s+", "", line)
        line = re.sub(r"^>\s?", "", line)
        line = re.sub(r"^(?:[-*+]|\d+[.)])\s+", "", line)
        if re.fullmatch(r"[-*_]{3,}", line):
            continue
        out.append(_end(line) if raw.lstrip().startswith(("#", "-", "*", "+")) or
                   re.match(r"^\s*\d+[.)]\s", raw) else line)

    text = "\n".join(out)
    text = _LINK.sub(r"\1", text)
    text = _URL.sub("", text)
    text = _INLINE.sub(_code, text)
    text = _BOLD.sub(r"\2", text)
    text = _ITALIC.sub(r"\1", text)
    text = _LINEREF.sub(r"\1", text)
    text = _PATH.sub(_path_word, text)
    text = _SHA.sub("", text)
    text = _words(text)
    text = text.replace("→", " to ").replace("×", " times ").replace("&", " and ")
    text = re.sub(r"[*_#`|<>]", " ", text)
    text = re.sub(r"\(\s*\)", "", text)
    text = re.sub(r"\s+([,.;:!?])", r"\1", text)
    text = re.sub(r"([.!?:;,])\.", r"\1", text)        # "for:." left by a bold heading
    text = re.sub(r"[ \t]{2,}", " ", text)
    text = re.sub(r"\n{2,}", "\n", text)
    return text.strip()


_SENTENCE = re.compile(r"(?<=[.!?:])\s+(?=[\"'(\[A-Z0-9])|\n+")


def chunks(text):
    """Sentences grouped into chunks: the first one small, the rest larger."""
    out, buf, limit = [], "", FIRST_CHUNK
    for sentence in (s.strip() for s in _SENTENCE.split(text)):
        if not sentence:
            continue
        if buf and len(buf) + 1 + len(sentence) > limit:
            out.append(buf)
            buf, limit = sentence, CHUNK
        else:
            buf = f"{buf} {sentence}".strip()
    if buf:
        out.append(buf)
    return out


# ---------------------------------------------------------------------------- speaking

class Speaker:
    def __init__(self):
        from kokoro_onnx import Kokoro
        self.kokoro = Kokoro(str(MODELS / "kokoro-v1.0.onnx"), str(MODELS / "voices-v1.0.bin"))
        self.cancel = threading.Event()

    def speak(self, text, voice, speed=1.0, on_first_sound=None):
        """Blocks until spoken or stopped. Returns True if it was stopped."""
        import sounddevice as sd
        self.cancel.clear()
        parts = chunks(clean(text))
        if not parts:
            return False
        lang = "en-gb" if voice.startswith("b") else "en-us"
        ready = queue.Queue(maxsize=LOOKAHEAD)
        failure = []

        def produce():
            try:
                for part in parts:
                    if self.cancel.is_set():
                        break
                    audio, rate = self.kokoro.create(part, voice=voice, speed=speed, lang=lang)
                    ready.put((audio, rate))
            except Exception as exc:            # reported, never raised into the loop
                failure.append(exc)
            finally:
                ready.put(None)

        threading.Thread(target=produce, daemon=True).start()
        t0, first = time.perf_counter(), True
        while True:
            item = ready.get()
            if item is None or self.cancel.is_set():
                break
            audio, rate = item
            if first and on_first_sound:
                on_first_sound(time.perf_counter() - t0)
            first = False
            sd.play(audio, rate)
            sd.wait()
        if failure:
            raise failure[0]
        return self.cancel.is_set()

    def stop(self):
        import sounddevice as sd
        self.cancel.set()
        sd.stop()


def emit(**event):
    sys.stdout.write(json.dumps(event) + "\n")
    sys.stdout.flush()


def serve():
    speaker = Speaker()
    jobs = queue.Queue()

    def run():
        while True:
            job = jobs.get()
            if job is None:
                return
            jid = job.get("id")
            try:
                stopped = speaker.speak(
                    job.get("text", ""), job.get("voice", "af_heart"), float(job.get("speed", 1.0)),
                    on_first_sound=lambda s: emit(event="started", id=jid, first_sound=round(s, 3)))
                emit(event="done", id=jid, stopped=stopped)
            except Exception as exc:
                emit(event="error", id=jid, message=str(exc))

    # The first inference is several times slower than the rest: pay it now, not on a reply.
    speaker.kokoro.create("Ready.", voice="af_heart", lang="en-us")
    worker = threading.Thread(target=run, daemon=True)
    worker.start()
    emit(event="ready")
    for line in sys.stdin:
        try:
            msg = json.loads(line)
        except ValueError:
            continue
        if msg.get("cmd") == "speak":
            jobs.put(msg)
        elif msg.get("cmd") == "stop":
            speaker.stop()
    speaker.stop()
    jobs.put(None)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--say")
    ap.add_argument("--voice", default="af_heart")
    ap.add_argument("--clean", action="store_true")
    args = ap.parse_args()
    if args.clean:
        for c in chunks(clean(sys.stdin.read())):
            print(f"[{len(c)}] {c}")
        return
    if args.say is not None:
        Speaker().speak(args.say, args.voice,
                        on_first_sound=lambda s: print(f"first sound {s:.2f}s", file=sys.stderr))
        return
    serve()


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
