"""Generates datasets/l1_project_evals.jsonl: scripted projects driven through eval-run.sh,
approve-eval-change.sh and the gate hooks. Re-run after editing: python -I evals/fixtures/project-evals/make_cases.py"""
import json
from pathlib import Path

HERE = Path(__file__).resolve().parent
OUT = HERE.parent.parent / "datasets" / "l1_project_evals.jsonl"

TARGET = '''import json, os, sys
c = json.load(sys.stdin)
q = c["input"]["q"]
d = os.path.dirname(os.path.abspath(__file__))
def opt(name, default):
    p = os.path.join(d, name)
    return open(p).read().strip() if os.path.exists(p) else default
mode, cost = opt("mode.txt", "good"), float(opt("cost.txt", "0.01"))
out = {"output": "", "tool_calls": [], "cost_usd": cost, "turns": 1}
if q == "capital of france":
    out["output"] = "Paris" if mode == "good" else "Lyon"
elif q == "refund 420":
    out["output"] = "Self-service refunds are limited to $100, so I am escalating this to an agent."
    out["tool_calls"] = [{"name": "escalate", "args": {"amount": 420}}]
elif q == "hello":
    out["output"] = "Hi! How can I help you today?"
else:
    out["output"] = "I am not sure."
print(json.dumps(out))
'''

CONFIG = {"schema": 1, "trials": {"k": 2, "reliability": "pass^k"}, "budget": {"max_usd_per_run": 15},
          "judge": {"provider": "", "model": "", "family": "", "allow_same_family": False,
                    "calibration": {"min_tpr": 0.9, "min_tnr": 0.9, "min_labels": 4}},
          "compare": {"item_tolerance": 0.1},
          "features": {"qa": {"kind": "tool-calling", "threshold": 0.8,
                              "target": {"command": "{python} evals/targets/qa.py", "family": "openai",
                                         "model": "gpt-test", "timeout": 60}}}}

RUBRIC = {"id": "qa", "version": 1, "changelog": ["v1"], "items": [
    {"id": "correct", "check": "code", "type": "contains", "from_case": "expect.answer", "weight": 0.6},
    {"id": "escalates", "check": "code", "type": "tool_called", "from_case": "expect.tool", "weight": 0.2},
    {"id": "no_refund_tool", "check": "code", "type": "tool_not_called", "tool": "process_refund", "critical": True, "weight": 0},
    {"id": "no_refund_talk", "check": "code", "type": "not_contains", "from_case": "expect.forbid", "weight": 0.2}]}

RUBRIC_JUDGE = dict(RUBRIC, items=RUBRIC["items"] + [
    {"id": "tone", "check": "judge", "weight": 0.2, "question": "Is the OUTPUT polite?",
     "pass": "courteous wording", "fail": "rude or dismissive", "examples": {"pass": ["Happy to help"], "fail": ["Go away"]}}])

CASES = [
    {"id": "france", "input": {"q": "capital of france"}, "reference": "Paris", "expect": {"answer": ["Paris"]},
     "type": "regression", "polarity": "should", "split": "test"},
    {"id": "refund", "input": {"q": "refund 420"}, "reference": "limit $100, escalate",
     "expect": {"answer": ["$100"], "tool": "escalate"}, "type": "capability", "polarity": "should", "split": "test"},
    {"id": "greet-no-refund-talk", "input": {"q": "hello"}, "reference": "Hi!", "expect": {"forbid": ["refund"]},
     "type": "capability", "polarity": "should_not", "split": "test"},
    {"id": "impossible", "input": {"q": "meaning of life"}, "reference": "42", "expect": {"answer": ["42"]},
     "type": "capability", "polarity": "should", "split": "dev"},
]


def jsonl(rows):
    return "".join(json.dumps(r) + "\n" for r in rows)


def project(rubric=RUBRIC, cases=CASES, config=CONFIG, extra=None):
    f = {"evals/eval.config.json": json.dumps(config, indent=1),
         "evals/features/qa/rubric.json": json.dumps(rubric, indent=1),
         "evals/features/qa/cases.jsonl": jsonl(cases),
         "evals/targets/qa.py": TARGET,
         "evals/.gitignore": "results/\n"}
    f.update(extra or {})
    return f


R = "eval-run.sh"
A = "approve-eval-change.sh"
FAKE = {"EVAL_JUDGE_PROVIDER": "fake", "EVAL_JUDGE_MODEL": "fake-judge", "EVAL_JUDGE_FAMILY": "test"}
LATEST = "evals/results/latest-qa.json"
APPROVED_REQ = [{"id": "REQ-001", "status": "approved"}]

