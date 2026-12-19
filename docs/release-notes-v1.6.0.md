# Release notes — v1.6.0

This release fixes what came up in the first full trial installing se-harness on a real two-app
mono-repo, step by step. Two of the fixes are bugs the trial reported. The rest are gaps seen in the
trial's screenshots: questions that dropped choices, gates that blocked intended work, setup steps
that leaked secrets or broke the app's own checks, and goal-loop steps that left manual cleanup.

## What changed

### Bugs fixed
- **Sourcegraph was missing from `/harness-init`'s code-memory question.** The question tool shows
  four options plus Other, and there were four drivers plus "defer". The four drivers are now the four
  options, and "defer" is typed in Other.
- **No `.env.harness` at the workspace root.** Workspace setup now creates it, and gitignores it when
  the root is a git repo.

### Graphify
- **App-only graphs.** A managed block in each app's `.graphifyignore` keeps harness and Graphify
  files out (`.harness/`, `tools/harness/`, the evals folder, `.claude/`, `AGENTS.md`, …). Only
  `tools/harness/` is excluded, never the whole `tools/` folder. In the trial, about half of a small
  app's graph was harness files.
- **A git post-commit hook keeps the graph fresh after every commit**: from the terminal, the IDE,
  Claude Code or Copilot.
  - The new `install-graphify-git-hook.sh` keeps any existing hook, leaves a hook that isn't a shell
    script alone, can be run again safely, and has `--uninstall`.
  - Updates run in the background, one at a time per app. Commits replayed by a rebase are skipped.
  - At a mono-repo root, only the apps a commit touched are updated.
  - The agent hook remains as a fallback, and does nothing while the git hook is installed.
- **No accidental LLM calls.** Every Graphify command runs with `GRAPHIFY_BACKEND=none` unless the
  user opts in (`memory.graphify.llm_labels: true`). In the trial, symbol names went to OpenAI only
  because `OPENAI_API_KEY` happened to be set in the shell.

### Gates and approvals
- **Intended contract changes go through.** A REQ lists the workspace contracts it means to change
  under `## Contract changes`. The approval covers that list, and `contract-check.sh` lets exactly
  those through, still naming their consumers. A contract that isn't listed, or one added after
  approval, still blocks the push.
- **Approval commands survive plugin updates.** Use
  `bash tools/harness/se-harness.sh approve-requirement REQ-NNN`, instead of a plugin-cache path
  that has the version number in it.
- **The approval guard allows read-only checks** such as `ls .harness/approvals 2>/dev/null`.
- **`/harness-goal` commits the approval record and the memory log itself.** The workspace root gets
  `.harness/requirements/` and `.harness/approvals/`.
- **harness-check no longer reports a false "hooks not enabled"** in a mono-repo app, or when the
  plugin is enabled in the user's own settings.

### Setup
- **Question design.** Every question has at most four options, short text, no "None" option in a
  multi-select, and no option that just means "type in Other". Bootstrap's install choice is
  "recommended set", "group by group" or "skip", instead of one long list.
- **`--unit <name>`** for `/harness-scan`, `/harness-conventions` and `/harness-bootstrap` runs one app
  from the workspace root. The name must match exactly.
- **`cloud: oci`** and `cloudflare` are now allowed values.
- **`/harness-bootstrap`:**
  - checks for port clashes before suggesting a `localhost` address (the trial was offered Langfuse
    on the app's own port);
  - keeps harness files out of Prettier's checks and offers fixed (LF) line endings for them;
  - checks that the environment variables a plugin's MCP server needs are set
    (`GITHUB_PERSONAL_ACCESS_TOKEN`);
  - never shows a command that puts a key on the command line;
  - for an app with no AI feature, sets up no eval judge, adapter, CI workflow or secret.

### Wiki and goal loop
- **`/harness-mem-wiki`:**
  - asks for a restart and `/mcp` login when the Atlassian tools aren't loaded;
  - trims `ATLASSIAN_BASE_URL` to the bare site URL;
  - reads pictures: screenshots inside `.docx` files, scanned PDFs and images, through the new
    `doc-extract.sh --images`;
  - corrects misheard product and ticket names in video transcripts against a glossary.
- **`/harness-goal`:**
  - a new preflight step checks the Jira login and which branch new work starts from (no silent
    stash or branch switch);
  - offers to close a finished run that was left open;
  - moves the Jira story through To Do → In Progress → In Review → Done;
  - checks for a real XRay or Zephyr test issue type before creating test cases.
- **AGENTS.md** now tells agents to offer `/harness-goal` for real work that has no REQ, and to run
  apps against a scratch copy of local data.

## Upgrading

Claude Code: `/plugin marketplace update se-harness`, `/plugin update se-harness`, restart. Copilot:
`copilot plugin update se-harness-copilot`, then `/harness-sync` to refresh a vendored `tools/harness/`.

In an existing project:
- Run `/harness-init --update`. It adds the root `.env.harness`, the approval folders and the
  `tools/harness/se-harness.sh` launcher.
- For Graphify apps, re-run `/harness-mem-graphify`. It writes the ignore block, rebuilds the graph
  and offers the git hook. Each clone installs the hook once, since `.git/hooks` isn't committed.

## Known limits

- Most of the setup and goal-loop changes are instructions to the agent, not checks a script
  enforces. Port checks, Jira status moves and the question rules depend on the agent following them.
- `doc-extract.sh --images` needs `pdftoppm` (Poppler) for PDFs. Pulling pictures out of Office files
  needs only `unzip`.
- Not included: Langfuse traces that show "JSON-only message" for the app's own spans (that comes
  from the app's tracing code), and a per-command token report.

601 tests in CI (562 at v1.5.1). Layer 1 evals run in CI; the model-backed Layer 2/3 evals were not
run for this release.
