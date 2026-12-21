---
description: Bootstrap the AI harness for this project — interview (new) or detect+confirm (existing), then generate profile, env, memory scaffold, org rules, and AGENTS.md/CLAUDE.md.
argument-hint: [--update]
---

# /harness-init — project intake & bootstrap

Set up the se-harness around the current repository. Interview the user, then generate all
per-project artifacts. **Idempotent**: re-running updates only generated content, never
hand-written files.

## How to ask (every question in this command)
AskUserQuestion shows at most **four options** plus its own automatic **Other**. Live trials hit
each of these, so:
- **Never more than four options.** Split by group or ask a follow-up; never drop a real choice
  to make room.
- **No option that means "type in Other"** (e.g. "Add or reword (type in Other)"): Other already
  is that. Say in the question text what to type there.
- **No "None" option in a multiSelect**: it can be ticked together with real choices. Selecting
  nothing means none; say so in the question text.
- **Short questions.** One or two sentences. Put evidence, tables and long descriptions in your
  message before the question, and keep each option's description to one line.
- **Each option says what it does, so the user can choose from the question alone.** Use the
  consequence, not a label ("Scaffold evals/ now: no cost until you add a feature", not "Now"). If
  an option needs more than a line (what it installs, what it costs, what it changes later), explain
  it in your message *before* the question. A live trial's user had to ask for the eval options in
  full, and the question was asked twice.

## Tools: the shipped scripts, not your own
Write and check harness files only with the plugin's scripts:
- `render-template.sh` renders AGENTS.md and CLAUDE.md, and `render-block.sh` splices the result.
- `yaml-flat.sh` reads a profile or manifest; `workspace-validate.sh` (`--profile` for one profile) checks them.
- `run-state.sh` and `doc-extract.sh` do what their names say.

Don't write python or node generators, or ad-hoc `assert` edit scripts, for these files. A live trial
did, and one of them mishandled a template section. For anything else that needs python, first check that
`python -c pass` really runs: on Windows `python` is often the Microsoft Store stub, and PyYAML is
often missing.

## Step 0 — Guard
If `.harness/profile.yaml` already exists and `$ARGUMENTS` does not contain `--update`:
show the existing profile summary and ask whether to update it or abort. Never silently
re-initialize.

## Step 0a — Make sure the harness assets are reachable
Every step below uses three things the plugin ships: **scripts**
(`${CLAUDE_PLUGIN_ROOT}/scripts/`), **templates** (`${CLAUDE_PLUGIN_ROOT}/templates/`) and the
**registry** (`${CLAUDE_PLUGIN_ROOT}/registry/`). All three are inside the installed plugin — **never
ask the user to clone the framework repo to get them.** On Claude Code that path is the
real installed plugin directory. On Copilot those paths are a repo-vendored convention
(`docs/setup-guide-copilot.md` Part 1.3/4.7): they only resolve once the assets have been copied into
this repo, which nothing does automatically. Check once, up front, instead of letting an arbitrary
later step fail:

1. Check that all three exist as real files: `${CLAUDE_PLUGIN_ROOT}/scripts/workspace-clone.sh`,
   `${CLAUDE_PLUGIN_ROOT}/templates/profile.yaml`, `${CLAUDE_PLUGIN_ROOT}/registry/recommendations.json`.
   - **All present** → nothing else in this step applies; continue to Step 1.
   - **Any missing** → go to point 2.
2. **Claude Code** (a real plugin root exists but a file is missing): the installed plugin is an old
   release that did not bundle templates/registry. Tell the user to update it —
   `/plugin marketplace update se-harness`, then `/plugin update se-harness`, then restart — and stop.
   Do not vendor, clone or generate anything.
3. **Copilot** (assets not vendored here yet): locate where the plugin itself is installed and vendor
   from there, trying each of these in order and stopping at the first that finds something:
   a. The installed plugin cache. Run:
      `find ~/.vscode/agent-plugins ~/.copilot -type d -path '*se-harness-copilot*/scripts' 2>/dev/null`
      (VS Code: `<host>/<org>/<repo>/plugins/se-harness-copilot/scripts/` under
      `~/.vscode/agent-plugins/`; Copilot CLI installs elsewhere, so both roots are searched). The
      parent of a match is `PLUGIN_DIR`.
      - **One match, and `PLUGIN_DIR/templates/profile.yaml` + `PLUGIN_DIR/registry/recommendations.json`
        exist** → vendor, then tell the user what you did and continue to Step 1:
        `mkdir -p tools/harness && cp -R PLUGIN_DIR/scripts/. tools/harness/ && cp -R PLUGIN_DIR/templates PLUGIN_DIR/registry PLUGIN_DIR/agents PLUGIN_DIR/plugin.json tools/harness/`
      - **One match, but `templates/` or `registry/` is missing** → the installed plugin is an old
        release without them. Tell the user to update it (`copilot plugin update se-harness-copilot`;
        in VS Code: Agent Customization → Plugins → update or reinstall from source), then re-run.
        Stop — do not ask for a clone.
      - **Multiple matches** (e.g. both a public and an internal-mirror install) → list them and ask
        which one via AskUserQuestion — never guess.
      - **None** → try (b).
   b. A sibling framework checkout at `../se-harness/` (the optional side-by-side clone some setup
      guides document) → if found, vendor from `../se-harness/plugins/se-harness-copilot/` the same
      way (scripts, templates, registry); else try (c).
   c. Neither found → stop. Say plainly that the plugin's files could not be found automatically.
      Offer: (1) reinstall/update the plugin and re-run, (2) give you the path of the plugin folder
      (the one containing `scripts/`, `templates/`, `registry/`) so you can vendor from it, or (3) as
      a last resort `git clone <se-harness repo url>` anywhere and point you at that checkout. Never
      guess at an install path.
