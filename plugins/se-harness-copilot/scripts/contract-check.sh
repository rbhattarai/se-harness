#!/usr/bin/env bash
# contract-check.sh — multi-repo tier 2 (A6): deterministic cross-unit impact check.
# When a change touches a contract file declared in workspace.yaml, flag every declared
# consumer — the "order-service changed its API, does payment-service still match?" case,
# solved without a service graph.
#
# usage: contract-check.sh <base-ref|-->   standalone (-- = auto base: origin/main, else HEAD~1)
#        no args = hook mode (PreToolUse pipes tool JSON on stdin; fires only on push/PR).
# exit:  0 = no contract impact (or no manifest — not a workspace project)
#        2 = contract changed; consumers listed on stderr

set -u
# Locate the manifest FIRST (before any stdin read): repo root, parent (meta-repo checkout
# beside member repos), or env. Not a workspace project → silent no-op.
MANIFEST=""
for c in "${WORKSPACE_MANIFEST:-}" workspace.yaml ../workspace.yaml; do
  [ -n "$c" ] && [ -f "$c" ] && MANIFEST="$c" && break
done
[ -n "$MANIFEST" ] || exit 0

# Mode by arguments (never probe the TTY — non-TTY shells without piped stdin would hang):
# args present = standalone (stdin untouched); no args = hook mode (stdin is always piped).
BASE=""
if [ $# -ge 1 ]; then
  [ "$1" != "--" ] && BASE="$1"
else
  HERE="$(dirname "${BASH_SOURCE[0]}")"
  TOOL=""; CMD=""
  if [ -f "$HERE/hook-input.sh" ]; then
    # shellcheck source=hook-input.sh
    . "$HERE/hook-input.sh"
    hook_read_input
    if [ -f "$HERE/irreversible-cmd.sh" ]; then
      . "$HERE/irreversible-cmd.sh"
      irr_maybe "$HOOK_INPUT" || exit 0     # zero-fork early allow for the common case
    fi
    hook_parse TOOL=tool_name,toolName CMD=command
  else    # vendored without the helper: plain-JSON extraction only
    INPUT=$(cat 2>/dev/null || true)
    CMD=$(printf '%s' "$INPUT" | sed -E 's/\\"/"/g' \
      | grep -oE '"command"[[:space:]]*:[[:space:]]*"(\\.|[^"\\])*"' | head -1 \
      | sed -E 's/^"command"[[:space:]]*:[[:space:]]*"//; s/"$//; s/\\"/"/g; s/\\\\/\\/g')
  fi
  # shellcheck source=irreversible-cmd.sh
  if [ -f "$HERE/irreversible-cmd.sh" ]; then
    . "$HERE/irreversible-cmd.sh"
  else    # vendored without the helper: original substring match, never fail open
    is_irreversible() { IRR_KIND="push"; printf '%s' "$1" | grep -qE '(git push|gh pr create)'; }
    is_irreversible_tool() { IRR_KIND="pr"; printf '%s' "$1" | grep -qiE 'create_pull_request|push_files'; }
  fi
  # Only a push or a new PR can carry a contract change to its consumers. Every other tool call
  # (Copilot fires preToolUse for ALL tools, not just shell) is none of this hook's business.
  if [ -n "$CMD" ]; then
    is_irreversible "$CMD" || exit 0
  elif [ -n "$TOOL" ]; then
    is_irreversible_tool "$TOOL" || exit 0
  else
    exit 0
  fi
  case "$IRR_KIND" in push|pr) ;; *) exit 0 ;; esac
fi

git rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 0
if [ -z "$BASE" ]; then
  if git rev-parse --verify -q origin/main >/dev/null; then BASE="origin/main";
  elif git rev-parse --verify -q HEAD~1 >/dev/null; then BASE="HEAD~1"; fi
  # No resolvable base (fresh repo): still check staged + working-tree changes below.
fi

CHANGED=$(
  [ -n "$BASE" ] && git diff --name-only "$BASE"...HEAD 2>/dev/null
  git diff --name-only 2>/dev/null
  git diff --cached --name-only 2>/dev/null
)
[ -n "$CHANGED" ] || exit 0

# Intended changes: a contract the push's approved REQ lists under "## Contract changes" (by name
# or file) is let through. The human's approval fingerprints that section, so the agent can't add
# to the list afterwards without making the approval stale. Needs req-approval.sh beside this
# script; without it every contract change blocks, as before.
DECLARED=""
HERE="${HERE:-$(dirname "${BASH_SOURCE[0]}")}"
if [ -f "$HERE/req-approval.sh" ]; then
  # shellcheck source=req-approval.sh
  . "$HERE/req-approval.sh"
  for rid in $(gate_scope_reqs); do
    rf=".harness/requirements/$rid.md"
    [ -f "$rf" ] && [ "$(approval_state "$rf" 2>/dev/null)" = ok ] || continue
    sec=$(awk '/^## / { k = ($0 ~ /^## Contract changes[[:space:]]*$/); next } k && /^[[:space:]]*[-*][[:space:]]/' "$rf" | tr -d '\r')
    [ -n "$sec" ] && DECLARED="$DECLARED$(printf '%s\n' "$sec" | sed "s/^/$rid	/")
