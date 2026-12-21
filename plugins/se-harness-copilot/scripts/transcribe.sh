#!/usr/bin/env bash
# transcribe.sh — local, timestamped transcript of a video or audio file with faster-whisper, for
# /harness-mem-wiki Step 5. Costs no model calls. Graphify's video extra (`graphifyy[video]`)
# installs faster-whisper but offers no command for a timestamped transcript, so a live trial
# wrote its own script; this is that script, shipped.
#
# usage: transcribe.sh <media-file> <out.txt> [glossary]
#   glossary   domain terms passed to the model as its initial prompt, so product and ticket names
#              aren't misheard ("loan-webapp, EMI, Jira SCRUM, ...")
# env:   SE_HARNESS_WHISPER_MODEL   model size (default base; small/medium are slower and better)
#        SE_HARNESS_WHISPER_PYTHON  a python that has faster_whisper (default: Graphify's uv tool
#                                   environment, then python3/python)
# out:   a header (source, model, language, duration, date, glossary), then one line per segment:
#        [mm:ss-mm:ss] text
# exit:  0 written · 1 usage or a failed run · 3 no python with faster_whisper found (install the
#        Graphify video extra: /harness-mem-graphify Step 2)

set -u
PROBE=0; [ "${1:-}" = --probe ] && PROBE=1     # --probe: exit 0 when faster_whisper is found, else 3
if [ "$PROBE" -eq 0 ]; then
  [ $# -ge 2 ] || { sed -n '7,16p' "$0" >&2; exit 1; }
  MEDIA="$1"; OUT="$2"; GLOSSARY="${3:-}"
  [ -f "$MEDIA" ] || { echo "transcribe: no such file: $MEDIA" >&2; exit 1; }
fi

has_fw() { "$1" -I -c "import faster_whisper" >/dev/null 2>&1; }
PY=""
for c in "${SE_HARNESS_WHISPER_PYTHON:-}" \
         "$(uv tool dir 2>/dev/null)/graphifyy/Scripts/python.exe" \
         "$(uv tool dir 2>/dev/null)/graphifyy/bin/python" python3 python; do
  [ -n "$c" ] || continue
  command -v "$c" >/dev/null 2>&1 || [ -x "$c" ] || continue
  has_fw "$c" && { PY="$c"; break; }
done
[ -n "$PY" ] || {
  echo "transcribe: no python with faster_whisper found (looked in Graphify's uv environment, then python3/python)." >&2
  echo "  Install the video extra: uv tool install --reinstall \"graphifyy[video]\"" >&2
  exit 3
}
[ "$PROBE" -eq 0 ] || { echo "faster_whisper: $PY"; exit 0; }

mkdir -p "$(dirname "$OUT")" || exit 1
# -I: isolated, so nothing from the current directory or the user's site-packages is imported.
"$PY" -I -c '
import datetime, os, sys, time
from pathlib import Path
from faster_whisper import WhisperModel

media, out, glossary = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
name = os.environ.get("SE_HARNESS_WHISPER_MODEL", "base")
t0 = time.time()
model = WhisperModel(name, device="cpu", compute_type="int8")
segments, info = model.transcribe(str(media), beam_size=5, initial_prompt=glossary or None)

def ts(s):
    return "%02d:%02d" % (int(s // 60), int(s % 60))

lines = ["[%s-%s] %s" % (ts(s.start), ts(s.end), s.text.strip()) for s in segments if s.text.strip()]
head = [
    "# Transcript: " + media.name,
    "# source: " + media.as_posix(),
    "# model: faster-whisper %s (cpu, int8), lang=%s, duration=%.0fs, transcribed %s"
    % (name, info.language, info.duration, datetime.date.today().isoformat()),
    "# glossary prompt: " + (glossary or "(none)"),
    "",
]
out.write_text("\n".join(head + lines) + "\n", encoding="utf-8")
print("transcribe: %d segments, lang=%s, %.0fs -> %s" % (len(lines), info.language, time.time() - t0, out))
' "$MEDIA" "$OUT" "$GLOSSARY"
