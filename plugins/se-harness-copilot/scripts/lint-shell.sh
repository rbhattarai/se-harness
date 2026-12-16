#!/usr/bin/env bash
# lint-shell.sh — lint a repo's shell scripts with ShellCheck. When ShellCheck is not installed,
# fall back to `bash -n` (syntax only) and say so on every run.
#
# usage: lint-shell.sh [--strict] [--exclude <glob>]... [--root <dir>] [-- shellcheck args...]
#   --strict     no fallback: exit 127 when shellcheck is missing (use in CI, where it must exist)
#   --exclude    skip paths matching a shell glob (repeatable), e.g. --exclude 'vendor/*'
#   --which      only print the shellcheck path found (exit 1 if none); lints nothing
#   --root       repo to lint (default: the current git repo's top level)
#   Extra args go to ShellCheck; default `-S warning`; `-x` (follow `source`) is always on.
#
# Files: every tracked and untracked-but-not-ignored *.sh (git ls-files). Outside a git repo:
# find, skipping .git and node_modules.
#
# Env: LINT_SHELL_SHELLCHECK=<path> uses that binary; set but empty = treat shellcheck as missing.
# Exit: 0 clean (or fallback found no syntax errors) | 1 findings / syntax errors |
#       127 shellcheck missing with --strict
# When the fallback runs, a NOTICE goes to stderr and, if .harness/ exists, the fact is written
# to .harness/state/lint-shell.json ({"checker":"bash -n", ...}) so /harness-sync can re-offer
# the install.
set -u

STRICT=0
ROOT=""
WHICH=0
EXCLUDES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --which) WHICH=1; shift ;;
    --strict) STRICT=1; shift ;;
    --exclude) EXCLUDES+=("${2:?--exclude needs a glob}"); shift 2 ;;
    --root) ROOT="${2:?--root needs a dir}"; shift 2 ;;
    --) shift; break ;;
    *) break ;;
  esac
done
[ $# -gt 0 ] || set -- -S warning

find_shellcheck() {
  local c
  # LINT_SHELL_SHELLCHECK, when set, is the only candidate: a path for a non-standard install, or
  # empty to act as if shellcheck were absent (the tests use that on runners that ship it).
  if [ -n "${LINT_SHELL_SHELLCHECK+set}" ]; then
    [ -n "$LINT_SHELL_SHELLCHECK" ] && [ -x "$LINT_SHELL_SHELLCHECK" ] && printf '%s' "$LINT_SHELL_SHELLCHECK"
    return 0
  fi
  c=$(command -v shellcheck 2>/dev/null || true)
  if [ -z "$c" ] && [ -n "${LOCALAPPDATA:-}" ]; then
    # winget installs here; its PATH change only reaches shells started afterwards.
    for c in "$LOCALAPPDATA"/Microsoft/WinGet/Packages/koalaman.shellcheck_*/shellcheck.exe \
             "$LOCALAPPDATA"/Microsoft/WinGet/Links/shellcheck.exe; do
      [ -f "$c" ] && break
      c=""
    done
  fi
  if [ -z "$c" ] && [ -n "${USERPROFILE:-}" ] && [ -f "$USERPROFILE/scoop/shims/shellcheck.exe" ]; then
    c="$USERPROFILE/scoop/shims/shellcheck.exe"
  fi
  printf '%s' "$c"
}

if [ "$WHICH" -eq 1 ]; then
  SC=$(find_shellcheck)
  [ -n "$SC" ] && { printf '%s\n' "$SC"; exit 0; }
  exit 1
fi

if [ -z "$ROOT" ]; then
  ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
fi
cd "$ROOT" || { echo "lint-shell: cannot cd to $ROOT" >&2; exit 1; }

excluded() {
  local f=$1 g
  for g in ${EXCLUDES[@]+"${EXCLUDES[@]}"}; do
    # shellcheck disable=SC2254  # $g is a glob on purpose
    case "$f" in $g) return 0 ;; esac
  done
  return 1
}

files=()
if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  while IFS= read -r f; do
    [ -f "$f" ] || continue
    excluded "$f" || files+=("$f")
  done < <(git ls-files --cached --others --exclude-standard -- '*.sh')
else
  while IFS= read -r f; do
    f=${f#./}
    excluded "$f" || files+=("$f")
  done < <(find . -name .git -prune -o -name node_modules -prune -o -type f -name '*.sh' -print)
fi
if [ ${#files[@]} -eq 0 ]; then
  echo "lint-shell: no shell scripts found"
  exit 0
fi

record_state() {  # $1 checker, $2 result
  [ -d .harness ] || return 0
  mkdir -p .harness/state 2>/dev/null || return 0
  printf '{"checker":"%s","result":"%s","files":%d,"date":"%s"}\n' \
    "$1" "$2" "${#files[@]}" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > .harness/state/lint-shell.json
}

SC=$(find_shellcheck)
if [ -n "$SC" ]; then
  echo "shellcheck $("$SC" --version | sed -n 's/^version: //p') — linting ${#files[@]} scripts"
  if "$SC" -x "$@" "${files[@]}"; then
    echo "shellcheck: clean"; record_state shellcheck clean; exit 0
  fi
  record_state shellcheck findings; exit 1
fi

if [ "$STRICT" -eq 1 ]; then
  echo "lint-shell: shellcheck not found and --strict is set." >&2
  echo "  Install: winget install koalaman.shellcheck | scoop install shellcheck | brew install shellcheck | apt-get install shellcheck" >&2
  exit 127
fi

# Fallback: syntax check only. Loud on purpose — the user must know the lint is weaker.
cat >&2 <<'EOF'
NOTICE: shellcheck is not installed, so this is a syntax-only check (bash -n).
        It catches parse errors, not quoting bugs, unset variables or portability problems.
        Install shellcheck to get the full lint:
          Windows: winget install koalaman.shellcheck   (or: scoop install shellcheck)
          macOS:   brew install shellcheck
          Linux:   apt-get install shellcheck  (or your distro's package)
        Then open a new terminal (winget's PATH change shows only in new shells).
EOF
echo "bash -n (fallback) — checking ${#files[@]} scripts"
bad=0
for f in "${files[@]}"; do
  if ! out=$(bash -n "$f" 2>&1); then
    bad=$((bad + 1))
    printf '%s\n' "$out" >&2
  fi
done
if [ "$bad" -eq 0 ]; then
  echo "bash -n: no syntax errors (shellcheck not run — see NOTICE above)"
  record_state "bash -n" clean; exit 0
fi
echo "bash -n: $bad script(s) with syntax errors" >&2
record_state "bash -n" findings; exit 1
