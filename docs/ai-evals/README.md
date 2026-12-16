# AI evals in se-harness

se-harness has AI evals in two places. The two share one engine but are aimed at different people.

| | (a) Evals of the harness | (b) Evals in projects the harness sets up |
|---|---|---|
| What is tested | se-harness itself: its agents, skills, `/harness-goal` and the hook scripts that gate them | The project's own AI features (a chatbot, RAG answer, classifier, agent), plus a check that the installed harness still protects the repo |
| Who runs it | se-harness maintainers and contributors | The project team, through `/harness-eval` |
| Where it lives | `evals/` in this repo | `evals/` (or `.harness/evals/`) in the project, created by `/harness-bootstrap` |
| Entry point | `bash evals/run-evals.sh` | `/harness-eval`, `/harness-eval-improve`, `scripts/eval-run.sh` |
| Guide | [harness-evals.md](harness-evals.md) | [project-evals.md](project-evals.md) |

## The shared engine: `evalkit`

`plugins/se-harness/scripts/evalkit/` is a Python package that uses the standard library only, so
it runs anywhere Python 3.10+ runs and needs no `pip install`. Both scopes use it:

| Module | What it does |
|---|---|
| `stats.py` | pass@k and pass^k (unbiased estimators), exact McNemar test for paired before/after runs, Wilson intervals, judge TPR/TNR |
| `judge.py` | LLM-as-judge: one call per rubric item, reasoning before the verdict, `pass` / `fail` / `unknown`. It also enforces the judge-family rule and talks to the providers (OpenAI, Azure OpenAI, OpenAI-compatible, Gemini, Anthropic, `claude` CLI, custom command, fake) |
| `budget.py` | The cost cap: a preflight estimate, a check before every call, and an ask-or-stop decision when the cap is reached |
| `versions.py` | Stamps every result with what produced it: git SHA and dirty flag, plugin hash, model, judge, prompt and rubric versions |
| `project.py` | The project runner behind `eval-run.sh` (scope b) |

## Decisions that apply to both scopes

1. **The judge is a different model family from the model it grades.** A model grading its own
   family's output is biased towards it.
   - The runner refuses a same-family judge unless the user opts in.
   - If no other family is available, the user is asked to use a *different model* of the same
     family. That choice is recorded, and the report says "same-family judge".
   - A model never grades itself, even with the opt-in.
2. **Budget: $15 per run by default.** This covers the model under test and the judge together.
   - The runner estimates the cost before starting.
   - When the cap is reached on a terminal, it asks whether to continue (which raises the cap by
     one step) or stop.
   - With no terminal (CI, or an agent with `EVAL_NONINTERACTIVE=1`), it stops with exit code 3
     and keeps the partial results, and `--resume` continues the run later.
   - Details and limits: [project-evals.md#budget](project-evals.md#budget).
3. **Grade the outcome, not the path.**
   - Use code checks wherever they can decide.
   - Use the judge only for what code cannot check, one criterion per call, with PASS/FAIL
     definitions.
   - `unknown` goes to a human. A judge error never counts as a pass.
4. **Measure the noise.**
   - Each case runs k times (k=3 by default) and is reported as pass^k.
   - A case that fails every trial is flagged *suspect*: check the task and the grader before
     blaming the model.
   - Before/after comparisons use McNemar.
5. **Humans approve what defines "good".** Rubric changes and `/harness-eval-improve` candidates
   need a recorded human approval. This is the same mechanism as REQ approval:
   - an approval file under `.harness/approvals/`
   - a gate that blocks push/PR while it is missing or stale
   - a hook that stops an agent from writing one
6. **Every project gets harness-check, AI or not.** It is a free, deterministic check that the
   installed hooks still block what they should. Product evals are recommended when the project
   has AI features and offered otherwise.

## Reading order

- Maintainer changing a prompt, agent, skill or hook in se-harness: [harness-evals.md](harness-evals.md).
- Team using se-harness on a product with AI features: [project-evals.md](project-evals.md).
- Status and backlog of the harness evals: [../evals-plan.md](../evals-plan.md).
