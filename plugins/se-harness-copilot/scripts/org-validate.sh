#!/usr/bin/env bash
# org-validate.sh — PostToolUse hook on Edit/Write (v0).
# Machine-checkable second pass for org conventions (A5 #7, WaveMaker pattern B11):
# warns when an edit imports a library the org has banned, so the agent
# self-corrects toward internal/preferred libraries (compose-first rule).
#
# v0 rule source: .harness/org-rules.txt — one rule per line, format:
#   banned:<pattern>[:<replacement hint>]
# Example:
#   banned:moment:use dayjs (org standard)
#   banned:lodash:use @acme/utils
# Later phases generate this file from profile.yaml's org: section.
#
# Checks the text the edit WROTE (Edit new_string / MultiEdit edits / Write content) when the payload
# carries it, so a legacy file that already imports a banned library doesn't warn on every unrelated
# edit; falls back to the whole file when the payload has no content. Patterns are literal (a `.`
# in `@acme/utils.v2` matches a dot, not any character).
# Exit 2 surfaces the warning to the agent (PostToolUse can't undo the edit — it's feedback, not a block).

set -u
RULES=".harness/org-rules.txt"
[ -f "$RULES" ] || exit 0
HERE="$(dirname "${BASH_SOURCE[0]}")"

FILE=""; NEW=""
if [ -f "$HERE/hook-input.sh" ]; then
  # shellcheck source=hook-input.sh
  . "$HERE/hook-input.sh"
  hook_read_input
  hook_parse FILE=file_path,path,filePath 'NEW*=content,new_string,file_text,new_str,newString'
else
  INPUT=$(cat)
  FILE=$(printf '%s' "$INPUT" | grep -oE '"file_path"[[:space:]]*:[[:space:]]*"[^"]+"' | head -1 \
    | sed -E 's/.*:[[:space:]]*"([^"]+)"/\1/')
fi
FILE="${FILE//\\//}"
[ -n "$FILE" ] && [ -f "$FILE" ] || exit 0

# What to scan: the written text when we have it (fallback-parser escapes turned back into lines),
# else the file on disk.
if [ -n "$NEW" ]; then
  SCAN=$(printf '%s\n' "$NEW" | sed 's/\\n/\n/g')
else
  SCAN=$(cat "$FILE" 2>/dev/null)
fi

ere_escape() { printf '%s' "$1" | sed 's/[][\.*^$+?(){}|/]/\\&/g'; }

WARNED=0
while IFS= read -r rule || [ -n "$rule" ]; do
  rule="${rule%$'\r'}"
  case "$rule" in
    banned:*)
      body="${rule#banned:}"
      pattern="${body%%:*}"
      hint="${body#*:}"; [ "$hint" = "$body" ] && hint=""
      [ -n "$pattern" ] || continue
      # A pattern ending in a letter/digit names a whole module: `moment` must not also flag
      # `momentum-js`. A pattern ending in - / . _ @ is a deliberate prefix (`@acme/legacy-`).
      boundary=""
      case "$pattern" in *[A-Za-z0-9]) boundary="([\"'/<@]|\$)" ;; esac
      if printf '%s\n' "$SCAN" | grep -qE "(import|require|from|using)[^\"']*[\"'<]$(ere_escape "$pattern")${boundary}"; then
        echo "se-harness org rule: '$pattern' is banned by org conventions in $FILE.${hint:+ Hint: $hint}" >&2
        declare -F hook_log >/dev/null && hook_log org-validate warn "banned import '$pattern'" "$FILE"
        WARNED=1
      fi
      ;;
  esac
done < "$RULES"

# Surface warnings to the agent without failing the edit.
[ "$WARNED" -eq 1 ] && exit 2
exit 0
