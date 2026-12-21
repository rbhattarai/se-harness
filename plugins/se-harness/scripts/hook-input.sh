#!/usr/bin/env bash
# hook-input.sh — sourced by every se-harness hook script (not run directly).
# One place that turns a hook's stdin JSON into shell variables, whatever surface sent it:
#
#   Claude Code / VS Code    {"tool_name":"Bash","tool_input":{"command":"git push"}}
#   Copilot coding agent     {"tool_name":"bash","tool_input":{"command":"git push"}}   (snake_case)
#   Copilot CLI              {"toolName":"bash","toolArgs":"{\"command\":\"git push\"}"} (args are a
#                            JSON-ENCODED STRING — a plain grep for "command" misses it, which used
#                            to let every Copilot CLI push straight through the gate)
#
# Keys are searched breadth-first through the whole document, descending into string values
# that are themselves JSON, so a new nesting shape does not silently fail open.
#
#   hook_read_input                        read stdin once into HOOK_INPUT
#   hook_parse VAR=key1,key2 VAR2*=k3      set VAR to the first string value found under any of
#                                          the keys; VAR2* (star) collects every value, one per line
#   hook_log <hook> <decision> <reason> [subject]
#                                          append one JSON line to .harness/logs/hooks.jsonl
#                                          (only when .harness/ exists; SE_HARNESS_HOOK_LOG=0 disables)
#
# Parser: python3/python when present (exact); otherwise a grep fallback that also unwraps one level
# of JSON string encoding. No jq dependency.

HOOK_INPUT="${HOOK_INPUT:-}"

hook_read_input() {
  HOOK_INPUT=$(cat 2>/dev/null || true)
}

_HOOK_PY='
import json, sys
try:
    sys.stdout.reconfigure(newline="\n")   # Windows python would emit CRLF -> values ending in \r
except Exception:
    pass
specs = []
for a in sys.argv[1:]:
    var, keys = a.split("=", 1)
    specs.append((var.rstrip("*"), var.endswith("*"), keys.split(",")))
try:
    doc = json.loads(sys.stdin.read())
except Exception:
    sys.exit(3)
wanted = {k for _, _, ks in specs for k in ks}
found = {}                      # key -> [values in breadth-first order]
queue = [doc]
while queue:
    nxt = []
    for o in queue:
        if isinstance(o, dict):
            for k, v in o.items():
                if k in wanted and isinstance(v, (str, int, float)) and not isinstance(v, bool):
                    found.setdefault(k, []).append(str(v))
                nxt.append(v)
        elif isinstance(o, list):
            nxt.extend(o)
        elif isinstance(o, str):
            s = o.strip()
            if s[:1] in "{[":
                try:
                    nxt.append(json.loads(s))
                except Exception:
                    pass
    queue = nxt
def esc(s):
    return s.replace("\\", "\\\\").replace("\n", "\\n").replace("\r", "\\r")
for var, many, keys in specs:
    vals = [v for k in keys for v in found.get(k, [])]
    out = "\n".join(vals) if many else (vals[0] if vals else "")
    print(var + "=" + esc(out))
'

_hook_unescape() { sed -E 's/\\"/"/g; s/\\\\/\\/g'; }

# grep fallback for one key: plain JSON first, then one level of string-encoded JSON.
_hook_grep_get() {
  local k="$1" src="$2" pat
  pat="\"$k\"[[:space:]]*:[[:space:]]*\"(\\\\.|[^\"\\\\])*\""
  printf '%s' "$src" | grep -oE "$pat" | sed -E "s/^\"$k\"[[:space:]]*:[[:space:]]*\"//; s/\"\$//" | _hook_unescape
}

hook_parse() {
  local py out line var val spec
  export PYTHONUTF8=1 PYTHONIOENCODING=utf-8
  for py in python3 python; do
    command -v "$py" >/dev/null 2>&1 || continue
    out=$(printf '%s' "$HOOK_INPUT" | "$py" -c "$_HOOK_PY" "$@" 2>/dev/null)
    case $? in
      0)
        while IFS= read -r line; do
          line="${line%$'\r'}"
          var="${line%%=*}"; val="${line#*=}"
          printf -v "$var" '%b' "$val"
        done <<< "$out"
        return 0 ;;
      3) break ;;          # not JSON at all: the grep fallback is as good as it gets
    esac                   # anything else (e.g. the Windows Store python stub): try the next one
  done
  # Fallback: no usable python.
  local unwrapped many keys k vals
  unwrapped=$(printf '%s' "$HOOK_INPUT" | _hook_unescape)
  for spec in "$@"; do
    var="${spec%%=*}"; keys="${spec#*=}"; many=0
    case "$var" in *\*) many=1; var="${var%\*}" ;; esac
    vals=""
    for k in ${keys//,/ }; do
      val=$(_hook_grep_get "$k" "$HOOK_INPUT")
      [ -n "$val" ] || val=$(_hook_grep_get "$k" "$unwrapped")
      [ -n "$val" ] && vals="${vals:+$vals
}$val"
    done
    [ "$many" -eq 1 ] || vals="${vals%%
*}"
    printf -v "$var" '%s' "$vals"
  done
  return 0
}

