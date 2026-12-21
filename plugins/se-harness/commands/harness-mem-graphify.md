---
description: Build and maintain Graphify structural-memory indexes for one repo or an entire se-harness workspace — install, extract, cluster/label, export full-symbol HTML, and merge per-repo graphs into a workspace-level graph.
argument-hint: "[repo_name]"
---

# /harness-mem-graphify — Graphify index build & merge

Build and maintain [Graphify](https://github.com/Graphify-Labs/graphify) indexes for a
se-harness project or workspace. Per-repo HTML is a symbol-level visualization with
descriptive symbol names. The workspace HTML is an overview of the merged graph; Graphify may
aggregate it when it exceeds the visualization limit, but its community names must still be
descriptive — never a bare `Community 0`/`Community 1`/etc.

This command only runs `graphify`, never installs or runs anything else; it never touches
`.env.harness`, property files, or deployment values. The only project files it writes are the
unit's `.graphifyignore` block (Step 3 point 3) and, if the user agrees, the post-commit hook
wiring ("Post-commit update hook" below).

## Step 1 — Scope

1. **Single repo** (`$ARGUMENTS` has a `repo_name`): process that one only. Validate the name
   against `workspace.yaml`'s `units:` or `repos.txt` and resolve its path beneath the
   workspace root. Don't ask whether to process the others.
2. **No repo given**: look for `workspace.yaml` or `repos.txt` in the current directory (same
   lookup `workspace-validate.sh`/`contract-check.sh` use). If found, ask whether to process
   every unit listed there, or name one unit, or stop — don't infer consent to run the
   workspace-wide loop from silence. If neither file exists, this is a single, non-workspace
   repo: process it alone, no question needed.
3. Use the workspace root resolved from `workspace.yaml`/`repos.txt`, not wherever the plugin
   itself is installed. `repos.txt` entries may be `<git-url>` or `<name>=<git-url>` lines
   (`workspace-clone.sh`'s format).
4. Skip any unit whose directory doesn't exist and report it. Never clone anything — that's
   `/harness-init` Step 1a's job.

## Step 2 — Confirm Graphify is actually the chosen driver, then install it

Never install or run Graphify for a unit that didn't choose it:

1. Check `workspace.yaml`'s `shared.memory.structural_driver` and the target unit's
   `.harness/profile.yaml` `memory.structural_driver` / `.harness/agentstack.lock` `components`
   for a Graphify entry (match case-insensitively on "graphify" — the recorded value may be the
   registry's full label or a short form; don't assume one exact string).
2. An explicit `declined` Graphify component recorded in that unit's own lockfile overrides an
   inherited workspace default — skip that unit unless the user explicitly selects Graphify for
   it in this invocation.
3. If Graphify wasn't selected anywhere relevant, ask before installing or running it for this
   invocation. If declined, stop — this is a deliberate `/harness-init` Step 6 choice, not
   something to override silently.
4. If the `graphify` CLI already runs (`graphify --version`), reuse it — don't reinstall. On
   Windows, also check `$HOME/.local/bin/graphify.exe` when it's missing from `PATH`.
5. If it needs installing:
   - **Python 3.10+** first (`python --version` / `python3 --version` / `py -3 --version`, as
     available). Missing or below 3.10 → ask the user to install/upgrade it themselves and stop
     this run until they confirm it's ready. **Never install Python yourself.**
   - **uv** next (`uv --version`; on Windows also check `$HOME/.local/bin/uv.exe`). Missing →
     ask the user whether to install it. Only on explicit approval, install it once for the
     user (not once per unit):
     - Bash shells with `curl`: `curl -LsSf https://astral.sh/uv/install.sh | sh`
     - Bash shells with `wget` but no `curl`: `wget -qO- https://astral.sh/uv/install.sh | sh`
     - PowerShell: `powershell -ExecutionPolicy ByPass -c "irm https://astral.sh/uv/install.ps1 | iex"`
     - None of the above available → ask the user to install uv themselves; don't run a Bash
       installer command from PowerShell or vice versa. Verify `uv --version` after.
   - **Install Graphify**: check `workspace.yaml`'s `shared.package_index` (optional —
     `{ url: "...", allow_insecure_host: "..." }`, a sibling of `shared.org`). If set, this org
     has a private package index and Graphify must come from it, never public PyPI:
     `uv tool install graphifyy --system-certs --index-url <url> --allow-insecure-host <allow_insecure_host>`.
     If the configured index is unreachable, stop and report the blocker — don't disable TLS
     verification or silently fall back to public PyPI. If `shared.package_index` isn't
     set, plain `uv tool install graphifyy` (public PyPI) is correct.
   - **Video extra, separately, always opt-in**: check whether it's already present (e.g.
     `graphify --version --verbose` or an import check for `faster_whisper`, whichever
     `graphify install --help`/its own docs confirm as current) — skip asking if so. If not,
     ask once, explicitly: install the `graphifyy[video]` extra to transcribe and index NAS
     video recordings (pulls in faster-whisper; this is a real, non-trivial download — say so).
     Only on approval: `uv tool install --reinstall "graphifyy[video]"` (same private-index
     handling as above if `shared.package_index` is set). Keep `--reinstall`: when Graphify is
     already installed, a plain `uv tool install "graphifyy[video]"` says "already installed" and
     adds nothing, which is what a live trial hit. Then prove the extra is there in Graphify's own
     environment, not the system python:
     `"$(uv tool dir)/graphifyy/Scripts/python.exe" -c "import faster_whisper"` on Windows, or
     `"$(uv tool dir)/graphifyy/bin/python" -c "import faster_whisper"` elsewhere. If the import
     fails, report it, and don't record the extra as installed. Declining is valid and the default — this command
     still does the plain code-graph work either way; nothing below depends on this extra being
     present. Record whichever outcome (installed / declined / already present) in the unit's
     `.harness/agentstack.lock` note for the `graphify` component, so later runs don't re-ask
     after a decline without the user changing their mind explicitly.
