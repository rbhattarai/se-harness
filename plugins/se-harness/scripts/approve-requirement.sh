#!/usr/bin/env bash
# approve-requirement.sh — the HUMAN side of HITL gate 1. Run it yourself, in your own terminal:
# approval-guard.sh blocks the agent from running it or touching .harness/approvals/.
#
# usage: approve-requirement.sh <REQ-ID> [--yes] [--by "<name>"]
#            show what is being approved, confirm, set `status: approved` and write the approval
#            record (.harness/approvals/REQ-NNN.approval) that gate-check.sh requires
#        approve-requirement.sh revoke <REQ-ID>     delete the record, set status back to draft
#        approve-requirement.sh status [REQ-ID]     read-only: each REQ's status + record state
#        approve-requirement.sh adopt [--yes]       upgrade path: record approval for every REQ that
#                                                   is already approved/in-progress but has no record
#                                                   (projects that predate approval records)
#
# Confirmation: on a terminal it asks before writing; without one, --yes is required (no silent
# approvals from scripts). Approver name: --by, else `git config user.name`, else $USER.
# exit: 0 done · 1 usage / not found / declined · 2 refused (epic, done, open questions with --strict)

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=req-approval.sh
. "$HERE/req-approval.sh"

die() { echo "approve-requirement: $*" >&2; exit 1; }

YES=0; BY=""; ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --yes|-y) YES=1 ;;
    --by) shift; BY="${1:-}" ;;
    --by=*) BY="${1#--by=}" ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) ARGS+=("$1") ;;
  esac
  shift
done
set -- "${ARGS[@]+"${ARGS[@]}"}"
[ -d .harness/requirements ] || die "no .harness/requirements/ here - run this from the project root."

approver() {
  [ -n "$BY" ] && { printf '%s' "$BY"; return; }
  local n; n=$(git config user.name 2>/dev/null || true)
  printf '%s' "${n:-${USER:-${USERNAME:-unknown}}}"
}

confirm() {   # confirm <question>
  [ "$YES" -eq 1 ] && return 0
  [ -t 0 ] || die "not a terminal - re-run with --yes to approve non-interactively."
  local a; printf '%s [y/N] ' "$1" >&2; read -r a
  case "$a" in y|Y|yes|YES) return 0 ;; *) echo "not approved." >&2; return 1 ;; esac
}

req_file() {
  local id="$1"
  case "$id" in REQ-[0-9]*) ;; [0-9]*) id="REQ-$id" ;; *) die "expected a REQ id like REQ-012, got '$1'" ;; esac
  [ -f ".harness/requirements/$id.md" ] || die "no .harness/requirements/$id.md"
  printf '.harness/requirements/%s.md' "$id"
}

set_status() {   # set_status <file> <status> — first `status:` line of the frontmatter only
  local f="$1" s="$2" tmp
  tmp="$f.tmp.$$"
  awk -v s="$s" '/^---\r?$/ { n++ }
       n == 1 && !done && /^status:/ {
         cr = ($0 ~ /\r$/) ? "\r" : ""; line = $0; sub(/\r$/, "", line)
         c = ""; if (match(line, /[ \t]+#.*$/)) c = substr(line, RSTART)
         print "status: " s c cr; done = 1; next }
       { print }' "$f" > "$tmp" && mv "$tmp" "$f"
}

write_record() {   # write_record <file>
  local f="$1" rec fp
  rec=$(approval_record_path "$f")
  fp=$(req_fingerprint "$f") || die "cannot hash $f (no sha256sum/shasum/openssl/python found)"
  mkdir -p "$APPROVALS_DIR"
  {
    printf 'req: %s\n' "$(basename "$f" .md)"
    printf 'fingerprint: %s\n' "$fp"
    printf 'approved_by: %s\n' "$(approver)"
    printf 'approved_at: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  } > "$rec"
  # Record gate 1 in the run log when a goal-loop run is bound to this REQ.
  [ -f "$HERE/run-state.sh" ] && bash "$HERE/run-state.sh" gate gate1 passed "$(approver)" --req "$(basename "$f" .md)" >/dev/null 2>&1 || true
  echo "approved: $(basename "$f" .md) by $(approver) ($fp) -> $rec"
}

show_summary() {   # what the human is approving
  local f="$1"
  echo "=== $(basename "$f" .md): $(sed -nE 's/^# (REQ-[0-9]+: )?//p' "$f" | head -1)"
  echo "status: $(req_status "$f")"
  _req_approved_text "$f" | sed 's/^/  | /' | head -60
  local linked
  linked=$(req_linked_files "$f")
  if [ -n "$linked" ]; then
    echo "Approving also covers these spec files in full (read them before you confirm):"
    printf '%s\n' "$linked" | sed 's/^/  - /'
  fi
  local open
  open=$(awk '/^## Open questions/ { o = 1; next } /^## / { o = 0 } o && /^[ \t]*- / && !/<anything/' "$f")
  if [ -n "$open" ]; then
    echo "WARNING: 'Open questions' is not empty - the template says it must be before approval:"
    printf '%s\n' "$open" | sed 's/^/  /'
  fi
}

cmd="${1:-}"
case "$cmd" in
  status)
    shift
    if [ $# -gt 0 ]; then files=$(req_file "$1"); else files=$(ls .harness/requirements/REQ-*.md 2>/dev/null); fi
    for f in $files; do
      printf '%-10s %-12s %s\n' "$(basename "$f" .md)" "$(req_status "$f")" "$(approval_state "$f")"
    done
    ;;
  revoke)
    shift; [ $# -ge 1 ] || die "usage: approve-requirement.sh revoke <REQ-ID>"
    f=$(req_file "$1")
    confirm "Revoke approval of $(basename "$f" .md)?" || exit 1
    rm -f "$(approval_record_path "$f")"
    set_status "$f" draft
    echo "revoked: $(basename "$f" .md) is draft again"
    ;;
  adopt)
    found=0
    for f in .harness/requirements/REQ-*.md; do
      [ -f "$f" ] || continue
      case "$(approval_state "$f")" in no-record|stale) ;; *) continue ;; esac
      found=1
      show_summary "$f"
      if confirm "Record your approval of $(basename "$f" .md) as it stands now?"; then write_record "$f"; fi
    done
    [ "$found" -eq 1 ] || echo "nothing to adopt: every approved REQ already has a valid record."
    ;;
  ""|-*) die "usage: approve-requirement.sh <REQ-ID> [--yes] [--by NAME] | revoke <REQ-ID> | status [REQ-ID] | adopt" ;;
  *)
    f=$(req_file "$cmd")
    st=$(req_status "$f")
    case "$st" in
      epic) echo "approve-requirement: $(basename "$f" .md) is an epic - approve its phase REQs, not the epic." >&2; exit 2 ;;
      done) echo "approve-requirement: $(basename "$f" .md) is done - open a new REQ for new work." >&2; exit 2 ;;
    esac
    show_summary "$f"
    confirm "Approve $(basename "$f" .md) as shown?" || exit 1
    # in-progress stays in-progress on a re-approval (after a change); anything else becomes approved
    [ "$st" = in-progress ] || set_status "$f" approved
    write_record "$f"
    ;;
esac
