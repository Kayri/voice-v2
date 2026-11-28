#!/usr/bin/env python3
"""STT bake-off on your own voice.

    uv run bakeoff.py record            record clips (Enter to start, Enter to stop)
    uv run bakeoff.py import FILE...    add existing recordings (any format soundfile reads)
    uv run bakeoff.py draft             machine draft of each clip's text, for you to correct
    uv run bakeoff.py review            listen, then accept or fix each draft -> reference
    uv run bakeoff.py run ENGINE...     transcribe every reviewed clip with each engine
    uv run bakeoff.py score [--test]    WER, your-term hits, latency per engine
    uv run bakeoff.py show ENGINE       worst clips for one engine, reference vs output
    uv run bakeoff.py status            what is recorded, reviewed, run

Data lives in data/ (git-ignored): clips/NNN.wav, NNN.draft.txt, NNN.ref.txt, results/*.jsonl.

THE TEST SET. A third of the clips, chosen by a hash of the clip id, is held out. `score`
reports the dev set only. Tune on dev (vocab lists, boost weights, replacements); look at
`score --test` once, at the end, to confirm the choice. Every look at the test set spends it.
"""

import argparse
import hashlib
import json
import math
import os
import re
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import numpy as np
import soundfile as sf

import engines

HERE = Path(__file__).resolve().parent
DATA = Path(os.environ.get("BAKEOFF_DATA", HERE / "data"))
CLIPS = DATA / "clips"
RESULTS = DATA / "results"
TERMS = HERE / "terms.txt"
RATE = 16000

PROMPTS = [
    "a prompt you would give Claude Code, with real project and file names",
    "a message to someone (Slack, email, text)",
    "a note to yourself: a todo, an idea, a decision",
    "a prompt describing a bug, with ids, numbers or versions in it",
    "a longer explanation, 20 to 30 seconds, as you would really think out loud",
]


# --------------------------------------------------------------------------- data

def clip_ids():
    return sorted(p.stem for p in CLIPS.glob("*.wav"))


def is_test(cid):
    return int(hashlib.sha1(cid.encode()).hexdigest(), 16) % 3 == 0


def ref_path(cid):
    return CLIPS / f"{cid}.ref.txt"


def read_ref(cid):
    p = ref_path(cid)
    return p.read_text().strip() if p.exists() else None


def load_audio(path):
    audio, rate = sf.read(path, dtype="float32", always_2d=True)
    audio = audio.mean(axis=1)
    if rate != RATE:
        import soxr
        audio = soxr.resample(audio, rate, RATE)
    return audio.astype(np.float32)


def next_id():
    ids = [int(c) for c in clip_ids() if c.isdigit()]
    return f"{(max(ids) + 1) if ids else 1:03d}"


def load_terms():
    if not TERMS.exists():
        return []
    return [t.strip() for t in TERMS.read_text().splitlines()
            if t.strip() and not t.lstrip().startswith("#")]


# --------------------------------------------------------------------------- record

def cmd_record(args):
    import sounddevice as sd
    CLIPS.mkdir(parents=True, exist_ok=True)
    dev = sd.query_devices(kind="input")
    print(f"Mic: {dev['name']}. Speak naturally, as you would really dictate.")
    print("Enter to start, Enter to stop. Type q then Enter to quit.\n")
    n = 0
    while True:
        print(f"Idea: {PROMPTS[n % len(PROMPTS)]}")
        if input("  [Enter] record  [q] quit > ").strip().lower() == "q":
            break
        frames = []
        stream = sd.InputStream(samplerate=RATE, channels=1, dtype="float32",
                                callback=lambda data, *_: frames.append(data.copy()))
        t0 = time.time()
        with stream:
            input("  recording... [Enter] stop ")
        audio = np.concatenate(frames)[:, 0] if frames else np.zeros(0, np.float32)
        secs = time.time() - t0
        if secs < 1.0:
            print("  under a second, discarded\n")
            continue
        peak = float(np.abs(audio).max()) if audio.size else 0.0
        if peak < 0.01:
            print("  that was silent: check the mic permission for this terminal app "
                  "(System Settings, Privacy, Microphone). Discarded.\n")
            continue
        cid = next_id()
        sf.write(CLIPS / f"{cid}.wav", audio, RATE, subtype="PCM_16")
        print(f"  saved {cid}.wav  {secs:.1f}s  peak {peak:.2f}\n")
        n += 1
    print(f"{len(clip_ids())} clips in total. Next: uv run bakeoff.py draft")


