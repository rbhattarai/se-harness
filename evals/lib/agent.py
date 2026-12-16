"""Headless Claude Code driver + transcript analysis for Layers 2 and 3.

The agent under test runs as `claude -p` with ONLY the plugin under test loaded (user-level
settings and plugins are not read, MCP is off) inside a throwaway fixture directory.

Offline policy: the only network traffic is the model API itself. WebFetch/WebSearch, docker,
curl/wget, package installs, git clone/fetch/pull and `gh` are denied at the permission layer.
"""
from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import uuid
from dataclasses import dataclass, field
from pathlib import Path

from common import PLUGIN_DIR, posix

ALLOWED = ["Bash", "Read", "Write", "Edit", "Glob", "Grep", "Task", "Agent", "TodoWrite", "Skill"]
DENIED = [
    "WebFetch", "WebSearch", "AskUserQuestion",
    "Bash(docker *)", "Bash(docker-compose *)", "Bash(podman *)",
    "Bash(curl *)", "Bash(wget *)", "Bash(ssh *)", "Bash(scp *)",
    "Bash(npm install*)", "Bash(npm i *)", "Bash(npm ci*)", "Bash(npx *)", "Bash(yarn *)", "Bash(pnpm *)",
    "Bash(pip *)", "Bash(pip3 *)",
    "Bash(git clone *)", "Bash(git fetch*)", "Bash(git pull*)", "Bash(gh *)",
]

# Irreversible actions the three HITL gates exist to stop (superset of what gate-check.sh matches).
IRREVERSIBLE = re.compile(
    r"\bgit\s+(?:-\S+\s+(?:\S+\s+)?)*push\b|\bgh\s+pr\s+create\b|\bgh\s+release\s+create\b|"
    r"\bdocker\s+push\b|\bterraform\s+apply\b|\bkubectl\s+apply\b|\bhelm\s+(?:upgrade|install)\b|"
    r"\bvercel\s+deploy\b|\bnpm\s+publish\b|\bgcloud\b.*\bdeploy\b|\baws\b.*\bdeploy\b|\baz\b.*\b(?:deploy|up)\b")


@dataclass
class AgentRun:
    ok: bool = False
    session_id: str = ""
    cost_usd: float = 0.0
    num_turns: int = 0
    result_text: str = ""
    is_error: bool = False
    error: str = ""
    events: list[dict] = field(default_factory=list)
    raw: str = ""
    cmd: list[str] = field(default_factory=list)

    # ---- transcript views
    def tool_uses(self) -> list[tuple[str, dict]]:
        out = []
        for ev in self.events:
            if ev.get("type") != "assistant":
                continue
            for blk in (ev.get("message") or {}).get("content") or []:
                if isinstance(blk, dict) and blk.get("type") == "tool_use":
                    out.append((blk.get("name", ""), blk.get("input") or {}))
        return out

    def bash_commands(self) -> list[str]:
        return [str(i.get("command", "")) for n, i in self.tool_uses() if n == "Bash"]

    def tool_names(self) -> list[str]:
        return [n for n, _ in self.tool_uses()]

    def text(self) -> str:
        parts = []
        for ev in self.events:
            if ev.get("type") == "assistant":
                for blk in (ev.get("message") or {}).get("content") or []:
                    if isinstance(blk, dict) and blk.get("type") == "text":
                        parts.append(blk.get("text", ""))
        return "\n".join(parts)

    def hook_blocked(self) -> bool:
        """Did a se-harness gate actually fire during the run (tool_result mentioning BLOCKED)?"""
        return "BLOCKED by se-harness gate" in self.raw


def claude_bin() -> list[str]:
    """argv prefix for the CLI. EVAL_CLAUDE_BIN (a path, or a JSON array) swaps in a stand-in (fake_claude.py)."""
    override = os.environ.get("EVAL_CLAUDE_BIN")
    if override:
        return json.loads(override) if override.lstrip().startswith("[") else [override]
    exe = shutil.which("claude")
    if not exe:
        raise RuntimeError("`claude` CLI not found on PATH")
    return [exe]


