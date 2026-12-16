#!/usr/bin/env bash
# req-approval.sh — sourced by gate-check.sh, approve-requirement.sh and approval-guard.sh.
# What "a human approved this requirement" means, in one place.
#
# Before: a REQ unlocked the gate when its frontmatter said `status: approved` — a line the agent
# itself could write. Now approval is a RECORD, written only by approve-requirement.sh (which the
# human runs; approval-guard.sh blocks the agent from running it or touching the records):
#
#   .harness/approvals/REQ-NNN.approval
#     req: REQ-NNN
#     fingerprint: sha256:<hex>     hash of what the human approved (see req_fingerprint)
#     approved_by: <name>
#     approved_at: <UTC ISO-8601>
#
# The fingerprint covers the parts a human approves — Refined requirement, Acceptance criteria,
# Out of scope (+ the OpenSpec proposal/specs when the REQ points at a change) — not frontmatter
# or Context/Impact, which later steps legitimately fill in (story keys, consumer tasks). Change an
# approved section afterwards and the record goes stale: the gate blocks until the human re-approves.
#
#   req_status <file>          frontmatter status (empty if none)
#   req_fingerprint <file>     sha256:<hex> of the approved sections
#   approval_state <file>      prints: ok | not-approved | no-record | stale   (exit 0 only for ok)
#   gate_scope_mode            strict | lenient   (profile.yaml `gate.scope`; absent = lenient)
#   gate_scope_reqs            REQ ids this push/PR belongs to (branch, then unpushed commits,
#                              then HEAD's message), one per line; empty when none can be inferred

APPROVALS_DIR=".harness/approvals"

req_status() {
  awk '/^---\r?$/ { n++; next }
       n == 1 && /^status:/ { sub(/^status:[ \t]*/, ""); sub(/[ \t]*(#.*)?\r?$/, ""); sub(/\r$/, ""); print; exit }
       n >= 2 { exit }' "$1" 2>/dev/null
}

req_field() {   # req_field <name> <file>  — any frontmatter scalar, comments stripped
  awk -v f="$1" '/^---\r?$/ { n++; next }
       n == 1 && $0 ~ "^" f ":" { sub("^" f ":[ \t]*", ""); sub(/[ \t]*(#.*)?\r?$/, ""); gsub(/^"|"$/, ""); print; exit }
       n >= 2 { exit }' "$2" 2>/dev/null
}

_sha256() {   # stdin -> hex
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

# The approved content, normalized: CR stripped, trailing blanks dropped, checkboxes un-ticked
# (ticking an acceptance criterion off later is progress, not a change of what was approved).
_req_approved_text() {
  local f="$1" body id
  body=$(awk '/^---\r?$/ && n < 2 { n++; next } n >= 2' "$f" | tr -d '\r' | sed -E 's/[[:space:]]+$//; s/^([[:space:]]*[-*] )\[[xX]\]/\1[ ]/')
  local sections
  sections=$(printf '%s\n' "$body" | awk '
    /^## / { keep = ($0 ~ /^## (Refined requirement|Acceptance criteria|Out of scope)[[:space:]]*$/) }
    keep')
  if [ -n "$sections" ]; then printf '%s\n' "$sections"; else printf '%s\n' "$body"; fi
  id=$(req_field openspec_change_id "$f")
  if [ -n "$id" ] && [ -d "openspec/changes/$id" ]; then
    { [ -f "openspec/changes/$id/proposal.md" ] && echo "openspec/changes/$id/proposal.md"
      [ -d "openspec/changes/$id/specs" ] && find "openspec/changes/$id/specs" -type f -name '*.md'
    } | LC_ALL=C sort | while IFS= read -r p; do
      printf '\n@@ %s\n' "$p"; tr -d '\r' < "$p" | sed -E 's/[[:space:]]+$//'
    done
  fi
}

req_fingerprint() {
  local h; h=$(_req_approved_text "$1" | _sha256) || return 1
  printf 'sha256:%s\n' "$h"
}

approval_record_path() { printf '%s/%s.approval\n' "$APPROVALS_DIR" "$(basename "$1" .md)"; }

approval_state() {
  local f="$1" rec want have
  case "$(req_status "$f")" in approved|in-progress) ;; *) echo not-approved; return 1 ;; esac
  rec=$(approval_record_path "$f")
  [ -f "$rec" ] || { echo no-record; return 1; }
  have=$(sed -nE 's/^fingerprint:[[:space:]]*([^[:space:]]+).*/\1/p' "$rec" | head -1 | tr -d '\r')
  want=$(req_fingerprint "$f")
  [ -n "$have" ] && [ "$have" = "$want" ] || { echo stale; return 1; }
  echo ok
}

gate_scope_mode() {
  local m
  m=$(awk '/^gate:/ { g = 1; next } g && /^[^ \t#]/ { g = 0 }
           g && /^[ \t]+scope:/ { sub(/^[ \t]+scope:[ \t]*/, ""); sub(/[ \t]*(#.*)?\r?$/, ""); print; exit }' \
        .harness/profile.yaml 2>/dev/null)
  case "$m" in strict) echo strict ;; *) echo lenient ;; esac
}

_req_ids() { grep -oE 'REQ-[0-9]+' | awk '!seen[$0]++'; }

gate_scope_reqs() {
  git rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
  local ids base
  ids=$(git branch --show-current 2>/dev/null | _req_ids)
  if [ -z "$ids" ]; then
    if git rev-parse --verify -q '@{u}' >/dev/null 2>&1; then base='@{u}'
    elif git rev-parse --verify -q origin/HEAD >/dev/null 2>&1; then base=origin/HEAD
    elif git rev-parse --verify -q origin/main >/dev/null 2>&1; then base=origin/main
    else base=""; fi
    [ -n "$base" ] && ids=$(git log --format=%B "$base..HEAD" 2>/dev/null | _req_ids)
  fi
  [ -n "$ids" ] || ids=$(git log -1 --format=%B 2>/dev/null | _req_ids)
  [ -n "$ids" ] && printf '%s\n' "$ids"
  return 0
}