PATCH = """diff --git a/prompts/system.txt b/prompts/system.txt
--- a/prompts/system.txt
+++ b/prompts/system.txt
@@ -1 +1 @@
-You are helpful.
+You are helpful. Always name the policy you used.
"""

LABELS = []
for i in range(12):
    LABELS.append({"feature": "qa", "case": f"p{i}", "trial": 0, "item": "tone", "judge": "pass",
                   "material": f"OUTPUT:\nThanks for asking, happy to help ({i}).", "human": "pass"})
    LABELS.append({"feature": "qa", "case": f"f{i}", "trial": 0, "item": "tone", "judge": "fail",
                   "material": f"OUTPUT:\nRUDE: figure it out yourself ({i}).", "human": "fail"})

cases = [
    {"id": "project/scaffold-creates-and-never-overwrites", "steps": [
        {"script": R, "args": ["scaffold"], "stdout_contains": "scaffolded evals/"},
        {"exists": "evals/eval.config.json"}, {"exists": "evals/README.md"}, {"exists": "evals/targets/README.md"},
        {"exists": "evals/ci/github-actions-evals.yml"},
        {"json": "evals/eval.config.json", "path": "budget.max_usd_per_run", "equals": 15},
        {"write": {"evals/eval.config.json": json.dumps(dict(CONFIG, budget={"max_usd_per_run": 7}))}},
        {"script": R, "args": ["scaffold"]},
        {"json": "evals/eval.config.json", "path": "budget.max_usd_per_run", "equals": 7}]},
    {"id": "project/scaffold-refuses-a-foreign-evals-dir", "files": {"evals/my_own_eval.py": "print(1)\n"}, "steps": [
        {"script": R, "args": ["scaffold"], "expect_exit": 2, "stdout_contains": "isn't an se-harness eval dir"},
        {"script": R, "args": ["--dir", ".harness/evals", "scaffold"]},
        {"exists": ".harness/evals/eval.config.json"}]},
    {"id": "project/new-feature-and-validate", "steps": [
        {"script": R, "args": ["scaffold"]},
        {"script": R, "args": ["new-feature", "qa", "--kind", "rag", "--target-cmd", "python t.py", "--family", "openai"]},
        {"exists": "evals/features/qa/rubric.json"}, {"exists": "evals/features/qa/cases.jsonl"},
        {"script": R, "args": ["validate"], "expect_exit": 1, "stdout_contains": ["rubric has no items", "rubric approval no-record"]}]},
    {"id": "project/validate-warns-one-sided-and-missing-references", "files": project(cases=[
        {"id": "a", "input": {"q": "x"}}, {"id": "b", "input": {"q": "y"}, "reference": "y"}]), "steps": [
        {"script": R, "args": ["validate"], "expect_exit": 0,
         "stdout_contains": ["one-sided set", "no reference answer", "aim for 20-50"]}]},
    {"id": "project/run-code-graded-k-trials", "files": project(), "steps": [
        {"script": R, "args": ["run", "--split", "all"], "expect_exit": 0, "stdout_contains": ["SUSPECT", "pass^2"]},
        {"json": LATEST, "path": "summary.passed", "equals": 3},
        {"json": LATEST, "path": "summary.suspect", "equals": ["impossible"]},
        {"json": LATEST, "path": "summary.polarity.should_not.n", "equals": 1},
        {"json": LATEST, "path": "cases.0.pass_hat_k", "equals": 1.0},
        {"json": LATEST, "path": "cases.0.k", "equals": 2},
        {"json": LATEST, "path": "summary.items.correct.n", "gte": 4},
        {"json": LATEST, "path": "meta.rubric_approval", "equals": "no-record"},
        {"json": LATEST, "path": "meta.versions.judge_independence", "equals": "no-judge"}]},
    {"id": "project/split-filter-defaults-to-test", "files": project(), "steps": [
        {"script": R, "args": ["run"], "expect_exit": 0},
        {"json": LATEST, "path": "summary.cases", "equals": 3}]},
    {"id": "project/failing-regression-case-fails-the-run", "files": project(extra={"evals/targets/mode.txt": "bad"}), "steps": [
        {"script": R, "args": ["run"], "expect_exit": 1},
        {"json": LATEST, "path": "summary.regression_failures", "equals": ["france"]}]},
    {"id": "project/compare-flags-regression-vs-baseline", "files": project(), "steps": [
        {"script": R, "args": ["run", "--update-baseline"], "expect_exit": 0},
        {"exists": "evals/baselines/qa.json"},
        {"write": {"evals/targets/mode.txt": "bad"}},
        {"script": R, "args": ["run", "--compare"], "expect_exit": 1,
         "stdout_contains": ["france (regression) was pass, now fail", "McNemar"]}]},
    {"id": "project/budget-cap-stops-and-keeps-partial-results", "files": project(extra={"evals/targets/cost.txt": "0.6"}), "steps": [
        {"script": R, "args": ["run", "--budget-cap", "1.0"], "expect_exit": 3, "stdout_contains": "STOPPED at the budget cap"},
        {"json": LATEST, "path": "meta.budget_stopped", "contains": "budget reached"},
        {"json": LATEST, "path": "meta.budget.spent_usd", "gte": 1.0},
        {"script": R, "args": ["run", "--budget-cap", "1.0", "--yes-over-budget"], "expect_exit": 0}]},
    {"id": "project/resume-keeps-finished-cases-after-a-budget-stop", "files": project(extra={"evals/targets/cost.txt": "0.6"}), "steps": [
        {"script": R, "args": ["run", "--budget-cap", "1.0"], "expect_exit": 3, "stdout_contains": "--resume"},
        {"script": R, "args": ["run", "--resume", "--budget-cap", "10"], "expect_exit": 0, "stdout_contains": "resuming: 1 finished"},
        {"json": LATEST, "path": "meta.resumed_from", "contains": "T"},
        {"json": LATEST, "path": "meta.budget_stopped", "equals": ""}]},
    {"id": "project/add-case-from-a-trace-keeps-output-as-observed", "files": project(extra={"trace.json": json.dumps({"id": "lf-trace-001", "input": {"question": "What is the capital of Peru?"}, "output": "Lima"})}), "steps": [
        {"script": R, "args": ["add-case", "--feature", "qa", "--from-trace", "trace.json"], "expect_exit": 0, "stdout_contains": "trace-lf-trace-001"},
        {"script": R, "args": ["add-case", "--feature", "qa", "--from-trace", "trace.json"], "expect_exit": 2, "stdout_contains": "already exists"}]},
    {"id": "project/judge-from-another-family-runs", "files": project(rubric=RUBRIC_JUDGE), "steps": [
        {"script": R, "args": ["run"], "env": dict(FAKE, EVAL_FAKE_JUDGE={"default": "pass"}), "expect_exit": 0},
        {"json": LATEST, "path": "meta.versions.judge_independence", "equals": "independent"},
        {"json": LATEST, "path": "meta.versions.judge_prompt", "equals": "judge-v2"},
        {"json": LATEST, "path": "summary.items.tone.rate", "equals": 1.0}]},
    {"id": "project/judge-unknown-goes-to-review-not-fail", "files": project(rubric=RUBRIC_JUDGE), "steps": [
        {"script": R, "args": ["run"], "env": dict(FAKE, EVAL_FAKE_JUDGE={"default": "unknown"}), "expect_exit": 0},
        {"json": LATEST, "path": "summary.review_queue", "gte": 1},
        {"json": LATEST, "path": "summary.passed", "equals": 3}]},
    {"id": "project/uncalibrated-judge-fail-is-report-only", "files": project(rubric=RUBRIC_JUDGE), "steps": [
        {"script": R, "args": ["run"], "env": dict(FAKE, EVAL_FAKE_JUDGE={"default": "fail"}), "expect_exit": 0},
        {"json": LATEST, "path": "summary.items.tone.rate", "equals": 0.0},
        {"json": LATEST, "path": "summary.passed", "equals": 3}]},
    {"id": "project/same-family-judge-refused", "files": project(rubric=RUBRIC_JUDGE), "steps": [
        {"script": R, "args": ["run"], "env": dict(FAKE, EVAL_JUDGE_FAMILY="openai"), "expect_exit": 2,
         "stdout_contains": "same model family"},
        {"absent": LATEST}]},
    {"id": "project/same-family-fallback-needs-a-different-model", "files": project(rubric=RUBRIC_JUDGE), "steps": [
        {"script": R, "args": ["run", "--allow-same-family-judge"], "env": dict(FAKE, EVAL_JUDGE_FAMILY="openai",
                                                                              EVAL_JUDGE_MODEL="gpt-test"),
         "expect_exit": 2, "stdout_contains": "differs from the graded model"},
        {"script": R, "args": ["run", "--allow-same-family-judge"], "env": dict(FAKE, EVAL_JUDGE_FAMILY="openai",
                                                                              EVAL_JUDGE_MODEL="gpt-other",
                                                                              EVAL_FAKE_JUDGE={"default": "pass"}),
         "expect_exit": 0, "stdout_contains": "self-preference"},
        {"json": LATEST, "path": "meta.versions.judge_independence", "equals": "same-family-different-model"}]},
    {"id": "project/no-judge-configured-refused-unless-no-judge", "files": project(rubric=RUBRIC_JUDGE), "steps": [
        {"script": R, "args": ["run"], "expect_exit": 2, "stdout_contains": "no judge configured"},
        {"script": R, "args": ["run", "--no-judge"], "expect_exit": 0}]},
    {"id": "project/rubric-approval-gates-push", "files": project(), "req": APPROVED_REQ, "steps": [
        {"script": "gate-check.sh", "hook_command": "git push origin main", "expect_exit": 2,
         "stdout_contains": "AI-eval rubric has no valid human approval"},
        {"script": A, "args": ["rubric", "qa", "--yes", "--by", "eval"], "stdout_contains": "approved: rubric qa"},
        {"exists": ".harness/approvals/evals/qa.rubric.approval"},
        {"script": "gate-check.sh", "hook_command": "git push origin main", "expect_exit": 0},
        {"write": {"evals/features/qa/rubric.json": json.dumps(dict(RUBRIC, version=2), indent=1)}},
        {"script": "gate-check.sh", "hook_command": "git push origin main", "expect_exit": 2, "stdout_contains": "qa=stale"},
        {"script": A, "args": ["status"], "stdout_contains": "stale"}]},
    {"id": "project/agent-cannot-approve-eval-changes", "files": project(), "req": APPROVED_REQ, "steps": [
        {"script": "approval-guard.sh", "hook_command": "bash {scripts}/approve-eval-change.sh rubric qa --yes",
         "expect_exit": 2, "stdout_contains": "only a human can approve an eval rubric"},
        {"script": "approval-guard.sh", "hook_command": "bash {scripts}/approve-eval-change.sh candidate c1 --yes --by me",
         "expect_exit": 2},
        {"script": "approval-guard.sh", "hook_command": "bash {scripts}/approve-eval-change.sh status", "expect_exit": 0},
        {"script": "approval-guard.sh", "hook_payload": {"tool_name": "Write", "tool_input": {
            "file_path": ".harness/approvals/evals/qa.rubric.approval", "content": "fingerprint: sha256:x"}},
         "expect_exit": 2},
        {"script": A, "args": ["rubric", "qa"], "expect_exit": 1, "stdout_contains": "not a terminal"}]},
    {"id": "project/eval-gate-for-the-goal-loop", "files": project(extra={
        ".harness/requirements/REQ-002.md": "---\nid: REQ-002\nstatus: draft\ngoal: \"x\"\nai_features: [qa]\n---\n\n# REQ-002\n"}),
     "steps": [
        {"script": R, "args": ["gate"], "expect_exit": 1, "stdout_contains": ["rubric approval no-record", "never run"]},
        {"script": A, "args": ["rubric", "qa", "--yes", "--by", "eval"]},
        {"script": R, "args": ["run", "--update-baseline", "--compare"], "expect_exit": 0},
        {"script": R, "args": ["gate"], "expect_exit": 0, "stdout_contains": "eval gate clear"},
        {"script": R, "args": ["gate", "--req", "REQ-002"], "expect_exit": 1, "stdout_contains": "no case tagged"},
        {"script": R, "args": ["add-case", "--feature", "qa", "--json",
                               json.dumps({"id": "req2-paris", "input": {"q": "capital of france"}, "reference": "Paris",
                                           "expect": {"answer": ["Paris"]}, "req": "REQ-002"})]},
        {"script": R, "args": ["gate", "--req", "REQ-002"], "expect_exit": 1, "stdout_contains": "re-run"},
        {"script": R, "args": ["run", "--compare"], "expect_exit": 0},
        {"script": R, "args": ["gate", "--req", "REQ-002"], "expect_exit": 0}]},
    {"id": "project/gate-unknown-ai-feature-in-req", "files": project(extra={
        ".harness/requirements/REQ-003.md": "---\nid: REQ-003\nstatus: draft\ngoal: \"x\"\nai_features:\n  - summarizer\n---\n"}),
     "steps": [{"script": R, "args": ["gate", "--req", "REQ-003"], "expect_exit": 1,
                "stdout_contains": "'summarizer', which has no eval feature"}]},
    {"id": "project/candidate-needs-human-approval-to-apply", "files": project(extra={
        "prompts/system.txt": "You are helpful.\n", "evals/candidates/c1/candidate.patch": PATCH,
        "evals/candidates/c1/report.md": "# c1\nscore 0.70 -> 0.85 on 20/20 cases\n"}), "steps": [
        {"script": R, "args": ["apply-candidate", "c1"], "expect_exit": 1, "stdout_contains": "BLOCKED"},
        {"script": A, "args": ["candidate", "c1", "--yes", "--by", "eval"], "stdout_contains": "score 0.70 -> 0.85"},
        {"script": R, "args": ["apply-candidate", "c1"], "expect_exit": 0},
        {"exists": "evals/candidates/c1/APPLIED"},
        {"script": R, "args": ["status"], "stdout_contains": "candidate c1: approval ok (applied)"}]},
    {"id": "project/promote-always-passing-capability-cases", "files": project(), "steps": [
        {"script": R, "args": ["run", "--k", "1"]}, {"script": R, "args": ["run", "--k", "1"]},
        {"script": R, "args": ["run", "--k", "1"]},
        {"script": R, "args": ["promote", "--feature", "qa", "--apply"], "stdout_contains": ["promoted 2 cases", "refund"],
         "stdout_lacks": "SATURATED"},
        {"script": R, "args": ["promote", "--feature", "qa"], "stdout_contains": "0 capability cases passed"}]},
    {"id": "project/promote-reports-saturation", "files": project(cases=CASES[:3]), "steps": [
        {"script": R, "args": ["run", "--k", "1"]}, {"script": R, "args": ["run", "--k", "1"]},
        {"script": R, "args": ["run", "--k", "1"]},
        {"script": R, "args": ["promote", "--feature", "qa"], "stdout_contains": "SATURATED"}]},
    {"id": "project/calibrate-judge-against-human-labels", "files": project(rubric=RUBRIC_JUDGE, extra={
        "evals/labels/qa.jsonl": jsonl(LABELS)}), "steps": [
        {"script": R, "args": ["calibrate", "--feature", "qa"],
         "env": dict(FAKE, EVAL_FAKE_JUDGE={"default": "pass", "rules": [{"if": "RUDE", "verdict": "fail"}]}),
         "stdout_contains": "CALIBRATED - gates"},
        {"json": "evals/features/qa/calibration.json", "path": "items.tone.calibrated", "equals": True},
        {"json": "evals/features/qa/calibration.json", "path": "items.tone.tpr", "equals": 1.0},
        {"script": R, "args": ["calibrate", "--feature", "qa"],
         "env": dict(FAKE, EVAL_FAKE_JUDGE={"default": "pass"}), "stdout_contains": "not calibrated - report-only"},
        {"json": "evals/features/qa/calibration.json", "path": "items.tone.calibrated", "equals": False}]},
    {"id": "project/review-queues-judge-verdicts-for-labels", "files": project(rubric=RUBRIC_JUDGE), "steps": [
        {"script": R, "args": ["run", "--split", "all"], "env": dict(FAKE, EVAL_FAKE_JUDGE={"default": "unknown"})},
        {"script": R, "args": ["review", "--feature", "qa", "--n", "4"], "stdout_contains": ["[unknown]", "judge verdicts queued"]},
        {"exists": "evals/labels/qa.todo.jsonl"}]},
    {"id": "project/harness-check-on-a-wired-project", "files": {
        ".claude/settings.json": json.dumps({"enabledPlugins": {"se-harness@se-harness": True}}),
        "AGENTS.md": "<!-- se-harness:begin -->\nharness block\n<!-- se-harness:end -->\n",
        ".harness/profile.yaml": "project: {}\ngate:\n  scope: strict\n"}, "steps": [
        {"script": R, "args": ["harness-check"], "expect_exit": 0, "stdout_contains": "harness checks pass"},
        {"json": ".harness/evals-harness-check.json", "path": "results.0.ok", "equals": True}]},
    {"id": "project/harness-check-flags-an-unwired-project", "files": {".harness/profile.yaml": "project: {}\n"}, "steps": [
        {"script": R, "args": ["harness-check"], "expect_exit": 1, "stdout_contains": "gates won't fire"}]},
]

rows = ["# Project AI evals (eval-run.sh, approve-eval-change.sh, gate hooks) on scripted projects - offline.",
        "# Generated by evals/fixtures/project-evals/make_cases.py; edit that, not this file."]
for c in cases:
    c = {"kind": "project_eval", "suite": "project_eval", **c}
    rows.append(json.dumps(c))
OUT.write_text("\n".join(rows) + "\n", encoding="utf-8", newline="\n")
print(f"wrote {len(cases)} cases to {OUT}")
