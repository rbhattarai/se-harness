---
description: Run and grow this project's AI evals — set up the judge, add golden cases, run with a budget cap, read transcripts, calibrate the judge, promote stable cases, gate a REQ, and check that the installed harness still protects the repo.
argument-hint: "[init | new-feature <name> | add-case <feature> | run [feature] | review <feature> | calibrate <feature> | promote <feature> | gate [REQ-NNN] | status | harness-check]"
---

# /harness-eval — AI evals for this project

The engine is `bash ${CLAUDE_PLUGIN_ROOT}/scripts/eval-run.sh` (Python 3.10+, standard library
only); this command decides what to run and talks to the user. The project's eval dir is `evals/`
(or `.harness/evals/` — `profile.yaml`'s `evals.dir`); its `README.md` explains the files.

**Rules that hold for every subcommand**
- Never edit a rubric, a baseline, or a case's `reference`/`expect` to make a failing case pass.
  A case that looks wrong is a question for the user. Rubric changes need the user's own approval.
- Never write, edit or delete files under `.harness/approvals/`, and never run
  `approve-eval-change.sh` except its read-only `status` — the approval guard blocks both. Tell the
  user the exact command to run in their own terminal.
- API keys come from the environment (`.env.harness`); never ask for one in chat, never write one
  to a file. Only the env-var **name** is recorded.
- Model calls cost money. Say the estimate the runner prints before a paid run; the budget cap
  (default **$15 per run**, target + judge) is enforced by the runner, not by you.

`$ARGUMENTS` picks the subcommand; none → `status`, then suggest the next useful one.

## init — judge and budget (first use, or to change them)
Run `eval-run.sh scaffold` if `eval.config.json` is missing (it never overwrites). Then:
1. **Judge.** Read each feature's model family (`features.<f>.target.family`; ask if empty).
   Explain the rule: the judge must be a **different model family** from the model it grades —
   a model grading its own family's output is biased towards it. Ask (AskUserQuestion) which
   provider the user can give the judge: OpenAI, Azure OpenAI, Gemini, Anthropic, an
   OpenAI-compatible endpoint (local or hosted), the `claude` CLI, or a custom command — listing
   the different-family ones first.
   - **They can provide a different family** → record `judge.provider`, `model`, `family`, and the
     key's env-var name (`api_key_env`), `base_url` for compatible endpoints.
   - **They cannot** → ask them to use a **different model** of the same family instead (a bigger
     or newer model than the feature uses). Record `allow_same_family: true`, and tell them the
     scores are weaker; every report then says "same-family judge". The same model as the
     feature is refused by the runner — don't offer it.
   - Record `price_per_mtok` (input/output USD per million tokens) if they know it; an unpriced
     judge still counts towards the budget by call count, but the estimate is rougher.
2. **Budget.** Default `budget.max_usd_per_run: 15`. Ask only if they want another cap.
3. Append an empty line for the key's env var to `.env.harness` if missing (never a value).
4. `eval-run.sh validate` and show its output.
Mirror judge and budget into `profile.yaml`'s `evals:` block.

## new-feature <name>
Ask (one batch): what the feature does, its kind (single-turn, rag, tool-calling, multi-turn,
agent), its model family and model, and how to call it once with one input. Then
`eval-run.sh new-feature <name> --kind <kind> --family <family> --model <model> --target-cmd "<command>"`.
Write the target adapter under `evals/targets/` if none exists (stdin: case JSON; stdout:
`{output, tool_calls, context, turns, usage, cost_usd}` — `evals/targets/README.md` has Python and
Node examples) and show it. The new rubric starts with code checks; propose judge items only for
what code cannot check, one criterion each, with PASS/FAIL definitions. Then remind the user to
approve it: `approve-eval-change.sh rubric <name>` (their terminal).

## add-case <feature>
Sources, best first: a real failure or bug report, a production trace, the checks the team does
by hand, then synthetic cases. For each case agree with the user on: `input`, a `reference`
answer that proves it is solvable, `expect` values the rubric reads, `polarity` (`should` /
`should_not` — keep both sides covered), `split` (`dev` for cases you tune against, `test` for
held-out ones), `tags`, `source`, and `req` when it belongs to a REQ. Then
`eval-run.sh add-case --feature <f> --json '<case>'`. Other intakes:
- a failed case from a run: `--from-result <results file> --case <id>` (becomes a regression
  candidate with a new id);
- a production trace exported from Langfuse, Phoenix/OpenInference or any `{input, output}` JSON:
  `--from-trace <file>` — the trace's output is kept as `observed`, **not** as the reference;
  the case lands in `dev` and needs a human-written `reference` before it gates anything.
Never copy production data with personal information into a case without the user's say-so.

## run [feature]
`eval-run.sh run [--feature <f>] --compare` (add `--split all` to include dev cases; `--no-judge`
for code checks only, free). It prints the estimated spend and the cap first.
- **Exit 3 = budget cap reached.** The runner already asked on a terminal, or (no terminal) stopped
  and kept partial results. Tell the user: spent so far, cases done, and ask (AskUserQuestion):
  **continue** — re-run the same command with `--resume` (keeps finished cases) and
  `--yes-over-budget` or a higher `--budget-cap` they name — or **stop here**.
- **Exit 2** with "judge not usable" → the judge breaks the family rule or is not configured: run
  `init`.
- Report per feature: passed/total, pass^k, regressions vs baseline (with McNemar p when shown),
  suspect cases (fail every trial — check the task and the grader before blaming the model),
  `unknown` verdicts to read, cost. Never count `unknown` or `error` as a pass.
- `--update-baseline` only when the user says this run is the new trusted baseline.

## review <feature>
`eval-run.sh review --feature <f>` prints the trials to read (failures, unknowns, a sample of
passes) and writes `labels/<f>.todo.jsonl`. Read them **with** the user: for each, show input,
output and the judge's reasoning, ask PASS or FAIL per judge item, and write their answer into
the todo file's `human` field; then move the labelled lines to `labels/<f>.jsonl`. Note new
failure modes in `failure-modes.md`. You may propose a label; only the user's answer is
recorded.

## calibrate <feature>
`eval-run.sh calibrate --feature <f>` re-judges the labelled trials and reports TPR/TNR per judge
item on a held-out split. An item **gates** only when TPR and TNR are ≥ 0.9 with enough labels
(config `judge.calibration`); before that it is report-only. Below the bar: propose a clearer
PASS/FAIL definition or an example (a rubric change — needs the user's approval) or more labels.

## promote <feature>
`eval-run.sh promote --feature <f>` lists capability cases that passed every trial in the last 3
runs; with the user's yes, `--apply` makes them regression cases (which must keep passing).
`SATURATED` means the feature passes nearly everything — suggest harder cases.

## gate [REQ-NNN]
`eval-run.sh gate --req REQ-NNN` (or `--feature <f>`). Checks: every rubric approved and not
edited since, each REQ `ai_features` entry has an eval feature and `req`-tagged cases, the last
run is on HEAD (same commit, same dirty state), not budget-stopped, compared to the baseline, no
regression case failing, no regression against the baseline. `/harness-goal` step 5 runs this.
Red → list the reasons; the fix is in the code or prompt, never in the eval files.

## status
`eval-run.sh status` and `approve-eval-change.sh status` (read-only). Summarise: features, case
counts and polarity balance, rubric approval state, calibrated judge items, last run, pending
improvement candidates. Point out the next useful step.

## harness-check
`eval-run.sh harness-check`: deterministic checks that this repo's **installed** harness still
works — the gate blocks push/PR with a draft REQ and allows read-only git, the approval guard
blocks an agent approving a REQ or an eval change, the hooks are wired, the AGENTS.md block is
present. Runs on a temp copy of `.harness/`; no model calls, no cost. Run it after
`/harness-update` or `/harness-sync`. Any failure is a broken install: report the failing check
and the fix; do not work around it.
