#!/usr/bin/env bash
# run-state.sh — durable state for a /harness-goal run, so a crashed or compacted session resumes
# from a record instead of from whatever the model can reconstruct.
#
# Storage: .harness/runs/<RUN-ID>/events.jsonl — append-only, one JSON object per line (no JSON
# rewriting, no jq), committed with the repo as the audit trail of the loop. .harness/runs/ACTIVE
# (gitignored) names the run in progress in this checkout.
#
# usage: run-state.sh start "<goal>"                 new run, becomes ACTIVE; prints its id
#        run-state.sh bind <REQ-ID>                  the active run works on this REQ (after step 3)
#        run-state.sh phase <phase> <status> [note]  status: started | done | skipped | failed
#        run-state.sh gate <gate1|gate2|gate3> <passed|rejected> [by] [--req REQ-ID]
#        run-state.sh task <task> <status> [worktree]
#        run-state.sh show [RUN-ID|REQ-ID]           summary (default: the active run)
#        run-state.sh resume                         exit 0 + summary + next step when an unfinished
#                                                    run is active; exit 1 when there is none
#        run-state.sh close [done|abandoned]
#
# Phases, in loop order (harness-goal.md step numbers):
#   preflight(0) grill(1) deep-dive(2) triage(2b) plan(2c) refine(3) story(4) implement(5)
#   review(5.6) e2e(6) pr(7) verify(8) deploy(9) close(10)
# `gate --req` (used by approve-requirement.sh) records against the run bound to that REQ even when
# it isn't the active one; with no such run it is a silent no-op.

set -u
RUNS=".harness/runs"
PHASES="preflight grill deep-dive triage plan refine story implement review e2e pr verify deploy close"

die() { echo "run-state: $*" >&2; exit 1; }
[ -d .harness ] || die "no .harness/ here - run from the project root."

jstr() {   # raw -> JSON string body
  local s="${1:0:500}"
  s=$(printf '%s' "$s" | tr '\n\r\t' '   ' | tr -d '\000-\010\013\014\016-\037')
  s="${s//\\/\\\\}"; s="${s//\"/\\\"}"
  printf '%s' "$s"
}
field() { sed -nE "s/.*\"$1\":\"(([^\"\\\\]|\\\\.)*)\".*/\1/p" | sed 's/\\"/"/g; s/\\\\/\\/g'; }

active() { [ -f "$RUNS/ACTIVE" ] && tr -d '\r\n ' < "$RUNS/ACTIVE"; }