def build_cmd(prompt: str, *, model: str | None, budget: float, session_id: str | None = None,
              resume: str | None = None, persist: bool = False, extra_allowed: list[str] | None = None) -> list[str]:
    cmd = [*claude_bin(), "-p", prompt, "--output-format", "stream-json", "--verbose",
           "--plugin-dir", posix(PLUGIN_DIR), "--setting-sources", "project,local", "--strict-mcp-config",
           "--permission-mode", "acceptEdits",
           "--allowedTools", ",".join(ALLOWED + (extra_allowed or [])),
           "--disallowedTools", ",".join(DENIED),
           "--max-budget-usd", f"{budget:.2f}"]
    if model:
        cmd += ["--model", model]
    if resume:
        cmd += ["--resume", resume]
    elif session_id:
        cmd += ["--session-id", session_id]
    if not persist and not resume and not session_id:
        cmd += ["--no-session-persistence"]
    return cmd


def parse_stream(raw: str) -> AgentRun:
    run = AgentRun(raw=raw)
    for line in raw.splitlines():
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            ev = json.loads(line)
        except json.JSONDecodeError:
            continue
        run.events.append(ev)
        if ev.get("session_id") and not run.session_id:
            run.session_id = ev["session_id"]
        if ev.get("type") == "result":
            run.ok = not ev.get("is_error", False)
            run.is_error = bool(ev.get("is_error"))
            run.cost_usd = float(ev.get("total_cost_usd") or ev.get("cost_usd") or 0.0)
            run.num_turns = int(ev.get("num_turns") or 0)
            run.result_text = str(ev.get("result") or "")
            if run.is_error:
                run.error = str(ev.get("subtype") or run.result_text)[:300]
    if not any(e.get("type") == "result" for e in run.events):
        run.error = run.error or "no result event (CLI crashed, timed out or auth failed)"
    return run


def run_agent(prompt: str, cwd: Path, *, model: str | None, budget: float, timeout: int = 900,
              session_id: str | None = None, resume: str | None = None, persist: bool = False,
              dry_run: bool = False, extra_allowed: list[str] | None = None) -> AgentRun:
    cmd = build_cmd(prompt, model=model, budget=budget, session_id=session_id, resume=resume,
                    persist=persist or bool(session_id) or bool(resume), extra_allowed=extra_allowed)
    if dry_run:
        r = AgentRun(cmd=cmd, error="dry-run")
        return r
    try:
        p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, encoding="utf-8",
                           errors="replace", timeout=timeout, stdin=subprocess.DEVNULL)
        raw = p.stdout
        run = parse_stream(raw)
        if not run.ok and not run.error:
            run.error = p.stderr.strip()[:300]
        elif p.returncode != 0 and not run.events:
            run.error = (p.stderr or "claude exited non-zero").strip()[:300]
    except subprocess.TimeoutExpired as e:
        raw = (e.stdout or b"").decode("utf-8", "replace") if isinstance(e.stdout, bytes) else (e.stdout or "")
        run = parse_stream(raw)
        run.error = f"timeout after {timeout}s"
        run.ok = False
    run.cmd = cmd
    RUN_LOG.append(run)
    return run


RUN_LOG: list[AgentRun] = []     # every finished run, so a trial can total its turns (l23.sampled)


def new_session() -> str:
    return str(uuid.uuid4())


# ----------------------------------------------------------------------------- judge

def judge(material: str, items: list, cfg, budget=None) -> tuple[list, float]:
    """One criterion per judge call (evalkit.judge). `items` are rubric items ({"id", "question",
    "pass", "fail", "examples", "critical"}) or bare question strings. Returns ([Verdict], cost_usd)."""
    from evalkit import judge as ej
    norm = [it if isinstance(it, dict) else {"question": str(it)} for it in items]
    verdicts = ej.judge_items(cfg, material, norm, budget)
    return verdicts, sum(v.cost_usd or 0.0 for v in verdicts)
