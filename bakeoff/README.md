# STT bake-off

Pick the dictation engine on **your** voice, mic and vocabulary, not on a leaderboard.
Everything runs on this Mac. Clips, transcripts and `terms.txt` are git-ignored.

## Candidates

| Engine | What | Vocabulary hint (`+vocab`) |
|---|---|---|
| `whisper-large-v3` | OpenAI Whisper, MLX | `initial_prompt` listing your terms |
| `whisper-large-v3-turbo` | Whisper, 4 decoder layers, much faster | same |
| `parakeet-v2` | NVIDIA Parakeet TDT 0.6B v2, English only, MLX | beam search with word boosting (`PARAKEET_BOOST`, default 2.0) |
| `parakeet-v3` | Parakeet TDT 0.6B v3, multilingual | same |
| `apple-speech` | macOS SpeechAnalyzer, `SpeechTranscriber` | `AnalysisContext` contextual strings |
| `apple-dictation` | macOS SpeechAnalyzer, `DictationTranscriber` | same |

Any engine name plus `+vocab` is the biased variant, e.g. `parakeet-v2+vocab`.

## Steps

```bash
cd bakeoff
cp terms.example.txt terms.txt        # then put your real jargon in it
./apple/build.sh                      # once: builds the Apple engine CLI
uv run bakeoff.py record              # 30 to 50 clips, 5 to 30 s, how you really dictate
uv run bakeoff.py draft               # machine draft per clip
uv run bakeoff.py review              # listen, correct -> the reference text
uv run bakeoff.py run whisper-large-v3 whisper-large-v3-turbo parakeet-v2 parakeet-v3 \
    apple-speech apple-dictation
uv run bakeoff.py run whisper-large-v3-turbo+vocab parakeet-v2+vocab apple-dictation+vocab
uv run bakeoff.py score               # dev set
uv run bakeoff.py show parakeet-v2    # where one engine goes wrong
uv run bakeoff.py score --test        # once, at the end
```

First runs download models from Hugging Face (about 1 to 3 GB each, cached in
`~/.cache/huggingface`). The first `record` makes macOS ask for microphone access for your
terminal app. `BAKEOFF_DATA=/some/dir` points the tool at another data folder (for testing).

## Recording well

- Use the mic and room you will really use. Several clips with the fan on or music playing,
  if that is your normal.
- Real content: Claude prompts with file and project names, messages, notes, ids and numbers.
  Do not read prepared text; reading sounds different from thinking out loud.
- Mix lengths: short commands (3 to 5 s) matter as much as long ones.

## Reading the score

- **WER** on normalised text (lowercase, no punctuation, number words as digits). It measures
  the words, not the formatting.
- **terms**: occurrences of your `terms.txt` words in the reference that the engine wrote
  exactly (case-insensitive). `T12` for `T-12` is a miss, because that is what gets typed.
- **lat**: time to transcribe a clip with the model already loaded, roughly key release to
  text for a non-streaming design.
- **The test set** is a fixed third of the clips (by hash of the clip id). Tune vocab lists,
  boost weights and replacements on the dev set only.

The `draft` step biases references toward the drafting engine (default `whisper-large-v3`): if
you accept its mistakes, it scores better than it should. Correct by ear.
