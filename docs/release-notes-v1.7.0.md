# Release notes — v1.7.0

This release fixes what came up in the second full trial: a fresh clone of the same two-app mono-repo,
with v1.6.0 installed and a goal run end to end. The trial found seven important issues and fifteen
smaller gaps. In some, the harness blocked ordinary work: the approval guard stopped a plain commit.
In others, it let work through unchecked: phases were logged as done without being run, and a contract
check passed with nothing to check.

## What changed

### Run log and gates
- **The run log needs evidence.** In the trial, grill, deep-dive and triage were all logged as done
  within 11 seconds, and verify was logged as done without anything being run. Now `run-state.sh`:
  - accepts `done` only after `started` for the same phase;
  - needs `--evidence <file|commit:SHA>` that exists for refine, story, implement, review, e2e and
    verify;
  - needs a reason for `skipped` and `failed`;
  - shows how long each phase took, so a two-second "deep-dive" is visible.
- **Gate 3 can be "not applicable"**, with a reason, when nothing deploys from the repo.
- **The approval guard reads only the shell code.** It blocked a commit because the message's
  `<noreply@…>` trailer had a `>` in it. It also blocked a heredoc that only mentioned
  `approve-eval-change`. Quoted text and heredoc bodies are now ignored. Running the approval scripts
  is still blocked, whether directly, through a variable or through the launcher, and so is writing
  approval files.
- **`contract-check.sh` passed with `contracts: []`** while the two apps changed the status values they
  share. It now:
  - matches globs and covers `kind: shared-data` files;
  - reads Windows line endings and inline comments, and skips the template's placeholder contract;
  - warns, without blocking, when `workspace.yaml` lists cross-unit relationships but no contracts.

### New scripts
- **`render-template.sh`** renders AGENTS.md and CLAUDE.md from the profile. Shared values fall back
  to `workspace.yaml`. A misspelled tag is an error, not a blank. In the trial, the agent wrote its own
  renderer, which mishandled a section.
- **`yaml-flat.sh`** is a small YAML reader written in awk, so no python is needed. It reports errors
  as file and line. `workspace-validate.sh` now uses it:
  - inline comments and Windows line endings work;
  - a new `--profile` mode checks a profile's allowed values;
  - a mono-repo's unit profiles are checked automatically.
- **`transcribe.sh`** transcribes video with the faster-whisper that `graphifyy[video]` installs, and
  takes a glossary of product terms.

### Setup and goal loop
- **Setup goes on its own branch with a PR.** In the trial, work was branched from the unmerged setup
  branch. The goal loop now says when setup isn't on the default branch yet. `/harness-goal close
  REQ-NNN` runs on the default branch, after the merge.
- **A `verify:` recipe in the profile.** Step 8 (local verify) runs it. When there is none, it works
  out a check on scratch data, then offers to save it, so the next REQ runs the same check.
- **Size-S goals take the direct path**; M and L use the agents.
- **The format check must pass the way the project's own script runs it.** Bootstrap asks how to
  handle line endings, since a Windows checkout failed the app's Prettier check.
- **Code that already breaks a guardrail**, such as a committed `server-key.pem`, is listed under
  "Needs fixing" and added to the scratchpad, so it isn't forgotten.
- **Questions say what each option does**, so the user can choose without asking for more detail.
- **`/harness-init` reports whether the plugins are enabled.** In the trial, se-harness was installed
  but disabled.
- **`eval-run.sh scaffold` no longer copies the eval CI workflow.** The workflow is added only when
  eval CI is chosen.

### Graphify and the wiki
- **The merged workspace graph stays fresh.** At a mono-repo root, the post-commit hook updates the
  apps a commit touched, then merges the workspace graph in the background.
- `/harness-mem-graphify` documents the 0.9.x commands, the labels path, the `--reinstall` needed for
  the video extra, and the installer's side effects (`*.graphify-bak`, an edited `CLAUDE.md`).
- **`doc-extract.sh --check-tools`** reports which extractors are installed. It finds Poppler installed
  by winget even when it isn't on PATH.
- **`doc-extract.sh --first-page N`** reads a long PDF in parts. In the trial, pages 21–35 of a
  35-page document were silently left out. A partial read is now recorded in the wiki manifest.
- The wiki notes that the REST fallback can't reach Xray test steps.

## Upgrading

Claude Code: `/plugin marketplace update se-harness`, `/plugin update se-harness`, restart. Copilot:
`copilot plugin update se-harness-copilot`, then `/harness-sync` to refresh a vendored `tools/harness/`.

In an existing project:
- Run `/harness-sync`. It re-renders AGENTS.md and CLAUDE.md with `render-template.sh`.
- Optionally, add a `verify:` block to `.harness/profile.yaml`. The goal loop also offers to add one
  the first time it verifies.
- A goal run that was started before this release may stop at its next `done`. Log a `started` for
  that phase first, then mark it `done` with `--evidence`.

## Known limits

- Most of the setup and goal-loop changes are still instructions to the agent. The run-log evidence
  rules, the approval guard and the contract check are enforced by scripts.
- `transcribe.sh` needs faster-whisper. `--first-page` and `--check-tools` need Poppler for PDFs.
- The macOS CI job was not picked up by a GitHub runner for the last commit of this release, twice.
  The run before it executed and failed only on a test line that this release fixes.

649 tests in CI (601 at v1.6.0). Layer 1 evals run in CI; the model-backed Layer 2/3 evals were not
run for this release.
