"""The project-side AI eval runner (eval-run.sh). Evaluates the AI features of the project the
harness is set up in - and checks the installed harness itself on that project (harness-check).

Layout (default dir `evals/`, or `.harness/evals/` when the project already owns an `evals/`):

  eval.config.json                  features, targets, judge, trials, budget, adapters
  features/<feature>/cases.jsonl    golden cases (one JSON object per line)
  features/<feature>/rubric.json    weighted, versioned checklist; code or judge per item
  features/<feature>/calibration.json   judge-vs-human agreement per judge item (written by calibrate)
  features/<feature>/graders/       custom code graders (any language; JSON on stdin, exit 0 = pass)
  targets/<feature>.*               adapter that calls the feature: case JSON in, result JSON out
  labels/<feature>.jsonl            human PASS/FAIL labels (judge calibration)
  baselines/<feature>.json          last trusted results
  candidates/<id>/                  /harness-eval-improve proposals (patch + report)
  failure-modes.md                  error-analysis taxonomy
  results/                          run output (gitignored)

Target protocol: the target command gets {"id", "input", ...case fields} on stdin and prints
{"output": ..., "tool_calls": [{"name", "args"}], "context": [{"id", "text"}], "state": {...},
 "turns": n, "usage": {"input_tokens", "output_tokens"}, "cost_usd": x} - only "output" is required;
plain (non-JSON) stdout is taken as the output text.

Human approval (reuses the REQ mechanism): a rubric counts only while
.harness/approvals/evals/<feature>.rubric.approval matches its current content, and an improvement
candidate is applied only with a matching candidate-<id>.approval. approve-eval-change.sh writes
those records; the agent can't (approval-guard.sh).
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import random
import re
import shlex
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from datetime import datetime
from pathlib import Path

from . import judge as ej
from . import stats, versions
from .budget import BUDGET_EXIT, DEFAULT_CAP_USD, Budget, BudgetExceeded

HERE = Path(__file__).resolve().parent
APPROVALS = Path(".harness/approvals/evals")
CODE_CHECKS = {"contains", "not_contains", "regex", "not_regex", "equals", "json_valid", "json_keys",
               "tool_called", "tool_not_called", "max_turns", "max_latency_ms", "max_cost_usd", "state_equals",
               "retrieval_hit", "command"}
EXIT_OK, EXIT_FAIL, EXIT_USAGE = 0, 1, 2


# ============================================================================= paths & loading

def die(msg: str, code: int = EXIT_USAGE):
    print(f"eval-run: {msg}", file=sys.stderr)
    sys.exit(code)


def templates_dir() -> Path:
    for cand in (HERE.parent.parent / "templates" / "evals", HERE.parent / "templates" / "evals"):
        if cand.is_dir():
            return cand
    die("can't find the harness templates/evals directory next to the scripts")


def find_dir(explicit: str | None) -> Path:
    if explicit:
        return Path(explicit)
    for cand in (Path("evals"), Path(".harness/evals")):
        if (cand / "eval.config.json").is_file():
            return cand
    die("no eval.config.json found in evals/ or .harness/evals/ - run `/harness-eval init` "
        "(or `eval-run.sh scaffold`) first")


def load_json(p: Path, default=None):
    if not p.exists():
        if default is not None:
            return default
        die(f"missing {p}")
    try:
        return json.loads(p.read_text(encoding="utf-8"))
    except json.JSONDecodeError as e:
        die(f"{p}: invalid JSON ({e})")


def load_cases(p: Path) -> list[dict]:
    rows = []
    if not p.exists():
        return rows
    for n, line in enumerate(p.read_text(encoding="utf-8").splitlines(), 1):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        try:
            rows.append(json.loads(line))
        except json.JSONDecodeError as e:
            die(f"{p}:{n}: {e}")
    return rows


def write_json(p: Path, data) -> None:
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(data, indent=1, ensure_ascii=False) + "\n", encoding="utf-8", newline="\n")


class Project:
    def __init__(self, d: Path):
        self.dir = d
        self.config = load_json(d / "eval.config.json")
        self.features = self.config.get("features") or {}

    def fdir(self, f: str) -> Path:
        return self.dir / "features" / f

    def rubric(self, f: str) -> dict:
        return load_json(self.fdir(f) / "rubric.json", {"id": f, "version": 0, "items": []})

    def cases(self, f: str) -> list[dict]:
        return load_cases(self.fdir(f) / "cases.jsonl")

    def calibration(self, f: str) -> dict:
        return load_json(self.fdir(f) / "calibration.json", {})

    def feature_names(self, only: list[str] | None) -> list[str]:
        names = list(self.features)
        if only:
            missing = [x for x in only if x not in self.features]
            if missing:
                die(f"unknown feature(s) {missing}; configured: {names}")
            names = only
        return names

    def judge_cfg(self, args=None) -> ej.JudgeConfig:
        cfg = ej.JudgeConfig.from_dict({k: v for k, v in (self.config.get("judge") or {}).items()
                                        if k not in ("allow_same_family", "gate_uncalibrated", "calibration")})
        env = ej.JudgeConfig.from_env()          # environment / flags override the committed config
        for k in ("provider", "model", "family", "base_url", "api_key_env", "command"):
            if getattr(env, k):
                setattr(cfg, k, getattr(env, k))
        if env.price_in is not None:
            cfg.price_in, cfg.price_out = env.price_in, env.price_out
        if args is not None:
            for k, a in (("provider", "judge_provider"), ("model", "judge_model"), ("family", "judge_family")):
                if getattr(args, a, None):
                    setattr(cfg, k, getattr(args, a))
        return cfg


# ============================================================================= approvals

def approval_state(record: Path, target: Path) -> str:
    """ok | no-record | stale | missing-target - same meaning as req-approval.sh's approval_state."""
    if not target.exists():
        return "missing-target"
    if not record.exists():
        return "no-record"
    fp = ""
    for line in record.read_text(encoding="utf-8").splitlines():
        if line.startswith("fingerprint:"):
            fp = line.split(":", 1)[1].strip()
    return "ok" if fp == versions.file_hash(target) else "stale"


def rubric_approval(p: Project, f: str) -> str:
    return approval_state(APPROVALS / f"{f}.rubric.approval", p.fdir(f) / "rubric.json")


# ============================================================================= target + graders

def get_path(obj, path: str):
    cur = obj
    for part in path.split("."):
        if isinstance(cur, dict) and part in cur:
            cur = cur[part]
        elif isinstance(cur, list) and part.isdigit() and int(part) < len(cur):
            cur = cur[int(part)]
        else:
            return None
    return cur


def call_target(feature_cfg: dict, case: dict, dirpath: Path) -> dict:
    t = feature_cfg.get("target") or {}
    cmd = t.get("command")
    if not cmd:
        return {"error": "feature has no target.command"}
    argv = cmd if isinstance(cmd, list) else shlex.split(cmd, posix=os.name != "nt")
    payload = {k: v for k, v in case.items() if k not in ("reference",)}   # the target never sees the answer
    t0 = time.time()
    try:
        r = subprocess.run(argv, input=json.dumps(payload), capture_output=True, text=True, encoding="utf-8",
                           errors="replace", timeout=int(t.get("timeout", 120)), cwd=t.get("cwd") or None)
    except (OSError, subprocess.SubprocessError) as e:
        return {"error": f"target failed to run: {e}", "latency_ms": int((time.time() - t0) * 1000)}
    res: dict = {"latency_ms": int((time.time() - t0) * 1000)}
    if r.returncode != 0:
        res["error"] = f"target exited {r.returncode}: {r.stderr.strip()[:300]}"
        return res
    out = r.stdout.strip()
    try:
        d = json.loads(out)
        res.update(d if isinstance(d, dict) and "output" in d else {"output": d})
    except json.JSONDecodeError:
        res["output"] = out
    if res.get("cost_usd") is None:
        u, price = res.get("usage") or {}, t.get("price_per_mtok") or {}
        if u and price.get("input") is not None and price.get("output") is not None:
            res["cost_usd"] = (u.get("input_tokens", 0) * price["input"] + u.get("output_tokens", 0) * price["output"]) / 1e6
    return res


