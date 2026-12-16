#!/usr/bin/env bash
# copilot-hook-adapter.sh — run a Claude-style se-harness hook script under GitHub Copilot
# hooks (.github/hooks/*.json), translating the semantics that differ:
#
#   Claude Code:   exit 2 = block (PreToolUse) / surface feedback (PostToolUse), stderr → agent
#   Copilot:       preToolUse deny = JSON {"hookSpecificOutput":{"permissionDecision":"deny",...}}
#                  + exit 0;  exit 2 does NOT block;  other non-zero exits fail-closed (deny);
#                  timeouts fail-open.   (docs.github.com/en/copilot/reference/hooks-reference)
#
# usage: copilot-hook-adapter.sh <pre|post> <script> [script-args...]
#   pre  → script exit 2 becomes an explicit deny JSON with the script's stderr as the reason
#   post → script output passes through as feedback; never blocks
#
# Payload field names differ per surface (coding agent: snake_case tool_input; CLI: camelCase
# toolArgs as a JSON-ENCODED STRING). The scripts read every shape through hook-input.sh, which
# searches the whole document and decodes string-encoded JSON — a plain grep for '"command"' does
# NOT match inside toolArgs, and that used to let Copilot CLI pushes through the gate.

set -u
MODE="${1:?usage: copilot-hook-adapter.sh <pre|post> <script> [args...]}"; shift
SCRIPT="${1:?script path required}"; shift || true

INPUT=$(cat 2>/dev/null || true)
OUT=$(printf '%s' "$INPUT" | bash "$SCRIPT" "$@" 2>&1)
CODE=$?

if [ "$MODE" = "pre" ] && [ "$CODE" -eq 2 ]; then
  # Claude-style block → Copilot explicit deny (JSON on stdout, exit 0).
  # Truncate BEFORE escaping, so the cut can never split a \" pair into invalid JSON.
  REASON=$(printf '%s' "$OUT" | tr '\n\r\t' '   ' | cut -c1-500 | sed 's/\\/\\\\/g; s/"/\\"/g')
  # Both shapes: the top-level fields (Copilot CLI / coding agent hooks reference) and the
  # hookSpecificOutput wrapper (Claude-convention surfaces such as VS Code). Each surface ignores
  # the keys it doesn't know, so one payload denies everywhere.
  printf '{"permissionDecision":"deny","permissionDecisionReason":"%s","hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$REASON" "$REASON"
  exit 0
fi

# Everything else: pass feedback through, never fail-closed by accident (a crashed logging
# hook must not deny the agent's tool call).
[ -n "$OUT" ] && printf '%s\n' "$OUT" >&2
exit 0
