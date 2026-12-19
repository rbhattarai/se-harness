#!/usr/bin/env bash
# gate-check.sh — PreToolUse hook on Bash and on irreversible MCP tools.
# HITL gate enforcement (A5 #5): blocks irreversible actions (push, PR create/merge, deploy,
# publish) unless the requirement they belong to was approved BY A HUMAN.
# Exit 2 = block with message to the agent; exit 0 = allow.
#
# "Approved" (req-approval.sh): frontmatter `status: approved|in-progress` AND a matching
# .harness/approvals/REQ-NNN.approval record — written only by approve-requirement.sh, which the
# human runs and approval-guard.sh keeps the agent away from. A record whose fingerprint no longer
# matches the approved sections is stale: the REQ changed after approval and must be re-approved.
#
# Scope: the REQs this push belongs to come from the branch name, else the unpushed commits, else
# HEAD's message (gate_scope_reqs). When that names REQs, only THOSE unlock it — approving REQ-001
# no longer unlocks a push of REQ-002's work. When it names none: `gate.scope: strict` in
# profile.yaml blocks (new projects); otherwise (lenient, the default for projects that predate the
# setting) any approved REQ unlocks, as before.
#
# Phase 5 (workspace-orchestration plan §5.3): an approved REQ whose impact spanned 2+ components
# also gets a REQ-NNN/workspace-plan.md; every row must reach `status: done` too. Phase 8 (§5.4):
# its frontmatter `integration:` must be `passed` — rows done in isolation is not the pieces
# working together.

set -u
HERE="$(dirname "${BASH_SOURCE[0]}")"

# Helpers are vendored together (tools/harness/). If one is missing, degrade to the original
# substring behaviour rather than fail OPEN - a missing file must never silently switch the gate off.
if [ -f "$HERE/hook-input.sh" ]; then
  . "$HERE/hook-input.sh"
else
  hook_read_input() { HOOK_INPUT=$(cat); }
  hook_parse() {
    TOOL=""
    CMD=$(printf '%s' "$HOOK_INPUT" | sed -E 's/\\"/"/g' \
      | grep -oE '"command"[[:space:]]*:[[:space:]]*"(\\.|[^"\\])*"' | head -1 \
      | sed -E 's/^"command"[[:space:]]*:[[:space:]]*"//; s/"$//; s/\\"/"/g; s/\\\\/\\/g')
  }
  hook_log() { :; }
fi
if [ -f "$HERE/irreversible-cmd.sh" ]; then
  # shellcheck source=irreversible-cmd.sh
  . "$HERE/irreversible-cmd.sh"
else
  is_irreversible() {
    IRR_KIND="push"
    printf '%s' "$1" | grep -qE '(gh pr (create|merge)|git push|docker push|terraform apply|vercel deploy|aws .* deploy|gcloud .* deploy|az .* (deploy|up))'
  }
  is_irreversible_tool() { IRR_KIND="pr"; printf '%s' "$1" | grep -qiE '(create|merge)_pull_request|push_files'; }
fi
declare -F irr_maybe >/dev/null || irr_maybe() { return 0; }
if [ -f "$HERE/req-approval.sh" ]; then
  # shellcheck source=req-approval.sh
  . "$HERE/req-approval.sh"