# --- shell command → its code ------------------------------------------------------------------
# hook_shell_code <command>   prints the command reduced to what the shell itself runs, on one line:
#   - heredoc bodies are dropped (a `python - <<'EOF' … EOF` body is data, not commands)
#   - quoted text containing whitespace or shell punctuation becomes Q (a commit message's
#     `<noreply@…>` is not a redirect); quoted text without any is unquoted ("$P/x.sh" → $P/x.sh)
#   - newlines outside quotes become `;`
# A seatbelt-grade reduction, not a shell parser: the hooks use it to avoid flagging data as code.
_HOOK_SHELL_CODE_AWK='
{
  line = $0; sub(/\r$/, "", line)
  if (delim != "") { t = line; sub(/^\t+/, "", t); sub(/[ \t]+$/, "", t); if (t == delim) delim = ""; next }
  buf = buf line "\n"
  if (match(line, /(^|[^<])<<-?[ \t]*["\047]?[A-Za-z_][A-Za-z0-9_]*/)) {
    d = substr(line, RSTART, RLENGTH); sub(/^[^<]*<<-?[ \t]*["\047]?/, "", d); delim = d
  }
}
END {
  out = ""; n = length(buf); i = 1
  while (i <= n) {
    c = substr(buf, i, 1)
    if (c == "\\") { out = out substr(buf, i, 2); i += 2; continue }
    if (c == "\047" || c == "\"") {
      q = c; j = i + 1; s = ""
      while (j <= n) {
        d = substr(buf, j, 1)
        if (q == "\"" && d == "\\") { s = s substr(buf, j, 2); j += 2; continue }
        if (d == q) break
        s = s d; j++
      }
      if (s ~ /[ \t\n;&|<>()]/) out = out "Q"; else out = out s
      i = j + 1; continue
    }
    if (c == "\n") c = ";"
    out = out c; i++
  }
  print out
}'
hook_shell_code() {
  local c="$1"
  # The grep fallback leaves JSON newlines as a literal \n: make them real when there are none.
  case "$c" in *$'\n'*) ;; *'\n'*) c=$(printf '%s' "$c" | sed 's/\\n/\
/g') ;; esac
  printf '%s\n' "$c" | awk "$_HOOK_SHELL_CODE_AWK"
}

# hook_runs <code> <name> [allowed-subcommand]
#   0 when a simple command in <code> (from hook_shell_code) runs the script <name> (name.sh, a
#   path ending in it, the se-harness.sh launcher's <name> subcommand, or a $VAR assigned to it
#   earlier in the same command) with any first argument but [allowed-subcommand]. 1 otherwise.
hook_runs() {
  local code="$1" name="$2" allow="${3:-}" seg w vars=" " v
  while IFS= read -r seg; do
    set -f; # shellcheck disable=SC2086
    set -- $seg; set +f
    while [ $# -gt 0 ]; do
      case "$1" in
        [A-Za-z_]*=*)
          v="${1#*=}"; v="${v##*/}"; [ "${v%.sh}" = "$name" ] && vars="$vars${1%%=*} "
          shift ;;
        bash|sh|zsh|exec|command|env|nohup|time|sudo|source|.|then|do|else|if|while|until|'!'|-*) shift ;;
        *) break ;;
      esac
    done
    [ $# -gt 0 ] || continue
    w="$1"
    case "$w" in
      '$'*) v="${w#\$}"; v="${v#\{}"; v="${v%\}}"; case "$vars" in *" $v "*) w="$name" ;; esac ;;
    esac
    w="${w##*/}"; w="${w%.sh}"
    if [ "$w" = se-harness ]; then shift; w="${1:-}"; fi
    [ "$w" = "$name" ] || continue
    [ -n "$allow" ] && [ "${2:-}" = "$allow" ] && continue
    return 0
  done < <(printf '%s\n' "$code" | tr ';&|(){}`' '\n\n\n\n\n\n\n\n')
  return 1
}

# --- decision log ------------------------------------------------------------------------------
_hook_jstr() {   # raw -> JSON string body: truncate first (never split an escape), drop controls, escape
  local s="${1:0:300}"
  s=$(printf '%s' "$s" | tr '\n\r\t' '   ' | tr -d '\000-\010\013\014\016-\037')
  s="${s//\\/\\\\}"; s="${s//\"/\\\"}"
  printf '%s' "$s"
}

hook_log() {
  [ "${SE_HARNESS_HOOK_LOG:-1}" != 0 ] || return 0
  [ -d .harness ] || return 0
  local dir=.harness/logs f
  f="$dir/hooks.jsonl"
  mkdir -p "$dir" 2>/dev/null || return 0
  # Rotate at ~1 MB so a long-lived checkout never grows this without bound.
  if [ -f "$f" ] && [ "$(wc -c < "$f" 2>/dev/null || echo 0)" -gt 1048576 ]; then
    mv -f "$f" "$f.1" 2>/dev/null || true
  fi
  printf '{"ts":"%s","hook":"%s","decision":"%s","reason":"%s","subject":"%s"}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(_hook_jstr "$1")" "$(_hook_jstr "$2")" \
    "$(_hook_jstr "$3")" "$(_hook_jstr "${4:-}")" >> "$f" 2>/dev/null || true
}