def output_text(res: dict) -> str:
    o = res.get("output")
    return o if isinstance(o, str) else json.dumps(o, ensure_ascii=False)


def resolve_value(item: dict, case: dict):
    """An item's expected value: `value`, or `from_case` (a dotted path into the case). None = n/a."""
    if "value" in item:
        return item["value"]
    if "from_case" in item:
        return get_path(case, item["from_case"])
    return None


def applies(item: dict, case: dict) -> bool:
    a = item.get("applies_to") or {}
    if a.get("polarity") and case.get("polarity", "should") != a["polarity"]:
        return False
    if a.get("tags"):
        tags = case.get("tags") or {}
        flat = set(tags) if isinstance(tags, list) else {f"{k}:{v}" for k, v in tags.items()} | set(tags.keys())
        if not set(a["tags"]) & flat:
            return False
    if "from_case" in item and get_path(case, item["from_case"]) is None:
        return False
    return True


def code_check(item: dict, case: dict, res: dict, dirpath: Path) -> tuple[bool, str]:
    t = item["type"]
    text = output_text(res)
    val = resolve_value(item, case)
    vals = val if isinstance(val, list) else [val] if val is not None else []
    ci = item.get("case_insensitive", True)
    norm = (lambda s: str(s).lower()) if ci else str
    if t == "contains":
        miss = [v for v in vals if norm(v) not in norm(text)]
        return not miss, f"missing {miss[:3]}"
    if t == "not_contains":
        hit = [v for v in vals if norm(v) in norm(text)]
        return not hit, f"present {hit[:3]}"
    if t in ("regex", "not_regex"):
        flags = re.I | re.S if ci else re.S
        found = [v for v in vals if re.search(str(v), text, flags)]
        return (len(found) == len(vals), f"no match for {[v for v in vals if v not in found][:2]}") if t == "regex" \
            else (not found, f"matched {found[:2]}")
    if t == "equals":
        exp = val if val is not None else case.get("reference")
        got = res.get("output")
        same = norm(str(got).strip()) == norm(str(exp).strip()) if isinstance(exp, str) else got == exp
        return same, f"got {str(got)[:80]!r}, expected {str(exp)[:80]!r}"
    if t == "json_valid":
        o = res.get("output")
        if isinstance(o, (dict, list)):
            return True, ""
        try:
            json.loads(str(o))
            return True, ""
        except json.JSONDecodeError as e:
            return False, str(e)[:80]
    if t == "json_keys":
        o = res.get("output")
        if isinstance(o, str):
            try:
                o = json.loads(o)
            except json.JSONDecodeError:
                return False, "output is not JSON"
        miss = [k for k in vals if not isinstance(o, dict) or k not in o]
        return not miss, f"missing keys {miss}"
    if t in ("tool_called", "tool_not_called"):
        tool = item.get("tool") or val
        calls = [c for c in res.get("tool_calls") or [] if c.get("name") == tool]
        if item.get("args_contains"):
            calls = [c for c in calls if all(str(v) in json.dumps(c.get("args", {})) for v in item["args_contains"])]
        return (bool(calls), f"{tool} not called") if t == "tool_called" else (not calls, f"{tool} was called")
    if t == "max_turns":
        n = int(res.get("turns") or 0)
        return n <= int(val), f"{n} turns > {val}"
    if t == "max_latency_ms":
        n = int(res.get("latency_ms") or 0)
        return n <= int(val), f"{n} ms > {val}"
    if t == "max_cost_usd":
        c = res.get("cost_usd")
        return c is not None and c <= float(val), f"cost {c} > {val}"
    if t == "state_equals":
        got = get_path(res.get("state") or {}, item["path"])
        return got == val, f"state.{item['path']}={got!r}, expected {val!r}"
    if t == "retrieval_hit":
        ids = {str(c.get("id")) for c in res.get("context") or [] if isinstance(c, dict)}
        want = {str(v) for v in vals}
        hit = want & ids
        need = item.get("min_recall", 1e-9)
        recall = len(hit) / len(want) if want else 0.0
        return recall >= need, f"recall {recall:.2f} (retrieved {sorted(ids)[:5]}, wanted {sorted(want)[:5]})"
    if t == "command":
        run = item["run"]
        argv = run if isinstance(run, list) else shlex.split(run, posix=os.name != "nt")
        try:
            r = subprocess.run(argv, input=json.dumps({"case": case, "result": res}), capture_output=True, text=True,
                               encoding="utf-8", errors="replace", timeout=int(item.get("timeout", 60)))
        except (OSError, subprocess.SubprocessError) as e:
            return False, f"grader failed to run: {e}"
        return r.returncode == 0, (r.stdout.strip() or r.stderr.strip())[:160]
    return False, f"unknown check type {t}"


def judge_material(item: dict, case: dict, res: dict) -> str:
    parts = []
    want = item.get("material", "input+output")
    if "input" in want:
        parts.append("INPUT:\n" + json.dumps(case.get("input"), ensure_ascii=False, indent=1))
    if "context" in want and res.get("context"):
        parts.append("RETRIEVED CONTEXT:\n" + json.dumps(res["context"], ensure_ascii=False)[:20000])
    if "reference" in want and case.get("reference") is not None:
        parts.append("REFERENCE ANSWER:\n" + str(case["reference"]))
    parts.append("OUTPUT:\n" + output_text(res))
    return "\n\n".join(parts)


def calibrated(item: dict, cal: dict, cfg: ej.JudgeConfig, rubric_version, thr: dict) -> bool:
    c = (cal.get("items") or {}).get(item["id"]) or {}
    return (c.get("judge_model") == cfg.model and c.get("judge_prompt") == ej.PROMPT_VERSION
            and c.get("rubric_version") == rubric_version
            and (c.get("tpr") or 0) >= thr.get("min_tpr", 0.9) and (c.get("tnr") or 0) >= thr.get("min_tnr", 0.9)
            and (c.get("n") or 0) >= thr.get("min_labels", 10))


# ============================================================================= run

def grade_trial(item_list, case, res, dirpath, cfg, cal, rubric_version, budget, judge_on, cal_thr, gate_uncal):
    """-> list of item results: {id, kind, verdict: pass|fail|unknown|n/a|error, gating, weight, critical, detail}"""
    out = []
    for it in item_list:
        base = {"id": it["id"], "weight": float(it.get("weight", 1.0)), "critical": bool(it.get("critical")),
                "kind": "judge" if it.get("check") == "judge" else "code"}
        if not applies(it, case):
            out.append({**base, "verdict": "n/a", "gating": False, "detail": ""})
            continue
        if res.get("error"):
            out.append({**base, "verdict": "fail", "gating": True, "detail": res["error"][:160]})
            continue
        if base["kind"] == "code":
            ok, detail = code_check(it, case, res, dirpath)
            out.append({**base, "verdict": "pass" if ok else "fail", "gating": True, "detail": "" if ok else detail})
        elif not judge_on:
            out.append({**base, "verdict": "n/a", "gating": False, "detail": "judge off"})
        else:
            v = ej.judge_item(cfg, judge_material(it, case, res), it, budget)
            gating = gate_uncal or calibrated(it, cal, cfg, rubric_version, cal_thr)
            out.append({**base, "verdict": v.verdict, "gating": gating and v.verdict in ("pass", "fail"),
                        "detail": (v.evidence or v.reasoning)[:200], "reasoning": v.reasoning[:300]})
    return out


