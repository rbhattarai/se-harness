#!/usr/bin/env bash
# lint-shell.sh — shellcheck every tracked shell script, the same way CI does.
# usage: bash tests/lint-shell.sh [--strict] [shellcheck args...]   (default severity: warning)
# Thin wrapper over plugins/se-harness/scripts/lint-shell.sh — the same script se-harness vendors
# into projects. Without shellcheck it falls back to `bash -n` with a NOTICE; CI passes --strict
# so a missing shellcheck fails the job instead.
# The generated Copilot copy (plugins/se-harness-copilot) is skipped: it is built from
# plugins/se-harness by build-copilot-plugin.sh, so linting the source covers it.
set -u
cd "$(dirname "$0")/.." || exit 1
strict=()
if [ "${1:-}" = "--strict" ]; then strict=(--strict); shift; fi
exec bash plugins/se-harness/scripts/lint-shell.sh ${strict[@]+"${strict[@]}"} \
  --exclude 'plugins/se-harness-copilot/*' "$@"