4. **Loops into units** (Step 1b / mono-repo): vendored paths are relative to the directory the steps
   run in, so when you `cd` into a unit, repeat check 1 there. If it fails, copy `tools/harness/` from
   the location you already vendored into this unit (no new search), and mention it once in the report.
5. `tools/harness/plugin.json` is the vendored copy of the plugin manifest: on Copilot it is the source of
   the version stamped into `agentstack.lock` (`se_harness`), since there is no other plugin.json to read.
   `tools/harness/agents/` lets `/harness-export` run from the vendored scripts.
6. The vendored `tools/harness/` is plain files that the repo-level hooks and scripts reference — it is
   normal to commit it with the repo.
7. **Plugin state, reported once (Claude Code).** Before the interview, read what is already set
   up, without changing anything: `claude plugin list` (installed plugins, and whether each is
   enabled), plus `enabledPlugins` in `~/.claude/settings.json`, `.claude/settings.json` and
   `.claude/settings.local.json` (each scope can turn a plugin on or off). Give one short table:
   plugin | installed | enabled | where. Say plainly when:
   - **se-harness itself is disabled, or missing from `enabledPlugins`, at this project's scope.**
     Its hooks (gate-check, approval-guard) then don't run here. A live trial's working copy had
     removed it, and nobody noticed. Recommend enabling it; don't edit settings unasked;
   - a plugin bootstrap will recommend (code-review, commit-commands, context7, atlassian, github)
     is installed but disabled. Bootstrap only needs to *enable* it, at project scope
     (`claude plugin enable <plugin>@<marketplace> --scope project`), not install it again.
   Bootstrap uses this table, so it doesn't have to rediscover it.

## Step 1 — Detect the setup target (workspace-orchestration plan §4.1)
Run `git rev-parse --is-inside-work-tree`.
- **Inside a git repo** → this is the existing, unchanged per-repo path. Continue at Step 2.
- **Not inside a git repo** → this directory is a candidate **workspace root**, not a repo to
  bootstrap directly. Offer workspace-level setup instead of silently treating it as a new
  single-repo project:
  1. Look for `repos.txt` in the current directory (one repo per line: `<git-url>` or
     `<name>=<git-url>` — same format `scripts/workspace-clone.sh` reads).
     - **Found** → this is the bootstrap inventory. Go to Step 1a.
     - **Not found** → ask: provide repo URLs now (write them to `repos.txt` in the format
       above, one per line, then go to Step 1a), or "I'll clone manually" (point at the
       existing documented side-by-side-clone flow in the setup guides, then stop — nothing
       else in this step applies).
  2. Cloning is **never automatic**. If the user wants it, continue; if not, stop here —
     `repos.txt` alone is a valid, harmless artifact to leave in place.

### Step 1a — Opt-in, confirmed clone (only when the user wants it)
1. Run `bash ${CLAUDE_PLUGIN_ROOT}/scripts/workspace-clone.sh plan repos.txt .` and show the
   table verbatim — name, status (`missing` / `matches` / `collision`), destination, source URL.
   This never touches disk.
2. **Confirm before acting**: if every row is `missing`, ask once for the whole batch
   (AskUserQuestion). If any row is `collision`, call it out by name and ask per-repo whether
   to skip it (default) or that the user will resolve it manually first — never ask to
   overwrite, that option doesn't exist.
3. Run `bash ${CLAUDE_PLUGIN_ROOT}/scripts/workspace-clone.sh apply repos.txt .` for the
   confirmed names only (pass them as trailing arguments; omit them to apply every entry if
   the whole batch was confirmed). Report exactly what the script reported — cloned, skipped
   (already present), skipped (collision, not touched), or failed — per repo. A `collision` or
   a failed clone never blocks the repos that succeeded.
4. Ask once (AskUserQuestion): **bootstrap every cloned repo now too** (recommended — go to
   Step 1b), or **leave them cloned** and the user will run `/harness-init` in each one
   themselves later (valid; stop here — this step never writes `.harness/profile.yaml` itself).

### Step 1b — Bootstrap every cloned unit in one pass (opt-in, from Step 1a point 4)
This replaces 20 separate `/harness-init` invocations with one: you drive Steps 2-8 yourself,
once per unit, inside this same run. Tell the user up front this may take a while for a large
workspace and that you'll report progress as you go.

1. **Create `workspace.yaml` now, with the shared choices made once** — don't wait for Step 3
   inside some later unit to ask this; asking it here first means every unit in the loop below
   inherits silently instead of asking the same question 20 times:
   - `topology: multi-repo`, `units:` from `repos.txt` (`repo:` form, `stack: []` until a unit
     is actually bootstrapped below).
   - **Methodology** — same options and wording as Step 4 point 1 — ask once, write to
     `shared.methodology`.
   - **Structural memory** — same options and wording as Step 6 — ask once, write to
     `shared.memory.structural_driver` (`null`/defer is a valid answer).
   - **Shared org context** — same questions as Step 5, scoped to whatever's genuinely common
     across units (a shared internal UI library, a company-wide banned-library rule) — ask
     once, write to `shared.org`. Repo-specific additions still get asked per unit in the loop
     below; this only captures what's common.
   - Validate with `bash ${CLAUDE_PLUGIN_ROOT}/scripts/workspace-validate.sh workspace.yaml`
     before continuing.
