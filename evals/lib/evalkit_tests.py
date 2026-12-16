"""Layer-1 self-tests for evalkit (plugins/se-harness/scripts/evalkit): the statistics, the budget,
and the judge's parsing and independence policy. Offline and free - the judge runs on the `fake`
provider. Each test returns list[Check]; datasets/l1_evalkit.jsonl names them."""
from __future__ import annotations

import json
import os

from common import Check
from evalkit import budget as eb
from evalkit import judge as ej
from evalkit import stats


def _close(a: float, b: float, eps: float = 1e-9) -> bool:
    return abs(a - b) < eps


# ----------------------------------------------------------------------------- stats

def stats_pass_k() -> list[Check]:
    return [
        Check("pass@3 with 1/3 = 1", _close(stats.pass_at_k(3, 1, 3), 1.0)),
        Check("pass^3 with 2/3 = 0", _close(stats.pass_hat_k(3, 2, 3), 0.0)),
        Check("pass^3 with 3/3 = 1", _close(stats.pass_hat_k(3, 3, 3), 1.0)),
        Check("pass@1 = per-trial rate", _close(stats.pass_at_k(4, 3, 1), 0.75)),
        Check("pass^2 from 5 trials, 4 passed = C(4,2)/C(5,2)", _close(stats.pass_hat_k(5, 4, 2), 6 / 10)),
        Check("pass@k >= pass^k", stats.pass_at_k(5, 2, 3) >= stats.pass_hat_k(5, 2, 3)),
    ]


def stats_mcnemar() -> list[Check]:
    return [
        Check("no discordant pairs -> p = 1", _close(stats.mcnemar_exact(0, 0), 1.0)),
        Check("1 vs 0 is noise", stats.mcnemar_exact(1, 0) > 0.05),
        Check("10 vs 0 is a real change", stats.mcnemar_exact(10, 0) < 0.01),
        Check("symmetric", _close(stats.mcnemar_exact(3, 7), stats.mcnemar_exact(7, 3))),
    ]


def stats_wilson_and_rates() -> list[Check]:
    lo, hi = stats.wilson(9, 10)
    r = stats.rates({"tp": 9, "fn": 1, "tn": 8, "fp": 2})
    return [
        Check("wilson contains the point estimate", lo < 0.9 < hi, f"{lo:.3f}-{hi:.3f}"),
        Check("wilson is wide for n=10", hi - lo > 0.25, f"{lo:.3f}-{hi:.3f}"),
        Check("tpr", _close(r["tpr"], 0.9)), Check("tnr", _close(r["tnr"], 0.8)), Check("n", r["n"] == 20),
    ]


# ----------------------------------------------------------------------------- budget

def budget_stops_without_terminal() -> list[Check]:
    b = eb.Budget(1.0, interactive=False)
    b.add(0.6)
    b.before_call("a")                          # under the cap: fine
    b.add(0.6)
    try:
        b.before_call("b")
        stopped = False
    except eb.BudgetExceeded:
        stopped = True
    return [Check("non-interactive run stops at the cap", stopped, f"spent {b.spent}")]


def budget_asks_and_extends() -> list[Check]:
    asked = []
    b = eb.Budget(1.0, interactive=True, ask=lambda q: asked.append(q) or True)
    b.add(1.2)
    b.before_call("x")
    no = eb.Budget(1.0, interactive=True, ask=lambda q: False)
    no.add(1.0)
    try:
        no.before_call("y")
        refused = False
    except eb.BudgetExceeded:
        refused = True
    return [Check("asks once the cap is reached", len(asked) == 1),
            Check("'yes' raises the cap by one step", _close(b.cap, 2.0), f"cap={b.cap}"),
            Check("'no' stops the run", refused)]


def budget_preflight_and_flags() -> list[Check]:
    b = eb.Budget(15.0, interactive=False)
    try:
        b.preflight(40.0)
        refused = False
    except eb.BudgetExceeded:
        refused = True
    y = eb.Budget(15.0, interactive=False, yes=True)
    y.preflight(40.0)
    y.add(20.0)
    y.before_call()
    u = eb.Budget(15.0, interactive=False)
    u.add(None)
    return [Check("estimate over the cap is refused when nobody can be asked", refused),
            Check("--yes-over-budget never stops", True),
            Check("unpriced calls are counted, not ignored", u.unpriced_calls == 1),
            Check("default cap is $15", _close(eb.DEFAULT_CAP_USD, 15.0))]


# ----------------------------------------------------------------------------- judge