"
  done
fi
declared_by() {   # declared_by <name> <file> -> the REQ id that lists it, if any
  printf '%s' "$DECLARED" | awk -F'\t' -v n="$1" -v f="$2" '
    function has(s, w,   i, b, a) { i = index(s, w); if (!i || w == "") return 0
      b = substr(s, i - 1, 1); a = substr(s, i + length(w), 1)
      return (i == 1 || b !~ /[[:alnum:]_.\/-]/) && (a == "" || a !~ /[[:alnum:]_.\/-]/) }
    has($2, n) || has($2, f) { print $1; exit }'
}

# Parse the contracts: section (strict stanza shape — see templates/workspace.yaml).
# Emits: name|file|provider|consumers. `file:` may be a glob, matched like a shell pattern (so `*`
# also crosses `/`: src/routes/*.ts matches src/routes/v2/x.ts).
matches_changed() {
  local f
  while IFS= read -r f; do
    # shellcheck disable=SC2053   # unquoted on purpose: $1 is the pattern
    [[ "$f" == $1 ]] && return 0
  done <<< "$CHANGED"
  return 1
}
IMPACT=0; NCONTRACTS=0
while IFS='|' read -r cname cfile cprovider cconsumers; do
  [ -n "$cfile" ] || continue
  [ "$cfile" = contracts/example-api.yaml ] && continue   # the template's placeholder
  NCONTRACTS=$((NCONTRACTS + 1))
  if matches_changed "$cfile"; then
    by=$(declared_by "$cname" "$cfile")
    if [ -n "$by" ]; then
      echo "se-harness contract-check: contract '$cname' ($cfile) changed, as approved $by declares." >&2
      echo "  consumers: ${cconsumers:-none declared} — list them in the PR and link their tasks to $by." >&2
      continue
    fi
    IMPACT=1
    echo "se-harness contract-check: contract '$cname' ($cfile) changed." >&2
    echo "  provider:  ${cprovider:-unknown}" >&2
    echo "  consumers: ${cconsumers:-none declared}" >&2
    echo "  → verify each consumer still matches, and link consumer tasks to this REQ." >&2
  fi
done <<EOF
$(awk '
  { sub(/\r$/, "") }                       # a CRLF working copy (Windows autocrlf)
  /^contracts:/ { inc=1; next }
  inc && /^[^ ]/ { inc=0 }
  inc && /^  - name:/    { if (name != "") printf "%s|%s|%s|%s\n", name, file, prov, cons;
                           name=$3; file=""; prov=""; cons="" }
  inc && /^    file:/     { f=$0; sub(/^    file:[ ]*/, "", f); sub(/[ ]+#.*$/, "", f)
                           gsub(/^["\047]|["\047]$/, "", f); file=f }
  inc && /^    provider:/ { prov=$2 }
  inc && /^    consumers:/ { sub(/^    consumers:[ ]*/, ""); gsub(/[\[\]]/, ""); cons=$0 }
  END { if (name != "") printf "%s|%s|%s|%s\n", name, file, prov, cons }
' "$MANIFEST")
EOF

# Relationships that nothing protects: the manifest says units talk to each other, but no contract
# names the interface, so a change to it passes here unseen. (A live trial changed the status set
# two apps share, and this check passed with `contracts: []`.) Warn, don't block.
NREL=$(awk '{ sub(/\r$/, "") } /^relationships:/ { r=1; next } r && /^[^ #]/ { r=0 }
  r && /^[[:space:]]+type:[[:space:]]*(calls|publishes-to|consumes-from|owns-data-for)([[:space:]#]|$)/ { n++ }
  END { print n+0 }' "$MANIFEST")
if [ "$NREL" -gt 0 ] && [ "$NCONTRACTS" -eq 0 ]; then
  echo "se-harness contract-check: warning: $MANIFEST lists $NREL cross-unit relationship(s) but no contracts," >&2
  echo "  so nothing between those units is checked. Register their interfaces under contracts:" >&2
  echo "  (/harness-scan proposes them from the relationships' evidence)." >&2
fi

if [ "$IMPACT" -eq 1 ]; then
  echo "  If this change is intended: list the contract under '## Contract changes' in the REQ, show" >&2
  echo "  the user, and have them re-run approve-requirement.sh for it; then push again." >&2
  declare -F hook_log >/dev/null && hook_log contract-check block "contract changed" "${CMD:-${TOOL:-standalone}}"
  exit 2
fi
exit 0