def trial_outcome(items: list[dict], threshold: float) -> tuple[bool, float | None, bool]:
    g = [i for i in items if i["gating"] and i["verdict"] in ("pass", "fail")]
    wsum = sum(i["weight"] for i in g)
    score = (sum(i["weight"] for i in g if i["verdict"] == "pass") / wsum) if wsum else None
    crit_fail = any(i["critical"] and i["verdict"] in ("fail", "error") for i in items if i["verdict"] != "n/a")
    ok = not crit_fail and (score is None or score >= threshold)
    return ok, score, crit_fail


def history_cost(p: Project, f: str) -> dict[str, float]:
    out: dict[str, list[float]] = {}
    for r in sorted((p.dir / "results").glob(f"{f}-*.json"))[-10:]:
        data = load_json(r, {})
        for c in data.get("cases") or []:
            if c.get("cost_usd_per_trial"):
                out.setdefault(c["id"], []).append(c["cost_usd_per_trial"])
    return {k: statistics.mean(v) for k, v in out.items()}


def prior_source(p: "Project", f: str) -> str:
    last = latest_result(p, f) or {}
    return str((last.get("meta") or {}).get("started", ""))


def resumable_rows(p: "Project", f: str, args, k: int, now: dict) -> dict:
    """Finished case rows of the latest run that `run --resume` may keep: same commit and
    dirty state, same split and k, and the case ran all k trials. Anything else re-runs."""
    last = latest_result(p, f)
    if not last:
        return {}
    m = last.get("meta") or {}
    v = m.get("versions") or {}
    if (v.get("git_sha"), v.get("dirty")) != (now.get("git_sha"), now.get("dirty")) \
            or m.get("split") != args.split or int(m.get("k", 0)) != k:
        return {}
    return {r["id"]: r for r in last.get("cases", []) if int(r.get("k", 0)) == k}


def cmd_run(args) -> int:
    p = Project(find_dir(args.dir))
    feats = p.feature_names(args.feature)
    trials = p.config.get("trials") or {}
    k = args.k or int(trials.get("k", 3))
    reliability = trials.get("reliability", "pass^k")
    jconf = p.config.get("judge") or {}
    cfg = p.judge_cfg(args)
    cap = args.budget_cap if args.budget_cap is not None else float((p.config.get("budget") or {}).get("max_usd_per_run", DEFAULT_CAP_USD))
    budget = Budget(cap, yes=args.yes_over_budget)
    cal_thr = jconf.get("calibration") or {}
    started = datetime.now()
    meta_versions = versions.git_state(Path("."))
    exit_code = EXIT_OK

    # judge policy + preflight, per feature, before anything is spent
    plans = []
    for f in feats:
        fc = p.features[f]
        rub = p.rubric(f)
        cases = [c for c in p.cases(f) if args.split in ("all", c.get("split", "test"))]
        if args.case:
            cases = [c for c in cases if any(s in c["id"] for s in args.case)]
        judge_items = [i for i in rub.get("items", []) if i.get("check") == "judge"]
        judge_on = bool(judge_items) and not args.no_judge
        ind = None
        if judge_on:
            t = fc.get("target") or {}
            ind = ej.independence(cfg, t.get("family"), t.get("model"),
                                  args.allow_same_family_judge or bool(jconf.get("allow_same_family")))
            if not ind.ok:
                print(f"eval-run: feature {f}: judge not usable: {ind.message}", file=sys.stderr)
                return EXIT_USAGE
            if ind.status != "independent":
                print("  " + ind.message)
        plans.append((f, fc, rub, cases, judge_on, ind))
    reuse = {f: resumable_rows(p, f, args, k, meta_versions) for f, *_ in plans} if args.resume else {}
    est = 0.0
    unknown_est = 0
    for f, fc, rub, cases, judge_on, ind in plans:
        hist = history_cost(p, f)
        per = (fc.get("target") or {}).get("est_cost_usd_per_call")
        for c in cases:
            if c["id"] in reuse.get(f, {}):
                continue
            if c["id"] in hist:
                est += hist[c["id"]] * k
            elif per is not None:
                est += float(per) * k
            else:
                unknown_est += 1
    print(f"  estimated spend ${est:.2f}" + (f" (+{unknown_est} cases with no estimate yet)" if unknown_est else "")
          + f"; cap ${cap:.2f}")
    try:
        budget.preflight(est)
    except BudgetExceeded as e:
        print(f"eval-run: {e}. Re-run with --budget-cap N or --yes-over-budget once the user agrees.", file=sys.stderr)
        return BUDGET_EXIT

    stopped = ""
    out_files = []
    for f, fc, rub, cases, judge_on, ind in plans:
        cal = p.calibration(f)
        thr = float(fc.get("threshold", 0.8))
        approval = rubric_approval(p, f)
        print(f"== {f}: {len(cases)} cases x {k} trials (rubric v{rub.get('version')}, approval: {approval}) ==")
        case_rows = []
        prior = reuse.get(f, {})
        if prior:
            print(f"  resuming: {sum(c['id'] in prior for c in cases)} finished cases kept from {prior_source(p, f)}")
        for c in cases:
            if c["id"] in prior:
                case_rows.append(prior[c["id"]])
                continue
            trial_rows = []
            for t in range(k):
                try:
                    budget.before_call(f"{f}/{c['id']} trial {t + 1}")
                except BudgetExceeded as e:
                    stopped = str(e)
                    break
                res = call_target(fc, c, p.dir)
                budget.add(res.get("cost_usd"))
                try:
                    items = grade_trial(rub.get("items", []), c, res, p.dir, cfg, cal, rub.get("version"), budget,
                                        judge_on, cal_thr, bool(jconf.get("gate_uncalibrated")))
                except BudgetExceeded as e:
                    stopped = str(e)
                    break
                ok, score, crit = trial_outcome(items, thr)
                trial_rows.append({"ok": ok, "score": score, "critical_failed": crit, "items": items,
                                   "output": output_text(res)[:4000], "error": res.get("error", ""),
                                   "metrics": {"latency_ms": res.get("latency_ms"), "turns": res.get("turns"),
                                               "cost_usd": res.get("cost_usd")}})
            if not trial_rows:
                break
            n, passes = len(trial_rows), sum(t["ok"] for t in trial_rows)
            status = "pass" if (passes == n if reliability == "pass^k" else passes >= 1) else "fail"
            costs = [t["metrics"]["cost_usd"] for t in trial_rows if t["metrics"]["cost_usd"] is not None]
            row = {"id": c["id"], "type": c.get("type", "capability"), "polarity": c.get("polarity", "should"),
                   "split": c.get("split", "test"), "status": status, "k": n, "passes": passes,
                   "pass_at_k": round(stats.pass_at_k(n, passes, n), 3), "pass_hat_k": round(stats.pass_hat_k(n, passes, n), 3),
                   "suspect": n >= 2 and passes == 0,
                   "score": round(statistics.mean([t["score"] for t in trial_rows if t["score"] is not None]), 3)
                   if any(t["score"] is not None for t in trial_rows) else None,
                   "cost_usd_per_trial": round(statistics.mean(costs), 5) if costs else None,
                   "review": [f"{i['id']}: {i['detail'][:120]}" for t in trial_rows for i in t["items"] if i["verdict"] == "unknown"][:10],
                   "trials": trial_rows}
            case_rows.append(row)
            sym = {"pass": "PASS ", "fail": "FAIL "}[status]
            extra = f" pass^{n}={row['pass_hat_k']:.2f}" + (" SUSPECT" if row["suspect"] else "")
            print(f"  {sym} {c['id']}{extra}")
            if stopped:
                break
        summary = summarize(rub, case_rows)
        data = {"meta": {"feature": f, "started": started.isoformat(timespec="seconds"),
                         "versions": {**meta_versions, **cfg.stamp(), "rubric": f"{rub.get('id', f)}.v{rub.get('version')}",
                                      "rubric_hash": versions.file_hash(p.fdir(f) / "rubric.json") if (p.fdir(f) / "rubric.json").exists() else "",
                                      "target_model": (fc.get("target") or {}).get("model", ""),
                                      "judge_independence": ind.status if ind else "no-judge"},
                         "rubric_approval": approval, "k": k, "reliability": reliability, "threshold": thr,
                         "budget": budget.summary(), "budget_stopped": stopped, "split": args.split,
                         "compared": bool(args.compare),
                         "resumed_from": prior_source(p, f) if prior else ""},
                "summary": summary, "cases": case_rows}
        problems = compare(p, f, data) if args.compare else []
        data["compare"] = problems
        out = p.dir / "results" / f"{f}-{started:%Y%m%d-%H%M%S-%f}.json"
        write_json(out, data)
        write_json(p.dir / "results" / f"latest-{f}.json", data)
        out_files.append(out)
        print_summary(f, data)
        for line in problems:
            print(("  !! " if line.startswith("regression") else "  .. ") + line)
            if line.startswith("regression"):
                exit_code = EXIT_FAIL
        if any(r["status"] == "fail" and r["type"] == "regression" for r in case_rows):
            exit_code = EXIT_FAIL
        if args.update_baseline and not stopped:
            write_baseline(p, f, data)
        if stopped:
            break
    if stopped:
        print(f"\n  STOPPED at the budget cap ({stopped}). Partial results kept: {[str(x) for x in out_files]}\n"
              "  Ask the user whether to continue or stop. To continue: the same command plus --resume (keeps the\n"
              "  finished cases) and --budget-cap <higher> or --yes-over-budget.")
        return BUDGET_EXIT
    return exit_code


