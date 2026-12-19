#!/usr/bin/env bash
# se-harness.sh — a stable way to run a se-harness script from your own terminal.
#
#   bash tools/harness/se-harness.sh approve-requirement REQ-007
#   bash tools/harness/se-harness.sh approve-eval-change rubric <feature>
#
# /harness-init copies this one file into the project's tools/harness/. The commands the
# harness asks a human to run (approving a requirement, an eval rubric) then point here, not at
# the plugin cache, whose path carries the plugin version (…/se-harness/1.5.0/scripts/…) and
# stops existing after the next update.
#
# Finds the script: beside this file first (the plugin's own scripts/, or a Copilot project whose
# tools/harness/ holds every script), else the installed Claude Code plugin — the install path in
# installed_plugins.json, else the newest version in the plugin cache.

set -u
name="${1:-}"
case "$name" in
  ""|*[!a-z0-9-]*) echo "usage: se-harness.sh <script-name> [args...]   e.g. approve-requirement REQ-007" >&2; exit 1 ;;
esac
shift
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ -f "$here/$name.sh" ] && [ "$(basename "$0")" != "$name.sh" ]; then
  exec bash "$here/$name.sh" "$@"
fi

cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins"
dir=""
if [ -f "$cfg/installed_plugins.json" ]; then
  # The first installPath under the "se-harness@<marketplace>" entry (no jq needed).
  dir=$(awk '/"se-harness@[^"]*"[[:space:]]*:/ { s = 1 }
             s && /"installPath"/ { sub(/^[^:]*:[[:space:]]*"/, ""); sub(/".*$/, ""); gsub(/\\\\/, "/"); print; exit }' \
          "$cfg/installed_plugins.json")
  [ -f "$dir/scripts/$name.sh" ] || dir=""
fi
if [ -z "$dir" ]; then
  dir=$(ls -d "$cfg"/cache/*/se-harness/*/ 2>/dev/null | sed 's#/$##' \
        | awk -F/ '{ print $NF "\t" $0 }' | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1 | cut -f2)
  [ -n "$dir" ] && [ -f "$dir/scripts/$name.sh" ] || dir=""
fi
[ -n "$dir" ] || { echo "se-harness.sh: can't find the se-harness plugin's $name.sh (is the plugin installed?)" >&2; exit 1; }
exec bash "$dir/scripts/$name.sh" "$@"