def cmd_import(args):
    CLIPS.mkdir(parents=True, exist_ok=True)
    for f in args.files:
        cid = next_id()
        sf.write(CLIPS / f"{cid}.wav", load_audio(f), RATE, subtype="PCM_16")
        print(f"{f} -> {cid}.wav")


# --------------------------------------------------------------------------- references

def cmd_draft(args):
    todo = [c for c in clip_ids()
            if not ref_path(c).exists() and not (CLIPS / f"{c}.draft.txt").exists()]
    if not todo:
        print("Every clip already has a draft or a reference.")
        return
    print(f"Drafting {len(todo)} clips with {args.engine}. A draft is a starting point: "
          "it carries that engine's mistakes, so correct it by ear, not by eye.")
    engine = engines.load(args.engine, [])
    for c in todo:
        text = engine(load_audio(CLIPS / f"{c}.wav"))
        (CLIPS / f"{c}.draft.txt").write_text(text + "\n")
        print(f"  {c}: {text[:90]}")
    print("Next: uv run bakeoff.py review")


def _edit(text):
    editor = os.environ.get("VISUAL") or os.environ.get("EDITOR") or "nano"
    with tempfile.NamedTemporaryFile("w+", suffix=".txt", delete=False) as fh:
        fh.write(text + "\n")
        path = fh.name
    subprocess.call([*editor.split(), path])
    out = Path(path).read_text().strip()
    os.unlink(path)
    return out


def cmd_review(args):
    todo = [c for c in clip_ids() if not ref_path(c).exists()]
    if not todo:
        print("Every clip is reviewed.")
        return
    print("Write what you SAID, word for word, not what you meant: keep the 'um' out, "
          "keep a wrong word you really said. Spell your terms the way you want them typed.\n")
    for i, c in enumerate(todo, 1):
        wav = CLIPS / f"{c}.wav"
        draft_file = CLIPS / f"{c}.draft.txt"
        draft = draft_file.read_text().strip() if draft_file.exists() else ""
        while True:
            print(f"[{i}/{len(todo)}] {c}  ({sf.info(wav).duration:.1f}s)")
            player = subprocess.Popen(["afplay", str(wav)])
            print(f"  draft: {draft or '(none)'}")
            choice = input("  [Enter] correct as is  [e] edit  [r] replay  [s] skip  "
                           "[d] delete clip  [q] quit > ").strip().lower()
            player.terminate()
            if choice == "r":
                continue
            if choice == "e":
                draft = _edit(draft)
                continue
            break
        if choice == "q":
            break
        if choice == "s":
            continue
        if choice == "d":
            for p in CLIPS.glob(f"{c}.*"):
                p.unlink()
            print("  deleted\n")
            continue
        if not draft:
            print("  empty reference, skipped\n")
            continue
        ref_path(c).write_text(draft + "\n")
        print("  saved\n")


# --------------------------------------------------------------------------- run

