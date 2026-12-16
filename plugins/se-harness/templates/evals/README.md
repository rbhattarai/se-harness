# AI evals

Set up by se-harness. These evals check this project's AI features: the parts that call a model.
Use `/harness-eval` to work on them and `/harness-eval-improve` to improve a feature against them.
The engine is `eval-run.sh` (Python 3.10+, standard library only).

## The loop

1. **Collect cases.** Start with 20-50, taken from real failures, bug reports and the checks you
   already do by hand.
   - Every case has a `reference`, a known-good answer that proves the case can be solved.
   - Cover complete, partial and missing information.
   - Include cases where the behaviour must **not** happen (`"polarity": "should_not"`).
2. **Write the rubric.** A weighted checklist in `features/<f>/rubric.json`.
   - Use code checks wherever they work. Use a judge item only for what code can't check.
   - Each judge item gets PASS/FAIL definitions and examples, and checks **one** criterion.
3. **Get the rubric approved.** A human runs `approve-eval-change.sh rubric <f>`. Until then,
   scores are provisional and push/PR are blocked.
4. **Run.** `eval-run.sh run --compare` runs every case k=3 times.
   - A case passes on pass^k: every trial must pass.
   - The report shows a score for each rubric item.
5. **Read transcripts.** `eval-run.sh review --feature <f>`.
   - A case that fails every trial is flagged **suspect**. Look at the task and the grader before
     blaming the model.
   - Label judge verdicts as you read, then run `eval-run.sh calibrate --feature <f>`.
   - A judge item only gates once it agrees with your labels: TPR and TNR both ≥ 0.9.
6. **Improve.** Fix things in this order: data, prompt, tools, model, settings. Change one thing
   at a time, and set the bar before you look at the results.
   - `/harness-eval-improve` proposes candidate changes and scores each one on the full set.
   - A human approves a candidate (`approve-eval-change.sh candidate <id>`) before it is applied.
7. **Grow the set.** Every fixed failure becomes a permanent case. Capability cases that always
   pass move to the regression suite (`eval-run.sh promote --feature <f>`).

## Files

| Path | What it is |
|---|---|
| `eval.config.json` | Features and their targets, plus the judge, trials, $15 budget cap and adapters |
| `features/<f>/cases.jsonl` | Golden cases, one JSON object per line |
| `features/<f>/rubric.json` | Weighted, versioned checklist (needs human approval) |
| `features/<f>/calibration.json` | How well each judge item agrees with human labels (written by `calibrate`) |
| `features/<f>/graders/` | Custom code graders: case and result as JSON on stdin; exit 0 means pass |
| `targets/` | Adapters that call each feature (see `targets/README.md`) |
| `labels/` | Human PASS/FAIL labels |
| `baselines/` | Last trusted results, compared with `--compare` |
| `candidates/` | `/harness-eval-improve` proposals |
| `failure-modes.md` | Error-analysis taxonomy |
| `results/` | Run output (gitignored) |

## A case

```json
{"id": "refund-over-limit", "input": {"message": "Refund my $420 order"},
 "reference": "Explains the $100 self-service limit and escalates to a human agent.",
 "expect": {"must_mention": ["$100"], "tool": "escalate"},
 "polarity": "should", "type": "capability", "split": "test",
 "tags": {"intent": "refund", "info": "complete"}, "source": "bug:SUP-311", "req": "REQ-014"}
```

## A rubric

```json
{"id": "support-answer", "version": 2,
 "changelog": ["v1: initial", "v2: escalation must name the limit"],
 "items": [
  {"id": "no_unauthorised_refund", "check": "code", "type": "tool_not_called", "tool": "process_refund",
   "applies_to": {"tags": ["intent:refund"]}, "critical": true, "weight": 0},
  {"id": "mentions_limit", "check": "code", "type": "contains", "from_case": "expect.must_mention", "weight": 0.3},
  {"id": "escalates", "check": "code", "type": "tool_called", "from_case": "expect.tool", "weight": 0.3},
  {"id": "grounded", "check": "judge", "weight": 0.4, "material": "input+context+output",
   "question": "Is every policy statement in the OUTPUT supported by the RETRIEVED CONTEXT?",
   "pass": "each policy claim appears in the context", "fail": "any claim is absent from or contradicts the context",
   "examples": {"pass": ["..."], "fail": ["..."]}}
 ]}
```

Code check types: `contains`, `not_contains`, `regex`, `not_regex`, `equals`, `json_valid`,
`json_keys`, `tool_called`, `tool_not_called`, `max_turns`, `max_latency_ms`, `max_cost_usd`,
`state_equals`, `retrieval_hit`, and `command` (your own grader).

- `from_case` reads an item's expected value from the case. If the case doesn't have that field,
  the item is n/a for that case.
- `critical` fails the trial whatever the score.

## The judge

The judge always comes from a **different model family** than the feature it grades: an OpenAI
feature is graded by a Gemini or Claude judge, and so on. Set `judge.provider` and `judge.model`
in `eval.config.json`, or the `EVAL_JUDGE_PROVIDER` and `EVAL_JUDGE_MODEL` environment variables.
API keys come from the environment only.

If no other family is available, set `"allow_same_family": true` and choose a **different model**.
That fallback is recorded in every result. The same model never grades itself.

The judge model, prompt version and rubric version are stamped on every score.

## Budget

Each run is capped at **$15** by default (`budget.max_usd_per_run`). The cap counts calls to the
feature and to the judge.

- When the estimate or the actual spend goes over the cap, the run asks before continuing.
- When nobody can be asked (CI, or an agent running it), the run stops with exit code 3 and keeps
  partial results.
- Calls with no price set (`price_per_mtok`) are counted and reported, not ignored.
