# Changelog

All notable changes to se-harness. Format follows [Keep a Changelog](https://keepachangelog.com/);
versions follow [SemVer](https://semver.org/). Full release notes for tagged versions are on the
[Releases page](https://github.com/rbhattarai/se-harness/releases); release notes for each version are also kept in
[docs/](./docs/) (`release-notes-vX.Y.Z.md`).

## [Unreleased]

## [1.7.0] — 2026-12-21

Fixes from the second full trial (a fresh 1.6.0 install in a mono-repo).

### Fixed
- **The approval guard blocked ordinary commands.** It matched script names and `>` anywhere in the
  command text, so it blocked a commit whose trailer had `<noreply@…>` in it and a heredoc that only
  mentioned `approve-eval-change`. It now reads only the shell code: quoted text and heredoc bodies
  are left out, and running the scripts directly, through `$VAR` or through the launcher is still
  blocked.
- **`contract-check` passed when nothing was checked.** It now matches globs, skips the placeholder
  contract, reads CRLF manifests with inline comments, and covers `kind: shared-data` files. It warns
  when the manifest lists cross-unit relationships but no contracts.
- **`workspace-validate` failed on inline comments and CRLF manifests.** It now reads YAML through the
  new `yaml-flat.sh`. A new `--profile` mode checks a profile's enum values, and a mono-repo's unit
  profiles are checked automatically.
- **`eval-run.sh scaffold` copied the eval CI workflow** even with no AI feature. The workflow is now
  added only when eval CI is chosen.
- **The Graphify hook didn't refresh the merged workspace graph** at a mono-repo root. It now updates
  the units a commit touched, then merges the workspace graph in the background.

### Added
- **The run log needs evidence.** In `run-state.sh`, `done` needs an earlier `started`, and the
  artifact phases need `--evidence <file|commit:SHA>` that exists. `skipped` and `failed` need a
  reason. gate3 can be `not-applicable`, with a reason. The summary shows how long each phase took.
- **`render-template.sh`** renders AGENTS.md and CLAUDE.md from the profile. The commands use it
  instead of rendering by hand. Shared values fall back to `workspace.yaml`. An unknown tag is an error.
- **`transcribe.sh`** transcribes video with the faster-whisper that Graphify's `[video]` extra
  installs, and takes a glossary of domain terms.
- **`doc-extract.sh --check-tools` and `--first-page`.** The first reports which extractors are
  installed, including Poppler installed by winget but not on PATH. The second reads a long PDF in
  parts. A partial read is recorded in the wiki manifest.
- **A `verify:` recipe in the profile** that `/harness-goal` step 8 runs, and offers to save after
  working one out.
- **`/harness-goal close REQ-NNN`**, run on the default branch after the merge. Size-S goals take the
  direct path. The format check must pass the way the project's own script runs it.
- **Setup lands on a branch with a PR**, and the goal loop says so when setup isn't on the default
  branch yet. Bootstrap asks how to handle line endings.
- **Code that already breaks a guardrail**, such as a committed key file, is listed under "Needs
  fixing" and added to the scratchpad.
- Question options now say what each choice does. Init reports whether the plugins are enabled. The
  wiki notes that its REST fallback can't reach Xray test steps. Graphify setup documents the installer's
  side effects and the 0.9.x commands.

## [1.6.0] — 2026-12-19

### Fixed
- **`/harness-init` lost Sourcegraph from the structural-memory question.** There are four drivers plus
  defer, and the question tool shows only four options plus Other, so one was dropped. The four drivers
  are now the four options; defer is typed in Other. `/harness-bootstrap` asks the same way.
- **`/harness-init` didn't create the workspace-root `.env.harness`.** Only per-unit files were made,
  and the user found the root one missing at `/harness-mem-wiki`. Workspace setup (multi-repo Step 1b
  and the mono-repo path) now creates it from `env.harness.workspace.example` when missing and
  gitignores it when the root is a git repo.

### Changed
- **`/harness-mem-graphify` builds app-only graphs.** It keeps a managed block in each unit's
  `.graphifyignore` that leaves out what se-harness and Graphify added (`.harness/`, `tools/harness/`,
  the evals dir, `.claude/`, `graphify-out/`, `AGENTS.md`/`CLAUDE.md`, …). In a trial, about half a small
  app's graph was the copied-in eval runner. When the block is new or changed, the graph is rebuilt with
  `graphify update --force` so the excluded files leave it.
- **The Graphify post-commit update hook is part of the Graphify setup.** `/harness-bootstrap` asks
  about it with the Graphify hand-off, and `/harness-mem-graphify` offers it after the first index.
  The new "Post-commit update hook" section has the exact wiring (vendored into `tools/harness/`, never
  the versioned plugin cache path).
- **`graphify-update-hook.sh` works from a mono-repo root**, where sessions usually start. With no
  `.harness/profile.yaml` but a `workspace.yaml`, it refreshes only the Graphify units under
  `units[].path` that the commit touched.
- **The Graphify update hook is a git `post-commit` hook**, so the user's own terminal and IDE commits
  refresh the graph too, not only the agent's. The new `install-graphify-git-hook.sh` writes a marked
  block into the hooks directory git uses (`core.hooksPath` and worktrees respected), keeps any existing
  hook, leaves a non-shell hook alone, and has `--uninstall`. The Claude Code / Copilot hook stays as a
  fallback for repos that decline the git hook and stands down when the git hook is installed. Runs are
  now one at a time per unit (commits during a run fold into one more round), rebase replays are
  skipped, and a repo's very first commit is no longer missed (`git diff-tree --root`).

### Fixed — gaps found in a live trial (demo-loan-app)
- **Intended contract changes no longer need a manual push.** A REQ lists the workspace contracts it
  means to change under `## Contract changes`; the human's approval fingerprints that list, and
  `contract-check.sh` lets exactly those through (still naming their consumers). Undeclared changes,
  or a list edited after approval, still block. The block message says how.
- **The approval guard no longer blocks read-only looks** such as `ls .harness/approvals 2>/dev/null`:
  redirects to `/dev/null` and `2>&1` aren't writes. Real writes are still blocked.
- **Approval commands survive plugin updates.** New `scripts/se-harness.sh` launcher, copied into
  `tools/harness/` by `/harness-init`, finds the installed plugin itself:
  `bash tools/harness/se-harness.sh approve-requirement REQ-NNN`. The gate and guard messages point to
  it, instead of the version-numbered plugin cache path.
- **`/harness-goal` commits the approval record** (with the REQ) once the human approves, and commits
  the tier-2 memory log before the PR and at close. The workspace root now gets `.harness/requirements/`
  and `.harness/approvals/`.
- **harness-check no longer reports a false "hooks not enabled"** in a mono-repo unit or when the plugin
  is enabled in the user's own settings: it looks in parent directories up to the repo root and in the
  user settings.
- **Graphify never calls an LLM by accident.** Every `graphify` command runs with `GRAPHIFY_BACKEND=none`
  unless the user opted in (`memory.graphify.llm_labels: true`); a trial sent symbol names to OpenAI
  only because `OPENAI_API_KEY` was in the shell. The update hook now reads `structural_driver` exactly.

### Changed — from the same trial
- **Question design**: `/harness-init`, `/harness-bootstrap`, `/harness-scan` and `/harness-conventions`
  share rules: at most four options, no "None" in a multi-select, no option that means "type in Other",
  short questions. Bootstrap's install choice is now "recommended set / group by group / skip" instead
  of one long multi-select.
- **`--unit <name>`** on `/harness-scan`, `/harness-conventions` and `/harness-bootstrap` runs for one
  unit from the workspace root, matched exactly (a typo no longer goes through).
- **`cloud: oci`** (and `cloudflare`) are allowed values.
- **Bootstrap checks ports** before offering a `localhost` host (Langfuse was offered on the app's own
  port 3000), keeps a managed `.prettierignore` block for harness files, offers a `.gitattributes`
  LF block, checks env credentials a plugin's MCP server needs (`GITHUB_PERSONAL_ACCESS_TOKEN`), and
  never shows a `--config` form carrying a Langfuse key.
- **No AI feature, no eval machinery**: init recommends "not yet" for product evals, and a scaffold with
  no AI feature gets no judge, adapter, CI workflow, dependency or secret.
- **`/harness-mem-wiki`** checks the MCP tools are loaded (restart and `/mcp` after adding a server),
  normalizes `ATLASSIAN_BASE_URL` to the bare site URL, looks at pictures (embedded `.docx` screenshots,
  scanned PDFs, images) with the new `doc-extract.sh --images`, and corrects misheard domain terms in
  transcripts against a glossary.
- **`/harness-goal`**: a new preflight 0c checks tracker login and the branch base (default branch, no
  silent stash or switch, unpushed commits on the default branch called out); a finished but still-open
  run is offered to close; Jira stories move To Do → In Progress → In Review → Done; test cases need an
  XRay/Zephyr type or the user's say-so for plain Tasks.
- **AGENTS.md** asks agents to offer `/harness-goal` for non-trivial work without a REQ, never stash or
  switch branches unasked, and run apps against a scratch copy of local data.

## [1.5.1] — 2026-12-18

### Added
- **EGM methodology** — [Elephant-Goldfish Model](https://github.com/google/elephant-goldfish-model) is now a
  fifth methodology choice (`methodology: egm`) in `/harness-init`, `/harness-bootstrap --reconfigure methodology`,
  `profile.yaml`/`workspace.yaml` and `workspace-validate.sh`. `/harness-bootstrap` installs it as a Claude Code
  plugin (`google/elephant-goldfish-model`, `egm@egm`). Like BMAD and Spec Kit, it is installed for your own use
  (`/egm:egm-draft`, `/egm:egm-review`, …). Not available on Copilot CLI.
- **`/harness-goal` delegates to EGM** — with `methodology: egm`, step 3 writes the grill output as EGM's
  `discussion_summary.md`, follows `egm-draft` to produce `docs/designs/<feature>.md`, then runs `egm-review` and
  `egm-resolve` before Gate 1: every Blocker and Major is fixed or explicitly accepted by the user. The REQ points at
  the design (`egm_design:`) and keeps its own acceptance criteria. Step 5 builds worktree tasks from the design's
  Detailed Implementation section and runs `egm-drift-report` on the merged result; e2e planning reads the design's
  Goals. Size S goals and Copilot CLI fall back to the built-in loop.
- **`/harness-methodology-egm`** — gated EGM setup: Claude Code 2.1.271+ check, confirmed plugin install and enable,
  optional headless `Read(...)` rules (only on confirmation), lockfile record. `/harness-bootstrap` hands off to it.

### Changed
- **Requirement approval covers the EGM design** — `req-approval.sh` adds the REQ's `egm_design` file to the approval
  fingerprint (new `req_linked_files` helper, shared with the OpenSpec files), so editing the design after approval
  makes it stale. The design's own `**Status:**` header line is left out, so the user can mark it Approved after
  approving without invalidating the record. `approve-requirement.sh` lists the linked spec files the human is approving.

## [1.5.0] — 2026-12-16

### Added
- **Human-only requirement approval**: `approve-requirement.sh <REQ-ID>` (run by a person, not the agent) records a
  fingerprint of the REQ's approved sections in `.harness/approvals/`. Gates check the record, so an edited
  requirement goes `stale` and needs re-approval. New `approval-guard.sh` hook blocks the agent from approving,
  writing approval records, or setting `status: approved` itself.
- **Scoped gates**: a push/PR/deploy is checked against the REQs its branch (`feat/REQ-NNN-…`) or commits name.
  `gate: scope: strict` in `profile.yaml` blocks pushes that map to no REQ.
- **Native permission rules** (`templates/claude-settings.json`), merged by `/harness-init` and `/harness-update`:
  `ask` for push, PR, release, publish and deploy commands and MCP tools; `deny` for edits to approval records.
- **MCP tool gating**: PR, push, release and deploy MCP tools go through the same gates as shell commands.
- **Run state** (`run-state.sh`): append-only `.harness/runs/RUN-*/events.jsonl` with phases and gates, plus
  `resume` to pick up an interrupted `/harness-goal`.
- **Decision log**: every hook block/allow decision is appended to `.harness/logs/hooks.jsonl` (rotated at 1 MB;
  `SE_HARNESS_HOOK_LOG=0` turns it off).
- **`structural-memory` skill**: one interface (status, query, impact, refresh) over graphify, codebase-memory-mcp,
  CodeGraph, Sourcegraph and none; commands and agents call it instead of each driver.
- **Shared agent fragments** (`templates/fragments/`, `sync-agent-fragments.sh --check`).
- **Shell lint for projects**: `/harness-bootstrap` offers a shellcheck row when the repo has `*.sh` files. It installs shellcheck (`install-shellcheck.sh`: winget then scoop on Windows, brew on macOS, the system package manager on Linux only as root, never sudo) and vendors `tools/harness/lint-shell.sh`. **If the install fails** (winget error, no package manager, or a "successful" install that leaves no binary), the bootstrap carries on: lint falls back to the syntax-only `bash -n` check, the user is told right away and again in the report, the lockfile records `fallback`, every lint run prints a NOTICE, and `/harness-sync` re-offers the install. `/harness-goal`'s gate runs it when a diff touches a `*.sh` file.
- **CI**: shellcheck over every tracked shell script (`tests/lint-shell.sh --strict`, also runnable locally; `--strict` fails instead of falling back), eval Layer 1 (skips missing private fixtures) and a macOS portability job.
- **AI evals in every project the harness sets up** ([docs/ai-evals/](docs/ai-evals/README.md)):
  - `/harness-init` asks about evals (Step 6b): product evals, optional adapters (promptfoo, DeepEval, Arize
    Phoenix, Langfuse datasets, Braintrust), the judge, and the budget.
  - `/harness-bootstrap` scaffolds `evals/`, installs and configures the chosen adapters, and runs harness-check
    (Step 4c, `--reconfigure evals`).
  - New `/harness-eval` and `/harness-eval-improve` commands. The engine is `eval-run.sh` plus the stdlib-only
    `evalkit` package.
  - Rubric changes and improvement candidates need a human approval (`approve-eval-change.sh`). `gate-check.sh`
    blocks push/PR on an unapproved or edited rubric; `approval-guard.sh` stops agents approving.
  - `/harness-goal` adds REQ-tagged eval cases for AI features and runs `eval-run.sh gate --req` before the PR.
  - `/harness-scan` detects AI features (`scan-evidence.sh` "AI / LLM FEATURES", the stack-detector
    `evals.ai_features` facet).
  - `/harness-sync` re-asks a deferred decision and reports eval health.
- **Judge and budget policy**, the same for the harness's own evals and for project evals:
  - The judge must be a different model family. A same-family judge must be a different model, opted into
    explicitly, and is stamped on every result.
  - One judge call per rubric item, with an `unknown` verdict. Errors never pass.
  - $15 cap per run: asks before going over, and stops with exit 3 (resumable) when nobody can be asked.
- **Harness evals**:
  - pass^k trials with a suspect flag, versioned rubrics (`evals/rubrics/`), `should`/`should_not` polarity.
  - Version stamps, and McNemar in `--compare`.
  - A new `reviewer` Layer-2 suite and a release eval gate (CONTRIBUTING.md).

### Changed
- **One hook-input parser** (`hook-input.sh`) for every surface. Fixes Copilot CLI payloads (`toolArgs` as a JSON
  string), which the old grep parsing let through unchecked.
- **Classifier** catches wrapped and indirect forms: `timeout`/`nice`/`sudo -u`/`xargs`/`npx`, `gh pr merge`,
  `gh workflow run`, `npm run deploy`, `make deploy`, `git subtree push`, kubectl/helm/pulumi/cdk mutations and more.
- **Hook latency**: a zero-fork prefilter allows everyday commands before any JSON parsing (about 1.0 s → 0.3 s per
  call on Windows); workspace plans are read in one awk pass.
- Copilot `hooks.json` is generated from `templates/copilot-hooks.json` and no longer maintained by hand.

### Fixed
- macOS (bash 3.2, BSD userland): `workspace-validate.sh` no longer uses `declare -A`; the test suite's `sed -i`
  calls are portable.

### Upgrade notes
- Shell lint: existing projects with `*.sh` files get the shellcheck row from `/harness-sync` (axis G) or
  `/harness-bootstrap`.
- Existing projects have no `evals:` block in `profile.yaml`; `/harness-sync` treats that as `unset` and offers AI
  evals once. Run `/harness-bootstrap --reconfigure evals` to set them up directly.
- REQs already `approved` before this version have no approval record: run
  `approve-requirement.sh adopt` once (or `/harness-update`), otherwise gates report `no-record`.
- Copilot projects: re-run the bootstrap to refresh `.github/hooks`.

## [1.4.0] — 2026-10-15

Design review in the goal loop: a read-only `reviewer` agent. [Release notes](./docs/release-notes-v1.4.0.md).

### Added
- **`reviewer` agent** (13th in the roster): read-only review of the REQ's merged diff. Checks, in priority order,
  Karpathy discipline (every changed line traces to an acceptance criterion; nothing speculative), clean code, and
  SOLID / design-pattern *smells the diff introduced* — never ideals, never pre-existing code. Returns a severity-ranked
  findings table (`block` / `fix` / `note`).
- **`/harness-goal` step 5.6 — Design review** for size M and L (skipped for S). `block`/`fix` findings go back to the
  owning implementer, then tests and the reviewer run once more; a second red round goes to the user. Findings land in
  `REQ-NNN/review.md` and the Gate 2 evidence table.
- **`design-principles` convention area** offered by `/harness-conventions`: the project's own stance on SOLID, patterns
  and clean code, drafted from evidence and biased toward Simplicity First. A confirmed doc overrides the reviewer's defaults.

## [1.3.1] — 2026-10-15

Copilot packaging fix: the plugin now bundles templates and registry; no sibling clone needed. [Release notes](./docs/release-notes-v1.3.1.md).

### Fixed
- **Copilot plugin shipped without `templates/` and `registry/`**, so `/harness-init` told users to clone the framework repo
  side by side. The generated plugin now bundles both, commands read them from `tools/harness/templates|registry/`, and
  `/harness-init` Step 0a vendors scripts + templates + registry from the installed plugin (VS Code `agent-plugins` or
  Copilot CLI), re-checks inside each unit of a workspace loop, and — on an old install lacking them — says to update the
  plugin instead of asking for a clone. On Claude Code a missing template now says to update the plugin. Also vendored: `agents/`
  (so `/harness-export` works from `tools/harness/`; `export-agents.sh` accepts `NAME.agent.md`) and `plugin.json` (the version
  stamp source on Copilot); `/harness-sync` and `/harness-update` re-vendor a stale `tools/harness/` after a plugin update.

## [1.3.0] — 2026-10-14

Structural-memory drivers: Sourcegraph, codebase-memory-mcp and CodeGraph get lifecycle commands. [Release notes](./docs/release-notes-v1.3.0.md).

### Added
- **`/harness-mem-codebase-memory` and `/harness-mem-codegraph`** — lifecycle commands for the other two structural-memory
  drivers, like `/harness-mem-graphify`: install only with confirmation, register explicitly (the vendors' installers
  otherwise auto-configure many clients), index per repo, refresh. CodeGraph asks which of the two unrelated projects
  (colbymchenry fully supported; codegraph-ai register-and-verify), enables the callers/callees/impact tools, and asks the
  telemetry question instead of assuming. Fixed the `.mcp.json` template for codebase-memory-mcp (`args: []`, no `serve`).
- **Sourcegraph as a structural-memory option** (Cloud or self-hosted, via its hosted MCP endpoint). `/harness-init` records
  `memory.sourcegraph` (deployment, URL, endpoint, OAuth or token auth); the new **`/harness-mem-sourcegraph`** command connects it
  (user-scope, per-repo `.mcp.json` with the token only as a `${SOURCEGRAPH_ACCESS_TOKEN}` reference, or the Copilot
  equivalents), verifies it, and reports which workspace repos the instance has indexed; `/harness-bootstrap` hands off to it; `/harness-goal`'s preflight and
  impact map use its cross-repo search; `decision-review.sh` shows the instance and a missing token variable.

## [1.2.0] — 2026-10-14

Conventions the agents follow, a `/harness-goal` preflight and scope triage, optional guardrails, revisitable
observability, and the local eval suite. [Release notes](./docs/release-notes-v1.2.0.md).

### Added
- **`org.guardrails`** — optional org policy rendered as a "Guardrails" section in AGENTS.md (omitted when empty).
  `/harness-init` lets you pick any of the preset rules (`templates/guardrails.preset.txt`: scope, security, secrets,
  ambiguity, honesty, destructive actions, licensing) and/or write your own; inherited via `shared.org` in a
  workspace. A soft instruction, not enforcement.
- **Workspace ↔ unit convention docs** — workspace-scope docs (`shared.org.convention_docs`) are mirrored into each
  unit's profile with a unit-relative path; `/harness-sync` axis E detects index/file/workspace drift, stale docs and
  missing inherited guardrails.
- Version 1.2.0 (plugin, marketplaces and build script in lockstep).
- **Scope triage in `/harness-goal`** (steps 2b/2c) — sizes the change (S/M/L) from cited signals before Gate 1. S/M run
  the loop as before; L offers a read-only Plan-mode analysis first, and if it is still large, splits into
  prioritized phases (an `epic` parent REQ plus one child REQ per phase) implemented one at a time, each with its
  own gates. `requirement.md` gains `size`, `parent`, `phase`.
- **`/harness-goal` preflight** (step 0) — checks conventions and memory readiness (code index fresh? wiki built for
  the configured sources?) before the grill, offers the fixing command, and runs a light memory lookup so the grill is
  informed. `/harness-bootstrap` now ends with a "Next commands" list (`/harness-mem-graphify`, `/harness-mem-wiki`,
  `/harness-conventions`) and offers the wiki build as a row (never run inline).
- **`/harness-conventions`** — turns detected libraries and code conventions into per-area convention docs
  (`.harness/conventions/<area>.md`: MUST/SHOULD rules, internal-library catalog, golden examples) indexed in
  `org.convention_docs` and AGENTS.md. Agents load the matching doc before writing code; `/harness-goal` flags
  areas without a confirmed doc and adds a convention review to the automated gate. `scan-evidence.sh` now
  reports existing AI instruction files and library source locations. Optional Copilot export to
  `.github/instructions/*.instructions.md`.
- **Local regression evals (`evals/`)** — offline, manual, no Docker; the model API is the only network use.
  Layer 1 (194 deterministic cases against the real hook and script code, plus grader self-tests and an
  oracle/null/reckless pipeline self-test), Layer 2 (headless single agent/skill evals: requirement grill,
  stack detection, architect, story writer, unit-tester mutation score), Layer 3 (full `/harness-goal` loop
  with a simulated human, hidden acceptance tests and a pressure scenario). Statuses pass / fail / error /
  skip / xfail / xpass; baselines and `--compare`. See [docs/evals-plan.md](./docs/evals-plan.md).
- **Observability is a recorded decision** — `observability:` block in `profile.yaml` and
  `workspace.yaml`'s `shared:` with status `unset | deferred | declined | configured`. "Not yet" is asked
  again at the next `/harness-sync`; "no thanks" never is. `scripts/decision-review.sh` reports the state
  (never a secret value).
- **`/harness-bootstrap --reconfigure <observability|memory|methodology>`** — shows what is in force and
  changes it later. `/harness-sync` surfaces the same decisions.
- **Langfuse, per surface, using the real integrations** — Claude Code: the `langfuse-observability` plugin
  (keys in the OS keychain, `LANGFUSE_BASE_URL`). Copilot CLI: no plugin exists, so native OpenTelemetry via
  `scripts/langfuse-otel-env.sh` (keys from `.env.harness`; prompt-content capture is opt-in).
- **Dash0 (Claude Code only)** — `dash0@claude-plugins-official`, user scope recommended, ingest-only token in
  the keychain, one plugin identity at a time. Copilot is recorded as manual.
- **Methodology choices** — `/harness-init` offers se-harness (built-in), OpenSpec, Spec Kit and BMAD.
- `scripts/irreversible-cmd.sh` — a shell-aware classifier of push / PR / deploy commands, used by the gates.
- README: "Where it has been used" (single repo, mono repo, multi-repo) and an accurate telemetry statement.
- `PRIVACY.md`: section on opt-in observability. Test suite: 377 tests (331 at v1.1.0).

### Changed
- The README telemetry badge reads "opt-in": se-harness itself sends nothing, but a backend you choose does.
- The export commands and the Copilot setup guide now list `irreversible-cmd.sh` among the scripts to vendor.

### Fixed
Found by the evals (32 bugs in all); the notable ones:
- **Gates:** `gate-check.sh` / `contract-check.sh` matched push and deploy commands by substring; they now
  classify real commands (env prefixes, `sudo`, git global options, `bash -c`, `eval`, `gh api`, docker /
  kubectl / helm / terraform / npm publish / cloud deploys) and never fail open if the helper isn't vendored.
- `gate-check.sh` read status from anywhere in a requirement file; it now reads frontmatter only, and a
  table row counts as done only when it is exactly `done`.
- `new-requirement.sh` mis-numbered after REQ-007 (octal arithmetic) and corrupted goals containing
  backslashes.
- `org-validate.sh` pattern boundaries for names ending in a letter or digit.
- `workspace-validate.sh` rejected `shared.methodology: se-harness`; it now accepts all four values.

## [1.1.0] — 2026-10-13
`/harness-update` with schema migrations, hand-edit-safe generated blocks, any-format NAS documents in
`/harness-mem-wiki`, and a self-contained plugin (`templates/` and `registry/` now ship inside it). See the
[release notes](https://github.com/rbhattarai/se-harness/releases/tag/v1.1.0).

## [1.0.0]
Six commands, 199 tests. See the [Releases page](https://github.com/rbhattarai/se-harness/releases).
