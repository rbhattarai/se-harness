#!/usr/bin/env bash
# memory-log-commit.sh — PostToolUse hook on Bash.
# Deterministic tier-2 memory maintenance: appends git commits, merges and PR creations to today's
# daily log automatically, so the session record accrues without LLM effort (A4 Phase 4).
#
# Logs what actually HAPPENED, not what the command line looked like:
#   - the command really runs `git commit` / `git merge` (shell-aware: `echo "git commit"` is not one)
#   - and HEAD moved in the last 2 minutes — a failed commit leaves HEAD where it was; the entry is
#     HEAD's real subject + short sha (deduplicated), not a guess parsed out of -m "..."
#   - `gh pr create` is logged only when the tool output carries the new PR's URL
# Always exits 0 — logging must never block work.

set -u
MEM=".harness/memory"
[ -d "$MEM" ] || exit 0
HERE="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=hook-input.sh
. "$HERE/hook-input.sh" 2>/dev/null || exit 0
# shellcheck source=irreversible-cmd.sh
. "$HERE/irreversible-cmd.sh" 2>/dev/null || exit 0

hook_read_input
case "$HOOK_INPUT" in *commit*|*merge*|*pr*) ;; *) exit 0 ;; esac    # zero-fork early exit
CMD=""
hook_parse CMD=command
[ -n "$CMD" ] || exit 0

DAY="$MEM/daily/$(date +%Y-%m-%d).md"
entry() {   # entry <text> [dedupe-key]
  mkdir -p "$MEM/daily"
  [ -f "$DAY" ] || printf '# %s\n\n' "$(date +%Y-%m-%d)" > "$DAY"
  [ -n "${2:-}" ] && grep -qF -- "$2" "$DAY" && return 0
  local branch; branch=$(git branch --show-current 2>/dev/null || echo "")
  printf -- '- %s %s%s\n' "$(date +%H:%M)" "$1" "${branch:+ (branch: $branch)}" >> "$DAY"
}

head_is_fresh() {   # HEAD committed within the last 120 s
  local t; t=$(git log -1 --format=%ct 2>/dev/null) || return 1
  [ -n "$t" ] && [ $(( $(date +%s) - t )) -le 120 ]
}

SUBS=$(cmd_git_subcommands "$CMD")
if printf '%s\n' "$SUBS" | grep -qxE 'commit|merge'; then
  if head_is_fresh; then
    sha=$(git rev-parse --short HEAD 2>/dev/null)
    subj=$(git log -1 --format=%s 2>/dev/null)
    if [ "$(git rev-list --parents -n 1 HEAD 2>/dev/null | wc -w)" -gt 2 ]; then
      entry "merged: $subj ($sha)" "($sha)"
    else
      entry "committed: $subj ($sha)" "($sha)"
    fi
  fi
fi

if is_irreversible "$CMD" && [ "$IRR_KIND" = pr ]; then
  url=$(printf '%s' "$HOOK_INPUT" | grep -oE 'https?://[^"[:space:]\\]+/pull/[0-9]+' | head -1)
  [ -n "$url" ] && entry "opened PR $url" "$url"
fi
exit 0
