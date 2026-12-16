#!/usr/bin/env bash
# eval-run.sh — the project's AI evals (driven by /harness-eval and /harness-eval-improve).
# usage: eval-run.sh [--dir DIR] <scaffold|new-feature|validate|run|add-case|review|calibrate|
#                                 promote|gate|apply-candidate|status|harness-check> [options]
#        eval-run.sh <command> --help
# Needs python >= 3.10 (standard library only). Runs isolated (-I): nothing from the project's own
# directory is importable, so a project file named json.py can't shadow the standard library.
# exit: 0 ok · 1 failed (regression, gate not clear, validation errors) · 2 usage/config ·
#       3 stopped at the budget cap (partial results kept; ask the user, then re-run)
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
for c in python3 python; do
  if command -v "$c" >/dev/null 2>&1 && "$c" -c "import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)" >/dev/null 2>&1; then
    exec "$c" -I -c "import sys; sys.path.insert(0, sys.argv[1]); from evalkit.project import main; sys.exit(main(sys.argv[2:]))" "$HERE" "$@"
  fi
done
echo "eval-run: python >= 3.10 not found (python3 or python on PATH)" >&2
exit 2
