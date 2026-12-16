---
description: Improve one AI feature against its evals — read the failures, propose small candidate changes (data, prompt, tools, model, settings), score each on the full case set within the budget, and hand the best to a human for approval before anything is applied.
argument-hint: "<feature> [--max-candidates N]"
---

# /harness-eval-improve — evidence-based improvement of an AI feature

A reflector loop: read why cases fail, propose a change, measure it on **every** case, keep it
only if it helps without breaking anything — and let a human decide. Nothing this command
proposes reaches the codebase without a recorded human approval
(`.harness/approvals/evals/candidate-<id>.approval`, the same mechanism as REQ approval).

**Never** edit cases, rubrics, baselines or labels to improve a score — that measures nothing.
Never touch `.harness/approvals/`; never run `approve-eval-change.sh` (except `status`).

`$ARGUMENTS`: the feature name (required; ask if missing — `eval-run.sh status` lists them) and
an optional `--max-candidates` (default 3).

## Step 0 — Preconditions
- `eval-run.sh validate --feature <f>` passes, and the rubric approval is `ok`
  (`approve-eval-change.sh status`). An unapproved rubric → stop: improving against a rubric
  nobody agreed to is not evidence.
- A baseline exists (`evals/baselines/<f>.json`). None → run `/harness-eval run <f>` with
  `--update-baseline` first, with the user's yes.
- The working tree is clean (candidates are diffs against HEAD).
- Say the cost up front: each candidate is one full run of the feature (cases × k trials ×
  target + judge), within the same **$15 per run** cap unless the user sets another. Ask how many
  candidates to try if the estimate for all of them is more than the cap.

## Step 1 — Read the failures (error analysis)
`eval-run.sh review --feature <f>` on the latest results. Read failing and `unknown` trials
yourself: group them into failure modes (`evals/failure-modes.md` — add new ones), count each,
and separate **grader problems** (a suspect case failing every trial, a judge item below its
calibration bar, a reference that is wrong) from **feature problems**. Grader problems go to the
user as questions — they are not fixed by this command.

## Step 2 — Propose candidates
For the most frequent feature-side failure mode, propose up to `--max-candidates` changes, each
**one change**, in this order of preference: data/context (retrieval, examples, input cleanup) →
prompt (instructions, format, few-shot) → tools (descriptions, schemas) → model → settings
(temperature, max tokens). For each, write down **before** running it: the change, the failure
mode it targets, the cases you expect to flip, and the bar ("+N cases on test, no regression
case failing, cost per case ≤ X").

For each candidate `<id>` (`<f>-<yyyymmdd>-<n>`):
1. Make the change in a worktree or on a scratch branch, never on the user's branch:
   `git worktree add ../<repo>-cand-<id> HEAD`.
2. Run the feature there: `eval-run.sh run --feature <f> --split all --compare` (exit 3 → ask the
   user continue/stop, as in `/harness-eval run`).
3. Save under `evals/candidates/<id>/` in the **main** tree:
   - `candidate.patch` — `git diff` of the change (code/prompt/config only; no eval files);
   - `report.md` — the hypothesis, the bar set beforehand, results vs baseline on dev **and**
     test (pass^k, per-item scores, flips both ways, McNemar p, cost and latency changes), the
     regression cases' status, the judge used (same-family flagged), the results file name;
   - `results.json` — a copy of the run's results file.
4. Remove the worktree.

## Step 3 — Choose and hand over
Rank candidates by test-split improvement that met the pre-set bar, with no regression case
failing and no cost blow-up. Dev-only gains are overfitting signals, not wins. Present a table
(candidate | change | test Δ | dev Δ | regressions | cost Δ | verdict). Then tell the user:

> Review `evals/candidates/<id>/report.md` and `candidate.patch`, then, in your own terminal:
> `bash ${CLAUDE_PLUGIN_ROOT}/scripts/approve-eval-change.sh candidate <id>`

Stop there. Do not apply anything in this run.

## Step 4 — Apply (a later turn, after the user approved)
`eval-run.sh apply-candidate <id>` refuses unless the approval record matches the patch's
fingerprint (an edited patch needs re-approval). After it applies: run
`/harness-eval run <f> --compare`, and then the change goes through the normal path — a REQ (an
AI change is a code change), tests, `/harness-goal`'s gates and PR review. Update the baseline
only after the PR is merged and the user says so.