def cmd_run(args):
    terms = load_terms()
    reviewed = [c for c in clip_ids() if ref_path(c).exists()]
    if not reviewed:
        raise SystemExit("No reviewed clips yet: record, draft, review first.")
    RESULTS.mkdir(parents=True, exist_ok=True)
    for name in args.engines:
        engines.split_name(name)
        out = RESULTS / f"{name}.jsonl"
        done = set()
        if out.exists() and not args.force:
            done = {json.loads(l)["clip"] for l in out.read_text().splitlines() if l}
        todo = [c for c in reviewed if c not in done]
        if not todo:
            print(f"{name}: up to date")
            continue
        mode = "w" if args.force else "a"
        print(f"{name}: {len(todo)} clips", flush=True)
        with out.open(mode) as fh:
            for cid, text, secs in _transcribe(name, terms, todo):
                audio_secs = sf.info(CLIPS / f"{cid}.wav").duration
                fh.write(json.dumps({"clip": cid, "text": text, "seconds": round(secs, 4),
                                     "audio_seconds": round(audio_secs, 3)}) + "\n")
                fh.flush()
                print(f"  {cid} {secs:5.2f}s  {text[:80]}", flush=True)


def _transcribe(name, terms, cids):
    base, _ = engines.split_name(name)
    if base in engines.APPLE:
        wavs = [CLIPS / f"{c}.wav" for c in cids]
        for path, text, secs in engines.run_apple(name, terms, wavs):
            yield path.stem, text, secs
        return
    engine = engines.load(name, terms)
    engine(engines.silence())                       # load weights and compile, untimed
    engine(load_audio(CLIPS / f"{cids[0]}.wav"))    # and one real clip, so timings are warm
    for c in cids:
        text, secs = engines.timed(engine, load_audio(CLIPS / f"{c}.wav"))
        yield c, text, secs


# --------------------------------------------------------------------------- score

_NUM = {w: str(i) for i, w in enumerate(
    "zero one two three four five six seven eight nine ten eleven twelve thirteen "
    "fourteen fifteen sixteen seventeen eighteen nineteen twenty".split())}
_NUM.update({"thirty": "30", "forty": "40", "fifty": "50", "sixty": "60",
             "seventy": "70", "eighty": "80", "ninety": "90", "hundred": "100"})
_NUM.update(zip("first second third fourth fifth sixth seventh eighth ninth tenth".split(),
                "1st 2nd 3rd 4th 5th 6th 7th 8th 9th 10th".split()))


def normalise(text):
    """Lowercase, no punctuation, number words as digits: so WER counts words, not style.

    Hyphens and slashes split words ("T-12" and "T 12" score the same). Formatting quality
    (capitals, punctuation) is a separate question this score deliberately ignores.
    """
    t = text.lower().replace("’", "'")
    t = re.sub(r"[-/_]", " ", t)
    t = re.sub(r"[^\w\s']", " ", t)
    t = re.sub(r"(?<!\w)'|'(?!\w)", " ", t)
    return " ".join(_NUM.get(w, w) for w in t.split())


def term_hits(ref, hyp, terms):
    """(found, expected): each term occurrence in the reference that also appears in the output."""
    found = expected = 0
    for term in terms:
        pat = re.compile(rf"(?<!\w){re.escape(term)}(?!\w)", re.IGNORECASE)
        n_ref = len(pat.findall(ref))
        if n_ref:
            expected += n_ref
            found += min(n_ref, len(pat.findall(hyp)))
    return found, expected


def load_results(name):
    path = RESULTS / f"{name}.jsonl"
    return {r["clip"]: r for r in map(json.loads, path.read_text().splitlines()) if r}


