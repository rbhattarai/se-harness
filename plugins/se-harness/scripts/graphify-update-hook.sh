#!/usr/bin/env bash
# graphify-update-hook.sh — keeps a unit's graphify-out/graph.json current after each commit.
# Opt-in, wired per repo by /harness-mem-graphify ("Post-commit update hook") only when Graphify
# is that repo's chosen structural-memory driver — never bundled into the plugin's global
# hooks.json, per the ECC "composable, opt-in" doctrine: a unit that chose
# CodeGraph/codebase-memory-mcp/deferred must never pay for this.
#
# Two ways in:
#   --git-post-commit  called by the git post-commit hook that install-graphify-git-hook.sh
#                      writes. Sees every commit: the user's own terminal, Claude Code, Copilot.
#   (no argument)      a Claude Code / Copilot PostToolUse(Bash) hook: fires on a `git commit`
#                      the agent runs. Only the fallback for a repo that declined the git hook;
#                      it stands down when the git hook is installed, so nothing runs twice.
#
# Refreshes with the cheap incremental path (`graphify update --no-cluster`, see
# /harness-mem-graphify Step 3 point 5) in the background, so the commit isn't slowed down.
# Never does cluster/label/export here — those stay in /harness-mem-graphify. At a mono-repo root
# whose merged workspace graph exists, it also re-merges that graph (merge only) once the unit
# refreshes finish.
#
# Run inside a unit (or a single repo), it refreshes that one. Run at a mono-repo root (no
# .harness/profile.yaml, but a workspace.yaml), it refreshes each Graphify unit listed under
# units[].path that the commit touched, and leaves the rest alone.
#
# Always exits 0 — this is a best-effort refresh, never allowed to block work.

set -u

# The marker install-graphify-git-hook.sh puts in the git hook. Keep the two in step.
GIT_HOOK_MARK='se-harness graphify update'

if [ "${1:-}" = "--git-post-commit" ]; then
  # A rebase replays commits one at a time and runs post-commit for each: skip those, the next
  # ordinary commit (or /harness-mem-graphify) catches the graph up.
  for d in rebase-merge rebase-apply; do
    p="$(git rev-parse --git-path "$d" 2>/dev/null)" && [ -d "$p" ] && exit 0
  done
  # git runs hooks with these set for its own use; the refresh below changes directory.
  unset GIT_INDEX_FILE
  if [ -n "${GIT_DIR:-}" ]; then GIT_DIR="$(cd "$GIT_DIR" 2>/dev/null && pwd)" || exit 0; export GIT_DIR; fi
else
  HERE="$(dirname "${BASH_SOURCE[0]}")"
  # shellcheck source=hook-input.sh
  . "$HERE/hook-input.sh" 2>/dev/null || exit 0
  # shellcheck source=irreversible-cmd.sh
  . "$HERE/irreversible-cmd.sh" 2>/dev/null || exit 0
  hook_read_input
  case "$HOOK_INPUT" in *commit*) ;; *) exit 0 ;; esac    # zero-fork early exit
  CMD=""
  hook_parse CMD=command
  # A real `git commit` (shell-aware: `echo "git commit"` is not one).
  cmd_git_subcommands "$CMD" | grep -qx commit || exit 0
  # The git hook already sees this commit: don't refresh twice.
  hooks_dir="$(git rev-parse --git-path hooks 2>/dev/null)" \
    && grep -qF "$GIT_HOOK_MARK" "$hooks_dir/post-commit" 2>/dev/null && exit 0
fi

# A unit is refreshed only if it bootstrapped, chose Graphify and already has a graph (the
# first build is /harness-mem-graphify's job).
unit_ready() {
  [ -f "$1/.harness/profile.yaml" ] || return 1
  grep -qiE "^[[:space:]]+structural_driver:[[:space:]]*[\"']?graphify" "$1/.harness/profile.yaml" 2>/dev/null || return 1
  [ -f "$1/graphify-out/graph.json" ] || return 1
}

# Background, detached, output discarded — never add commit latency or hook noise. One run at a
# time per unit: a commit that lands while a run is going leaves a "pending" mark and the running
# one goes round once more, so back-to-back commits never write graph.json at the same time.
refresh() {
  (
    cd "$1" || exit 0
    lock="graphify-out/.se-harness-update.lock"
    # A lock older than 30 minutes is left over from a run that was killed.
    [ -n "$(find "$lock" -maxdepth 0 -mmin +30 2>/dev/null)" ] && rm -rf "$lock"
    if ! mkdir "$lock" 2>/dev/null; then
      : > "$lock/pending" 2>/dev/null
      exit 0
    fi
    # shellcheck disable=SC2016  # $1 is expanded by the inner sh, on purpose
    nohup sh -c 'while :; do rm -f "$1/pending"; GRAPHIFY_BACKEND=none graphify update . --no-cluster; [ -f "$1/pending" ] || break; done; rm -rf "$1"' sh "$lock" >/dev/null 2>&1 &
  ) >/dev/null 2>&1
}

