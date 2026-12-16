# AI evals in projects the harness sets up

For teams using se-harness on their own product. When se-harness sets up a project, it also sets
up two kinds of eval:

- **harness-check**, for every project. A free, deterministic check that the installed hooks
  still block what they should.
- **Product evals**, for the project's own AI features: the parts that call a model, such as a
  chatbot, a RAG answer, a classifier, an extraction step or an agent. They are recommended when
  the project has such features and offered otherwise.

Overview of both eval scopes: [README.md](README.md). The `README.md` scaffolded into the
project's `evals/` folder is the day-to-day reference; this page explains the whole flow.

## How it gets set up

| Step | What happens |
|---|---|
| `/harness-scan` | `scan-evidence.sh` lists model SDKs, agent frameworks, vector stores, prompt files and existing eval setups. The `stack-detector` skill confirms which are actually *called*, and proposes `evals.ai_features`: name, location, entry point, kind and **model family** for each |
| `/harness-init` Step 6b | Tells you evals will be set up and asks about the rest: product evals now, not yet, or no thanks; which **adapters** you want; the **judge** (a different model family, see below); and the **budget** ($15 per run by default). Records the answers in `profile.yaml`'s `evals:` block. Installs nothing |
| `/harness-bootstrap` | Adds the eval rows to its manifest (harness-check, product evals, one row per chosen adapter, eval CI). Step 4c: scaffolds `evals/`, registers each feature with a target adapter, writes the judge and budget into `eval.config.json`, installs and configures the adapters you picked, runs harness-check, optionally adds the CI workflow, and adds the evals section to `AGENTS.md` |
| You | Review each rubric and approve it in your own terminal: `approve-eval-change.sh rubric <feature>`. Until you do, push and PR are blocked |
| `/harness-eval` | Daily use: add cases, run, review, calibrate, promote, gate, status, harness-check |
| `/harness-goal` | For a REQ that changes an AI feature: story-writer adds eval cases tagged with the REQ, step 5 runs the eval gate, and the PR evidence shows the results |
| `/harness-eval-improve` | Proposes changes to a feature, scores each on the full case set, and waits for your approval |
| `/harness-sync` | Asks again if you deferred, finds new AI features with no evals, reports health (unapproved rubrics, uncalibrated judge items, saturated features, stale runs) and re-runs harness-check |

To change a decision later: `/harness-bootstrap --reconfigure evals`.

## Runner and adapters

The **built-in runner** (`eval-run.sh`, Python 3.10+, standard library only) is always installed.
It is the one the gate reads, and it owns the approvals, budget and judge policy. Adapters are
optional extras on top. Each one reads the **same** `features/<f>/cases.jsonl` and calls the
**same** target, so there is one golden set and several ways to look at it.