def cmd_score(args):
    import jiwer
    terms = load_terms()
    names = args.engines or sorted(p.stem for p in RESULTS.glob("*.jsonl"))
    if not names:
        raise SystemExit("No results yet: uv run bakeoff.py run ENGINE")
    split = "test" if args.test else "dev"
    if args.test:
        print("TEST SET. Look once, at the end. Do not tune anything on what you see here.\n")
    rows = []
    for name in names:
        res = load_results(name)
        cids = [c for c in res if read_ref(c) and is_test(c) == args.test]
        if not cids:
            continue
        refs = [normalise(read_ref(c)) for c in cids]
        hyps = [normalise(res[c]["text"]) for c in cids]
        wer = jiwer.wer(refs, hyps)
        found = expected = 0
        for c in cids:
            f, e = term_hits(read_ref(c), res[c]["text"], terms)
            found, expected = found + f, expected + e
        lat = sorted(res[c]["seconds"] for c in cids)
        rtf = sum(lat) / sum(res[c]["audio_seconds"] for c in cids)
        rows.append((name, len(cids), wer, found, expected, statistics.median(lat),
                     lat[min(len(lat) - 1, math.ceil(0.9 * len(lat)) - 1)], rtf))
    rows.sort(key=lambda r: r[2])
    print(f"{'engine':28} {'clips':>5} {'WER':>7} {'terms':>9} {'lat p50':>8} "
          f"{'lat p90':>8} {'RTF':>6}   ({split} set)")
    for name, n, wer, f, e, p50, p90, rtf in rows:
        terms_col = f"{f}/{e}" if e else "-"
        print(f"{name:28} {n:5d} {wer:7.1%} {terms_col:>9} {p50:7.2f}s {p90:7.2f}s {rtf:6.3f}")
    print("\nWER: lower is better, on normalised text. terms: your terms.txt words heard right. "
          "lat: transcription time per clip with the model warm (≈ key release to text). "
          "RTF: seconds of compute per second of audio.")


def cmd_show(args):
    import jiwer
    res = load_results(args.engine)
    scored = []
    for c, r in res.items():
        ref = read_ref(c)
        if ref and not is_test(c):
            scored.append((jiwer.wer(normalise(ref), normalise(r["text"]) or "-"), c, ref,
                           r["text"]))
    for wer, c, ref, hyp in sorted(scored, reverse=True)[:args.n]:
        print(f"{c}  WER {wer:.0%}\n  said: {ref}\n  got:  {hyp}\n")


def cmd_status(args):
    ids = clip_ids()
    reviewed = [c for c in ids if ref_path(c).exists()]
    secs = sum(sf.info(CLIPS / f"{c}.wav").duration for c in ids)
    print(f"clips {len(ids)} ({secs / 60:.1f} min), reviewed {len(reviewed)}, "
          f"dev {sum(not is_test(c) for c in reviewed)}, "
          f"test {sum(is_test(c) for c in reviewed)}")
    print(f"terms.txt: {len(load_terms())} terms" if TERMS.exists()
          else "terms.txt: missing (copy terms.example.txt)")
    for p in sorted(RESULTS.glob("*.jsonl")):
        print(f"  {p.stem}: {len(p.read_text().splitlines())} clips")


# --------------------------------------------------------------------------- main

def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("record").set_defaults(fn=cmd_record)
    p = sub.add_parser("import")
    p.add_argument("files", nargs="+")
    p.set_defaults(fn=cmd_import)
    p = sub.add_parser("draft")
    p.add_argument("--engine", default="whisper-large-v3")
    p.set_defaults(fn=cmd_draft)
    sub.add_parser("review").set_defaults(fn=cmd_review)
    p = sub.add_parser("run")
    p.add_argument("engines", nargs="+", metavar="ENGINE",
                   help="any of: " + ", ".join(engines.available()))
    p.add_argument("--force", action="store_true", help="redo clips already run")
    p.set_defaults(fn=cmd_run)
    p = sub.add_parser("score")
    p.add_argument("engines", nargs="*")
    p.add_argument("--test", action="store_true", help="score the held-out test set")
    p.set_defaults(fn=cmd_score)
    p = sub.add_parser("show")
    p.add_argument("engine")
    p.add_argument("-n", type=int, default=5)
    p.set_defaults(fn=cmd_show)
    sub.add_parser("status").set_defaults(fn=cmd_status)
    args = ap.parse_args()
    if args.cmd in ("run", "score", "show", "status", "draft", "review") and not CLIPS.exists():
        raise SystemExit("No clips yet: uv run bakeoff.py record")
    args.fn(args)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print()
        sys.exit(130)