6. Verify `graphify --version` before processing any unit, and say which version it is. The
   commands below were checked against Graphify **0.9.x**. On another version, check each
   subcommand against `graphify --help` before using it. Never trust a subcommand's own `--help`:
   in 0.9.130, `graphify merge-graphs --help` exits 2 and prints only "Run 'graphify --help'".
   If a command below doesn't exist in the installed version, stop that step and report it
   rather than improvising a replacement.
7. For each unit missing its own project-level Graphify skill, run `graphify install --project`
   (let it auto-detect the ecosystem) — or, if auto-detection picks wrong, the explicit flag for
   this session's surface (Copilot CLI/VS Code vs Claude Code; check `graphify install --help`
   for current flag names rather than guessing — a live trial found a bare `windows` platform
   value wires Claude Code, not VS Code Copilot, so don't assume the obvious-looking name is
   right). Keep any existing skill files; never overwrite a unit's own customizations.
   **What the installer changes besides the skill** (0.9.x, seen in a live trial). Check each item
   and report it:
   - It adds advisory `graphify hook-guard` hooks to the unit's `.claude/settings.json` and leaves
     a `settings.json.graphify-bak` copy beside it. Diff the two, and confirm the se-harness
     permission rules and hooks are all still there. The `*.graphify-bak` files are git-ignored by
     the harness's `.gitignore` block; delete them once the diff looks right.
   - It creates `.claude/CLAUDE.md` and adds a graphify section to `CLAUDE.md`. Run
     `bash ${CLAUDE_PLUGIN_ROOT}/scripts/render-block.sh --check CLAUDE.md` and expect `clean`. If it
     says `modified`, the installer wrote inside the managed block: move its lines below the
     END marker, then re-render the block.
8. Record a successful install in that unit's `.harness/agentstack.lock` (`components`): name
   `graphify`, source `Graphify-Labs/graphify (PyPI: graphifyy)`, installed version, install
   method, today's date, status `installed`. Never flip a prior `declined` status without the
   user's explicit choice in this invocation.

