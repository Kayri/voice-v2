#!/usr/bin/env python3
"""Parakeet / Whisper dictation worker for Voice.app (MLX, on this Mac).

Voice.app starts it with the engine name and keeps it running, so the model stays loaded.
These engines transcribe a whole clip rather than streaming, so for live typing the audio so
far is re-transcribed every PARTIAL_EVERY seconds of new speech; both are fast enough
(about 0.1 s for Parakeet, 0.4 s for Whisper turbo per pass) that this keeps up.

Protocol, one JSON object per line:

  stdin   {"cmd": "begin", "id": 3}
          {"cmd": "audio", "pcm": "<base64 int16 little-endian, 16 kHz mono>"}
          {"cmd": "end"}                         transcribe everything, reply "final"
          {"cmd": "cancel"}
  stdout  {"event": "ready", "engine": "parakeet"}
          {"event": "partial", "id": 3, "text": "..."}
          {"event": "final", "id": 3, "text": "...", "seconds": 0.12}
          {"event": "error", "id": 3, "message": "..."}

    python worker.py parakeet --file clip.wav     transcribe one file and exit (testing)
"""

import base64
import json
import sys
import threading
import time

import numpy as np

RATE = 16000
PARTIAL_EVERY = 0.5          # seconds of new audio between live passes
PARTIAL_MIN = 1.0            # no live pass on less audio: Whisper invents words from silence
MODELS = {
    "parakeet": "mlx-community/parakeet-tdt-0.6b-v2",
    "whisper": "mlx-community/whisper-large-v3-turbo",
}


class Parakeet:
    def __init__(self):
        import mlx.core as mx
        from parakeet_mlx import from_pretrained
        from parakeet_mlx.audio import get_logmel
        self.mx, self.get_logmel = mx, get_logmel
        self.model = from_pretrained(MODELS["parakeet"])

    def __call__(self, audio):
        mel = self.get_logmel(self.mx.array(audio, dtype=self.mx.float32),
                              self.model.preprocessor_config)
        return self.model.generate(mel)[0].text.strip()


class Whisper:
    def __init__(self):
        import mlx_whisper
        self.t = mlx_whisper.transcribe
        self(np.zeros(RATE, dtype=np.float32))          # load weights now

    def __call__(self, audio):
        out = self.t(audio, path_or_hf_repo=MODELS["whisper"], language="en",
                     condition_on_previous_text=False, verbose=None)
        return out["text"].strip()


def emit(**event):
    sys.stdout.write(json.dumps(event) + "\n")
    sys.stdout.flush()


class Session:
    """Audio of the dictation in progress, shared by the reader and the inference thread."""
    def __init__(self):
        self.lock = threading.Condition()
        self.id = None
        self.pcm = bytearray()
        self.ending = False
        self.done_upto = 0           # bytes covered by the last partial


def limit_memory():
    """MLX keeps freed GPU buffers in a cache for reuse, and never shrinks it by itself:
    measured 2026-11-28, Parakeet grew to an 11 GB footprint after a few long dictations,
    re-transcribed twice a second. Cap the cache; it is emptied after each dictation too."""
    import mlx.core as mx
    mx.set_cache_limit(256 * 1024 * 1024)
    return mx


def serve(name):
    mx = limit_memory()
    engine = (Parakeet if name == "parakeet" else Whisper)()
    engine(np.zeros(RATE // 2, dtype=np.float32))     # first pass compiles; pay it now
    s = Session()

    def audio(pcm):
        return np.frombuffer(bytes(pcm), dtype="<i2").astype(np.float32) / 32768.0

    def infer():
        while True:
            with s.lock:
                while not (s.ending or (s.id is not None and
                           len(s.pcm) - s.done_upto >= PARTIAL_EVERY * RATE * 2)):
                    s.lock.wait()
                sid, pcm, final = s.id, bytes(s.pcm), s.ending
                if final:
                    s.id, s.pcm, s.ending, s.done_upto = None, bytearray(), False, 0
                else:
                    s.done_upto = len(pcm)
            if sid is None:
                continue
            if not final and len(pcm) < PARTIAL_MIN * RATE * 2:
                continue
            t0 = time.perf_counter()
            try:
                text = engine(audio(pcm)) if len(pcm) >= RATE // 5 else ""
            except Exception as exc:                   # reported, never raised
                emit(event="error", id=sid, message=str(exc))
                continue
            if final:
                mx.clear_cache()
                emit(event="final", id=sid, text=text, seconds=round(time.perf_counter() - t0, 3),
                     active_mb=round(mx.get_active_memory() / 2**20),
                     peak_mb=round(mx.get_peak_memory() / 2**20))
                mx.reset_peak_memory()
            else:
                with s.lock:
                    still = s.id == sid and not s.ending
                if still:
                    emit(event="partial", id=sid, text=text)

    threading.Thread(target=infer, daemon=True).start()
    emit(event="ready", engine=name)
    for line in sys.stdin:
        try:
            msg = json.loads(line)
        except ValueError:
            continue
        cmd = msg.get("cmd")
        with s.lock:
            if cmd == "begin":
                s.id, s.pcm, s.ending, s.done_upto = msg.get("id"), bytearray(), False, 0
            elif cmd == "audio" and s.id is not None and not s.ending:
                s.pcm += base64.b64decode(msg.get("pcm", ""))
            elif cmd == "end" and s.id is not None:
                s.ending = True
            elif cmd == "cancel":
                s.id, s.pcm, s.ending, s.done_upto = None, bytearray(), False, 0
            s.lock.notify_all()


def main():
    name = sys.argv[1] if len(sys.argv) > 1 else "parakeet"
    if name not in MODELS:
        sys.exit(f"engine must be one of {', '.join(MODELS)}")
    if "--file" in sys.argv:
        import soundfile as sf
        engine = (Parakeet if name == "parakeet" else Whisper)()
        for path in sys.argv[sys.argv.index("--file") + 1:]:
            a, rate = sf.read(path, dtype="float32", always_2d=True)
            a = a.mean(axis=1)
            if rate != RATE:
                import soxr
                a = soxr.resample(a, rate, RATE)
            t0 = time.perf_counter()
            text = engine(a.astype(np.float32))
            print(f"{time.perf_counter() - t0:.2f}s  {text}")
        return
    serve(name)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
