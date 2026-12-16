#!/usr/bin/env bash
# install-shellcheck.sh — install shellcheck for /harness-bootstrap's "shell lint" component.
# Third-party code: the caller confirms with the user before running this.
#
# usage: install-shellcheck.sh [--dry-run]
#   Windows (Git Bash/MSYS): winget, then scoop if winget is missing or fails
#   macOS: brew   ·   Linux: apt-get / dnf / apk, only when already root (never sudo)
# After the install it checks shellcheck can actually be found (lint-shell.sh --which):
# a package manager that "succeeds" but leaves no binary still counts as a failure.
#
# Exit: 0 installed (or already present) — prints the path
#       4 not installed → fallback: lint-shell.sh will use `bash -n` (syntax only).
#         A NOTICE on stderr says why and gives the manual command; the caller must tell the user
#         and record the component as `fallback` in the lockfile.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

found() { bash "$HERE/lint-shell.sh" --which 2>/dev/null; }

if p=$(found); then
  echo "shellcheck already installed: $p"; exit 0
fi

attempts=()   # "manager: result" lines for the notice
manual=""
try() {  # $1 label, rest: command
  local label=$1; shift
  if [ "$DRY" -eq 1 ]; then echo "would run: $*"; attempts+=("$label: dry run"); return 1; fi
  echo "running: $*"
  local rc=0
  "$@" || rc=$?
  if p=$(found); then
    echo "shellcheck installed with $label: $p"
    attempts+=("$label: ok")
    return 0
  fi
  if [ "$rc" -eq 0 ]; then attempts+=("$label: exited 0 but shellcheck still not found")
  else attempts+=("$label: failed (exit $rc)"); fi
  return 1
}

case "$(uname -s 2>/dev/null)" in
  MINGW*|MSYS*|CYGWIN*|Windows_NT)
    manual="winget install --id koalaman.shellcheck -e   (or: scoop install shellcheck)"
    if command -v winget >/dev/null 2>&1; then
      try winget winget install --id koalaman.shellcheck -e --silent && exit 0
    else
      attempts+=("winget: not available")
    fi
    if command -v scoop >/dev/null 2>&1; then
      try scoop scoop install shellcheck && exit 0
    else
      attempts+=("scoop: not available")
    fi
    ;;
  Darwin)
    manual="brew install shellcheck"
    if command -v brew >/dev/null 2>&1; then try brew brew install shellcheck && exit 0
    else attempts+=("brew: not available"); fi
    ;;
  *)
    manual="sudo apt-get install -y shellcheck   (or: sudo dnf install ShellCheck | apk add shellcheck)"
    if [ "$(id -u 2>/dev/null)" != "0" ]; then
      attempts+=("system package manager: needs root — not run (this script never uses sudo)")
    elif command -v apt-get >/dev/null 2>&1; then try apt-get apt-get install -y shellcheck && exit 0
    elif command -v dnf >/dev/null 2>&1; then try dnf dnf install -y ShellCheck && exit 0
    elif command -v apk >/dev/null 2>&1; then try apk apk add shellcheck && exit 0
    else attempts+=("no supported package manager found"); fi
    ;;
esac

{
  echo "NOTICE: shellcheck could not be installed — falling back to the syntax-only check (bash -n)."
  for a in "${attempts[@]}"; do echo "        - $a"; done
  echo "        Shell lint still runs (lint-shell.sh), but it only catches parse errors until"
  echo "        shellcheck is installed. To install it yourself:"
  echo "          $manual"
  echo "        then open a new terminal and re-run /harness-sync (it re-offers the install)."
} >&2
exit 4
