#!/usr/bin/env python3
"""se-harness eval runner.  See evals/README.md.

  run-evals.sh                         Layer 1 (offline, free)
  run-evals.sh --layer 2               Layer 2 (model-backed, single-agent artifacts)
  run-evals.sh --layer 3               Layer 3 (headless /harness-goal end to end)
  run-evals.sh --layer all --compare   everything, diffed against committed baselines
  run-evals.sh fixtures [--force]      (re)build the pinned source snapshots
"""
from __future__ import annotations

import argparse
import json
import os
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "lib"))

from common import (BASELINES_DIR, DATASETS_DIR, PLUGIN_DIR, REPO_ROOT, RESULTS_DIR, RUBRICS_DIR,  # noqa: E402
                    CaseResult, load_jsonl)
from evalkit import judge as ejudge, stats, versions  # noqa: E402
from evalkit.budget import BUDGET_EXIT, DEFAULT_CAP_USD, Budget, BudgetExceeded  # noqa: E402

LAYER1_FILES = ["l1_gates.jsonl", "l1_contracts.jsonl", "l1_hooks.jsonl", "l1_scaffold.jsonl",
                "l1_grader_selftests.jsonl", "l1_pipeline.jsonl", "l1_evalkit.jsonl", "l1_project_evals.jsonl"]
# these select a stand-in CLI / scripted judge through process environment, so they can't share a process
SEQUENTIAL_KINDS = {"pipeline_selftest", "evalkit_selftest", "project_eval"}
LAYER2_FILE = "l2_artifacts.jsonl"
LAYER3_FILE = "l3_goal_loop.jsonl"

SYMBOL = {"pass": "PASS ", "fail": "FAIL ", "xfail": "xfail", "xpass": "XPASS", "error": "ERROR", "skip": "skip "}


def select(cases: list[dict], args) -> list[dict]:
    out = cases
    if args.suite:
        out = [c for c in out if {c.get("suite"), c.get("kind"), c["id"].split("/")[0]} & set(args.suite)]
    if args.case:
        out = [c for c in out if any(s in c["id"] for s in args.case)]
    return out


def run_layer1(args) -> list[CaseResult]:
    import l1
    cases: list[dict] = []
    for f in LAYER1_FILES:
        p = DATASETS_DIR / f
        if p.exists():
            cases += load_jsonl(p)
    cases = select(cases, args)
    if not cases:
        return []
    t0 = time.time()
    par = [c for c in cases if c.get("kind") not in SEQUENTIAL_KINDS]
    seq = [c for c in cases if c.get("kind") in SEQUENTIAL_KINDS]
    with ThreadPoolExecutor(max_workers=args.jobs) as ex:
        results = list(ex.map(l1.run_case, par))
    results += [l1.run_case(c) for c in seq]
    print(f"  layer 1: {len(results)} cases in {time.time() - t0:.1f}s")
    return results


def run_layer(n: int, args) -> list[CaseResult]:
    import l23
    f = DATASETS_DIR / (LAYER2_FILE if n == 2 else LAYER3_FILE)
    cases = select(load_jsonl(f), args) if f.exists() else []
    return l23.run_cases(n, cases, args) if cases else []


# ----------------------------------------------------------------------------- reporting