def judge_parse() -> list[Check]:
    v1 = ej.parse_reply('blah {"reasoning": "r", "verdict": "PASS", "evidence": "e"} trailing')
    v2 = ej.parse_reply('{"verdict": "unknown"}')
    v3 = ej.parse_reply("no json here")
    v4 = ej.parse_reply('{"answer": "no"}')                 # legacy yes/no shape still understood
    return [Check("pass parsed (case-insensitive)", v1[0] == "pass"),
            Check("unknown parsed", v2[0] == "unknown"),
            Check("garbage is an error, never a pass", v3[0] == "error"),
            Check("legacy no -> fail", v4[0] == "fail")]


def judge_one_call_per_item() -> list[Check]:
    os.environ["EVAL_FAKE_JUDGE"] = json.dumps({"default": "pass", "rules": [{"if": "second", "verdict": "fail"},
                                                                             {"if": "third", "verdict": "unknown"}]})
    cfg = ej.JudgeConfig(provider="fake", model="fake", family="test")
    items = [{"question": "first criterion"}, {"question": "second criterion"}, {"question": "third criterion"}]
    vs = ej.judge_items(cfg, "MATERIAL", items)
    prompt = ej.build_prompt("M", {"question": "Q", "pass": "P", "fail": "F", "examples": {"pass": ["e1"]}})
    os.environ.pop("EVAL_FAKE_JUDGE", None)
    return [Check("one verdict per item, in order", [v.verdict for v in vs] == ["pass", "fail", "unknown"],
                  str([v.verdict for v in vs])),
            Check("prompt carries PASS/FAIL definitions and examples",
                  "PASS means: P" in prompt and "FAIL means: F" in prompt and "Example of PASS: e1" in prompt),
            Check("prompt asks for reasoning before the verdict", prompt.find('"reasoning"') < prompt.find('"verdict"')),
            Check("prompt version stamped", ej.PROMPT_VERSION == cfg.stamp()["judge_prompt"])]


def judge_independence_policy() -> list[Check]:
    gpt = ej.JudgeConfig(provider="openai", model="gpt-x")
    gem = ej.JudgeConfig(provider="gemini", model="gemini-x")
    opus = ej.JudgeConfig(provider="claude-cli", model="opus")
    none = ej.JudgeConfig()
    compat = ej.JudgeConfig(provider="openai-compatible", model="some-local-model", base_url="http://x")
    return [
        Check("openai judge on Claude output: independent", ej.independence(gpt, "anthropic", "sonnet").status == "independent"),
        Check("gemini judge on Claude output: independent", ej.independence(gem, "anthropic", None).status == "independent"),
        Check("claude judge on Claude output: refused by default", not ej.independence(opus, "anthropic", "sonnet").ok),
        Check("same-family fallback allowed with a different model",
              ej.independence(opus, "anthropic", "sonnet", True).status == "same-family-different-model"),
        Check("same-family fallback refused for the SAME model", not ej.independence(opus, "anthropic", "opus", True).ok),
        Check("same-family fallback refused when the graded model is unknown",
              not ej.independence(opus, "anthropic", None, True).ok),
        Check("unconfigured judge refused, with how-to", not ej.independence(none, "anthropic", None).ok
              and "EVAL_JUDGE_PROVIDER" in ej.independence(none, "anthropic", None).message),
        Check("unknown judge family refused until declared", not ej.independence(compat, "anthropic", None).ok),
        Check("product on gpt, judge gemini: independent", ej.independence(gem, "openai", "gpt-4o").ok),
        Check("product on gpt, judge gpt: refused", not ej.independence(gpt, "openai", "gpt-4o").ok),
        Check("family from model name", ej.family_of_model("anthropic/claude-x") == "anthropic"
              and ej.family_of_model("gpt-5") == "openai" and ej.family_of_model("gemini-2") == "google"),
    ]


def judge_error_is_never_a_pass() -> list[Check]:
    cfg = ej.JudgeConfig(provider="command", model="x", family="test", command=["definitely-not-a-real-binary-xyz"])
    v = ej.judge_item(cfg, "M", {"question": "Q"})
    os.environ["EVAL_FAKE_JUDGE"] = "garbage"
    g = ej.judge_item(ej.JudgeConfig(provider="fake", model="f", family="test"), "M", {"question": "Q"})
    os.environ.pop("EVAL_FAKE_JUDGE", None)
    return [Check("a crashing judge yields 'error'", v.verdict == "error", v.verdict),
            Check("an unparseable reply yields 'error'", g.verdict == "error", g.verdict),
            Check("errors do not pass", not v.passed and not g.passed)]


TESTS = {f.__name__: f for f in (stats_pass_k, stats_mcnemar, stats_wilson_and_rates, budget_stops_without_terminal,
                                  budget_asks_and_extends, budget_preflight_and_flags, judge_parse,
                                  judge_one_call_per_item, judge_independence_policy, judge_error_is_never_a_pass)}
