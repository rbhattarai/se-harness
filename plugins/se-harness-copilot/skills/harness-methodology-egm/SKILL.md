---
name: harness-methodology-egm
description: Install and enable EGM (google/elephant-goldfish-model) for one repo or an entire se-harness workspace, gated on methodology:egm actually being selected — setup only, /harness-goal drives the actual draft/review/drift lifecycle.
---


# /harness-methodology-egm — EGM setup

Get [EGM](https://github.com/google/elephant-goldfish-model) (Elephant-Goldfish Model) installed
and enabled wherever `methodology: egm` was actually chosen. **Setup only**: it never runs
`egm-draft`, `egm-review` or `egm-drift-report` itself. `/harness-goal` steps 3, 5 and 6 do that,
as part of driving an actual goal, not as a standalone action here.

EGM is a Claude Code plugin, not a per-repo CLI: one install serves every repo on this machine,
and it writes nothing into a project until one of its skills runs. So unlike OpenSpec there is
no per-unit `init` step. What *is* per unit is the choice (Step 2) and the lockfile record (Step 4).

## Step 1 — Host and scope

1. **Host.** EGM supports Claude Code, Codex CLI and Antigravity. It does **not** support
   GitHub Copilot CLI. On Copilot, stop here: say that `methodology: egm` can't be delegated to on
   this client, that `/harness-goal` will run its own built-in loop instead, and that the user can
   run `/harness-bootstrap --reconfigure methodology` to pick another one. Install nothing.
2. **Single repo** (`$ARGUMENTS` has a `repo_name`): process that one only. Validate it against
   `workspace.yaml`'s `units:` or `repos.txt` and resolve its path beneath the workspace root.
3. **No repo given**: look for `workspace.yaml` or `repos.txt`. If found, ask whether to process
   every unit listed there, name one, or stop. Don't infer consent from silence. If neither file
   exists, this is a single, non-workspace repo: process it alone.
4. Skip any unit whose directory doesn't exist and report it. Never clone anything.

## Step 2 — Confirm EGM is actually the chosen methodology

Never install EGM for, or record it in, a unit that didn't choose it:

1. Check `workspace.yaml`'s `shared.methodology` and the target unit's `.harness/profile.yaml`
   `methodology` field for `egm`. An explicit different choice recorded in that unit's own
   `profile.yaml` (a documented deviation, per `/harness-init` Step 4) overrides an inherited
   workspace default. Skip that unit unless the user explicitly selects EGM for it in this
   invocation.
2. If EGM wasn't selected anywhere relevant, ask before installing it for this invocation. If
   declined, stop.

## Step 3 — Install and enable the plugin (once per machine)

1. **Claude Code version.** EGM's reviewer subagents rely on `omitClaudeMd` for fresh-context
   isolation, which needs Claude Code **2.1.271 or later**. Check `claude --version`. If it is
   older, ask the user to update Claude Code themselves and stop until they confirm. Never update
   it yourself. Without that isolation the "goldfish" reviewers inherit project context, and a
   reviewer with context is not a goldfish review.
2. **Already installed?** Check `claude plugin list` (or look for a
   `~/.claude/plugins/cache/egm/egm/<version>/` directory). If `egm@egm` is installed and enabled,
   reuse it. Don't reinstall. If it is installed but disabled, ask before running
   `claude plugin enable egm@egm`.
3. **Install** (confirm with the user first — third-party code, Apache-2.0, published by Google
   LLC but "not an officially supported Google product"):
   ```
   claude plugin marketplace add google/elephant-goldfish-model
   claude plugin install egm@egm
   claude plugin enable egm@egm
   ```
   If the `claude` CLI isn't available in this environment, print those as the interactive
   `/plugin marketplace add google/elephant-goldfish-model` and `/plugin install egm@egm` commands
   for the user to run, and mark the item `pending-user`.
4. **Install the whole plugin.** Never copy EGM's `skills/` folder on its own (for example into
   `.claude/skills/`). The skills read EGM's `agents/` and `resources/document_standards/` at run
   time and break without them.
5. Tell the user a **new session** is needed before EGM's skills and `egm:*` reviewer agents
   appear. `/harness-goal` can't use EGM in the session that installed it.
6. **Headless runs (optional).** Interactive sessions prompt for reads of EGM's plugin folder.
   Headless runs (`claude -p`, CI) don't, so EGM's docs ask for `Read(...)` permission rules for the
   plugin's `agents/`, `docs/`, `resources/` and `skills/` folders under
   `~/.claude/plugins/cache/egm/egm/<version>/`. On Windows use the `C:\Users\<you>\...` or
   `//c/Users/<you>/...` form; EGM's docs warn that `//C:/...` does not match. Only if the user
   runs goals headless: show the exact rules for this machine and add them to their settings file
   **only after they confirm**. Never add them silently. They name a version folder, so they need
   updating after an EGM upgrade.

## Step 4 — Record it

For each unit in scope, record a successful install in that unit's `.harness/agentstack.lock`
(`components`): name `egm`, source `google/elephant-goldfish-model (Claude Code plugin egm@egm)`,
installed version (the `<version>` folder name, or `version` in the plugin's
`.claude-plugin/plugin.json`), install method `claude plugin`, today's date, status `installed`.
Never flip a prior `declined` status without the user's explicit choice in this invocation.

Don't write an `EGM artifact directory:` line into `CLAUDE.md`/`AGENTS.md`. `/harness-goal` names
a per-REQ artifact directory in each EGM run instead, so drafts and review reports land next to
the REQ they belong to rather than in the repo root.

## Step 5 — Report

State the Claude Code version, the EGM version, and whether it was already installed, newly
installed or newly enabled. Per unit: recorded vs skipped (didn't choose EGM, or declined). Close
with: EGM is ready for `/harness-goal` from the **next** session, for each unit listed as recorded.