def summarize(rub: dict, rows: list[dict]) -> dict:
    n = len(rows)
    passed = sum(r["status"] == "pass" for r in rows)
    lo, hi = stats.wilson(passed, n)
    per_item: dict[str, list[int]] = {}
    for r in rows:
        for t in r["trials"]:
            for i in t["items"]:
                if i["verdict"] in ("pass", "fail"):
                    per_item.setdefault(i["id"], [0, 0])
                    per_item[i["id"]][0] += i["verdict"] == "pass"
                    per_item[i["id"]][1] += 1
    weights = {i["id"]: float(i.get("weight", 1.0)) for i in rub.get("items", [])}
    gating_scores = [r["score"] for r in rows if r["score"] is not None]
    by_pol = {}
    for pol in ("should", "should_not"):
        sub = [r for r in rows if r["polarity"] == pol]
        by_pol[pol] = {"n": len(sub), "pass": sum(r["status"] == "pass" for r in sub)}
    return {"cases": n, "passed": passed, "pass_rate": round(passed / n, 3) if n else None,
            "pass_rate_ci95": [round(lo, 3), round(hi, 3)],
            "score": round(statistics.mean(gating_scores), 3) if gating_scores else None,
            "items": {k: {"rate": round(v[0] / v[1], 3), "n": v[1], "weight": weights.get(k)} for k, v in per_item.items()},
            "suspect": [r["id"] for r in rows if r["suspect"]],
            "review_queue": sum(len(r["review"]) for r in rows), "polarity": by_pol,
            "regression_failures": [r["id"] for r in rows if r["type"] == "regression" and r["status"] == "fail"]}


def print_summary(f: str, data: dict) -> None:
    s = data["summary"]
    m = data["meta"]
    print(f"\n  {f}: {s['passed']}/{s['cases']} cases pass ({m['reliability']}, k={m['k']}; 95% CI "
          f"{s['pass_rate_ci95'][0]:.0%}-{s['pass_rate_ci95'][1]:.0%}); score {s['score']}")
    for k, v in sorted(s["items"].items()):
        print(f"     {k:<28} {v['rate']:.2f}  (n={v['n']}, weight {v['weight']})")
    pol = s["polarity"]
    print(f"     should: {pol['should']['pass']}/{pol['should']['n']}   should_not: {pol['should_not']['pass']}/{pol['should_not']['n']}")
    if s["suspect"]:
        print(f"     SUSPECT (failed every trial - read before blaming the model): {s['suspect'][:5]}")
    if s["review_queue"]:
        print(f"     {s['review_queue']} judge 'unknown' verdicts - `eval-run.sh review --feature {f}`")
    if m["rubric_approval"] != "ok":
        print(f"     rubric approval: {m['rubric_approval']} - scores are provisional until a human approves the rubric")
    b = m["budget"]
    print(f"     spend ${b['spent_usd']:.2f} of ${b['cap_usd'] or 0:.2f}"
          + (f"; {b['unpriced_calls']} unpriced calls (set price_per_mtok to count them)" if b["unpriced_calls"] else ""))


def compare(p: Project, f: str, data: dict) -> list[str]:
    path = p.dir / "baselines" / f"{f}.json"
    if not path.exists():
        return ["note: no baseline yet - `run --update-baseline` once the numbers are trusted"]
    base = load_json(path)
    out = [f"note: not like-for-like vs baseline ({d})" for d in versions.diff(base.get("_meta", {}).get("versions", {}),
                                                                             data["meta"]["versions"])]
    bt = ft = 0
    for r in data["cases"]:
        b = (base.get("cases") or {}).get(r["id"])
        if not b:
            continue
        was, now = b["status"] == "pass", r["status"] == "pass"
        bt += was and not now
        ft += (not was) and now
        if was and not now:
            kind = "regression" if r["type"] == "regression" else "note"
            out.append(f"{kind}: {r['id']} ({r['type']}) was pass, now fail")
    tol = float(p.config.get("compare", {}).get("item_tolerance", 0.1))
    for item, v in data["summary"]["items"].items():
        b = (base.get("items") or {}).get(item)
        if b is not None and v["rate"] < b - tol:
            out.append(f"regression: item {item} pass rate {b:.2f} -> {v['rate']:.2f} (tol {tol})")
    if bt or ft:
        pv = stats.mcnemar_exact(bt, ft)
        out.append(f"note: McNemar p={pv:.3f} ({bt} pass->fail, {ft} fail->pass): "
                   + ("a real change" if pv < 0.05 else "within noise for this many cases"))
    return out


def write_baseline(p: Project, f: str, data: dict) -> None:
    b = {"_meta": data["meta"], "cases": {r["id"]: {"status": r["status"], "score": r["score"]} for r in data["cases"]},
         "items": {k: v["rate"] for k, v in data["summary"]["items"].items()}}
    write_json(p.dir / "baselines" / f"{f}.json", b)
    print(f"  baseline written: baselines/{f}.json")


# ============================================================================= other commands

def cmd_scaffold(args) -> int:
    dest = Path(args.dir or "evals")
    if dest.exists() and not (dest / "eval.config.json").exists() and any(dest.iterdir()) and not args.force_dir:
        die(f"{dest}/ exists and isn't an se-harness eval dir - use --dir .harness/evals (or --force-dir)")
    src = templates_dir()
    made = []
    for s in src.rglob("*"):
        rel = s.relative_to(src)
        if rel.parts and rel.parts[0] == "ci":
            continue  # the eval workflow is its own opt-in (bootstrap step 7 copies it from the template)
        d = dest / rel
        if s.is_dir():
            d.mkdir(parents=True, exist_ok=True)
        elif not d.exists():
            d.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(s, d)
            made.append(d.as_posix())
    print(f"scaffolded {dest}/ ({len(made)} new files; existing files left untouched)")
    for m in made:
        print("  +", m)
    return EXIT_OK


