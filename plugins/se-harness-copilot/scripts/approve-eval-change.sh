#!/usr/bin/env bash
# approve-eval-change.sh — the HUMAN side of eval changes. Run it yourself, in your own terminal:
# approval-guard.sh blocks the agent from running it or touching .harness/approvals/.
#
# usage: approve-eval-change.sh rubric <feature> [--yes] [--by NAME]
#            show the rubric (items, weights, critical flags, judge definitions) and its changelog,
#            confirm, record the approval. Until then the feature's scores are provisional and
#            gate-check.sh blocks push/PR.
#        approve-eval-change.sh candidate <id> [--yes] [--by NAME]
#            show an /harness-eval-improve candidate (report + patch), confirm, record it; only then
#            `eval-run.sh apply-candidate <id>` applies it.
#        approve-eval-change.sh revoke rubric <feature> | revoke candidate <id>
#        approve-eval-change.sh status       read-only: every rubric/candidate and its approval state
#
# Confirmation: on a terminal it asks; without one, --yes is required. Approver: --by, else
# `git config user.name`, else $USER.  exit: 0 done · 1 usage / not found / declined
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=eval-approval.sh
. "$HERE/eval-approval.sh"

die() { echo "approve-eval-change: $*" >&2; exit 1; }
YES=0; BY=""; ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --yes|-y) YES=1 ;;
    --by) shift; BY="${1:-}" ;;
    --by=*) BY="${1#--by=}" ;;
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
    *) ARGS+=("$1") ;;
  esac
  shift
done
set -- "${ARGS[@]+"${ARGS[@]}"}"
D=$(eval_dir) || die "no eval dir here (evals/ or .harness/evals/ with eval.config.json) - run this from the project root."

approver() {
  [ -n "$BY" ] && { printf '%s' "$BY"; return; }
  local n; n=$(git config user.name 2>/dev/null || true)
  printf '%s' "${n:-${USER:-${USERNAME:-unknown}}}"
}
confirm() {
  [ "$YES" -eq 1 ] && return 0
  [ -t 0 ] || die "not a terminal - re-run with --yes to approve non-interactively."
  local a; printf '%s [y/N] ' "$1" >&2; read -r a
  case "$a" in y|Y|yes|YES) return 0 ;; *) echo "not approved." >&2; return 1 ;; esac
}
target_of() {   # target_of rubric|candidate <name>
  case "$1" in
    rubric) printf '%s/features/%s/rubric.json' "$D" "$2" ;;
    candidate) printf '%s/candidates/%s/candidate.patch' "$D" "$2" ;;
    *) die "kind must be rubric or candidate" ;;
  esac
}
record_of() {
  case "$1" in rubric) printf '%s/%s.rubric.approval' "$EVAL_APPROVALS_DIR" "$2" ;; candidate) printf '%s/candidate-%s.approval' "$EVAL_APPROVALS_DIR" "$2" ;; esac
}
write_record() {   # write_record <kind> <name> <file>
  local rec fp
  rec=$(record_of "$1" "$2")
  fp=$(eval_file_fingerprint "$3") || die "cannot hash $3 (no sha256sum/shasum/openssl/python found)"
  mkdir -p "$EVAL_APPROVALS_DIR"
  { printf 'kind: %s\n' "$1"; printf 'target: %s\n' "$3"; printf 'fingerprint: %s\n' "$fp"
    printf 'approved_by: %s\n' "$(approver)"; printf 'approved_at: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"; } > "$rec"
  echo "approved: $1 $2 by $(approver) ($fp) -> $rec"
}
show() {   # show <kind> <file>
  echo "=== $1: $2"
  if [ "$1" = rubric ]; then
    for py in python3 python; do
      command -v "$py" >/dev/null 2>&1 || continue
      "$py" -I - "$2" <<'PY' && break
import json, sys
r = json.load(open(sys.argv[1], encoding="utf-8"))
print(f"rubric {r.get('id')} v{r.get('version')}")
for c in (r.get("changelog") or [])[-3:]:
    print("  changelog:", c)
for i in r.get("items", []):
    kind = "judge" if i.get("check") == "judge" else i.get("type", "?")
    print(f"  - {i.get('id')} [{kind}] weight {i.get('weight', 1)}{' CRITICAL' if i.get('critical') else ''}")
    if i.get("question"):
        print(f"      Q: {i['question']}")
    if i.get("pass"):
        print(f"      PASS: {i['pass']}")
    if i.get("fail"):
        print(f"      FAIL: {i['fail']}")
PY
    done
  else
    local rep; rep="$(dirname "$2")/report.md"
    [ -f "$rep" ] && sed 's/^/  | /' "$rep" | head -60
    echo "--- patch ($(wc -l < "$2" | tr -d ' ') lines) ---"; head -80 "$2"
  fi
}

case "${1:-}" in
  status)
    for r in "$D"/features/*/rubric.json; do
      [ -f "$r" ] || continue
      f=$(basename "$(dirname "$r")")
      printf '%-10s %-28s %s\n' rubric "$f" "$(eval_approval_state "$(record_of rubric "$f")" "$r")"
    done
    for c in "$D"/candidates/*/candidate.patch; do
      [ -f "$c" ] || continue
      id=$(basename "$(dirname "$c")")
      printf '%-10s %-28s %s\n' candidate "$id" "$(eval_approval_state "$(record_of candidate "$id")" "$c")"
    done ;;
  revoke)
    [ $# -ge 3 ] || die "usage: approve-eval-change.sh revoke rubric|candidate <name>"
    confirm "Revoke approval of $2 $3?" || exit 1
    rm -f "$(record_of "$2" "$3")"; echo "revoked: $2 $3" ;;
  rubric|candidate)
    [ $# -ge 2 ] || die "usage: approve-eval-change.sh $1 <name>"
    f=$(target_of "$1" "$2"); [ -f "$f" ] || die "no $f"
    show "$1" "$f"
    confirm "Approve $1 $2 as shown?" || exit 1
    write_record "$1" "$2" "$f" ;;
  *) die "usage: approve-eval-change.sh rubric <feature> | candidate <id> | revoke rubric|candidate <name> | status" ;;
esac