def report(results: list[CaseResult], verbose: bool) -> None:
    by_status: dict[str, int] = {}
    for r in results:
        by_status[r.status] = by_status.get(r.status, 0) + 1
    print()
    for r in results:
        show = r.status in ("fail", "error", "xpass") or verbose
        if r.status == "xfail" and not verbose:
            continue
        if not show and r.status == "pass":
            continue
        sc = f" score={r.score:.2f}" if r.score is not None else ""
        if r.k:
            sc += f" pass^{r.k}={r.pass_hat_k:.2f} pass@{r.k}={r.pass_at_k:.2f} ({r.passes}/{r.k} trials)"
        print(f"  {SYMBOL[r.status]} {r.id}{sc}")
        if r.suspect:
            print("         SUSPECT: failed every trial - read results/transcripts before blaming the agent")
        for item in r.review[:3]:
            print(f"         needs human review: {item}")
        if r.status in ("fail", "error"):
            for c in r.failed_checks[:6]:
                print(f"         - {c.name}: {c.detail[:160]}")
        if r.status == "xpass":
            print(f"         known_gap now passes - remove the flag: {r.known_gap[:140]}")
        if r.status == "xfail" and verbose:
            print(f"         known gap: {r.known_gap[:140]}")
    gaps = [r for r in results if r.status == "xfail"]
    if gaps and not verbose:
        print(f"\n  {len(gaps)} known gaps (xfail) hidden - rerun with -v to list them")
    model = [r for r in results if r.k]
    if model:
        crit_all = sum(1 for r in model if r.status == "pass")
        lo, hi = stats.wilson(crit_all, len(model))
        print(f"\n  model-backed: {crit_all}/{len(model)} cases pass (95% CI {lo:.0%}-{hi:.0%}); "
              f"{sum(len(r.review) for r in model)} judge 'unknown' verdicts await review; "
              f"{sum(r.suspect for r in model)} suspect tasks")
    total_cost = sum(r.cost_usd for r in results)
    parts = [f"{by_status.get(k, 0)} {k}" for k in ("pass", "fail", "error", "xfail", "xpass", "skip") if by_status.get(k)]
    print(f"\n  {len(results)} cases: " + ", ".join(parts) + (f"   (model spend ${total_cost:.2f})" if total_cost else ""))


def compare_baseline(results: list[CaseResult], layer_key: str, tol: float, meta: dict) -> list[str]:
    """regression:* lines fail the run; note:* lines are printed only."""
    path = BASELINES_DIR / f"{layer_key}.json"
    if not path.exists():
        return [f"note: no baseline at {path.name} - run with --update-baseline once you trust the numbers"]
    base = json.loads(path.read_text(encoding="utf-8"))
    problems = []
    bmeta = base.get("_meta") or {}
    for d in versions.diff(bmeta.get("versions") or {}, meta.get("versions") or {}):
        problems.append(f"note: not like-for-like vs baseline ({d}) - score changes may come from this")
    b_to_f = f_to_p = 0
    for r in results:
        b = base.get(r.id)
        if b is None or r.status == "skip":
            continue
        was, now = b["status"] == "pass", r.status == "pass"
        b_to_f += was and not now
        f_to_p += (not was) and now
        if was and not now:
            problems.append(f"regression: {r.id} was pass, now {r.status}")
        if b.get("score") is not None and r.score is not None and r.score < b["score"] - tol:
            problems.append(f"regression: {r.id} score {b['score']:.2f} -> {r.score:.2f} (tol {tol})")
        bm, rm = b.get("metrics") or {}, r.metrics or {}
        for key in ("turns", "cost_usd"):
            if bm.get(key) and rm.get(key) and rm[key] > 1.5 * bm[key]:
                problems.append(f"note: {r.id} {key} {bm[key]} -> {rm[key]} (>1.5x baseline)")
    if b_to_f or f_to_p:
        p = stats.mcnemar_exact(b_to_f, f_to_p)
        verdict = "a real change" if p < 0.05 else "within noise for this many cases"
        problems.append(f"note: McNemar exact p={p:.3f} on {b_to_f} pass->fail vs {f_to_p} fail->pass: {verdict}")
    return problems


def write_baseline(results: list[CaseResult], layer_key: str, meta: dict) -> None:
    """Merge into the existing baseline: skipped cases (missing fixture, budget stop) keep their old entry."""
    BASELINES_DIR.mkdir(exist_ok=True)
    path = BASELINES_DIR / f"{layer_key}.json"
    data = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}
    kept = 0
    for r in results:
        if r.status == "skip":
            kept += r.id in data
            continue
        entry = {"status": r.status, "score": r.score}
        if r.k:
            entry.update({"pass_hat_k": r.pass_hat_k, "k": r.k, "metrics": r.metrics})
        data[r.id] = entry
    data["_meta"] = {"versions": meta.get("versions", {}), "updated": meta.get("started", "")}
    path.write_text(json.dumps(data, indent=1, sort_keys=True) + "\n", encoding="utf-8")
    n = len([k for k in data if not k.startswith("_")])
    print(f"  baseline written: baselines/{layer_key}.json ({n} cases{f', {kept} skipped kept as before' if kept else ''})")


