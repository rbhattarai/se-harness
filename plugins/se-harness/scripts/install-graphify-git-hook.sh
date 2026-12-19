#!/usr/bin/env bash
# install-graphify-git-hook.sh — add (or remove) the se-harness block in a repo's git
# post-commit hook, so every commit (the user's own terminal included, not only the agent's)
# refreshes Graphify's graph in the background via tools/harness/graphify-update-hook.sh.
# Wired by /harness-mem-graphify ("Post-commit update hook"), only with the user's yes.
#
# Usage: install-graphify-git-hook.sh [--uninstall] [repo-dir]     (repo-dir defaults to .)
#
# - Writes to the hooks directory git really uses (`git rev-parse --git-path hooks`, so
#   core.hooksPath and worktrees are respected). That directory is local to this checkout
#   unless core.hooksPath points into the working tree (husky and the like), in which case
#   the file is tracked and this script says so.
# - Never overwrites an existing hook: the block goes right after its shebang line, so a later
#   `exit` in the user's own hook can't skip it. A hook that isn't a shell script is left alone.
# - Idempotent: a hook that already has the block is not touched.
#
# Exit: 0 done or already done, 1 usage / not a git repo / vendored hook missing,
#       2 existing hook isn't a shell script (nothing written; prints the line to add by hand).

set -u

MARK='se-harness graphify update'   # graphify-update-hook.sh looks for this; keep in step
BLOCK_START="# >>> $MARK (managed by /harness-mem-graphify; remove with install-graphify-git-hook.sh --uninstall)"
BLOCK_LINE="[ -f tools/harness/graphify-update-hook.sh ] && bash tools/harness/graphify-update-hook.sh --git-post-commit </dev/null >/dev/null 2>&1 || true  # $MARK"
BLOCK_END="# <<< $MARK"

uninstall=0
if [ "${1:-}" = "--uninstall" ]; then uninstall=1; shift; fi
dir="${1:-.}"

top="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || { echo "not a git repository: $dir" >&2; exit 1; }
hooks="$(cd "$top" && git rev-parse --git-path hooks)" || exit 1
case "$hooks" in /*|[A-Za-z]:*) ;; *) hooks="$top/$hooks" ;; esac
hook="$hooks/post-commit"

if [ "$uninstall" = 1 ]; then
  if [ ! -f "$hook" ] || ! grep -qF "$MARK" "$hook"; then echo "no se-harness block in $hook"; exit 0; fi
  tmp="$hook.se-harness.tmp"
  grep -vF "$MARK" "$hook" > "$tmp"
  # Nothing left but a shebang and blank lines: the hook was ours alone.
  if ! sed '1{/^#!/d;}' "$tmp" | grep -q '[^[:space:]]'; then
    rm -f "$tmp" "$hook"; echo "removed $hook"
  else
    cat "$tmp" > "$hook"; rm -f "$tmp"; echo "removed the se-harness block from $hook"
  fi
  exit 0
fi

[ -f "$top/tools/harness/graphify-update-hook.sh" ] || {
  echo "missing $top/tools/harness/graphify-update-hook.sh — vendor it first (see /harness-mem-graphify)" >&2
  exit 1
}

if [ -f "$hook" ] && grep -qF "$MARK" "$hook"; then
  echo "already installed: $hook"; exit 0
fi

mkdir -p "$hooks" || exit 1
if [ ! -f "$hook" ]; then
  printf '#!/bin/sh\n%s\n%s\n%s\n' "$BLOCK_START" "$BLOCK_LINE" "$BLOCK_END" > "$hook"
else
  first="$(head -n 1 "$hook" | tr -d '\r')"
  case "$first" in
    '#!'*sh | '#!'*'sh '*) body_from=2; head_line="$first" ;;   # sh, bash, dash, zsh, env bash, sh -e
    '#!'*)
      echo "$hook is not a shell script ($first); left unchanged." >&2
      echo "Have it run this shell line after each commit:  $BLOCK_LINE" >&2
      exit 2 ;;
    *) body_from=1; head_line='#!/bin/sh' ;;
  esac
  tmp="$hook.se-harness.tmp"
  { printf '%s\n%s\n%s\n%s\n' "$head_line" "$BLOCK_START" "$BLOCK_LINE" "$BLOCK_END"; tail -n "+$body_from" "$hook"; } > "$tmp"
  cat "$tmp" > "$hook"; rm -f "$tmp"
fi
chmod +x "$hook" 2>/dev/null
echo "installed: $hook"

case "$hooks/" in
  "$top"/.git/*) ;;
  "$top"/*) echo "note: core.hooksPath points into the working tree, so $hook is a tracked file — commit it to share the hook, or revert it to keep it to yourself" ;;
esac
exit 0