| Adapter | Good for | Install (bootstrap confirms first) |
|---|---|---|
| promptfoo | Prompt and model comparisons, red-teaming, Node teams | `npm install --save-dev promptfoo` |
| DeepEval | Python projects, RAG metrics, pytest in CI | `pip install -U deepeval` into the project's venv |
| Arize Phoenix / Arize AX | Tracing the feature, turning production traces into cases, judge evals over spans | `pip install arize-phoenix arize-phoenix-evals` (self-hosted UI on `localhost:6006`); AX is the hosted product |
| Langfuse datasets | Projects already tracing with Langfuse (the harness's observability choice) | `pip install langfuse` / `npm install langfuse` |
| Braintrust | A hosted experiment UI and shared scorers | `pip install braintrust autoevals` |

The exact commands and the config each one needs are in `registry/recommendations.json` under
`evals.adapters`. Entries marked `verified: false` are checked against the tool's current docs
before running. Keys always go to `.env.harness`.

## The files

```
evals/
  eval.config.json              features + targets, judge, trials (k), budget, adapters
  README.md                     the day-to-day guide
  features/<f>/cases.jsonl      golden cases
  features/<f>/rubric.json      weighted, versioned checklist (human-approved)
  features/<f>/calibration.json judge vs human agreement (written by calibrate)
  features/<f>/graders/         your own code graders
  targets/                      adapters that call each feature
  labels/                       human PASS/FAIL labels
  baselines/                    last trusted results
  candidates/                   /harness-eval-improve proposals
  adapters/<name>/              promptfoo / DeepEval / ... configs, if chosen
  failure-modes.md              error-analysis taxonomy
  results/                      run output (gitignored)
.harness/approvals/evals/       human approval records (rubrics, candidates)
```

### Target protocol

The runner starts the target once per trial.

- **stdin:** the case as JSON. The case's `reference` is never sent.
- **stdout:** one JSON object: `{output, tool_calls, context, state, turns, usage, cost_usd}`.
  Only `output` is required.

The target calls the **real** entry point, with production prompts and settings. Python and Node
examples are in `evals/targets/README.md`.

### A case

```json
{"id": "refund-over-limit", "input": {"message": "Refund my $420 order"},
 "reference": "Explains the $100 self-service limit and escalates to a human agent.",
 "expect": {"must_mention": ["$100"], "tool": "escalate"},
 "polarity": "should", "type": "capability", "split": "test",
 "tags": {"intent": "refund"}, "source": "bug:SUP-311", "req": "REQ-014"}
```

| Field | What it means |
|---|---|
| `reference` | A known-good answer. It proves the case is solvable; graders may compare against it, the target never sees it |
| `polarity` | `should` or `should_not` (it must refuse, must not invent, must not call a tool). `validate` warns when a feature is one-sided |
| `type` | `capability` (still being learned) or `regression` (must keep passing). Cases graduate with `promote` |
| `split` | `dev` (tune against these) or `test` (held out; the default for runs and the gate) |
| `req` | Ties the case to a REQ, so `gate --req` can require it |

Case sources, best first:

1. real failures and bug reports
2. production traces (`add-case --from-trace`, from Langfuse, Phoenix or any `{input, output}` JSON). The trace's output is kept as `observed`, not as the reference
3. the checks you already do by hand
4. synthetic cases

Start with 20–50.

### A rubric

A rubric is a versioned, weighted checklist.

- **Code checks:** `contains`, `not_contains`, `regex`, `not_regex`, `equals`, `json_valid`,
  `json_keys`, `tool_called`, `tool_not_called`, `max_turns`, `max_latency_ms`, `max_cost_usd`,
  `state_equals`, `retrieval_hit`, and `command` (your own grader).
- **Item options:**
  - `from_case` reads the expected value from the case. The item is n/a for cases without that
    field.
  - `applies_to` limits an item to tagged cases.
  - `critical` fails the trial whatever the score.
- **Judge items:** one criterion each, with PASS and FAIL definitions and examples. The judge
  reasons, then answers `pass`, `fail` or `unknown`.
  - `unknown` goes to you to read.
  - An error is never a pass.

A trial passes when no critical item failed and the weighted score reaches the feature's
`threshold` (default 0.8). A case passes on **pass^k**: all k trials (k=3 by default) must pass.

## The judge

The judge must come from a **different model family** from the feature it grades: a GPT or Gemini
judge for a Claude feature, a Claude or Gemini judge for a GPT feature. A model grading its own
family's output is biased towards it.

1. `/harness-init` and `/harness-eval init` ask which other-family provider you can give the
   judge: OpenAI, Azure OpenAI, Gemini, Anthropic, an OpenAI-compatible endpoint, the `claude`
   CLI, or your own command.
2. If you cannot provide one, you are asked to use a **different model** of the same family.
   `allow_same_family: true` is recorded and every result says "same-family judge".
3. The same model as the feature is always refused.

Only the env-var **name** of the key is recorded; the value lives in `.env.harness`.

**Calibration.** A judge item is report-only until it agrees with human labels:

1. `review` queues trials for labelling.
2. You label them PASS or FAIL.
3. `calibrate` measures TPR and TNR on a held-out split.

At ≥ 0.9 each, with at least 10 labels, the item starts to gate. Code checks gate from day one.

## Budget

Each run is capped at **$15** by default (`budget.max_usd_per_run`). Set another cap per project in
`eval.config.json`, or per run with `--budget-cap`.

- **What counts:** every call to the feature (the target reports `cost_usd` or `usage`) and every
  judge call. With no price set, a judge call is still counted and reported, but its dollar cost
  is unknown. Set `judge.price_per_mtok` for real numbers.
- **Before the run:** an estimate from earlier runs' costs (or the feature's
  `est_cost_usd_per_call`). Cases with no history are listed as "no estimate yet". If the estimate
  is over the cap you are asked first.
