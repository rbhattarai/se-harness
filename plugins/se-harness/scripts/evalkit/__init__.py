"""evalkit: the eval engine shared by se-harness's own evals (repo `evals/`) and the AI evals the
harness sets up inside a project (`eval-run.sh`, `/harness-eval`, `/harness-eval-improve`).

Standard library only, Python >= 3.10. Modules:
  judge     LLM-as-judge: one criterion per call, reasoning before verdict, pass|fail|unknown,
            pluggable providers, judge-independence (model family) policy
  stats     pass@k, pass^k, McNemar exact test, Wilson interval
  budget    a spend cap that asks before going over (and stops when nobody can be asked)
  versions  what produced a score: git SHA, content hashes, models, rubric versions
  project   the project-side runner behind eval-run.sh
"""
__all__ = ["judge", "stats", "budget", "versions"]