2. **Workspace-level memory** — distinct from any one unit's own `.harness/memory/`; this is
   for decisions that span the whole product, starting with the choices just made. Create
   `.harness/memory/{MEMORY.md,SCRATCHPAD.md,daily/.gitkeep,wiki/index.md,wiki/log.md}` at the
   workspace root, same templates as Step 7 point 4, and log today's methodology/
   structural-memory/org decisions as the first daily entry. Also create
   `.harness/requirements/.gitkeep` and `.harness/approvals/.gitkeep` there, and copy
   `${CLAUDE_PLUGIN_ROOT}/scripts/se-harness.sh` to `tools/harness/se-harness.sh` (skip on Copilot):
   `/harness-goal` run from the workspace root, the usual place for a goal that spans units,
   writes its REQ and the human's approval record at the root.
   **Workspace-root `.env.harness`**: org-wide credentials (Jira/Confluence, GitHub, SharePoint,
   NAS) live here, once for the whole workspace, never in a unit. Copy
   `${CLAUDE_PLUGIN_ROOT}/templates/env.harness.workspace.example` to `.env.harness` at the
   workspace root **only if it doesn't already exist** (leave an existing one untouched; never
   read or print its values). If the workspace root is inside a git repo (`git rev-parse
   --is-inside-work-tree`; true for a mono-repo, false for a plain sibling-clone folder), append
   the lines of `${CLAUDE_PLUGIN_ROOT}/templates/gitignore.harness` that aren't already in that
   repo's `.gitignore`, the same way as Step 7 point 3. Tell the user it exists and that it is
   filled only when they want `/harness-mem-wiki` or the Atlassian/GitHub tools. Don't ask them to
   fill it now. A live trial left it out and the user found it missing only at
   `/harness-mem-wiki`.
3. **Loop.** For each unit, in order: `cd` into it and run Steps 2 through 8 of this same
   command, directly — you're already running the command, so continue the flow yourself
   rather than telling the user to re-invoke it. Steps 4-6's inheritance logic now finds
   everything already set in `workspace.yaml` from point 1, so each unit asks **only** what's
   genuinely unit-specific (stack details `/harness-scan` can't detect, DevOps/cloud target,
   libraries unique to that unit). If a unit has nothing left to ask, say so and go straight to
   Step 7 for it — don't manufacture a question to fill the slot. A unit that fails (directory
   missing, detection error) gets reported and skipped; it never aborts the remaining units.
4. **Finalize.** Once every unit has a real `.harness/profile.yaml`, update
   `workspace.yaml`'s `units[].stack` from what each unit actually detected, re-validate, and
   report one table: unit | bootstrapped? | stack | methodology | structural_driver | notes.
   Tell the user `/harness-bootstrap` is still **per-repo** (installs are repo-level artifacts)
   — run it in whichever unit they want companion tools installed first; its own Step 1 already
   reads `shared.memory.structural_driver` and the methodology choice from `workspace.yaml`, so
   it won't ask again. If that shared choice is Graphify, once `/harness-bootstrap` has run in
   each unit, `/harness-mem-graphify` with no `repo_name` builds every unit's index and merges
   them into one workspace-level graph in a single pass — mention it as the natural next step
   once bootstrap is done across the units.

## Step 2 — New or existing?
Look at the repo (any source files beyond scaffolding?). Propose your conclusion and confirm
with the user via AskUserQuestion — don't assume.

## Step 3 — Topology
Check for workspace markers: `pnpm-workspace.yaml`, `nx.json`, `turbo.json`, `lerna.json`,
`*.sln`, Maven multi-module `pom.xml` (`<modules>`), `go.work`, `WORKSPACE`/`MODULE.bazel` —
**or**, absent all of those, **two or more sibling directories, each with its own independent
build manifest** (`package.json`, `pom.xml`, `build.gradle`/`build.gradle.kts`, `go.mod`,
`Cargo.toml`, `*.csproj`, ...) **and no root-level aggregator of the same kind**. This second
signal matters: a real mono-repo found this way during a live trial (three sibling services,
no `nx.json`/`turbo.json`/root `pom.xml`, nothing formal at all) — relying on the formal-tool
list alone would have missed it and fallen through to "single," which is wrong. The signal is
weaker than a formal marker, so it still gets proposed and confirmed, never concluded silently
either way (principle 3) — list which manifest identified each sibling directory as part of
the evidence you present.

