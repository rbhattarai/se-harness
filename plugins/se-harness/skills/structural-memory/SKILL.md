---
name: structural-memory
description: The one interface to tier-1 structural (code) memory, whatever driver a repo chose - Graphify, codebase-memory-mcp, CodeGraph, Sourcegraph, or none. Use whenever a harness command or agent needs to know whether code memory is ready (status), find a symbol or file (query), map callers / blast radius for a change (impact), or say how to bring the index up to date (refresh). Consumers ask for an operation; only this file knows how each driver answers it.
---

# structural-memory — one interface, one row per driver

Callers (`/harness-goal` steps 0b, 2 and 5.1, `/harness-scan`, `/harness-sync`, `/harness-conventions`, and
the architect via the supervisor) never branch on the driver themselves. They ask for one of four
**operations** and report what came back. Adding a driver = one new row in each table below plus its
`/harness-mem-<driver>` lifecycle command — no caller changes.

## Which driver

`memory.structural_driver` in `.harness/profile.yaml` (or `shared.memory.structural_driver` in
`workspace.yaml` when this repo inherits it). Values: `graphify` · `codebase-memory-mcp` · `codegraph`
(variant in `memory.codegraph.variant`) · `sourcegraph` · `null` / `deferred` / absent.
Any other memory MCP server the project wired into `.mcp.json` (a mem0-style server, ...) counts as
available when its tools are present this session — use it, but assume nothing beyond its tool docs.

## Operations

### `status` — is code memory usable for this goal?
Read-only, cheap, never builds or installs anything. Answer with one of: **ready** · **stale** ·
**not built** · **not connected** · **not on instance** · **none configured**.

| Driver | How to tell |
|---|---|
| graphify | `graphify-out/graph.json` + `GRAPH_REPORT.md` exist → ready; their mtime older than the latest commits → stale; missing → not built |
| codebase-memory-mcp | its tools (`mcp__<server>__*`) present this session? no → not connected. `index_status` / `list_projects` shows this repo indexed? no → not built. Its watcher only covers the open session's project, so other repos may be stale |
| codegraph | tools present? no → not connected. `codegraph_status` (if enabled), or a missing `.codegraph/` → not built. The colbymchenry variant lists only `codegraph_explore` unless `CODEGRAPH_MCP_TOOLS` is set (see `/harness-mem-codegraph`) |
| sourcegraph | `mcp__sourcegraph__*` tools present? no → not connected. `list_repos` includes this repo (and each `workspace.yaml` unit)? no → not on instance. No local index to go stale — but it reflects the instance's default branch, not this working tree |
| null / deferred | none configured (valid — callers fall back to Grep/Glob and say so) |

### `query <symbol | file | concept>` — where is it, what is it
| Driver | Call |
|---|---|
| graphify | `graphify query <symbol-or-file>` via Bash, or read `GRAPH_REPORT.md` / `graph.json` directly (agents without Bash: read the files) |
| codebase-memory-mcp | its search / symbol tools (`mcp__<server>__*`) |
| codegraph | `codegraph_explore` / `codegraph_search` / `codegraph_node` |
| sourcegraph | `keyword_search` / `nls_search`; `go_to_definition`; `read_file` / `list_files` for a repo you haven't cloned. Prefix queries with `memory.sourcegraph.repo_scope` if set |
| none | Grep/Glob |

### `impact <files | symbols>` — callers, dependents, blast radius of a change
| Driver | Call |
|---|---|
| graphify | `graphify query <symbol>` for neighbours; `GRAPH_REPORT.md` communities for the module boundary |
| codebase-memory-mcp | its callers / references tools |
| codegraph | `codegraph_callers` / `codegraph_callees` / `codegraph_impact` (need `CODEGRAPH_MCP_TOOLS`) |
| sourcegraph | `find_references` for symbol blast radius; `keyword_search` across **every repo on the instance in one query** (its strength in a multi-repo workspace); `commit_search` / `diff_search` for history |
| none | Grep/Glob for the symbol and its importers — label the result "text search, not a structural query" |

Then, independent of the driver: if `workspace.yaml` exists, its `contracts:` / `relationships:`
(provides / consumes) add contract impact and name the components a change touches.

### `refresh` — how to bring it up to date (never run from a read-only caller)
| Driver | Point the user at |
|---|---|
| graphify | `/harness-mem-graphify` (build or refresh); the opt-in commit hook keeps it close to current |
| codebase-memory-mcp | `/harness-mem-codebase-memory` (register / restart) or `--refresh` |
| codegraph | `/harness-mem-codegraph` or `--refresh` |
| sourcegraph | `/harness-mem-sourcegraph verify` (tools connected?) · `coverage` (repo on the instance?) |
| none | `/harness-init` Step 6 or `/harness-bootstrap` to choose a driver — optional |

## Rules for every caller
- **Indexed memory is a lead, not evidence.** Confirm against the local files before citing a result;
  Sourcegraph answers for the default branch, a Graphify index for its build commit.
- **Fallbacks are stated, never silent.** If the configured driver isn't ready, say which state it is in,
  use Grep/Glob for this run, and label those results as text search — not as equivalent to a
  structural query. Record the gap where the caller records evidence (e.g. the REQ's impact map:
  "memory gaps: ...").
- **Read-only callers never fix memory.** `status` / `query` / `impact` don't build, install, ingest or
  restart anything; they name the `refresh` command and move on.