# ----------------------------------------------------------------------------- judge + versions

def needs_judge(layers: list[int], args) -> bool:
    if args.no_judge or args.dry_run:
        return False
    for n in layers:
        if n == 1:
            continue
        f = DATASETS_DIR / (LAYER2_FILE if n == 2 else LAYER3_FILE)
        if f.exists() and any(c.get("judge") or c.get("rubric") for c in select(load_jsonl(f), args)):
            return True
    return False


def run_versions(args) -> dict:
    v = versions.git_state(REPO_ROOT)
    v["plugin_hash"] = versions.tree_hash(PLUGIN_DIR, ["agents/*.md", "commands/*.md", "skills/*/SKILL.md",
                                                      "scripts/*.sh", "templates/**/*", "hooks/*.json"])
    v["agent_model"] = args.model or "cli-default"
    rub = {}
    for f in sorted(RUBRICS_DIR.glob("*.json")):
        try:
            d = json.loads(f.read_text(encoding="utf-8"))
            rub[d["id"]] = d["version"]
        except (OSError, ValueError, KeyError):
            pass
    v["rubrics"] = rub
    if getattr(args, "judge_cfg", None) is not None:
        v.update(args.judge_cfg.stamp())
        v["judge_independence"] = args.judge_independence
    return v


def main() -> int:
    ap = argparse.ArgumentParser(prog="run-evals")
    ap.add_argument("command", nargs="?", default="run", choices=["run", "fixtures"])
    ap.add_argument("--layer", default="1", help="1, 2, 3 or all (default 1)")
    ap.add_argument("--suite", action="append", help="only this suite (repeatable)")
    ap.add_argument("--case", action="append", help="only cases whose id contains this (repeatable)")
    ap.add_argument("--samples", type=int, default=3, help="runs per model-backed case (default 3)")
    ap.add_argument("--model", default=None, help="model alias/name for the agent under test")
    ap.add_argument("--judge-provider", default=None,
                    help="judge provider: openai | azure-openai | openai-compatible | gemini | anthropic | claude-cli | "
                         "command (default: $EVAL_JUDGE_PROVIDER). Must be a different model family than the agent "
                         "(Claude) unless --allow-same-family-judge")
    ap.add_argument("--judge-model", default=None, help="judge model (default: $EVAL_JUDGE_MODEL)")
    ap.add_argument("--judge-family", default=None, help="judge model family when the provider/model name doesn't say")
    ap.add_argument("--judge-base-url", default=None, help="judge endpoint (azure-openai, openai-compatible)")
    ap.add_argument("--allow-same-family-judge", action="store_true",
                    help="fallback when no other model family is available: a Claude judge, but a DIFFERENT model "
                         "than --model (recorded in the results as same-family-different-model)")
    ap.add_argument("--budget", type=float, default=2.0, help="max USD per model-backed agent run (default 2.0)")
    ap.add_argument("--budget-cap", type=float, default=DEFAULT_CAP_USD,
                    help=f"max USD for this whole invocation, agent + judge (default {DEFAULT_CAP_USD:g}); asks before "
                         "going over, stops (exit 3, partial results kept) when nobody can be asked")
    ap.add_argument("--yes-over-budget", action="store_true", help="don't ask when the cap is reached; keep going")
    ap.add_argument("--resume", default=None, help="results file of a stopped run: skip the cases it already finished")
    ap.add_argument("--max-turns", type=int, default=40)
    ap.add_argument("--jobs", type=int, default=8, help="parallel layer-1 cases")
    ap.add_argument("--dry-run", action="store_true", help="layers 2/3: build the fixture and print the command; no model call")
    ap.add_argument("--no-judge", action="store_true", help="skip LLM-judge questions (programmatic checks only)")
    ap.add_argument("--keep", action="store_true", help="keep the sandbox directories for inspection")
    ap.add_argument("--compare", action="store_true", help="fail on regression against baselines/")
    ap.add_argument("--tolerance", type=float, default=0.10, help="allowed score drop vs baseline")
    ap.add_argument("--update-baseline", action="store_true")
    ap.add_argument("-v", "--verbose", action="store_true")
    ap.add_argument("--force", action="store_true")
    ap.add_argument("--skip-missing-fixtures", action="store_true",
                    help="layer 1: report cases whose fixture snapshot isn't built as skip instead of "
                         "aborting (CI, where the private fixture source repos aren't checked out)")
    args = ap.parse_args()
    if args.skip_missing_fixtures:
        os.environ["EVAL_SKIP_MISSING_FIXTURES"] = "1"

    if args.command == "fixtures":
        sys.argv = [sys.argv[0]] + (["--force"] if args.force else [])
        sys.path.insert(0, str(Path(__file__).resolve().parent / "fixtures"))
        import make
        make.main()
        return 0

    layers = [1, 2, 3] if args.layer == "all" else [int(args.layer)]
    started = datetime.now()

    # --- judge: a different model family than the agent under test (Claude), or an explicit fallback
    args.judge_cfg, args.judge_independence = None, ""
    if needs_judge(layers, args):
        cfg = ejudge.JudgeConfig.from_env(args.judge_provider, args.judge_model, family=args.judge_family,
                                          base_url=args.judge_base_url)
        ind = ejudge.independence(cfg, "anthropic", args.model, args.allow_same_family_judge)
        if not ind.ok:
            print("ERROR: judge items selected but the judge is not usable: " + ind.message)
            return 2
        if ind.status != "independent":
            print("  " + ind.message)
        args.judge_cfg, args.judge_independence = cfg, ind.status

    args.budget_tracker = Budget(args.budget_cap, yes=args.yes_over_budget)
    args.budget_stopped = ""
    prior: list[dict] = []
    args.done_ids = set()
    if args.resume:
        data = json.loads(Path(args.resume).read_text(encoding="utf-8"))
        prior = [r for r in (data.get("results") if isinstance(data, dict) else data)
                 if r.get("status") not in ("skip", "error")]
        args.done_ids = {r["id"] for r in prior}
        print(f"  resuming: {len(args.done_ids)} finished cases kept from {args.resume}")

    meta = {"started": started.isoformat(timespec="seconds"), "versions": run_versions(args)}
    exit_code = 0
    all_results: list[CaseResult] = []
    for n in layers:
        print(f"== Layer {n} ==")
        try:
            results = run_layer1(args) if n == 1 else run_layer(n, args)
        except BudgetExceeded as e:                 # refused at preflight
            print(f"  !! {e}")
            args.budget_stopped = str(e)
            results = []
        all_results += results
        report(results, args.verbose)
        key = f"layer{n}"
        if args.update_baseline and results and not args.dry_run and not args.budget_stopped:
            write_baseline(results, key, meta)
        if args.compare and results and not args.dry_run:
            for p in compare_baseline(results, key, args.tolerance, meta):
                print("  !!" if p.startswith("regression") else "  ..", p)
                if p.startswith("regression"):
                    exit_code = 1
        if any(r.status in ("fail", "error", "xpass") for r in results):
            exit_code = 1
        if args.budget_stopped:
            break

    if (all_results or prior) and not args.dry_run:
        RESULTS_DIR.mkdir(exist_ok=True)
        out = RESULTS_DIR / f"run-{started:%Y%m%d-%H%M%S}.json"
        meta["budget"] = args.budget_tracker.summary()
        meta["budget_stopped"] = args.budget_stopped
        out.write_text(json.dumps({"meta": meta, "results": prior + [r.to_json() for r in all_results]}, indent=1)
                       + "\n", encoding="utf-8")
        print(f"\n  results: {out}")
        if args.budget_tracker.spent or args.budget_tracker.unpriced_calls:
            b = args.budget_tracker.summary()
            print(f"  spend: ${b['spent_usd']:.2f} of cap ${b['cap_usd'] or 0:.2f}"
                  + (f"; {b['unpriced_calls']} judge calls unpriced (set EVAL_JUDGE_PRICE_IN/OUT)" if b["unpriced_calls"] else ""))
        if args.budget_stopped:
            print(f"  STOPPED at the budget cap. Continue later with: bash evals/run-evals.sh <same options> "
                  f"--resume {out.as_posix()}  (raise the cap with --budget-cap N)")
            return BUDGET_EXIT
    return exit_code


if __name__ == "__main__":
    sys.exit(main())