else
  # Vendored without the helper: the original frontmatter-only rule (no records, no scoping).
  req_status() {
    awk '/^---\r?$/ { n++; next }
         n == 1 && /^status:/ { sub(/^status:[ \t]*/, ""); sub(/[ \t]*(#.*)?\r?$/, ""); sub(/\r$/, ""); print; exit }
         n >= 2 { exit }' "$1"
  }
  approval_state() { case "$(req_status "$1")" in approved|in-progress) echo ok ;; *) echo not-approved; return 1 ;; esac; }
  gate_scope_reqs() { :; }
  gate_scope_mode() { echo lenient; }
fi

hook_read_input
# Most tool calls (ls, git status, npm test, ...) can't be irreversible: allow them before paying for a
# JSON parse. irr_maybe is a zero-fork superset of the classifier (see irreversible-cmd.sh).
irr_maybe "$HOOK_INPUT" || exit 0
TOOL=""; CMD=""
hook_parse TOOL=tool_name,toolName CMD=command

SUBJECT=""
if [ -n "$CMD" ] && is_irreversible "$CMD"; then
  SUBJECT="$CMD"
elif [ -n "$TOOL" ] && is_irreversible_tool "$TOOL"; then
  SUBJECT="tool $TOOL"
else
  exit 0
fi

# No harness in this repo → not our business.
[ -d ".harness/requirements" ] || exit 0

# The command a human runs. A project with the stable launcher gets that (the plugin cache path
# carries the plugin version and stops existing after an update); else the absolute path.
if [ -f tools/harness/se-harness.sh ]; then
  APPROVE_CMD="bash tools/harness/se-harness.sh approve-requirement"
  EVAL_APPROVE_CMD="bash tools/harness/se-harness.sh approve-eval-change"
else
  APPROVE_CMD="bash $(cd "$HERE" && pwd)/approve-requirement.sh"
  EVAL_APPROVE_CMD="bash $(cd "$HERE" && pwd)/approve-eval-change.sh"
fi
case "${IRR_KIND:-}" in pr) WHAT="PR" ;; merge) WHAT="merge" ;; push) WHAT="push" ;; *) WHAT="deploy/publish" ;; esac

block() {   # block <log reason> <message lines...>
  local reason="$1"; shift
  hook_log gate-check block "$reason" "$SUBJECT"
  printf '%s\n' "$@" >&2
  exit 2
}

# --- which REQs does this action belong to? --------------------------------------------------------
SCOPED=$(gate_scope_reqs)
APPROVED=""
PROBLEMS=""
if [ -n "$SCOPED" ]; then
  for id in $SCOPED; do
    f=".harness/requirements/$id.md"
    if [ ! -f "$f" ]; then PROBLEMS="${PROBLEMS}${id}=missing; "; continue; fi
    st=$(approval_state "$f")
    if [ "$st" = ok ]; then APPROVED="${APPROVED}${f} "; else PROBLEMS="${PROBLEMS}${id}=${st}; "; fi
  done
  if [ -n "$PROBLEMS" ]; then
    case "$PROBLEMS" in
      *=no-record*|*=stale*)
        block "scoped REQ not human-approved: $PROBLEMS" \
          "BLOCKED by se-harness gate: this $WHAT belongs to a requirement without a valid human approval (${PROBLEMS% })." \
          "no-record/stale = the REQ is not approved, or changed after approval. Show the user the REQ and ask them to run, in their own terminal: $APPROVE_CMD <REQ-ID>" ;;
      *)
        block "scoped REQ not approved: $PROBLEMS" \
          "BLOCKED by se-harness gate: this $WHAT belongs to ${SCOPED//$'\n'/, }, which is not approved (${PROBLEMS% })." \
          "Present the refined requirement to the user and get explicit approval (HITL gate) first: $APPROVE_CMD <REQ-ID>" ;;
    esac
  fi
else
  if [ "$(gate_scope_mode)" = strict ] && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    block "unscoped (strict)" \
      "BLOCKED by se-harness gate: can't tell which requirement this $WHAT belongs to (gate.scope: strict)." \
      "Name the branch after it (e.g. feat/REQ-012-short-name) or put the REQ id in the commit message, then retry."
  fi
  STALE=""
  for f in .harness/requirements/REQ-*.md; do
    [ -f "$f" ] || continue
    st=$(approval_state "$f")
    case "$st" in
      ok) APPROVED="${APPROVED}${f} " ;;
      no-record|stale) STALE="${STALE}$(basename "$f" .md)=${st}; " ;;
    esac
  done
  if [ -z "$APPROVED" ]; then
    if [ -n "$STALE" ]; then
      block "no valid approval record: $STALE" \
        "BLOCKED by se-harness gate: no requirement has a valid human approval record (${STALE% })." \
        "The user approves a REQ by running, in their own terminal: $APPROVE_CMD <REQ-ID>"
    fi
    block "no approved requirement" \
      "BLOCKED by se-harness gate: no requirement in .harness/requirements/ has status: approved." \
      "Present the refined requirement to the user and get explicit approval (HITL gate) first: $APPROVE_CMD <REQ-ID>"
  fi
