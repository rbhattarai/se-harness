# Release notes — v1.5.0

se-harness now sets up AI evals in the projects it bootstraps, and only a human can approve a requirement or an eval
rubric. This release also adds shell lint for projects, hardens the hooks and makes them faster.

## What changed

- **AI evals for projects** ([docs/ai-evals/](./ai-evals/README.md)).
  - Setup: `/harness-init` asks about evals, `/harness-bootstrap` scaffolds `evals/`, and `/harness-scan` detects
    the project's AI features.
  - New commands: `/harness-eval` (cases, runs, gate, calibration) and `/harness-eval-improve` (candidate changes a
    human approves).
  - Optional adapters: promptfoo, DeepEval, Arize Phoenix, Langfuse datasets and Braintrust.
  - Judge: a model from a different family than the one it grades. A same-family judge needs an explicit opt-in and
    is stamped on every result.
  - Budget: $15 per run. The run asks before going over; when nobody can answer, it stops and can be resumed.
- **Human-only approval.**
  - `approve-requirement.sh` and `approve-eval-change.sh` record a fingerprint of what was approved. An edited
    requirement or rubric becomes stale and needs approval again.
  - `approval-guard.sh` blocks an agent from approving.
  - Gates are scoped to the REQs a branch or its commits name.
- **Shell lint for projects.**
  - `/harness-bootstrap` offers shellcheck when the repo has `*.sh` files and vendors `tools/harness/lint-shell.sh`.
  - Installers: winget or scoop on Windows, brew on macOS, the system package manager on Linux (never sudo).
  - If the install fails, the bootstrap continues with a `bash -n` syntax check:
    - the user is told right away and again in the report;
    - the lockfile records `fallback`;
    - every lint run prints a notice;
    - `/harness-sync` offers the install again.
- **Hooks.**
  - One hook-input parser for both surfaces. This fixes Copilot CLI payloads that previously went unchecked.
  - A stronger command classifier for wrapped and indirect commands.
  - Native permission rules, MCP tool gating, run state with resume, and a decision log.
  - About 3× faster per call on Windows.
- **Harness evals**: pass^k trials, versioned rubrics, version stamps, McNemar in `--compare`, a `reviewer` suite and
  a release eval gate.
- **Portability**: `workspace-validate.sh` runs on macOS bash 3.2, the tests use portable `sed -i`, and CI runs
  shellcheck over every shell script.

## Upgrading

Claude Code: `/plugin marketplace update se-harness`, `/plugin update se-harness`, restart. Copilot:
`copilot plugin update se-harness-copilot`, then `/harness-sync` to refresh a vendored `tools/harness/`.

Then, per project:
- Run `approve-requirement.sh adopt` once (or `/harness-update`). Otherwise REQs approved before this version report
  `no-record`.
- Run `/harness-sync`, which offers AI evals and shell lint once.
- Copilot projects: run the bootstrap again to refresh `.github/hooks`.

543 tests in CI (409 at v1.4.0). Model-backed Layer 2/3 eval baselines are not recorded yet.
