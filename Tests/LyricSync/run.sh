#!/bin/zsh
# Lyric sync check on the Mac, against labelled songs (see README.md).
#
#   Tests/LyricSync/run.sh [--ref <git ref>] <lines|asr-label|eval> <song>…
#
# Builds LyricSyncEval with the app's lyric, separation and preparation code from the working
# tree, or from <git ref> (e.g. HEAD) to measure the app as it was. Work files (separated stems,
# compiled models) go to $LYRIC_SYNC_WORK (default: a folder in $TMPDIR, kept between runs).
set -euo pipefail

ROOT="${0:A:h:h:h}"
REF=""
if [[ "${1:-}" == "--ref" ]]; then REF="$2"; shift 2; fi
WORK="${LYRIC_SYNC_WORK:-${TMPDIR:-/tmp}/finpro-lyric-sync}"
mkdir -p "$WORK"

SRC="$ROOT"
TAG="worktree"
if [[ -n "$REF" ]]; then
  TAG="ref-$(git -C "$ROOT" rev-parse --short "$REF")"
  SRC="$WORK/$TAG"
  rm -rf "$SRC" && mkdir -p "$SRC"
  git -C "$ROOT" archive "$REF" finpro | tar -x -C "$SRC"
fi

[[ -d "$WORK/CrepeTiny.mlmodelc" ]] || xcrun coremlcompiler compile "$ROOT/finpro/Resources/CrepeTiny.mlmodel" "$WORK" > /dev/null
[[ -d "$WORK/HTDemucs.mlmodelc" ]] || xcrun coremlcompiler compile "$ROOT/finpro/Resources/HTDemucs.mlpackage" "$WORK" > /dev/null

# The code being measured decides which behaviour the tool mirrors.
FLAGS=()
grep -q "lineHoldAfterEnd" "$SRC/finpro/Presentation/Import/ImportSongViewModel.swift" && FLAGS+=(-D TRIMMER_HOLD)
grep -q "lyricLinesForTrim" "$SRC/finpro/Domain/UseCases/PrepareSongUseCase.swift" && FLAGS+=(-D RECUT_AFTER_BACKOFF)

BIN="$WORK/LyricSyncEval-$TAG"
xcrun swiftc -O -D DEBUG -swift-version 5 -suppress-warnings "${FLAGS[@]}" \
  $(find "$SRC/finpro/Domain" -name '*.swift') \
  "$SRC/finpro/Shared/DSP/CrepePitchDetector.swift" \
  "$SRC/finpro/Shared/DSP/CrepeEstimate.swift" \
  "$SRC/finpro/Shared/DSP/PitchMath.swift" \
  "$SRC/finpro/Shared/DSP/ShortTimeFourierTransform.swift" \
  "$SRC/finpro/Shared/DSP/DemucsSpectrogram.swift" \
  "$SRC/finpro/Data/Audio/CrepeAnalysisRepository.swift" \
  "$SRC/finpro/Data/Audio/AudioTranspositionRepositoryImpl.swift" \
  "$SRC/finpro/Data/Separation/CoreMLSeparationError.swift" \
  "$SRC/finpro/Data/Separation/HTDemucsStemSeparationRepository.swift" \
  "$SRC/finpro/Presentation/Import/LyricsProviding.swift" \
  $(find "$SRC/finpro/Data/Lyrics" -name '*.swift') \
  "$ROOT/Tests/LyricSync/main.swift" \
  -o "$BIN"

echo "measuring $TAG (${FLAGS[*]:-no flags})" >&2
"$BIN" "$WORK/CrepeTiny.mlmodelc" "$WORK/HTDemucs.mlmodelc" "$WORK" "$@" 2>&1 | grep -v "non-interleaved"