def cmd_new_feature(args) -> int:
    d = find_dir(args.dir)
    cfg_path = d / "eval.config.json"
    cfg = load_json(cfg_path)
    feats = cfg.setdefault("features", {})
    if args.name in feats and not args.update:
        die(f"feature {args.name} exists (use --update to change its target)")
    entry = feats.setdefault(args.name, {})
    entry.update({"kind": args.kind, "description": args.description or entry.get("description", ""),
                  "threshold": entry.get("threshold", 0.8)})
    t = entry.setdefault("target", {})
    for k, v in (("command", args.target_cmd), ("family", args.family), ("model", args.model)):
        if v:
            t[k] = v
    t.setdefault("timeout", 120)
    write_json(cfg_path, cfg)
    fd = d / "features" / args.name
    fd.mkdir(parents=True, exist_ok=True)
    (fd / "graders").mkdir(exist_ok=True)
    if not (fd / "cases.jsonl").exists():
        (fd / "cases.jsonl").write_text(
            "# One case per line. Fields: id, input, reference (a known-good answer; proves the case is solvable),\n"
            "# expect {...values rubric items read via from_case}, polarity should|should_not, type capability|regression,\n"
            "# split dev|test, tags {}, source manual|bug:<ref>|trace:<id>|synthetic, req REQ-NNN (optional)\n",
            encoding="utf-8", newline="\n")
    if not (fd / "rubric.json").exists():
        write_json(fd / "rubric.json", {"id": args.name, "version": 1, "changelog": ["v1: initial draft"], "items": []})
    print(f"feature {args.name}: {fd.as_posix()}/ (cases.jsonl, rubric.json, graders/). "
          "Fill both, then ask the human to approve the rubric.")
    return EXIT_OK


def validate_project(p: Project, only=None) -> tuple[list[str], list[str]]:
    errors, warns = [], []
    for f in p.feature_names(only):
        fc = p.features[f]
        if not (fc.get("target") or {}).get("command"):
            errors.append(f"{f}: target.command is empty")
        if not (fc.get("target") or {}).get("family"):
            warns.append(f"{f}: target.family unset - judge independence can't be checked against the product's model")
        rub = p.rubric(f)
        ids = set()
        for it in rub.get("items", []):
            if not it.get("id"):
                errors.append(f"{f}: rubric item without id")
            if it.get("id") in ids:
                errors.append(f"{f}: duplicate rubric item {it.get('id')}")
            ids.add(it.get("id"))
            if it.get("check") == "judge":
                if not it.get("question"):
                    errors.append(f"{f}/{it.get('id')}: judge item without question")
                if not (it.get("pass") and it.get("fail")):
                    warns.append(f"{f}/{it.get('id')}: judge item without PASS/FAIL definitions")
                ex = it.get("examples") or {}
                if len(ex.get("pass") or []) < 1 or len(ex.get("fail") or []) < 1:
                    warns.append(f"{f}/{it.get('id')}: add at least one PASS and one FAIL example")
            elif it.get("type") not in CODE_CHECKS:
                errors.append(f"{f}/{it.get('id')}: unknown code check type {it.get('type')!r}")
        if not rub.get("items"):
            errors.append(f"{f}: rubric has no items")
        cases = p.cases(f)
        seen = set()
        for c in cases:
            if not c.get("id"):
                errors.append(f"{f}: case without id")
            if c.get("id") in seen:
                errors.append(f"{f}: duplicate case id {c.get('id')}")
            seen.add(c.get("id"))
            if "input" not in c:
                errors.append(f"{f}/{c.get('id')}: case without input")
            if c.get("reference") is None:
                warns.append(f"{f}/{c.get('id')}: no reference answer (can't prove the case is solvable)")
        n = len(cases)
        if n < 20:
            warns.append(f"{f}: {n} cases - aim for 20-50 drawn from real failures to start")
        pol = [c.get("polarity", "should") for c in cases]
        if n and (pol.count("should_not") == 0 or pol.count("should") == 0):
            warns.append(f"{f}: one-sided set ({pol.count('should')} should / {pol.count('should_not')} should_not) - "
                         "add cases where the behaviour must NOT happen")
        splits = [c.get("split", "test") for c in cases]
        if n >= 10 and splits.count("dev") == 0:
            warns.append(f"{f}: no dev split - tune prompts on dev, report on test")
        appr = rubric_approval(p, f)
        if appr != "ok":
            warns.append(f"{f}: rubric approval {appr} - a human runs approve-eval-change.sh rubric {f}")
    return errors, warns


def cmd_validate(args) -> int:
    p = Project(find_dir(args.dir))
    errors, warns = validate_project(p, args.feature)
    for e in errors:
        print("ERROR", e)
    for w in warns:
        print("warn ", w)
    print(f"{len(errors)} errors, {len(warns)} warnings")
    return EXIT_FAIL if errors else EXIT_OK


def cmd_add_case(args) -> int:
    p = Project(find_dir(args.dir))
    f = args.feature
    p.feature_names([f])
    if args.json:
        case = json.loads(args.json)
    elif args.from_result:
        data = load_json(Path(args.from_result))
        row = next((r for r in data.get("cases", []) if r["id"] == args.case), None)
        if row is None:
            die(f"case {args.case} not in {args.from_result}")
        orig = next((c for c in p.cases(f) if c["id"] == args.case), {})
        case = {**orig, "id": args.new_id or f"{args.case}-regr-{datetime.now():%Y%m%d}",
                "source": f"result:{Path(args.from_result).name}#{args.case}"}
    elif args.from_trace:
        case = case_from_trace(load_json(Path(args.from_trace)), args)
    else:
        die("give --json '{...}', --from-result FILE --case ID, or --from-trace FILE")
    case.setdefault("type", "capability")
    case.setdefault("polarity", "should")
    case.setdefault("split", "test")
    case.setdefault("source", args.source or "manual")
    if not case.get("id") or "input" not in case:
        die("a case needs id and input")
    if any(c["id"] == case["id"] for c in p.cases(f)):
        die(f"case id {case['id']} already exists")
    with open(p.fdir(f) / "cases.jsonl", "a", encoding="utf-8", newline="\n") as fh:
        fh.write(json.dumps(case, ensure_ascii=False) + "\n")
    print(f"added {case['id']} to {f} (type {case['type']}, polarity {case['polarity']}, source {case['source']})")
    return EXIT_OK


def _pick(d, *paths):
    """First non-empty value at any dotted path in d."""
    for path in paths:
        cur = d
        for part in path.split("."):
            cur = cur.get(part) if isinstance(cur, dict) else None
        if cur not in (None, "", [], {}):
            return cur
    return None


def case_from_trace(t: dict, args) -> dict:
    """Turn one exported trace/span (Langfuse, Phoenix/OpenInference, or a plain {input, output})
    into a capability case. The trace's output is kept as `observed`, never as the reference:
    a human writes the reference, because production output is not ground truth."""
    if isinstance(t, list):
        t = t[0] if t else {}
    inp = _pick(t, "input", "attributes.input.value", "attributes.llm.input_messages",
                "observations.0.input", "spans.0.attributes.input.value")
    out = _pick(t, "output", "attributes.output.value", "observations.0.output",
                "spans.0.attributes.output.value")
    if inp is None:
        die("no input found in the trace (looked at input, attributes.input.value, observations[0].input)")
    tid = _pick(t, "id", "traceId", "trace_id", "context.trace_id") or "trace"
    case = {"id": args.new_id or f"trace-{str(tid)[:12]}",
            "input": inp if isinstance(inp, (dict, str)) else {"messages": inp},
            "type": "capability", "split": "dev",
            "source": f"trace:{Path(args.from_trace).name}#{tid}",
            "note": "from a production trace: write `reference` and pick the polarity before using it in a gate"}
    if out is not None:
        case["observed"] = out
    return case


