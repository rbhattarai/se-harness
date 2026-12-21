#!/usr/bin/env bash
# approval-guard.sh — PreToolUse hook on Bash and on file edits (Edit|Write|MultiEdit|NotebookEdit).
# Keeps HITL gate 1 human: the agent may draft and refine a requirement, but approving it is the
# human's act (approve-requirement.sh, run in their own terminal). Blocks the agent from:
#   - running approve-requirement.sh (except its read-only `status` subcommand)
#   - running approve-eval-change.sh (AI-eval rubrics and /harness-eval-improve candidates; except `status`)
#   - writing anything under .harness/approvals/ (edit tools, or shell writes/moves/deletes)
#   - setting `status: approved` in a REQ that isn't already approved (edit tools or sed/perl/...)
# A seatbelt, not a sandbox (see irreversible-cmd.sh): it stops an agent from skipping the human
# by accident or by eagerness; native permission rules (templates/claude-settings.json) back it up.
# Exit 2 = block; 0 = allow. No .harness/ → no-op.

set -u
[ -d .harness ] || exit 0
HERE="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=hook-input.sh
. "$HERE/hook-input.sh" 2>/dev/null || exit 0
# shellcheck source=req-approval.sh
. "$HERE/req-approval.sh" 2>/dev/null || exit 0

hook_read_input
# Zero-fork early allow: nothing in the payload mentions approvals, requirements or REQ ids.
case "$HOOK_INPUT" in *approv*|*.harness*|*REQ-*|*requirements*) ;; *) exit 0 ;; esac
TOOL=""; CMD=""; FILES=""; NEW=""
hook_parse TOOL=tool_name,toolName CMD=command 'FILES*=file_path,path,filePath,notebook_path' \
           'NEW*=content,new_string,file_text,new_str,newString,new_source'

# The command a human runs. A project with the stable launcher gets that (the plugin cache path
# carries the plugin version and stops existing after an update); else the absolute path.
if [ -f tools/harness/se-harness.sh ]; then
  APPROVE_CMD="bash tools/harness/se-harness.sh approve-requirement"
  EVAL_APPROVE_CMD="bash tools/harness/se-harness.sh approve-eval-change"
else
  APPROVE_CMD="bash $(cd "$HERE" && pwd)/approve-requirement.sh"
  EVAL_APPROVE_CMD="bash $(cd "$HERE" && pwd)/approve-eval-change.sh"
fi
block() {
  hook_log approval-guard block "$1" "${2:-}"
  echo "BLOCKED by se-harness: only a human can approve a requirement ($1)." >&2
  echo "Show the user the REQ and ask them to run, in their own terminal: $APPROVE_CMD <REQ-ID>" >&2
  exit 2
}

sets_approved() { printf '%s\n' "$1" | sed 's/\\n/\n/g' | grep -qiE '^[[:space:]]*status:[[:space:]]*"?approved"?([[:space:]]|#|$)'; }

# --- file edits ------------------------------------------------------------------------------------
case "$(printf '%s' "$TOOL" | tr '[:upper:]' '[:lower:]')" in bash|shell|powershell|run_in_terminal) FILES="" ;; esac
if [ -n "$FILES" ]; then
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    p="${p//\\//}"
    case "$p" in
      */.harness/approvals/*|.harness/approvals/*) block "edit to $p" "$p" ;;
      */.harness/requirements/REQ-*.md|.harness/requirements/REQ-*.md)
        case "${p##*/requirements/}" in */*) continue ;; esac     # REQ-NNN/ sub-files are not the REQ
        if sets_approved "$NEW"; then
          rel=".harness/requirements/${p##*/requirements/}"
          case "$(req_status "$rel")" in approved|in-progress) ;; *) block "status: approved written into $rel" "$p" ;; esac
        fi ;;
    esac
  done <<< "$FILES"
  exit 0
fi

# --- shell commands --------------------------------------------------------------------------------
[ -n "$CMD" ] || exit 0
# What the shell runs, without heredoc bodies or quoted text: a script that only *mentions* the
# approval commands (a python heredoc rendering a template, a commit message) runs neither.
CODE=$(hook_shell_code "$CMD")
hook_runs "$CODE" approve-requirement status && block "agent ran approve-requirement" "$CMD"
if hook_runs "$CODE" approve-eval-change status; then
  hook_log approval-guard block "agent ran approve-eval-change" "$CMD"
  echo "BLOCKED by se-harness: only a human can approve an eval rubric or an improvement candidate." >&2
  echo "Show the user what changed and ask them to run, in their own terminal: $EVAL_APPROVE_CMD rubric <feature> | candidate <id>" >&2
  exit 2
fi
# Portable word boundaries (BSD grep has no \b): a writer program, a redirect, or an in-place edit.
WRITES='(>|(^|[^[:alnum:]_.-])(tee|rm|mv|cp|touch|mkdir|ln|install|dd|perl|python[0-9.]*|node|ruby|truncate)([^[:alnum:]_.-]|$)|sed[[:space:]]+(-[a-zA-Z]*i|--in-place)|git[[:space:]]+(rm|mv|checkout|restore|reset|stash))'
# Redirects that write nothing (`2>/dev/null`, `>/dev/null`, `2>&1`, `>&2`) are not writes: a
# read-only look such as `ls .harness/approvals 2>/dev/null` must not be blocked. The write check
# runs on the code only (a `>` inside a quoted commit message is not a redirect), while the path
# check still reads the whole command, heredoc bodies included (`python - <<EOF … open(…approvals…)`).
# Staging or committing an approval record the human wrote (`git add`/`git commit`) writes nothing
# under .harness/approvals/, so it passes.
CMD_W=$(printf '%s' "$CODE" | sed -E 's#[0-9]*>>?[[:space:]]*/dev/null##g; s#[0-9]*>&[0-9]##g; s#&>[[:space:]]*/dev/null##g')
if printf '%s' "$CMD" | grep -q '\.harness/approvals'; then
  printf '%s' "$CMD_W" | grep -qE "$WRITES" && block "shell write to .harness/approvals" "$CMD"
fi
if printf '%s' "$CMD" | grep -qE 'REQ-[0-9]+|requirements/' && printf '%s' "$CMD" | grep -qiE 'status:[[:space:]]*"?approved'; then
  printf '%s' "$CMD_W" | grep -qE "$WRITES" && block "shell edit setting status: approved" "$CMD"
fi
exit 0