fi

# --- workspace plans of the approved REQs ------------------------------------------------------------
INCOMPLETE=""
N_INCOMPLETE=0
NOT_INTEGRATED=""
for req_file in $APPROVED; do
  req_id=$(basename "$req_file" .md)
  plan="$(dirname "$req_file")/$req_id/workspace-plan.md"
  [ -f "$plan" ] || continue
  # One awk pass per plan (no per-row subprocesses): <incomplete count> TAB <first rows> TAB <integration>
  IFS=$'\t' read -r n rows integ < <(awk -v req="$req_id" '
    /^integration:/ && integ == "" { v = $0; sub(/^integration:[ \t]*/, "", v); sub(/[ \t\r].*$/, "", v); integ = v }
    /^- component:/ {
      line = $0; sub(/\r$/, "", line)
      comp = line; sub(/^- component:[ \t]*/, "", comp); sub(/[ \t]*\|.*$/, "", comp)
      st = ""
      if (match(line, /status:[ \t]*[^|]*/)) { st = substr(line, RSTART, RLENGTH); sub(/^status:[ \t]*/, "", st); sub(/[ \t]+$/, "", st) }
      if (st != "done") { n++; if (n <= 5) rows = rows req "/" comp "=" st "; " }
    }
    END { printf "%d\t%s\t%s\n", n, (rows == "" ? "-" : rows), (integ == "" ? "pending" : integ) }' "$plan")
  if [ "${n:-0}" -gt 0 ]; then
    # cap: keep the message short for any hook adapter that truncates it (e.g. Copilot's 500-char
    # deny-reason limit) — the count still reports the true total.
    [ "$N_INCOMPLETE" -lt 5 ] && INCOMPLETE="${INCOMPLETE}${rows}"
    N_INCOMPLETE=$((N_INCOMPLETE + n))
  fi
  # Phase 8: rows can all be `done` and the combined integration check still not have passed.
  [ "$integ" = passed ] || NOT_INTEGRATED="${NOT_INTEGRATED}${req_id}=${integ}; "
done

if [ "$N_INCOMPLETE" -gt 0 ]; then
  # Actionable line FIRST — an adapter that truncates the message (e.g. Copilot CLI's deny
  # reason, cut to 500 chars) must not lose the instruction to make room for row detail.
  block "workspace-plan rows incomplete ($N_INCOMPLETE)" \
    "BLOCKED by se-harness gate: every workspace-plan.md row must reach status: done before push/PR/deploy." \
    "Not yet done ($N_INCOMPLETE total): ${INCOMPLETE}"
fi

if [ -n "$NOT_INTEGRATED" ]; then
  block "integration not passed: $NOT_INTEGRATED" \
    "BLOCKED by se-harness gate: workspace-plan.md's combined integration check hasn't passed yet." \
    "Every row being done does not mean the pieces work together — see §5.4. Status: ${NOT_INTEGRATED}"
fi

# --- AI-eval rubrics: what "good" means for the project's AI features is human-approved too --------
# (evals/ or .harness/evals/ set up by /harness-eval; no eval dir = nothing to check)
if [ -f "$HERE/eval-approval.sh" ]; then
  # shellcheck source=eval-approval.sh
  . "$HERE/eval-approval.sh"
  UNAPPROVED=$(eval_unapproved_rubrics)
  if [ -n "$UNAPPROVED" ]; then
    block "eval rubric not human-approved: $UNAPPROVED" \
      "BLOCKED by se-harness gate: an AI-eval rubric has no valid human approval (${UNAPPROVED% })." \
      "no-record/stale = never approved, or edited since. Show the user the rubric and ask them to run, in their own terminal: $EVAL_APPROVE_CMD rubric <feature>"
  fi
elif [ -f evals/eval.config.json ] || [ -f .harness/evals/eval.config.json ]; then
  block "eval-approval.sh missing" \
    "BLOCKED by se-harness gate: this project has AI evals but eval-approval.sh is not next to gate-check.sh, so rubric approvals can't be checked." \
    "Re-vendor the harness scripts (tools/harness/) or update the plugin."
fi

hook_log gate-check allow "approved: ${APPROVED% }" "$SUBJECT"
exit 0
