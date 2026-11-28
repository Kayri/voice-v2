"""Speech-to-text engines under test. Each one: load once, then transcribe 16 kHz mono arrays.

An engine name is `<base>` or `<base>+vocab`. The `+vocab` variant feeds terms.txt to the
engine's own biasing mechanism:
  whisper-*   initial_prompt listing the terms
  parakeet-*  beam search with a word booster (baseline parakeet decodes greedily, so
              `+vocab` also changes the decoder; compare it as a package, not a single knob)
  apple-*     AnalysisContext contextual strings (handled in apple/apple_stt.swift)
"""

import json
import os
import subprocess
import time
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
APPLE_BIN = HERE / "apple" / "build" / "apple-stt"

WHISPER = {
    "whisper-large-v3": "mlx-community/whisper-large-v3-mlx",
    "whisper-large-v3-turbo": "mlx-community/whisper-large-v3-turbo",
}
PARAKEET = {
    "parakeet-v2": "mlx-community/parakeet-tdt-0.6b-v2",   # English only
    "parakeet-v3": "mlx-community/parakeet-tdt-0.6b-v3",   # 25 European languages
}
APPLE = {
    "apple-speech": "speech",          # SpeechTranscriber, general purpose
    "apple-dictation": "dictation",    # DictationTranscriber, tuned for dictation
}

PARAKEET_BOOST = float(os.environ.get("PARAKEET_BOOST", "2.0"))


def available():
    names = [*WHISPER, *PARAKEET, *APPLE]
    return names + [f"{n}+vocab" for n in names]


def split_name(name):
    base, _, variant = name.partition("+")
    if base not in {*WHISPER, *PARAKEET, *APPLE} or variant not in ("", "vocab"):
        raise SystemExit(f"unknown engine {name!r}. Known: {', '.join(available())}")
    return base, variant == "vocab"


class Whisper:
    def __init__(self, base, terms):
        import mlx_whisper
        self._t = mlx_whisper.transcribe
        self.repo = WHISPER[base]
        self.prompt = ("Vocabulary: " + ", ".join(terms) + ".") if terms else None

    def __call__(self, audio):
        out = self._t(audio, path_or_hf_repo=self.repo, language="en",
                      initial_prompt=self.prompt, condition_on_previous_text=False,
                      verbose=None)
        return out["text"].strip()


class Parakeet:
    def __init__(self, base, terms):
        import mlx.core as mx
        from parakeet_mlx import Beam, DecodingConfig, from_pretrained
        from parakeet_mlx.audio import get_logmel
        from parakeet_mlx.boost import lift, words
        self.mx, self.get_logmel = mx, get_logmel
        self.model = from_pretrained(PARAKEET[base])
        if terms:
            booster = lift(words({t: PARAKEET_BOOST for t in terms}), self.model.vocabulary)
            self.config = DecodingConfig(decoding=Beam(booster=booster))
        else:
            self.config = DecodingConfig()

    def __call__(self, audio):
        mel = self.get_logmel(self.mx.array(audio, dtype=self.mx.float32),
                              self.model.preprocessor_config)
        return self.model.generate(mel, decoding_config=self.config)[0].text.strip()


def load(name, terms):
    base, vocab = split_name(name)
    terms = terms if vocab else []
    if base in WHISPER:
        return Whisper(base, terms)
    if base in PARAKEET:
        return Parakeet(base, terms)
    return None  # Apple engines run as a batch in a separate process, see run_apple


def run_apple(name, terms, wavs):
    """Yield (clip_path, text, seconds). One process for all clips so timings are warm."""
    base, vocab = split_name(name)
    if not APPLE_BIN.exists():
        raise SystemExit(f"{APPLE_BIN} missing: run apple/build.sh first")
    cmd = [str(APPLE_BIN), "--engine", APPLE[base]]
    if vocab and terms:
        cmd += ["--vocab", ",".join(terms)]
    proc = subprocess.Popen(cmd + [str(w) for w in wavs], stdout=subprocess.PIPE, text=True)
    for line in proc.stdout:
        row = json.loads(line)
        if "error" in row:
            raise SystemExit(f"apple-stt: {row['error']}")
        yield Path(row["file"]), row["text"], row["seconds"]
    if proc.wait() != 0:
        raise SystemExit(f"apple-stt exited {proc.returncode}")


def timed(engine, audio):
    t0 = time.perf_counter()
    text = engine(audio)
    return text, time.perf_counter() - t0


def silence(seconds=1.0):
    return np.zeros(int(16000 * seconds), dtype=np.float32)