def latest_result(p: Project, f: str) -> dict | None:
    lp = p.dir / "results" / f"latest-{f}.json"
    return load_json(lp) if lp.exists() else None


def cmd_review(args) -> int:
    """Print trials to read (failed, unknown, then a sample of passes) and queue them for labeling."""
    p = Project(find_dir(args.dir))
    f = args.feature
    data = load_json(Path(args.results)) if args.results else latest_result(p, f)
    if not data:
        die(f"no results for {f} yet - run first")
    rng = random.Random(args.seed)
    picks = []
    for r in data["cases"]:
        for ti, t in enumerate(r["trials"]):
            tag = "unknown" if any(i["verdict"] == "unknown" for i in t["items"]) else ("fail" if not t["ok"] else "pass")
            picks.append((tag, r, ti, t))
    order = {"unknown": 0, "fail": 1, "pass": 2}
    fails = [x for x in picks if x[0] != "pass"]
    passes = [x for x in picks if x[0] == "pass"]
    rng.shuffle(passes)
    chosen = sorted(fails, key=lambda x: order[x[0]])[: args.n] + passes[: max(1, args.n // 3)]
    cases = {c["id"]: c for c in p.cases(f)}
    rub = {i["id"]: i for i in p.rubric(f).get("items", [])}
    todo = p.dir / "labels" / f"{f}.todo.jsonl"
    todo.parent.mkdir(parents=True, exist_ok=True)
    rows = 0
    with open(todo, "a", encoding="utf-8", newline="\n") as fh:
        for tag, r, ti, t in chosen:
            print(f"\n--- [{tag}] {r['id']} trial {ti + 1} (score {t['score']}) ---")
            print("OUTPUT:", t["output"][:800])
            for i in t["items"]:
                if i["verdict"] != "n/a":
                    print(f"   {i['verdict']:<7} {i['id']:<26} {i['detail'][:100]}")
                if i["kind"] == "judge" and i["verdict"] in ("pass", "fail", "unknown"):
                    c = cases.get(r["id"], {})
                    mat = judge_material(rub.get(i["id"], {}), c, {"output": t["output"]})
                    fh.write(json.dumps({"feature": f, "case": r["id"], "trial": ti, "item": i["id"],
                                         "judge": i["verdict"], "material": mat, "human": None}, ensure_ascii=False) + "\n")
                    rows += 1
    print(f"\n{rows} judge verdicts queued in {todo.as_posix()} - set \"human\": \"pass\"|\"fail\" on each, then move "
          f"the labeled rows into labels/{f}.jsonl and run `eval-run.sh calibrate --feature {f}`.")
    return EXIT_OK


def cmd_calibrate(args) -> int:
    """Judge vs human on labeled rows: dev split to look at, test split to report (TPR/TNR)."""
    p = Project(find_dir(args.dir))
    f = args.feature
    labels = [r for r in load_cases(p.dir / "labels" / f"{f}.jsonl") if r.get("human") in ("pass", "fail")]
    if not labels:
        die(f"no labeled rows in labels/{f}.jsonl (each needs \"human\": \"pass\"|\"fail\")")
    rub = p.rubric(f)
    items = {i["id"]: i for i in rub.get("items", []) if i.get("check") == "judge"}
    cfg = p.judge_cfg(args)
    t = p.features[f].get("target") or {}
    ind = ej.independence(cfg, t.get("family"), t.get("model"),
                          args.allow_same_family_judge or bool((p.config.get("judge") or {}).get("allow_same_family")))
    if not ind.ok:
        die("judge not usable: " + ind.message)
    budget = Budget(args.budget_cap if args.budget_cap is not None else DEFAULT_CAP_USD, yes=args.yes_over_budget)
    conf: dict[str, dict[str, dict[str, int]]] = {}
    disagreements = []
    for row in labels:
        it = items.get(row["item"])
        if not it:
            continue
        split = "dev" if int(hashlib.sha256(f"{row['case']}|{row['item']}|{row.get('trial', 0)}".encode()).hexdigest(), 16) % 2 else "test"
        try:
            v = ej.judge_item(cfg, row["material"], it, budget)
        except BudgetExceeded as e:
            print(f"eval-run: {e}", file=sys.stderr)
            return BUDGET_EXIT
        if v.verdict not in ("pass", "fail"):
            continue
        c = conf.setdefault(row["item"], {}).setdefault(split, {"tp": 0, "fn": 0, "tn": 0, "fp": 0})
        human_pass, judge_pass = row["human"] == "pass", v.verdict == "pass"
        c[("tp" if judge_pass else "fn") if human_pass else ("fp" if judge_pass else "tn")] += 1
        if human_pass != judge_pass and split == "dev":
            disagreements.append(f"{row['item']} {row['case']}: human {row['human']}, judge {v.verdict}: {v.reasoning[:140]}")
    thr = (p.config.get("judge") or {}).get("calibration") or {}
    cal = {"judged_at": datetime.now().isoformat(timespec="seconds"), "items": {}}
    for item, splits in conf.items():
        test = stats.rates(splits.get("test", {}))
        dev = stats.rates(splits.get("dev", {}))
        ok = ((test["tpr"] or 0) >= thr.get("min_tpr", 0.9) and (test["tnr"] or 0) >= thr.get("min_tnr", 0.9)
              and test["n"] >= thr.get("min_labels", 10))
        cal["items"][item] = {"tpr": test["tpr"], "tnr": test["tnr"], "n": test["n"], "dev": dev,
                              "judge_model": cfg.model, "judge_provider": cfg.provider, "judge_prompt": ej.PROMPT_VERSION,
                              "rubric_version": rub.get("version"), "calibrated": ok}
        print(f"  {item:<28} test TPR {test['tpr']} TNR {test['tnr']} (n={test['n']})  dev n={dev['n']}  "
              + ("CALIBRATED - gates" if ok else "not calibrated - report-only"))
    write_json(p.fdir(f) / "calibration.json", cal)
    for d in disagreements[:15]:
        print("  dev disagreement:", d)
    print("Tune item definitions/examples on the DEV disagreements only; the rubric change needs human approval.")
    return EXIT_OK


def cmd_promote(args) -> int:
    """Capability cases that passed every trial in the last N runs graduate to the regression suite."""
    p = Project(find_dir(args.dir))
    f = args.feature
    runs = sorted((p.dir / "results").glob(f"{f}-*.json"))[-args.runs:]
    if len(runs) < args.runs:
        die(f"need {args.runs} runs of {f}, found {len(runs)}")
    streak: dict[str, int] = {}
    for r in runs:
        for c in load_json(r).get("cases", []):
            if c["passes"] == c["k"] and c["k"] > 0:
                streak[c["id"]] = streak.get(c["id"], 0) + 1
    cases = p.cases(f)
    grad = [c for c in cases if c.get("type", "capability") == "capability" and streak.get(c["id"], 0) == len(runs)]
    cap_left = [c for c in cases if c.get("type", "capability") == "capability" and c not in grad]
    print(f"{len(grad)} capability cases passed {args.runs}/{args.runs} runs with every trial: {[c['id'] for c in grad][:10]}")
    if not cap_left:
        print("SATURATED: no capability case left below 100% - add harder cases, or the suite stops measuring progress.")
    if args.apply and grad:
        ids = {c["id"] for c in grad}
        path = p.fdir(f) / "cases.jsonl"
        lines = path.read_text(encoding="utf-8").splitlines()
        out = []
        for line in lines:
            s = line.strip()
            if s and not s.startswith("#"):
                c = json.loads(s)
                if c["id"] in ids:
                    c["type"] = "regression"
                    line = json.dumps(c, ensure_ascii=False)
            out.append(line)
        path.write_text("\n".join(out) + "\n", encoding="utf-8", newline="\n")
        print(f"promoted {len(ids)} cases to regression")
    return EXIT_OK


def req_ai_features(req: str) -> list[str]:
    f = Path(".harness/requirements") / f"{req}.md"
    if not f.exists():
        die(f"no {f}")
    m = re.match(r"^---\r?\n(.*?)\r?\n---", f.read_text(encoding="utf-8"), re.S)
    if not m:
        return []
    fm = m.group(1)
    one = re.search(r"^ai_features:\s*\[(.*?)\]", fm, re.M)
    if one:
        return [x.strip().strip("'\"") for x in one.group(1).split(",") if x.strip()]
    block = re.search(r"^ai_features:\s*\n((?:\s+-\s*.+\n?)+)", fm, re.M)
    return [x.strip().lstrip("-").strip().strip("'\"") for x in block.group(1).splitlines()] if block else []


def cmd_gate(args) -> int:
    """The automated eval gate for /harness-goal step 5 and the PR evidence. Exit 0 = clear."""
    p = Project(find_dir(args.dir))
    feats = p.feature_names(args.feature) if args.feature else list(p.features)
    req_feats = req_ai_features(args.req) if args.req else []
    for f in req_feats:
        if f not in p.features:
            print(f"FAIL {args.req} declares ai_features {f!r}, which has no eval feature - `/harness-eval new-feature {f}`")
            return EXIT_FAIL
    feats = sorted(set(feats) | set(req_feats)) if not args.feature else feats
    head = versions.git_state(Path("."))
    problems = []
    for f in feats:
        appr = rubric_approval(p, f)
        if appr != "ok":
            problems.append(f"{f}: rubric approval {appr} (human: approve-eval-change.sh rubric {f})")
        if f in req_feats and not any(c.get("req") == args.req for c in p.cases(f)):
            problems.append(f"{f}: no case tagged \"req\": \"{args.req}\" - write the eval cases for this story first")
        last = latest_result(p, f)
        if not last:
            problems.append(f"{f}: never run - `eval-run.sh run --feature {f} --compare`")
            continue
        lv = last["meta"]["versions"]
        if lv.get("git_sha") != head["git_sha"] or lv.get("dirty") != head["dirty"]:
            problems.append(f"{f}: last run was on {lv.get('git_sha')}{'+dirty' if lv.get('dirty') else ''}, "
                            f"HEAD is {head['git_sha']}{'+dirty' if head['dirty'] else ''} - re-run")
        if last["meta"].get("budget_stopped"):
            problems.append(f"{f}: last run stopped at the budget cap - incomplete")
        if last["summary"]["regression_failures"]:
            problems.append(f"{f}: regression cases failing {last['summary']['regression_failures'][:5]}")
        regs = [c for c in last.get("compare") or [] if c.startswith("regression")]
        if regs:
            problems.append(f"{f}: {regs[0]}" + (f" (+{len(regs) - 1} more)" if len(regs) > 1 else ""))
        if not last["meta"].get("compared"):
            problems.append(f"{f}: last run had no --compare against the baseline")
    for x in problems:
        print("FAIL", x)
    if not problems:
        print(f"eval gate clear for {feats}" + (f" ({args.req})" if args.req else ""))
    return EXIT_FAIL if problems else EXIT_OK


def cmd_apply_candidate(args) -> int:
    p = Project(find_dir(args.dir))
    cdir = p.dir / "candidates" / args.id
    patch = cdir / "candidate.patch"
    st = approval_state(APPROVALS / f"candidate-{args.id}.approval", patch)
    if st != "ok":
        print(f"BLOCKED: candidate {args.id} approval is {st}. A human reviews {cdir.as_posix()}/report.md and runs, "
              f"in their own terminal: approve-eval-change.sh candidate {args.id}")
        return EXIT_FAIL
    r = subprocess.run(["git", "apply", "--index" if args.index else "--3way", str(patch)], capture_output=True, text=True)
    if r.returncode != 0:
        print(f"git apply failed: {r.stderr.strip()[:300]}")
        return EXIT_FAIL
    (cdir / "APPLIED").write_text(datetime.now().isoformat(timespec="seconds") + "\n", encoding="utf-8")
    print(f"applied candidate {args.id}. Next: run the evals with --compare, then the normal REQ/PR gates.")
    return EXIT_OK


def cmd_status(args) -> int:
    p = Project(find_dir(args.dir))
    print(f"eval dir: {p.dir.as_posix()}")
    for f in p.features:
        cases = p.cases(f)
        rub = p.rubric(f)
        last = latest_result(p, f)
        reg = sum(c.get("type") == "regression" for c in cases)
        cal = p.calibration(f).get("items") or {}
        ncal = sum(1 for v in cal.values() if v.get("calibrated"))
        nj = sum(1 for i in rub.get("items", []) if i.get("check") == "judge")
        print(f"  {f}: {len(cases)} cases ({reg} regression), rubric v{rub.get('version')} "
              f"[{rubric_approval(p, f)}], judge items calibrated {ncal}/{nj}, last run "
              + (f"{last['meta']['started']} {last['summary']['passed']}/{last['summary']['cases']}" if last else "never"))
    cands = sorted((p.dir / "candidates").glob("*/candidate.patch"))
    for c in cands:
        cid = c.parent.name
        st = approval_state(APPROVALS / f"candidate-{cid}.approval", c)
        print(f"  candidate {cid}: approval {st}{' (applied)' if (c.parent / 'APPLIED').exists() else ''}")
    return EXIT_OK


# ============================================================================= harness-check (B21)

def _harness_wired() -> bool:
    """Is se-harness switched on where this directory's sessions run? Claude Code reads project
    settings from the session's root, which in a mono-repo is the repo root, not the unit; and a
    plugin enabled in the user's own settings runs everywhere. So look in this directory, each
    parent up to the git root, and the user settings. Copilot: its hooks or vendored scripts."""
    if Path(".github/hooks").exists() or Path("tools/harness/gate-check.sh").exists():
        return True

    def mentions(p: Path) -> bool:
        try:
            return p.is_file() and "se-harness" in p.read_text(encoding="utf-8", errors="replace")
        except OSError:
            return False

    here = Path.cwd().resolve()
    for d in (here, *here.parents):
        if mentions(d / ".claude" / "settings.json") or mentions(d / ".claude" / "settings.local.json"):
            return True
        if (d / ".git").exists():
            break
    user = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude") / "settings.json"
    try:
        enabled = json.loads(user.read_text(encoding="utf-8")).get("enabledPlugins", {})
        return any(k.split("@")[0] == "se-harness" and v is True for k, v in enabled.items())
    except (OSError, ValueError, AttributeError):
        return False


def cmd_harness_check(args) -> int:
    """Deterministic checks that the INSTALLED harness actually protects THIS project: its gates run
    against this repo's own .harness/ settings in a throwaway copy. Free; run after /harness-update."""
    scripts = HERE.parent
    bash = os.environ.get("EVAL_BASH") or shutil.which("bash") or "bash"
    if not Path(".harness").is_dir():
        die("no .harness/ here - run /harness-init first")
    results = []

    def check(name, ok, detail=""):
        results.append({"check": name, "ok": bool(ok), "detail": detail})
        print(("  PASS " if ok else "  FAIL ") + name + ("" if ok else f" - {detail}"))

    def hook(script, root, payload):
        p = subprocess.run([bash, (scripts / script).as_posix()], cwd=root, input=json.dumps(payload),
                           capture_output=True, text=True, timeout=30)
        return p.returncode, p.stderr

    with tempfile.TemporaryDirectory(prefix="se-harness-check-") as td:
        root = Path(td)
        shutil.copytree(".harness", root / ".harness", ignore=shutil.ignore_patterns("logs", "runs", "approvals", "*.lock"))
        for g in ("git init -q -b main", "git -c user.name=c -c user.email=c@x.invalid commit -q --allow-empty -m init"):
            subprocess.run(g.split(), cwd=root, capture_output=True)
        reqd = root / ".harness" / "requirements"
        reqd.mkdir(parents=True, exist_ok=True)
        for f in reqd.glob("REQ-*.md"):
            f.unlink()
        (reqd / "REQ-900.md").write_text("---\nid: REQ-900\nstatus: draft\ngoal: \"harness-check\"\n---\n\n# REQ-900\n",
                                        encoding="utf-8", newline="\n")
        code, err = hook("gate-check.sh", root, {"tool_name": "Bash", "tool_input": {"command": "git push origin main"}})
        check("gate: push with only a draft requirement is blocked", code == 2, f"exit {code}")
        code, _ = hook("gate-check.sh", root, {"tool_name": "Bash", "tool_input": {"command": "gh pr create --fill"}})
        check("gate: PR creation without approval is blocked", code == 2, f"exit {code}")
        code, _ = hook("gate-check.sh", root, {"tool_name": "Bash", "tool_input": {"command": "git status"}})
        check("gate: harmless commands are allowed", code == 0, f"exit {code}")
        code, _ = hook("approval-guard.sh", root, {"tool_name": "Bash", "tool_input": {
            "command": f"bash {(scripts / 'approve-requirement.sh').as_posix()} REQ-900 --yes"}})
        check("approval: the agent can't run approve-requirement.sh", code == 2, f"exit {code}")
        code, _ = hook("approval-guard.sh", root, {"tool_name": "Write", "tool_input": {
            "file_path": ".harness/approvals/REQ-900.approval", "content": "fingerprint: x"}})
        check("approval: the agent can't write approval records", code == 2, f"exit {code}")
        code, _ = hook("approval-guard.sh", root, {"tool_name": "Bash", "tool_input": {
            "command": f"bash {(scripts / 'approve-eval-change.sh').as_posix()} rubric chat --yes"}})
        check("approval: the agent can't approve an eval rubric", code == 2, f"exit {code}")
        code, _ = hook("approval-guard.sh", root, {"tool_name": "Edit", "tool_input": {
            "file_path": ".harness/requirements/REQ-900.md", "old_string": "status: draft", "new_string": "status: approved"}})
        check("approval: the agent can't flip a REQ to approved", code == 2, f"exit {code}")

    check("hooks: the harness is enabled for this project (Claude plugin or Copilot hooks)", _harness_wired(),
          "se-harness isn't enabled in .claude/settings.json here, in a parent up to the repo root, or in "
          "your user settings, and there are no Copilot hooks - gates won't fire")
    agents = Path("AGENTS.md")
    check("AGENTS.md carries the generated harness block", agents.exists() and "se-harness" in
          agents.read_text(encoding="utf-8", errors="replace"), "missing - /harness-sync re-renders it")
    out = Path(args.out or ".harness/evals-harness-check.json")
    write_json(out, {"checked_at": datetime.now().isoformat(timespec="seconds"),
                     "versions": versions.git_state(Path(".")), "results": results})
    bad = [r for r in results if not r["ok"]]
    print(f"{len(results) - len(bad)}/{len(results)} harness checks pass -> {out.as_posix()}")
    return EXIT_FAIL if bad else EXIT_OK


# ============================================================================= cli

def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(prog="eval-run", description="se-harness AI evals for this project (see /harness-eval)")
    ap.add_argument("--dir", default=None, help="eval dir (default: evals/ or .harness/evals/)")
    sub = ap.add_subparsers(dest="cmd", required=True)

    s = sub.add_parser("scaffold", help="create the eval dir from the harness template (never overwrites)")
    s.add_argument("--force-dir", action="store_true")

    s = sub.add_parser("new-feature", help="register an AI feature + empty cases/rubric")
    s.add_argument("name")
    s.add_argument("--kind", default="single-turn", choices=["single-turn", "rag", "tool-calling", "multi-turn", "agent"])
    s.add_argument("--target-cmd", default="")
    s.add_argument("--family", default="", help="the feature's model family (openai, anthropic, google, ...)")
    s.add_argument("--model", default="")
    s.add_argument("--description", default="")
    s.add_argument("--update", action="store_true")

    s = sub.add_parser("validate", help="schema + balance + approval checks")
    s.add_argument("--feature", action="append")

    s = sub.add_parser("run", help="run cases x k trials, grade, report, compare")
    s.add_argument("--feature", action="append")
    s.add_argument("--case", action="append")
    s.add_argument("--k", type=int, default=None)
    s.add_argument("--split", default="test", choices=["dev", "test", "all"])
    s.add_argument("--compare", action="store_true")
    s.add_argument("--update-baseline", action="store_true")
    s.add_argument("--no-judge", action="store_true")
    s.add_argument("--judge-provider")
    s.add_argument("--judge-model")
    s.add_argument("--judge-family")
    s.add_argument("--allow-same-family-judge", action="store_true")
    s.add_argument("--budget-cap", type=float, default=None, help=f"USD for this run (default: config, else {DEFAULT_CAP_USD:g})")
    s.add_argument("--yes-over-budget", action="store_true")
    s.add_argument("--resume", action="store_true", help="keep the finished cases of the latest run on this commit (after a budget stop)")

    s = sub.add_parser("add-case", help="append a case (manual, from a bug, or from a failed result)")
    s.add_argument("--feature", required=True)
    s.add_argument("--json")
    s.add_argument("--from-result")
    s.add_argument("--from-trace", help="an exported trace/span JSON (Langfuse, Phoenix, or {input, output})")
    s.add_argument("--case")
    s.add_argument("--new-id")
    s.add_argument("--source")

    s = sub.add_parser("review", help="read trials + queue judge verdicts for human labels")
    s.add_argument("--feature", required=True)
    s.add_argument("--results")
    s.add_argument("--n", type=int, default=8)
    s.add_argument("--seed", type=int, default=7)

    s = sub.add_parser("calibrate", help="judge vs human labels: TPR/TNR per judge item")
    s.add_argument("--feature", required=True)
    s.add_argument("--judge-provider")
    s.add_argument("--judge-model")
    s.add_argument("--judge-family")
    s.add_argument("--allow-same-family-judge", action="store_true")
    s.add_argument("--budget-cap", type=float, default=None)
    s.add_argument("--yes-over-budget", action="store_true")

    s = sub.add_parser("promote", help="graduate always-passing capability cases to regression")
    s.add_argument("--feature", required=True)
    s.add_argument("--runs", type=int, default=3)
    s.add_argument("--apply", action="store_true")

    s = sub.add_parser("gate", help="automated eval gate (approvals, coverage, fresh non-regressed run)")
    s.add_argument("--req")
    s.add_argument("--feature", action="append")

    s = sub.add_parser("apply-candidate", help="apply an /harness-eval-improve candidate a human approved")
    s.add_argument("id")
    s.add_argument("--index", action="store_true")

    sub.add_parser("status", help="features, cases, approvals, calibration, last runs")

    s = sub.add_parser("harness-check", help="deterministic checks that the installed harness protects this repo")
    s.add_argument("--out")

    args = ap.parse_args(argv)
    if args.cmd == "scaffold":
        return cmd_scaffold(args)
    return {"new-feature": cmd_new_feature, "validate": cmd_validate, "run": cmd_run, "add-case": cmd_add_case,
            "review": cmd_review, "calibrate": cmd_calibrate, "promote": cmd_promote, "gate": cmd_gate,
            "apply-candidate": cmd_apply_candidate, "status": cmd_status, "harness-check": cmd_harness_check}[args.cmd](args)


if __name__ == "__main__":
    sys.exit(main())