## Step 3 — Index each selected unit

Process units sequentially; report progress as you go. A failure in one unit is reported and
skipped — it never aborts the remaining units.

**No LLM unless the user opted in.** Graphify picks an LLM backend by itself when it finds a key in
the environment (`OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, `GEMINI_API_KEY`, …). In a live trial it
started sending symbol names to OpenAI for labelling only because the user's shell happened to have
`OPENAI_API_KEY` set. So prefix **every** `graphify` command in this workflow with
`GRAPHIFY_BACKEND=none` (Graphify's own switch that disables every LLM backend): labels then come
from Graphify's deterministic hub-based names, and from you (point 7). Leave the prefix off only
when the unit's `profile.yaml` has `memory.graphify.llm_labels: true`, which is set only after the
user, told that symbol and file names leave the machine and which provider their key points at,
says yes. Never ask that by default.

For each unit:

1. Confirm it's a git worktree and check its current branch/status. Never switch branches,
   stage, commit, or alter the user's pre-existing changes.
2. Keep generated Graphify output out of git: if `graphify-out/graph.json` isn't already
   ignored, add `graphify-out/` to that unit's `.git/info/exclude` (local-only; never the
   tracked `.gitignore`, since this is a per-checkout cache, not a repo policy).
3. **App code only.** The graph is for the unit's own code, not for what the harness and
   Graphify put in it. A live trial found about half of a small app's graph was the copied-in
   eval runner and the profile. Keep a managed block in the unit's `.graphifyignore`
   (gitignore syntax; Graphify reads it on top of `.gitignore` and `.git/info/exclude`, and it
   can only exclude more). Create the file if it is missing. Replace only the lines between the
   markers, and keep everything else in the file:
   ```
   # >>> se-harness (managed by /harness-mem-graphify; edit outside this block)
   .harness/
   tools/harness/
   <evals.dir>/
   .claude/
   .github/hooks/
   .worktrees/
   graphify-out/
   AGENTS.md
   CLAUDE.md
   *.seaa.*
   # <<< se-harness
   ```
   - `<evals.dir>` is this unit's `evals.dir` from `profile.yaml` (default `evals`). Leave the line
     out when `evals.status` is `declined` and the directory doesn't exist.
   - Never exclude a whole `tools/` directory: only `tools/harness/` belongs to the harness, and
     many repos keep real code elsewhere under `tools/`.
   - If the user wants more left out (vendored code, generated clients), they add it outside the
     block. Never guess at app paths yourself.
   - `.graphifyignore` is a normal repo file, the scope the team agreed on. Say it was created or
     changed so the user can commit it. Never stage or commit it yourself.
4. Preserve the unit's existing `.graphify_labels.json` — it may hold human-curated labels;
   never overwrite a non-placeholder label with a guess. Graphify 0.9.x keeps it at
   `graphify-out/.graphify_labels.json`, with a `.graphify_labels.json.sig` beside it; older
   versions kept it at the unit root. Look in both places (`find . -name .graphify_labels.json
   -not -path '*/node_modules/*'`) before deciding there is none. Every mention of
   `.graphify_labels.json` below means the file you found.
5. Build or update the graph:
   - **No `graphify-out/graph.json` yet** → the full build, `graphify extract . --code-only
     --no-cluster`.
   - **It exists and point 3 just created or changed the managed block** → rebuild so the
     excluded files leave the graph: `graphify update . --no-cluster --force`. The graph gets
     smaller on purpose, and without `--force` Graphify refuses to write a graph with fewer nodes.
     Say how many nodes it had before and after.
   - **Otherwise** → the cheap incremental path, `graphify update . --no-cluster` (no
     semantic/API extraction).
   Don't opt into document, image, video, or other LLM-backed extraction in this workflow.
6. Cluster and generate the report: `graphify cluster-only .` (never pass `--no-label` —
   Graphify can generate deterministic hub-based names without an LLM backend).
7. Check `graphify-out/graph.json` and `.graphify_labels.json` for any label still matching
   `Community <number>`. If any remain: `graphify label . --missing-only`, then re-cluster.
   Preserve existing descriptive labels. If placeholders still remain, look at each affected
   community's actual member symbols/namespaces/source paths and write a concise, factual label
   into `.graphify_labels.json` yourself — never invent a domain name the members don't
   support — then re-cluster and verify again.
8. Before replacing an existing aggregated `graph.html`, preserve it once as
   `graph-communities.html`, if that backup doesn't already exist — don't lose the prior
   community-level overview.
9. Export the full symbol-level HTML, including for large units — don't let Graphify's default
   >5,000-node aggregation kick in here. Read the node count from `graph.json` and run
   `graphify export html --graph graphify-out/graph.json --node-limit <node-count-plus-one>`.
10. Verify: `graph.json`, `GRAPH_REPORT.md`, and `graph.html` all exist; every node carries its
   real symbol/file name; `.graphify_labels.json` and graph-node `community_name` values are
   descriptive; the HTML has no generic `Community <number>` label. (Graphify's own report
   headings intentionally carry a numeric prefix, e.g. `### Community 12 - "Order Generation
   Services"` — validate the quoted title, not the prefix.) Confirm the output is still
   git-ignored, and that no node's source file sits under a path in the `.graphifyignore`
   block. Any check failing means fixing the labeling/export for *this* unit before
   moving to the next — don't carry a half-finished unit forward.

## Step 4 — Workspace graph

Only when more than one unit was in scope (skip entirely for a single-repo run). Refresh the
shared index from every unit that actually has a graph — don't require all of them to, and
don't clone anything missing.

1. Merge every available `<unit>/graphify-out/graph.json` with `graphify merge-graphs`:
   `GRAPHIFY_BACKEND=none graphify merge-graphs <unit-a>/graphify-out/graph.json
   <unit-b>/graphify-out/graph.json … --out <file>` (the 0.9.x form; there's no useful
   `merge-graphs --help`, see Step 2 point 6).
2. Write the canonical merged database to `graphify-out/graph.json` at the workspace root. If
   this is a new destination, preserve any existing differently-named merged graph already
   there rather than deleting/renaming it. If the canonical destination already exists, keep a
   dated backup before replacing it.
3. `graphify cluster-only . --graph graphify-out/graph.json` to produce the merged
   `GRAPH_REPORT.md`, labels, and workspace overview HTML. The merged HTML may use an
   aggregated community view when the combined graph is too large for individual symbols —
   those aggregate nodes still need descriptive labels, never `Community <number>`.
4. Verify the merged graph parses, contains nodes from the processed units, and has no generic
   community label anywhere (graph nodes, label sidecar, or HTML). Report which units'
   graphs were included and which were skipped (missing or failed validation).

## Step 5 — Completion report

Per unit: Graphify version, whether the video extra is installed/declined, node/edge counts,
whether community labels were verified descriptive, whether its HTML is full-symbol or a
preserved community overview. Plus, if Step 4 ran: the merged workspace graph's location and
which units it includes. Call out every skipped unit or validation failure explicitly — never
silently drop one from the report. Also report whether each unit's `.graphifyignore` block was
created, changed or already current, and whether the post-commit update hook is wired.

## Post-commit update hook

Re-running this command in full (re-cluster, re-label, re-export, re-merge) on every commit
would be too slow to run inline. The cheap part, keeping each unit's `graphify-out/graph.json`
current with `graphify update . --no-cluster` (Step 3 point 5's incremental path), is done by
`graphify-update-hook.sh` from a **git `post-commit` hook**, so it runs after every commit: the
user's own terminal and IDE as well as Claude Code and Copilot. It runs in the background, one
run at a time per unit (commits that land during a run are folded into one more round), skips
the commits a rebase replays, and never does cluster/label/export/merge. It no-ops at once for
a unit that didn't choose Graphify, has no graph yet, or doesn't have Graphify on PATH.

Don't use `graphify hook install` for this: its hook does a full rebuild with clustering on every
commit, which is slow and can send symbol names to an LLM for labelling.

**When to offer it.** After the first successful index of a unit, if the hook isn't wired yet,
ask once (recommended) whether to wire it. `/harness-bootstrap` asks the same question when it
hands off here. Don't ask again in the same run after a no.

**Where it goes.** In each git repository that holds a Graphify unit, at the repo's top level
(git runs hooks there):
- a single repo, or a multi-repo unit: that repo;
- a **mono-repo**: the repo root, once. Run from there, the script reads `workspace.yaml`'s
  `units[].path` and refreshes only the Graphify units the commit touched.

**How.**
1. Copy `graphify-update-hook.sh`, `hook-input.sh` and `irreversible-cmd.sh` from
   `${CLAUDE_PLUGIN_ROOT}/scripts/` into the repo's `tools/harness/` (the git hook needs only the
   first; the agent fallback below needs all three). Never overwrite a copy the user edited.
2. Run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/install-graphify-git-hook.sh" <repo-dir>`. It writes
   a marked block into the hooks directory git really uses (`core.hooksPath` and worktrees are
   respected), right after the shebang of an existing hook so nothing of the user's is
   replaced, and does nothing if the block is already there. Exit 2 means the existing hook is
   not a shell script: nothing was written; show the user the line it printed to add by hand.
   `--uninstall` takes the block out again.
3. Show the user the hook file and the block. Say that `.git/hooks` is local to this checkout:
   it isn't committed, so each clone (a teammate's, a fresh one) runs step 2 itself. If the
   script says `core.hooksPath` points into the working tree (husky and the like), the hook
   file is tracked: ask whether to commit it for the team or keep it local. Never commit it
   unasked.

