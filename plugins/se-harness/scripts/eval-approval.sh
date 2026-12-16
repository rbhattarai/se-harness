#!/usr/bin/env bash
# eval-approval.sh — sourced by approve-eval-change.sh and gate-check.sh. What "a human approved this
# eval change" means, in one place - the same model as req-approval.sh for requirements:
#
#   .harness/approvals/evals/<feature>.rubric.approval     a feature's rubric (what "good" means)
#   .harness/approvals/evals/candidate-<id>.approval       an /harness-eval-improve candidate patch
#     kind: rubric | candidate
#     target: <path of the approved file>
#     fingerprint: sha256:<hex>      hash of the file, CR stripped (evalkit/versions.py file_hash)
#     approved_by: <name>
#     approved_at: <UTC ISO-8601>
#
# Edit the rubric after approval and the record goes stale: scores are provisional and gate-check.sh
# blocks push/PR until the human re-approves. approval-guard.sh keeps the agent from writing records.
#
#   eval_dir                    the project's eval dir (evals/ or .harness/evals/), empty if none
#   eval_file_fingerprint <f>   sha256:<hex>
#   eval_approval_state <record> <file>    ok | no-record | stale | missing-target  (exit 0 only for ok)
#   eval_unapproved_rubrics     "<feature>=<state>; ..." for every rubric that isn't ok (empty = all ok)

EVAL_APPROVALS_DIR=".harness/approvals/evals"

eval_dir() {
  local d
  for d in evals .harness/evals; do
    [ -f "$d/eval.config.json" ] && { printf '%s' "$d"; return 0; }
  done
  return 1
}

_eval_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1
  elif command -v shasum >/dev/null 2>&1; then shasum -a 256 | cut -d' ' -f1
  elif command -v openssl >/dev/null 2>&1; then openssl dgst -sha256 | sed 's/^.*= *//'
  else
    local py; for py in python3 python; do
      command -v "$py" >/dev/null 2>&1 && "$py" -c "import hashlib,sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())" 2>/dev/null && return
    done
    return 1
  fi
}

eval_file_fingerprint() {
  local h; h=$(tr -d '\r' < "$1" | _eval_sha256) || return 1
  printf 'sha256:%s\n' "$h"
}

eval_approval_state() {   # eval_approval_state <record> <file>
  local rec="$1" f="$2" want got
  [ -f "$f" ] || { echo missing-target; return 1; }
  [ -f "$rec" ] || { echo no-record; return 1; }
  want=$(sed -n 's/^fingerprint:[[:space:]]*//p' "$rec" | tr -d '\r' | head -1)
  got=$(eval_file_fingerprint "$f") || { echo stale; return 1; }
  if [ "$want" = "$got" ]; then echo ok; else echo stale; return 1; fi
}

eval_unapproved_rubrics() {
  local d r feat st out=""
  d=$(eval_dir) || return 0
  for r in "$d"/features/*/rubric.json; do
    [ -f "$r" ] || continue
    feat=$(basename "$(dirname "$r")")
    st=$(eval_approval_state "$EVAL_APPROVALS_DIR/$feat.rubric.approval" "$r")
    [ "$st" = ok ] || out="${out}${feat}=${st}; "
  done
  printf '%s' "$out"
}