# Only if Graphify is actually installed — never install from a hook.
command -v graphify >/dev/null 2>&1 || exit 0

if [ -f ".harness/profile.yaml" ]; then
  # Inside one unit, or a single repo.
  unit_ready "." && refresh "."
  exit 0
fi

# At a mono-repo root: no profile here, but workspace.yaml lists the units by path. Refresh each
# Graphify unit the commit touched and skip the rest, so an unrelated commit costs nothing.
# Multi-repo units (repo:, no path:) are other checkouts with their own hook.
[ -f "workspace.yaml" ] || exit 0
CHANGED="$(git diff-tree --root --no-commit-id --name-only -r HEAD 2>/dev/null)" || exit 0
[ -n "$CHANGED" ] || exit 0
unit_paths() {
  awk '
    /^[[:space:]]*units:[[:space:]]*(#.*)?$/ { inu = 1; ind = match($0, /[^ ]/); next }
    inu && /^[[:space:]]*[^[:space:]#-]/ && match($0, /[^ ]/) <= ind { inu = 0 }
    inu && /^[[:space:]]*(-[[:space:]]*)?path:/ {
      v = $0
      sub(/^[[:space:]]*(-[[:space:]]*)?path:[[:space:]]*/, "", v)
      sub(/[[:space:]]*#.*$/, "", v)
      gsub(/["\047]/, "", v)
      sub(/\/$/, "", v)
      if (v != "" && v != ".") print v
    }
  ' workspace.yaml
}
READY=""; REFRESHED=0
while IFS= read -r unit; do
  case "$unit" in /*|*..*) continue ;; esac        # stay inside this repo
  unit_ready "$unit" || continue
  READY="$READY $unit"
  printf '%s\n' "$CHANGED" | awk -v u="$unit/" 'index($0, u) == 1 { f = 1 } END { exit !f }' || continue
  refresh "$unit"; REFRESHED=1
done <<EOF
$(unit_paths)
EOF

# The workspace graph: once /harness-mem-graphify has built one (Step 4), re-merge it from every
# Graphify unit's graph after their refreshes finish, so the merged graph doesn't go stale (a live
# trial found it only ever refreshed by hand). Only the merge: the merged report, labels and HTML
# still come from a /harness-mem-graphify run. In the background, one at a time, never blocking.
# Set SE_HARNESS_GRAPHIFY_MERGE=0 to turn it off.
if [ "$REFRESHED" -eq 1 ] && [ -f graphify-out/graph.json ] && [ "${SE_HARNESS_GRAPHIFY_MERGE:-1}" != 0 ]; then
  (
    lock="graphify-out/.se-harness-merge.lock"
    [ -n "$(find "$lock" -maxdepth 0 -mmin +30 2>/dev/null)" ] && rm -rf "$lock"
    mkdir "$lock" 2>/dev/null || { : > "$lock/pending" 2>/dev/null; exit 0; }
    # shellcheck disable=SC2016,SC2086  # expanded by the inner sh; $READY is a word list on purpose
    nohup sh -c '
      lock="$1"; shift
      while :; do
        rm -f "$lock/pending"
        n=0   # wait for the unit refreshes (at most 30 minutes)
        while [ $n -lt 360 ]; do
          busy=0; for u in "$@"; do [ -d "$u/graphify-out/.se-harness-update.lock" ] && busy=1; done
          [ $busy -eq 0 ] && break; sleep 5; n=$((n + 1))
        done
        g=""; for u in "$@"; do g="$g $u/graphify-out/graph.json"; done
        GRAPHIFY_BACKEND=none graphify merge-graphs $g --out graphify-out/.se-harness-merge.json \
          && [ -s graphify-out/.se-harness-merge.json ] \
          && mv -f graphify-out/.se-harness-merge.json graphify-out/graph.json
        rm -f graphify-out/.se-harness-merge.json
        [ -f "$lock/pending" ] || break
      done
      rm -rf "$lock"' sh "$lock" $READY >/dev/null 2>&1 &
  ) >/dev/null 2>&1
fi

exit 0