**Agent fallback (only if the user declines the git hook).** The same script also works as an
agent hook that fires on the `git commit`s the agent runs, and nothing else. It stands down by
itself once the git hook is installed, so the two never both run.
- Claude Code: merge this entry into that directory's `.claude/settings.json` under
  `hooks.PostToolUse` (create the keys if missing, keep every existing entry, add nothing twice):
  `{"matcher": "Bash", "hooks": [{"type": "command", "command": "bash \"$CLAUDE_PROJECT_DIR/tools/harness/graphify-update-hook.sh\"", "timeout": 10}]}`.
  Use the vendored path, never the plugin cache path: that path carries the plugin version and
  breaks on the next update. A Claude Code hook fires only in the session's own directory, so
  in a mono-repo wire the root as well as any unit a session is opened in.
- Copilot: add a `postToolUse` entry running
  `bash tools/harness/copilot-hook-adapter.sh post tools/harness/graphify-update-hook.sh` to
  `.github/hooks/se-harness.json`, in the same shape as its other entries.

Record the choice in the unit's `.harness/agentstack.lock` note for the `graphify` component
(`update hook: git | agent-only | declined`), so a later run doesn't ask again.

**The merged workspace graph.** At a mono-repo root whose `graphify-out/graph.json` exists (Step 4
built it), the hook also re-merges that graph from every Graphify unit's graph once the units'
refreshes finish. It runs in the background, one merge at a time, and goes through a temp file so
a failed merge leaves the old graph in place. That keeps the merged *graph* current. The merged
report, labels and HTML still come only from a run of this command, and so does a
multi-repo workspace, whose units live in other checkouts. `SE_HARNESS_GRAPHIFY_MERGE=0` turns
the merge off.

**What it can't do.** After a rebase, the graphs catch up on the next commit or a run of this
command. The full rebuild (cluster, label, export) isn't something a commit hook should do.
Re-run `/harness-mem-graphify` with no `repo_name` periodically, or point an external scheduler
(cron, Windows Task Scheduler, a nightly CI workflow) at it from the workspace root, outside any
agent session, if you want the merged report and HTML to stay fresh without a manual trigger.
