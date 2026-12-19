#!/usr/bin/env bash
# graphify-update-hook.sh — PostToolUse hook on Bash (opt-in, wired per-repo by
# /harness-bootstrap only when Graphify is that repo's chosen structural-memory driver —
# never bundled into the plugin's global hooks.json, per the ECC "composable, opt-in" doctrine:
# a unit that chose CodeGraph/codebase-memory-mcp/deferred must never pay for this).
#
# After a git commit, refreshes graphify-out/graph.json with the cheap incremental path
# (`graphify update --no-cluster`, see /harness-mem-graphify Step 3 point 5) in the
# background, so the structural index stays close to current without slowing the commit down.
# Never does cluster/label/export/merge here — those stay in /harness-mem-graphify, run
# explicitly or on a periodic external trigger (see that command's "Post-commit update hook"
# section, which also says where and how this hook is wired).
#
# Run inside a unit (or a single repo), it refreshes that one. Run at a mono-repo root (no
# .harness/profile.yaml, but a workspace.yaml), it refreshes each Graphify unit listed under
# units[].path that the commit touched, and leaves the rest alone.
#
# Always exits 0 — this is a best-effort refresh, never allowed to block work.

set -u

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

# A unit is refreshed only if it bootstrapped, chose Graphify and already has a graph (the
# first build is /harness-mem-graphify's job).
unit_ready() {
  [ -f "$1/.harness/profile.yaml" ] || return 1
  grep -A2 '^memory:' "$1/.harness/profile.yaml" 2>/dev/null | grep -qi 'graphify' || return 1
  [ -f "$1/graphify-out/graph.json" ] || return 1
}

# Background, detached, output discarded — never add commit latency or hook noise.
refresh() {
  ( cd "$1" && nohup graphify update . --no-cluster >/dev/null 2>&1 & ) >/dev/null 2>&1
}

# Only if Graphify is actually installed — never install from a hook.
command -v graphify >/dev/null 2>&1 || exit 0

if [ -f ".harness/profile.yaml" ]; then
  # The session runs inside one unit, or in a single repo.
  unit_ready "." && refresh "."
  exit 0
fi

# The session runs at a mono-repo root: no profile here, but workspace.yaml lists the units by
# path. Refresh each Graphify unit the commit touched and skip the rest, so an unrelated commit
# costs nothing. Multi-repo units (repo:, no path:) are other checkouts, not this hook's job.
[ -f "workspace.yaml" ] || exit 0
CHANGED="$(git diff-tree --no-commit-id --name-only -r HEAD 2>/dev/null)" || exit 0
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
unit_paths | while IFS= read -r unit; do
  case "$unit" in /*|*..*) continue ;; esac        # stay inside this repo
  printf '%s\n' "$CHANGED" | awk -v u="$unit/" 'index($0, u) == 1 { f = 1 } END { exit !f }' || continue
  unit_ready "$unit" && refresh "$unit"
done

exit 0