- **Either signal found** → propose **mono-repo**, list detected units (name each sibling
  directory and the manifest/marker that identified it), confirm. Create
  `workspace.yaml` at the repo root from `${CLAUDE_PLUGIN_ROOT}/templates/workspace.yaml` (units with `path:`, one
  per detected unit).
  - Then look for cross-unit relationships with real evidence — a unit's manifest depending on
    another unit's package name, an import crossing unit directories, a `depends_on` in a
    workspace-level compose file. Propose each as a `components:`/`relationships:` entry
    (schemaVersion 2, additive — see `${CLAUDE_PLUGIN_ROOT}/templates/workspace.yaml`'s commented example) **only
    with the evidence attached**; a relationship you can't cite stays an open question you
    mention in the report, never a written entry (§3.1 — no evidence, no relationship). Confirm
    the whole proposed list with the user before writing it; validate with
    `bash ${CLAUDE_PLUGIN_ROOT}/scripts/workspace-validate.sh workspace.yaml` before reporting
    success.
  - **Contracts, from those relationships.** A relationship is only protected once its interface
    is a registered contract: contract-check.sh reads `contracts:`, never `relationships:`. A live
    trial had three evidenced relationships and `contracts: []`, so a change to the shared loan
    status passed contract-check with nothing to check. For each confirmed `calls`,
    `publishes-to` or `consumes-from` relationship, propose a contract whose `file:` is the
    provider's interface: an OpenAPI/proto/event schema if one exists, otherwise the route or
    payload-type file(s) the evidence cites (globs allowed). Confirm the list with the user like
    the relationships.
  - **Shared data files** (a data directory, a SQLite file or a JSON store that two or more units read
    or write): ask who owns each one, with **one unit owns it, the others consume it** or **shared
    by all of them** as the options. Don't leave it as an open question. Write the answer as an
    `owns-data-for` relationship and as a `kind: shared-data` contract listing the data file and
    the type files that define its records, so a change to either side is flagged.
  - **Loop into each detected unit**, same shape as Step 1b (the sibling-clone path): ask once
    whether to bootstrap every detected unit now (recommended), bootstrap specific ones (name
    them), or leave `workspace.yaml` as the only artifact for now and let the user `/harness-init`
    each unit manually later. If proceeding, the shared methodology/structural-memory/org
    choices (Step 1b point 1) get asked **once here**, written to this same repo-root
    `workspace.yaml`'s `shared:` block (there's no separate workspace root to write them to —
    the mono-repo's own root *is* the workspace root); write the workspace-level memory
    scaffold and the workspace-root `.env.harness` (both Step 1b point 2) at this repo's root
    too, distinct from any unit's own `.harness/memory/` and `.env.harness`. Then, for each chosen unit, `cd` into it and run Steps 2 through 8 of
    this same command directly (Step 1b point 3's exact mechanism) — the repo root itself never
    gets its own `.harness/profile.yaml`, only `workspace.yaml`, the shared memory scaffold and the
    workspace-root `.env.harness`;
    each unit gets its own full bootstrap. Finalize and report the same way Step 1b point 4
    does, unit | bootstrapped? | stack | methodology | structural_driver | notes.
- **No markers, but internal module structure is evident** (Spring Modulith
  `@ApplicationModule`/`spring-modulith` dependency, NestJS feature folders each with their own
  `@Module()`, Django-style `INSTALLED_APPS` per-app folders, a `src/modules/`-or-`src/domains/`
  convention, or similar) → this is a **modulith candidate**, not proof of one. Ask explicitly:
  *"This looks like it's organized into internal modules (evidence: ...). Is this one deployable
  app with internal module boundaries, or should I treat it as a plain single repo?"* Directory
  structure is a clue, never a silent conclusion (principle 3). If confirmed: `topology:
  modulith`, one `unit` (`path: .`), and propose `components:` (`kind: module`) for each
  detected module plus any evidenced `relationships:` between them — same confirm-before-write
  and `workspace-validate.sh` check as above.
- Ask whether this repo is part of a **multi-repo product** (sibling repos forming one system).
  If yes: record the workspace meta-repo URL in the profile; if no meta-repo exists yet, offer
  to generate `workspace.yaml` from the template (units with `repo:`) for the user to place in
  a meta-repo. Ask about **contracts** (OpenAPI/proto/event schemas this repo provides or
  consumes) and fill the `contracts:` section — it powers the contract-check hook. If this repo
  *also* has mono-repo or modulith structure confirmed above, `topology:` is **hybrid**, not
  mono-repo or multi-repo alone — both halves of the manifest apply.
- Otherwise → **single** (no workspace.yaml needed).

## Step 4 — Interview (AskUserQuestion, batch related questions, max 4 per call)

**Workspace inheritance first** (workspace-orchestration plan §3.2, phase 3): methodology and
non-code sources default to **workspace** scope; stack and DevOps/cloud stay **repo** scope by
design (local facts, never inherited). Look for `workspace.yaml` or `../workspace.yaml` (same
lookup `contract-check.sh`/`workspace-validate.sh` use). If found, read `shared.methodology`
and `shared.jira_project`/`shared.confluence_spaces`/`shared.sharepoint_sites`:
- Any already set → **inherit silently**, tell the user what was inherited, skip asking about
  it below.
- Any empty/missing → ask as usual (below). After the user answers, offer to write it back
  into the workspace manifest's `shared:` block so every other unit in this workspace inherits
  it too — confirm first (it's a file outside this repo), then
  `bash ${CLAUDE_PLUGIN_ROOT}/scripts/workspace-validate.sh <that workspace.yaml>` before
  reporting success.

Ask only what wasn't detected and isn't already inherited. Cover:
1. **Methodology** (workspace-scoped by default) — five choices, in this order:
   **se-harness (built-in)** (this framework's own SDLC: grill → REQ → story → architecture
   doc → implement → gates loop, zero extra dependencies — the recommended default; record
   `methodology: se-harness`) / **OpenSpec** (brownfield, delta-based) / **Spec Kit**
   (greenfield, spec-first) / **BMAD** (roles/stakeholders, enterprise) / **EGM**
   (Elephant-Goldfish Model: design specs drafted with full context, then reviewed by
   fresh-context subagents before a human approves; record `methodology: egm`).
   Recommend based on project type; user decides. **Be honest about what's actually wired**:
   only se-harness (built-in), OpenSpec and EGM change `/harness-goal`'s own behavior today —
   pick OpenSpec and step 3 of that loop runs `/opsx:propose` to seed the REQ, step 10 runs
   `/opsx:archive` to close it (`/harness-methodology-openspec` handles setup). Pick EGM and
   step 3 drafts an EGM design doc and runs EGM's fresh-context goldfish review on it before
   Gate 1, and step 5 checks the code against it with EGM's drift report
   (`/harness-methodology-egm` handles setup). EGM is a Claude Code plugin (also Codex CLI and
   Antigravity, **not Copilot CLI**, where `/harness-goal` falls back to its built-in loop), needs
   Claude Code 2.1.271+, and a full review costs about 10 reviewer subagents per design — mention
   all three when it's picked. Picking BMAD or Spec Kit installs the tool via
   `/harness-bootstrap` for the user's own parallel/manual use, but `/harness-goal` still runs its
   own built-in loop regardless, exactly like choosing se-harness (built-in) — say this plainly
   when either comes up, don't imply parity with OpenSpec or EGM. If this repo's choice
   **deviates** from an inherited workspace default, that's a documented exception: record it
   as an inline comment next to `methodology:` in this repo's `profile.yaml` (e.g.
   `methodology: bmad   # workspace default is openspec — deviates because <reason>`), never a
   silent divergence.
2. **Stack** — *new projects only* (existing projects get this from `/harness-scan`):
   offer presets first — `Python (FastAPI + Postgres)`, `Node + React (Express/Postgres/Redis)`,
   `Node + Angular`, `Other (specify)` — then confirm databases/messaging/devops details.
3. **DevOps + cloud**: CI system, container approach (default docker-compose), cloud target
   (aws / azure / gcp / oci / vercel / cloudflare / none-yet).
4. **Non-code sources** (workspace-scoped by default): Jira project key, Confluence space keys,
   SharePoint sites, NAS document paths, NAS video paths (each optional — record ""/`[]` when
   not used). Recording a path here doesn't ingest anything — `/harness-mem-wiki` is what
   actually reads and synthesizes these sources, later, on its own schedule.

## Step 5 — Organization context (required before AGENTS.md/CLAUDE.md is finalized)

**Workspace inheritance first** (same lookup and write-back pattern as Step 4): if
`shared.org` in the workspace manifest already has `internal_libraries`/`preferred_libraries`/
`conventions`, inherit them and tell the user what was inherited — skip asking about anything
already covered. Ask only about what's missing, then offer to write new answers back into
`shared.org` (confirm first) so later repos inherit them too. If `shared.org.convention_docs`
lists workspace-scope convention docs, copy each into this repo's `org.convention_docs` with
`scope: workspace` and the path rewritten relative to this repo (see `/harness-conventions`,
"Workspace ↔ unit docs"); don't re-ask about them.

Ask explicitly — for new projects this is the only source; for existing projects collect what
the user knows now (Phase 2 `/harness-scan` will verify/extend it):
1. **Internal libraries** the company built (name, registry/scope, purpose) — these become
   *generation targets* (compose-first), not just context.
2. **Preferred/mandated libraries** — "use X, never Y" pairs with reasons.
3. **Coding conventions/guidelines** — inline rules and/or a Confluence/SharePoint URL
   (the wiki-ingest skill will pull the URL's content into domain memory later).
None of these are required — record empty lists if the org has none; don't nag.

4. **Guardrails** (optional, off by default) — policy on what the agent should and shouldn't help
   with. Read `${CLAUDE_PLUGIN_ROOT}/templates/guardrails.preset.txt` (`id | label | rule` per line)
   and ask in two steps: (a) AskUserQuestion, multiSelect, one option per preset line using its label
   (the ones marked "(recommended)" first; at most four, so split into two questions if the preset
   has more), with **no "None" option**: the question text says "Select none for no guardrails";
   (b) only if they selected any, ask once whether to keep them as they are (one option, recommended)
   or change them, with the question text saying "To add or reword a rule, type it in Other". Never
   offer an option that itself says "type in Other". Write the final
   rule texts to `org.guardrails`, one rule per line. The rule text carries deliberate carve-outs
   (business-domain questions, authorized security work) — if the user rewrites a rule, don't
   silently strengthen or weaken it. Never invent guardrails and never infer them from the code. Say
   plainly that this is an instruction in AGENTS.md, not enforcement. In a workspace it is a
   `shared.org` field: ask once, inherit silently in every unit; a unit may add its own lines.

Whatever the answers, tell the user these three only seed the profile: the **detailed,
per-area rules and the library catalog** (what to use for what, import paths, examples) are
captured separately by `/harness-conventions`, which reads the code and the libraries' own
sources. For an existing project that runs best after `/harness-scan`; if the user says they
have existing instruction files (e.g. `copilot-instructions.md`), note that it will use them as
input. Do not run it from here — init has not scanned the code yet. For the one-pass workspace
paths (Step 1b / mono-repo loop), do not ask again per unit; the Step 8 report lists it once.

## Step 6 — Structural memory (tier 1 only — workspace-orchestration plan §4.5)

This step records a **choice**, never an installation — running the actual installer (e.g.
`uv tool install graphifyy`) is `/harness-bootstrap`'s job, not init's; init never executes
third-party code. It also touches **tier 1 only**. Tiers 2 (session log) and 3 (domain wiki)
are always plain markdown under `.harness/memory/`, at every topology — nothing here changes
that; Step 7's memory scaffold below is unconditional and identical regardless of this choice.

**Workspace inheritance first** (same lookup and write-back pattern as Steps 4-5): if
`shared.memory.structural_driver` in the workspace manifest is already set (non-null), inherit
it silently, tell the user what was inherited, and skip the question below.

Otherwise, ask once: offer the `memory.structural.choose_one` list from
`${CLAUDE_PLUGIN_ROOT}/registry/recommendations.json` (currently CodeGraph — two unrelated repos, disambiguate by
URL, not name — codebase-memory-mcp, Graphify, or **Sourcegraph**; each has its own
`/harness-mem-*` command that bootstrap hands off to, so init only records the choice — and for CodeGraph, which
project, as `memory.codegraph.variant`), summarizing each option's tradeoff from the
registry's `note` field in a sentence or two, plus an explicit **defer** choice (valid; this is
an open bake-off, not a requirement — don't nag about it later).

**Fit the question in four options.** AskUserQuestion shows at most four options plus its own
automatic "Other", and there are four drivers plus defer — so a fifth option gets dropped, and a
live trial lost Sourcegraph that way. Ask it exactly like this:
- The four options are the four drivers, in this order: **Graphify**, **CodeGraph**,
  **codebase-memory-mcp**, **Sourcegraph**. CodeGraph is one option; which of the two projects is
  a follow-up question only when it's picked.
- **Defer** is not an option. Say it in the question text instead: *"Not sure yet? Choose Other and
  type `defer`, and you can pick later with `/harness-bootstrap --reconfigure memory`."* Treat
  "defer", "later", "skip", "none" or "not now" typed in Other as defer.
- Never drop a driver to make room, and never split the drivers across two questions.

Record the answer:
- **Workspace exists** → write it to `shared.memory.structural_driver` in the workspace
  manifest (confirm first, it's a file outside this repo) so every unit inherits the same
  choice; echo it into this repo's `profile.yaml` too (`memory.structural_driver`) for local
  visibility.
- **No workspace** (single repo) → write directly to this repo's `profile.yaml`
  (`memory.structural_driver`).

**If Sourcegraph is chosen**, it is a remote service, not something to install, and its details are
owned by **`/harness-mem-sourcegraph`**. Here, record only the driver (`sourcegraph`) and ask the
instance questions it defines in its Step 1 (deployment, URL, endpoint, OAuth vs token — read that
step and ask them once; in a workspace they go to `shared.memory.sourcegraph`, inherited by every
unit). Leave the registration scope, the `.mcp.json` wiring, the connection check and the coverage
report to `/harness-bootstrap` (which hands off to `/harness-mem-sourcegraph`). Say plainly: it needs
an Enterprise plan with MCP enabled, and the repos must already be on that instance.

A deferred choice is recorded as `null`, not skipped silently — `/harness-bootstrap` and
`/harness-scan` both check this field before falling back to asking or probing generically.
If the choice is Graphify, the sequence after this command is `/harness-bootstrap` (installs
the CLI) then `/harness-mem-graphify` (builds the first index) — mention both, in order, so
the user isn't left wondering why nothing got indexed yet.

## Step 6b — AI evals (every project)

Like Step 6, this records a **choice**: `/harness-bootstrap` installs and configures, init runs
nothing. Tell the user once, plainly, that the harness sets up AI evals in this project, in two
scopes:

1. **harness-check** — deterministic checks that the installed hooks still block what they should
   (a push without an approved REQ, an agent writing an approval). Free, no model calls, offered to
   every project, AI or not. Default: on.
2. **Product evals** — golden cases and rubrics for the project's **own** AI features (a chatbot,
   RAG answer, classifier, agent). **Recommend** them when Step 4 or `/harness-scan` found AI
   features (an LLM SDK that is actually called). With **no AI feature found, recommend "not yet"**
   (a live trial on an app with no AI feature got a gpt-5 judge, eval CI, a dev dependency and an
   `OPENAI_API_KEY` repo secret it had no use for). The built-in runner (`scripts/eval-run.sh`,
   Python stdlib only) is always the base: it owns the REQ gate, the human approval of rubrics, the
   budget cap and the judge policy.

Then ask (one AskUserQuestion batch, `multiSelect` on adapters):
- **Product evals**: now / not yet (`deferred`, `/harness-sync` asks again) / no thanks (`declined`).
  The recommended option is "now" only when an AI feature was found, else "not yet". If the user
  picks "now" with no AI feature, it still records `configured`, and bootstrap sets up only the
  runner and an empty `evals/` (no judge, adapter, dependency, CI workflow or secret) while
  `evals.ai_features` is empty. Skip the adapter and judge questions in that case.
- **Adapters** (optional, any number, on top of the built-in runner) — summarise each from
  `evals.adapters.<name>.label` and `suits` in `${CLAUDE_PLUGIN_ROOT}/registry/recommendations.json`:
  promptfoo, DeepEval, Arize Phoenix (or the hosted Arize AX), Langfuse datasets (suggest it when
  `observability.provider` is langfuse), Braintrust. Ask this only when product evals are "now".
  It is a multiSelect with no "None" option: the question text says "Select none to use only the
  built-in runner". Five adapters don't fit in four options: offer the four that suit the stack and
  name the fifth in the question text as something to type in Other.
- **Judge** (only when product evals are chosen): which provider and model grades the outputs.
  State the rule from `evals.judge_policy`: the judge must come from a **different model family**
  than the feature it grades (e.g. a GPT or Gemini judge for a Claude feature, or a Claude judge for
  a GPT feature). Ask the user for that provider. **If they cannot provide one**, suggest a
  different model of the same family (e.g. a larger or newer model than the one the feature uses),
  record `allow_same_family: true`, and tell them the scores are weaker and the report will say so.
  Never pick the model under test as its own judge. Record the provider, model, family and the
  **name** of the env var holding the key — never a key.
- **Budget**: default `$15` per run (model calls of the feature plus the judge). Over the cap the
  runner asks whether to continue or stop; in CI it stops and keeps partial results. Ask only if
  they want a different number.

Record the answers in `profile.yaml`'s `evals:` block (`status`, `adapters`, `judge`, `budget_usd`,
`harness_check`, `decided: <today>`). In a workspace, offer to store the judge and budget in
`shared.evals` of the workspace manifest (confirm first; it is a file outside this repo) so units
inherit them; each unit keeps its own `ai_features` and cases.

## Step 7 — Generate artifacts
Order matters; use the exact mechanics below.

1. **`.harness/profile.yaml`** — render from `${CLAUDE_PLUGIN_ROOT}/templates/profile.yaml`
   with all interview answers. Never put secrets here. Edit the template's lines in place (keep
   its comments), then check it:
   `bash ${CLAUDE_PLUGIN_ROOT}/scripts/workspace-validate.sh --profile .harness/profile.yaml`. It
   needs no python or PyYAML, and it reports YAML errors with their line numbers and any
   fixed-choice field with a value it doesn't allow. Fix the profile until it is clean.
2. **`.env.harness`** — copy `${CLAUDE_PLUGIN_ROOT}/templates/env.harness.example` **only if `.env.harness` doesn't
   already exist**; leave existing files untouched. This repo-level file is for this repo's own
   secrets only (cloud-provider creds matching its `cloud:` field, anything else repo-specific)
   — it no longer carries Jira/Confluence/SharePoint/GitHub placeholders; those are org-wide,
   not per-repo, and live in a **workspace-root** `.env.harness` instead
   (`${CLAUDE_PLUGIN_ROOT}/templates/env.harness.workspace.example`). In a workspace, Step 1b
   point 2 creates that file (also on the mono-repo path in Step 3). `/harness-mem-wiki` reads
   it, and creates it only if it is still missing. Tell the user which repo-level vars to fill
   for what this repo actually needs.
3. **`.gitignore`** — append each line of `${CLAUDE_PLUGIN_ROOT}/templates/gitignore.harness` that isn't already
   present (grep before append; create `.gitignore` if missing).
4. **Memory scaffold** (skip any file that already exists):
   ```
   .harness/memory/MEMORY.md        (from ${CLAUDE_PLUGIN_ROOT}/templates/memory/MEMORY.md)
   .harness/memory/SCRATCHPAD.md    (from ${CLAUDE_PLUGIN_ROOT}/templates/memory/SCRATCHPAD.md)
   .harness/memory/daily/           (empty dir, .gitkeep)
   .harness/memory/wiki/index.md    (from ${CLAUDE_PLUGIN_ROOT}/templates/memory/wiki-index.md)
   .harness/memory/wiki/log.md      (from ${CLAUDE_PLUGIN_ROOT}/templates/memory/wiki-log.md)
   .harness/requirements/           (empty dir, .gitkeep)
   .harness/approvals/              (empty dir, .gitkeep — approve-requirement.sh writes here, humans only)
   tools/harness/se-harness.sh      (copy of ${CLAUDE_PLUGIN_ROOT}/scripts/se-harness.sh; skip on Copilot, whose
                                     tools/harness/ already holds it)
   ```
   `se-harness.sh` is the stable way a human runs an approval from their own terminal
   (`bash tools/harness/se-harness.sh approve-requirement REQ-NNN`): it finds the installed plugin
   itself, so the command survives plugin updates. The plugin cache path carries the version
   (`.../se-harness/1.5.0/scripts/...`) and breaks after the next update.
5. **`.harness/org-rules.txt`** — one line per banned pair from the org answers:
   `banned:<never>:use <use> (<reason>)`. Empty file if none (the org-validate hook no-ops).
6. **AGENTS.md and CLAUDE.md** — render the *inner* content of
   `${CLAUDE_PLUGIN_ROOT}/templates/AGENTS.md.tmpl` / `${CLAUDE_PLUGIN_ROOT}/templates/CLAUDE.md.tmpl`
   with the renderer, never by hand and never with a generator script of your own (a live trial
   wrote python generators that mishandled an inverted section). Write the profile first
   (`project.description` included), then render each block to a temp file outside the repo and
   splice it:
   ```
   bash ${CLAUDE_PLUGIN_ROOT}/scripts/render-template.sh --inner [--workspace ../workspace.yaml] \
     ${CLAUDE_PLUGIN_ROOT}/templates/AGENTS.md.tmpl .harness/profile.yaml > <tmp>/agents.block
   bash ${CLAUDE_PLUGIN_ROOT}/scripts/render-template.sh --inner [--workspace ../workspace.yaml] \
     ${CLAUDE_PLUGIN_ROOT}/templates/CLAUDE.md.tmpl .harness/profile.yaml > <tmp>/claude.block
   bash ${CLAUDE_PLUGIN_ROOT}/scripts/render-block.sh AGENTS.md <tmp>/agents.block
   bash ${CLAUDE_PLUGIN_ROOT}/scripts/render-block.sh CLAUDE.md <tmp>/claude.block
   ```
   Pass `--workspace` with the manifest's path in a workspace unit, so values the unit inherits
   (methodology, org, Jira, the structural driver) come from `shared:`. The renderer exits 1 on a
   YAML error in either file or on a tag it can't fill; fix the profile, never the output.
   This is the ONLY way to touch these files — never edit them directly, so hand-written
   content outside the markers survives. The script stamps `sha=<hash>` on the END marker so
   later syncs can tell a hand-edited block from an untouched one. On a `--update` re-run, exit
   code **3** means the block was hand-edited and left untouched (`<target>.seaa.proposed` holds
   the new version): show a diff, ask keep-mine / take-new, and only on take-new re-run with
   `--force` (edited block saved to `<target>.seaa.bak`). Never pass `--force` unasked.
7. **`.harness/agentstack.lock`** — JSON: `schema_version: 1` (layout of `.harness/` data;
   bumped only when a release needs a migration), `se_harness` version (from plugin.json — on Copilot `tools/harness/plugin.json` —
   the version that last wrote this project's generated content),
   `initialized`/`updated` ISO dates, `profile` echo of key choices (methodology, stack,
   cloud, topology, `memory.structural_driver`), `components: {}` (Phase 3 fills this).
8. **`.claude/settings.json` permission rules** (Claude Code) — merge
   `${CLAUDE_PLUGIN_ROOT}/templates/claude-settings.json`'s `permissions.ask` and `permissions.deny`
   into the project's `.claude/settings.json`: create the file if missing; otherwise add only the
   entries not already present, keep every existing key and entry, and never remove or reorder
   anything (show the user the added lines). These make Claude Code itself ask before push/PR/merge/
   deploy commands and the GitHub MCP write tools, independent of the hook scripts — the hooks stay as
   the requirement-aware layer. Copilot: hooks only (`/harness-export` installs
   `.github/hooks/se-harness.json`); there is no equivalent permission file.
9. **Gate scope** — the rendered `profile.yaml` carries `gate: scope: strict` (from the template):
   tell the user once that pushes/PRs must map to their REQ (branch `feat/REQ-NNN-…` or the REQ id in
   commit messages), and that `lenient` restores "any approved REQ unlocks".

## Step 8 — Report & next steps
Summarize what was created vs. skipped (already existed). Anything you noticed that already breaks
a guardrail the user just set (a committed key file under "never commit secrets") goes under
**Needs fixing**, and as an open item in `.harness/memory/SCRATCHPAD.md`, the same way
`/harness-scan` Step 5 records it. Then:
- **Existing project** → "run `/harness-scan` to detect stack/devops/org conventions from the
  code, then `/harness-conventions` to write them up as per-area convention docs the agents follow" (Phase 2 — if not yet available, say so and note the profile can be completed manually).
- **Memory**: if a structural driver was chosen in Step 6, bootstrap installs it and (for
  Graphify) hands off to `/harness-mem-graphify` to build the first index. If Step 4 recorded
  non-code sources (Jira/Confluence/SharePoint/NAS), nothing is ingested yet — `/harness-mem-wiki`
  does that, separately, after bootstrap, because it needs credentials in the workspace
  `.env.harness`. Say which of the two applies so the user knows what comes next.
- **AI evals**: say what Step 6b recorded — harness-check on/off; product evals now / deferred /
  declined; adapters picked; judge (and whether it is the same-family fallback). `/harness-bootstrap`
  installs and scaffolds them; `/harness-eval` runs them afterwards.
- Both → next: Phase 3 bootstrap (methodology + stack plugins + the structural-memory driver
  chosen in Step 6, if any), then `/harness-goal <goal>`.
- Remind: fill `.env.harness`, commit `.harness/` + AGENTS.md/CLAUDE.md, DON'T commit `.env.harness`.
  If Jira or Confluence is configured, say that `ATLASSIAN_BASE_URL` takes the bare site only
  (`https://<site>.atlassian.net`): no `/wiki`, `/jira` or `/browse/...` from the browser bar. Say
  also that `/harness-goal` and `/harness-mem-wiki` need the `atlassian` plugin enabled *and*
  authorized (`/mcp`) to create stories and read Xray test steps.
  Recommend committing the setup on a `chore/se-harness-setup` branch and merging it into the
  default branch (through a PR) before the first `/harness-goal`, since REQ branches start from the
  default branch. `/harness-bootstrap`'s report offers to do this once the setup is complete.
