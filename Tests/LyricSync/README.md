# Lyric sync check

Measures how well the lyrics follow each song, against labels: when each lyric line really starts.
It runs the app's own lyric search, separation and preparation code on the Mac.

## What it reports

For each song, on the parts a user typically sings (suggested chorus, first verse, a part starting
inside a phrase):

- **trimmer**: the Select Clip screen, which shows the synced lyrics as found (no correction).
- **recording**: the recording screen, after preparation moved the lines onto the sung vocals.

| Column | Meaning |
|---|---|
| start ≤0.3 s / ≤0.5 s | share of labelled lines whose shown start is that close to the label |
| median \|err\| | typical distance between shown and labelled start |
| right line shown | share of the 2 s after each labelled start in which the screen highlights that line |

Target: 95% of lines within 0.3 s on the recording screen.

## Labels

Labels live next to the songs, in `test-media/labels/<song name>.json` (not committed: `test-media/`
is ignored). Two kinds:

- **tap** (gold): a person taps along in `label.html`. Any language.
- **asr** (silver): words the on-device recognizer hears in the separated vocals, English only. A
  line is labelled only when its first three words are heard in a row within 3 s of the synced time.
  Accurate to about 0.2 s, so it can't tell 0.3 s apart reliably; prefer tap labels.
- `words-label` takes words heard by another recognizer. Tried with whisper.cpp (large-v3-turbo,
  DTW word times) on three Indonesian songs on 2026-11-27: its word times were 1–2.5 s off (a line
  the vocals start at 35.4 s was stamped 34.1 s), so those labels were thrown away. Don't use
  whisper.cpp word times as labels.

Keep some labelled songs aside and never tune thresholds on them, so the numbers stay honest.

## Steps

```bash
# 1. The lyric lines the app finds, for labelling
Tests/LyricSync/run.sh lines test-media/<song>.mp3

# 2a. Tap labels: open Tests/LyricSync/label.html in a browser, load the song and its .lines.json,
#     tap Space at each line start, Download, save as test-media/labels/<song name>.json
# 2b. Or, for an English song, silver labels:
Tests/LyricSync/run.sh asr-label test-media/<song>.mp3

# 3. Measure the working tree, or the app as it was at a commit
Tests/LyricSync/run.sh eval test-media/*.mp3
Tests/LyricSync/run.sh --ref HEAD eval test-media/*.mp3
```

The lyrics come from LRCLIB (network), so a run may pick another upload than an earlier run did.
Separated stems are cached in `$LYRIC_SYNC_WORK` (default `$TMPDIR/finpro-lyric-sync`).