- **At the cap:**
  - On a terminal, the runner asks whether to continue (the cap goes up by one step) or stop.
  - With no terminal (CI, or an agent running it with `EVAL_NONINTERACTIVE=1`), it **stops with
    exit 3** and keeps the partial results. The agent then asks you whether to continue or stop.
  - To continue, re-run with `--resume` (finished cases are kept) plus `--yes-over-budget` or a
    higher `--budget-cap`.
- **Limits to know:**
  - The check runs before each call, so a run can end above the cap by at most the cost of one
    call.
  - The cap is per run, not per day or month.
  - A provider's own spending limits are separate and still apply.

## Approvals and the gate

The same mechanism protects REQs and evals:

| What | Approved by | Record | Enforced by |
|---|---|---|---|
| A rubric (what "good" means) | A human: `approve-eval-change.sh rubric <f>` | `.harness/approvals/evals/<f>.rubric.approval`, holding the sha256 of the rubric | `gate-check.sh` blocks push/PR while any rubric's approval is missing or stale (the rubric changed after approval) |
| An improvement candidate | A human: `approve-eval-change.sh candidate <id>` | `.harness/approvals/evals/candidate-<id>.approval`, holding the sha256 of the patch | `eval-run.sh apply-candidate` refuses without it |
| — | — | — | `approval-guard.sh` blocks an agent from running `approve-eval-change.sh` (except `status`) or writing under `.harness/approvals/` |

`eval-run.sh gate --req REQ-NNN` (run by `/harness-goal` step 5) checks:

- the rubric approvals
- that every `ai_features` entry in the REQ has an eval feature and req-tagged cases
- that the last run is on HEAD (same commit and dirty state), finished within the budget, and was
  compared to the baseline
- that no regression case failed and nothing regressed against the baseline

## Improving a feature

`/harness-eval-improve <feature>`:

1. Reads the failures and groups them into failure modes. Grader problems (suspect cases,
   uncalibrated items) go to you as questions.
2. Proposes up to three candidates. Each is **one** change, tried in this order: data or context,
   prompt, tools, model, settings. The bar each must clear is written down before it runs.
3. Runs each candidate on every case in a scratch worktree.
4. Writes `evals/candidates/<id>/` (patch, report, results) and ranks the candidates on the
   held-out test split. Dev-only gains count as overfitting.
5. Stops. You read the report and approve in your own terminal.
6. In a later turn, `apply-candidate` applies the approved patch. The change then goes through
   the normal REQ, tests and PR gates.

## harness-check

`eval-run.sh harness-check` checks the harness installed in **this** project. It works on a
throwaway copy of `.harness/` and checks that:

- the gate blocks `git push` with a draft REQ and allows read-only git
- the approval guard blocks an agent approving a REQ or an eval change, or writing an approval
- the hooks are wired
- the `AGENTS.md` block is present

It makes no model calls and costs nothing. Results go to `.harness/evals-harness-check.json`. Run it
after `/harness-update`; `/harness-sync` runs it too.

## CI

Bootstrap can copy `templates/evals/ci/github-actions-evals.yml` to `.github/workflows/evals.yml`
and vendor the runner to `tools/harness/`. The workflow has two jobs:

- **Pull requests:** `run --split all --no-judge --compare --budget-cap 5`. Code checks only; the
  feature's own calls still cost money.
- **Manual full run** (`workflow_dispatch`): with the judge and the $15 cap.

Both set `EVAL_NONINTERACTIVE=1`, so a budget stop fails the job with exit 3 instead of hanging.

## Exit codes

`eval-run.sh`: 0 ok · 1 failed (cases, gate, check) · 2 usage or policy (no judge, same-family
judge refused, bad config) · 3 budget cap reached.