run_for_req() {   # newest run bound to REQ-ID
  local id="$1" f
  # Run ids are RUN-<UTC timestamp>, so a reverse glob sort is newest-first (no ls parsing).
  local runs=("$RUNS"/RUN-*/events.jsonl) i
  for ((i = ${#runs[@]} - 1; i >= 0; i--)); do
    f="${runs[i]}"; [ -f "$f" ] || continue
    grep -q "\"event\":\"bind\",\"req\":\"$id\"" "$f" && { basename "$(dirname "$f")"; return 0; }
  done
  return 1
}

emit() {   # emit <run-id> <json fields without braces>
  local run="$1"
  [ -d "$RUNS/$run" ] || die "no run $run"
  printf '{"ts":"%s",%s}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$2" >> "$RUNS/$run/events.jsonl"
}

need_active() { local r; r=$(active); [ -n "$r" ] && [ -d "$RUNS/$r" ] || die "no active run - start one with: run-state.sh start \"<goal>\""; printf '%s' "$r"; }

summary() {   # summary <run-id>
  local run="$1" f="$RUNS/$1/events.jsonl" goal req last_phase last_status
  [ -f "$f" ] || die "no run $run"
  goal=$(grep '"event":"start"' "$f" | head -1 | field goal)
  req=$(grep '"event":"bind"' "$f" | tail -1 | field req)
  echo "run:   $run"
  echo "goal:  $goal"
  echo "req:   ${req:-(not bound yet)}"
  echo "state: $(grep -q '"event":"close"' "$f" && grep '"event":"close"' "$f" | tail -1 | field status || echo open)"
  echo "phases:"
  local p st
  for p in $PHASES; do
    st=$(grep "\"event\":\"phase\",\"phase\":\"$p\"" "$f" | tail -1 | field status)
    [ -n "$st" ] && printf '  %-10s %s\n' "$p" "$st"
  done
  if grep -q '"event":"gate"' "$f"; then
    echo "gates:"
    grep '"event":"gate"' "$f" | while IFS= read -r l; do
      printf '  %-10s %-8s by %s at %s\n' "$(printf '%s' "$l" | field gate)" "$(printf '%s' "$l" | field status)" \
        "$(printf '%s' "$l" | field by)" "$(printf '%s' "$l" | field ts)"
    done
  fi
  if grep -q '"event":"task"' "$f"; then
    echo "tasks:"
    grep '"event":"task"' "$f" | field task | awk '!s[$0]++' | while IFS= read -r t; do
      l=$(grep "\"event\":\"task\",\"task\":\"$(jstr "$t")\"" "$f" | tail -1)
      printf '  %-20s %-10s %s\n' "$t" "$(printf '%s' "$l" | field status)" "$(printf '%s' "$l" | field worktree)"
    done
  fi
  last_phase=$(grep '"event":"phase"' "$f" | tail -1 | field phase)
  last_status=$(grep '"event":"phase"' "$f" | tail -1 | field status)
  if [ -z "$last_phase" ]; then
    echo "next:  preflight (step 0)"
  elif [ "$last_status" = started ] || [ "$last_status" = failed ]; then
    echo "next:  resume $last_phase (it was $last_status, never finished)"
  else
    local nxt="" seen=0
    for p in $PHASES; do
      [ "$seen" -eq 1 ] && { nxt="$p"; break; }
      [ "$p" = "$last_phase" ] && seen=1
    done
    echo "next:  ${nxt:-close} (after $last_phase $last_status)"
  fi
}

cmd="${1:-}"; [ $# -gt 0 ] && shift
case "$cmd" in
  start)
    [ $# -ge 1 ] || die 'usage: run-state.sh start "<goal>"'
    r=$(active)
    if [ -n "$r" ] && [ -d "$RUNS/$r" ] && ! grep -q '"event":"close"' "$RUNS/$r/events.jsonl"; then
      die "run $r is still open - resume it, or close it first: run-state.sh close abandoned"
    fi
    id="RUN-$(date -u +%Y%m%d-%H%M%S)"
    mkdir -p "$RUNS/$id"
    printf '%s\n' "$id" > "$RUNS/ACTIVE"
    emit "$id" "\"event\":\"start\",\"goal\":\"$(jstr "$1")\",\"by\":\"$(jstr "$(git config user.name 2>/dev/null || echo "${USER:-}")")\""
    echo "$id"
    ;;
  bind)
    [ $# -ge 1 ] || die "usage: run-state.sh bind <REQ-ID>"
    case "$1" in REQ-[0-9]*) ;; *) die "expected a REQ id like REQ-012" ;; esac
    r=$(need_active); emit "$r" "\"event\":\"bind\",\"req\":\"$1\""
    ;;
  phase)
    [ $# -ge 2 ] || die "usage: run-state.sh phase <phase> <started|done|skipped|failed> [note]"
    case " $PHASES " in *" $1 "*) ;; *) die "unknown phase '$1' (one of: $PHASES)" ;; esac
    case "$2" in started|done|skipped|failed) ;; *) die "status must be started|done|skipped|failed" ;; esac
    r=$(need_active); emit "$r" "\"event\":\"phase\",\"phase\":\"$1\",\"status\":\"$2\",\"note\":\"$(jstr "${3:-}")\""
    ;;
  gate)
    REQ=""; ARGS=()
    while [ $# -gt 0 ]; do case "$1" in --req) shift; REQ="${1:-}" ;; *) ARGS+=("$1") ;; esac; shift; done
    set -- "${ARGS[@]+"${ARGS[@]}"}"
    [ $# -ge 2 ] || die "usage: run-state.sh gate <gate1|gate2|gate3> <passed|rejected> [by] [--req REQ-ID]"
    case "$1" in gate1|gate2|gate3) ;; *) die "gate must be gate1|gate2|gate3" ;; esac
    case "$2" in passed|rejected) ;; *) die "status must be passed|rejected" ;; esac
    if [ -n "$REQ" ]; then r=$(run_for_req "$REQ") || exit 0; else r=$(need_active); fi
    emit "$r" "\"event\":\"gate\",\"gate\":\"$1\",\"status\":\"$2\",\"by\":\"$(jstr "${3:-}")\""
    ;;
  task)
    [ $# -ge 2 ] || die "usage: run-state.sh task <task> <status> [worktree]"
    r=$(need_active); emit "$r" "\"event\":\"task\",\"task\":\"$(jstr "$1")\",\"status\":\"$(jstr "$2")\",\"worktree\":\"$(jstr "${3:-}")\""
    ;;
  show)
    if [ $# -ge 1 ]; then
      case "$1" in REQ-[0-9]*) r=$(run_for_req "$1") || die "no run bound to $1" ;; *) r="$1" ;; esac
    else r=$(need_active); fi
    summary "$r"
    ;;
  resume)
    r=$(active)
    [ -n "$r" ] && [ -f "$RUNS/$r/events.jsonl" ] || exit 1
    grep -q '"event":"close"' "$RUNS/$r/events.jsonl" && exit 1
    summary "$r"
    ;;
  close)
    st="${1:-done}"; case "$st" in done|abandoned) ;; *) die "close status must be done|abandoned" ;; esac
    r=$(need_active); emit "$r" "\"event\":\"close\",\"status\":\"$st\""
    rm -f "$RUNS/ACTIVE"
    echo "closed $r ($st)"
    ;;
  *) sed -n '2,24p' "$0"; [ -z "$cmd" ] && exit 1; die "unknown command '$cmd'" ;;
esac
