# Release notes — v1.5.1

se-harness now supports [EGM](https://github.com/google/elephant-goldfish-model) (Elephant-Goldfish Model) as a
methodology, and `/harness-goal` delegates to it the way it does to OpenSpec. EGM drafts a design with full project
context (the elephant) and has it reviewed by fresh-context subagents (the goldfish) before a human approves it.

## What changed

- **EGM as a methodology choice.** `/harness-init` and `/harness-bootstrap --reconfigure methodology` offer it as a
  fifth option (`methodology: egm`), next to se-harness (built-in), OpenSpec, Spec Kit and BMAD.
- **`/harness-goal` drives EGM** for M and L goals:
  - Step 3: the grill output becomes EGM's `discussion_summary.md`; `egm-draft` writes `docs/designs/<feature>.md`;
    `egm-review` and `egm-resolve` run before Gate 1. Every Blocker and Major is fixed or explicitly accepted by
    the user.
  - The REQ points at the design (`egm_design:`) and keeps its own acceptance criteria, since EGM designs have Goals
    but no testable criteria.
  - Step 5: worktree tasks come from the design's Detailed Implementation Plan, its Verification Plan joins the
    automated gate, and `egm-drift-report` checks the merged code against the design.
  - Step 6: e2e planning reads the design's Goals and Critical User Journeys.
  - Size S goals and Copilot CLI (which EGM doesn't support) use the built-in loop.
- **New `/harness-methodology-egm`.** Gated setup: checks for Claude Code 2.1.271+, stops on Copilot CLI, installs
  and enables the plugin after confirmation, offers headless `Read(...)` rules only on confirmation, and records
  the lockfile entry. `/harness-bootstrap` hands off to it.
- **Approval covers the design.** `req-approval.sh` adds the REQ's `egm_design` file to the approval fingerprint, so
  editing the design after approval makes it stale. The design's own `**Status:**` line is excluded, and paths
  outside the repo are ignored. `approve-requirement.sh` lists the spec files being approved.

## Upgrading

Claude Code: `/plugin marketplace update se-harness`, `/plugin update se-harness`, restart. Copilot:
`copilot plugin update se-harness-copilot`, then `/harness-sync` to refresh a vendored `tools/harness/`.

To use EGM in a project: `/harness-bootstrap --reconfigure methodology`, pick EGM, then start a new session before
running `/harness-goal`. Projects that don't choose EGM are unaffected.

## Known limits

- The EGM delegation has not yet been run end to end on a real project.
- A full EGM review starts about 10 reviewer subagents per design (175k–310k tokens in EGM's own measured runs).

562 tests in CI (543 at v1.5.0). Layer 1 evals run in CI; the model-backed Layer 2/3 evals were not run for this
release.
