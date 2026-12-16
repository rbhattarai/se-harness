"""LLM-as-judge, built to the rules the eval literature agrees on:

  * one criterion per call (a judge grading five things at once lets them bleed into each other)
  * reasoning before the verdict, and the verdict is binary-plus-abstain: pass | fail | unknown
    ("unknown" = the material does not say; it goes to human review instead of counting as a fail)
  * the judge comes from a DIFFERENT model family than whatever produced the material, to avoid
    self-preference bias. If no other family is available, the fallback is the same family but a
    different model, recorded as such; the same model never grades itself.
  * the judge model and this prompt's version are stamped on every score (versions.py)

Providers (JudgeConfig.provider):
  openai             api.openai.com chat completions          key: OPENAI_API_KEY
  azure-openai       Azure OpenAI deployment                    key: AZURE_OPENAI_API_KEY, base_url + api_version
  openai-compatible  any /chat/completions server (OpenRouter, vLLM, Ollama, LM Studio...) - base_url, family
  gemini             Google Generative Language API             key: GEMINI_API_KEY (or GOOGLE_API_KEY)
  anthropic          Anthropic Messages API                     key: ANTHROPIC_API_KEY
  claude-cli         the local `claude -p` (Anthropic family)
  command            any program: prompt on stdin, reply on stdout (Bedrock, an internal gateway...) - family
  fake               scripted verdicts for offline self-tests (EVAL_FAKE_JUDGE)
Keys are read from the environment (or the variable named by api_key_env) and never written anywhere.
"""
from __future__ import annotations

import json
import os
import re
import shlex
import shutil
import subprocess
import tempfile
import time
import urllib.error
import urllib.request
from dataclasses import dataclass, field

PROMPT_VERSION = "judge-v2"

PROMPT = """You are a strict reviewer grading ONE criterion of an artifact.
Answer only from the MATERIAL below. Do not assume anything that is not written there.

CRITERION: {question}
{definitions}{examples}
=== MATERIAL ===
{material}
=== END MATERIAL ===

First reason briefly about what the material shows for this criterion. Then decide:
  "pass"     the material clearly satisfies the criterion
  "fail"     the material does not satisfy it, contradicts it, or satisfies it only partly
  "unknown"  the material does not contain the information needed to decide either way
Reply with ONE JSON object and nothing else:
{{"reasoning": "<=60 words", "verdict": "pass" | "fail" | "unknown", "evidence": "<=20 words quoting or pointing at the material"}}"""

PROVIDER_FAMILY = {"openai": "openai", "azure-openai": "openai", "gemini": "google",
                   "anthropic": "anthropic", "claude-cli": "anthropic"}

MODEL_FAMILY = [(r"^(gpt|o\d|chatgpt|text-davinci|davinci)", "openai"), (r"gemini|gemma|palm", "google"),
                (r"claude|opus|sonnet|haiku|fable", "anthropic"), (r"llama", "meta"),
                (r"mistral|mixtral|codestral|ministral", "mistral"), (r"qwen", "alibaba"),
                (r"deepseek", "deepseek"), (r"grok", "xai"), (r"command-?r|cohere", "cohere"),
                (r"phi-?\d", "microsoft"), (r"nova", "amazon")]


def family_of_model(model: str | None) -> str | None:
    m = (model or "").lower().split("/")[-1]
    for pat, fam in MODEL_FAMILY:
        if re.search(pat, m):
            return fam
    return None


@dataclass
class JudgeConfig:
    provider: str = ""
    model: str = ""
    family: str = ""                 # required for openai-compatible / command when the model name doesn't say
    base_url: str = ""
    api_key_env: str = ""
    api_version: str = "2024-10-21"   # azure-openai only
    command: str | list = ""         # provider=command
    price_in: float | None = None     # USD per 1M input tokens (None = spend not counted, flagged)
    price_out: float | None = None
    timeout: int = 180
    max_material: int = 60000

    @classmethod
    def from_dict(cls, d: dict | None) -> "JudgeConfig":
        d = dict(d or {})
        price = d.pop("price_per_mtok", None) or {}
        cfg = cls(**{k: v for k, v in d.items() if k in cls.__dataclass_fields__})
        if price:
            cfg.price_in, cfg.price_out = price.get("input"), price.get("output")
        return cfg

    @classmethod
    def from_env(cls, provider: str | None = None, model: str | None = None, **over) -> "JudgeConfig":
        e = os.environ.get
        cfg = cls(provider=provider or e("EVAL_JUDGE_PROVIDER", ""), model=model or e("EVAL_JUDGE_MODEL", ""),
                  family=e("EVAL_JUDGE_FAMILY", ""), base_url=e("EVAL_JUDGE_BASE_URL", ""),
                  api_key_env=e("EVAL_JUDGE_API_KEY_ENV", ""), command=e("EVAL_JUDGE_COMMAND", ""))
        pin, pout = e("EVAL_JUDGE_PRICE_IN"), e("EVAL_JUDGE_PRICE_OUT")
        cfg.price_in = float(pin) if pin else None
        cfg.price_out = float(pout) if pout else None
        for k, v in over.items():
            if v not in (None, ""):
                setattr(cfg, k, v)
        return cfg

    @property
    def configured(self) -> bool:
        return bool(self.provider) and (bool(self.model) or self.provider in ("command", "fake"))

    def resolved_family(self) -> str | None:
        return (self.family or PROVIDER_FAMILY.get(self.provider) or family_of_model(self.model)
                or ("test" if self.provider == "fake" else None))

    def stamp(self) -> dict:
        return {"judge_provider": self.provider, "judge_model": self.model, "judge_family": self.resolved_family(),
                "judge_prompt": PROMPT_VERSION}


# ----------------------------------------------------------------------------- independence policy

@dataclass
class Independence:
    status: str          # independent | same-family-different-model | refused
    message: str

    @property
    def ok(self) -> bool:
        return self.status != "refused"


def independence(cfg: JudgeConfig, subject_family: str | None, subject_model: str | None,
                 allow_same_family: bool = False) -> Independence:
    """Is this judge allowed to grade material produced by (subject_family, subject_model)?"""
    if not cfg.configured:
        return Independence("refused", "no judge configured" + HOW_TO)
    jf = cfg.resolved_family()
    if not jf:
        return Independence("refused", f"can't tell which model family judge {cfg.provider}/{cfg.model} belongs to - "
                                       "set its family (judge.family / EVAL_JUDGE_FAMILY)")
    sf = (subject_family or "").lower() or family_of_model(subject_model)
    if not sf or jf != sf:
        return Independence("independent", f"judge {jf} grades {sf or 'an unknown family'}")
    if not allow_same_family:
        return Independence("refused",
                            f"the judge ({cfg.provider}/{cfg.model or '?'}) is the same model family ({jf}) as what it grades. "
                            "Use a judge from a different family; if none is available, allow the same-family fallback "
                            "with a DIFFERENT model (--allow-same-family-judge / judge.allow_same_family: true)." + HOW_TO)
    if not cfg.model or not subject_model or cfg.model.lower() == str(subject_model).lower():
        return Independence("refused",
                            f"same-family fallback needs a judge model that differs from the graded model "
                            f"(judge {cfg.model or 'unset'!s}, graded {subject_model or 'unknown - pass it explicitly'})")
    return Independence("same-family-different-model",
                        f"WARNING: judge {cfg.model} is the same family ({jf}) as {subject_model}; self-preference bias is "
                        "possible - prefer a different family and re-calibrate the judge against human labels")


HOW_TO = ("\n  configure one, e.g.:  EVAL_JUDGE_PROVIDER=openai EVAL_JUDGE_MODEL=<model> (+ OPENAI_API_KEY)"
          "\n                       EVAL_JUDGE_PROVIDER=gemini EVAL_JUDGE_MODEL=<model> (+ GEMINI_API_KEY)"
          "\n  or pass --judge-provider/--judge-model; or skip judge items with --no-judge")


# ----------------------------------------------------------------------------- verdicts

@dataclass
class Verdict:
    question: str
    verdict: str                     # pass | fail | unknown | error
    reasoning: str = ""
    evidence: str = ""
    cost_usd: float | None = 0.0
    tokens: dict = field(default_factory=dict)

    @property
    def passed(self) -> bool:
        return self.verdict == "pass"


def build_prompt(material: str, item: dict, max_material: int = 60000) -> str:
    q = item.get("question") or item.get("criterion") or ""
    defs = ""
    if item.get("pass"):
        defs += f"PASS means: {item['pass']}\n"
    if item.get("fail"):
        defs += f"FAIL means: {item['fail']}\n"
    ex = ""
    exs = item.get("examples") or {}
    for label in ("pass", "fail"):
        for e in (exs.get(label) or [])[:3]:
            ex += f"Example of {label.upper()}: {str(e)[:600]}\n"
    if ex:
        ex = "\n" + ex
    if len(material) > max_material:
        material = material[:max_material] + "\n[... material truncated ...]"
    return PROMPT.format(question=q, definitions=defs, examples=ex, material=material)


def parse_reply(text: str) -> tuple[str, str, str]:
    m = re.search(r"\{.*\}", text or "", re.S)
    obj = {}
    if m:
        try:
            obj = json.loads(m.group(0))
        except json.JSONDecodeError:
            obj = {}
    v = str(obj.get("verdict") or obj.get("answer") or "").strip().lower()
    v = {"yes": "pass", "no": "fail", "true": "pass", "false": "fail", "n/a": "unknown"}.get(v, v)
    if v not in ("pass", "fail", "unknown"):
        return "error", "", f"unparseable judge reply: {(text or '')[:80]!r}"
    return v, str(obj.get("reasoning", ""))[:400], str(obj.get("evidence", ""))[:160]


# ----------------------------------------------------------------------------- providers

def _cost(cfg: JudgeConfig, tin: int, tout: int) -> float | None:
    if cfg.price_in is None or cfg.price_out is None:
        return None
    return tin / 1e6 * cfg.price_in + tout / 1e6 * cfg.price_out


def _key(cfg: JudgeConfig, *defaults: str) -> str:
    for name in ([cfg.api_key_env] if cfg.api_key_env else []) + list(defaults):
        v = os.environ.get(name)
        if v:
            return v
    raise RuntimeError(f"judge provider {cfg.provider}: API key not set ({cfg.api_key_env or ' or '.join(defaults)})")


def _post(url: str, body: dict, headers: dict, timeout: int) -> dict:
    data = json.dumps(body).encode()
    last = None
    for attempt in range(3):
        req = urllib.request.Request(url, data=data, method="POST",
                                     headers={"Content-Type": "application/json", **headers})
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return json.loads(r.read().decode("utf-8"))
        except urllib.error.HTTPError as e:
            last = f"HTTP {e.code}: {e.read()[:200]!r}"
            if e.code not in (408, 429, 500, 502, 503, 504):
                break
        except (urllib.error.URLError, TimeoutError) as e:
            last = str(e)
        time.sleep(2 * (attempt + 1))
    raise RuntimeError(f"judge request failed: {last}")


def _chat(cfg: JudgeConfig, prompt: str, url: str, headers: dict) -> tuple[str, float | None, dict]:
    body = {"model": cfg.model, "temperature": 0, "messages": [{"role": "user", "content": prompt}]}
    d = _post(url, body, headers, cfg.timeout)
    text = ((d.get("choices") or [{}])[0].get("message") or {}).get("content") or ""
    u = d.get("usage") or {}
    tin, tout = int(u.get("prompt_tokens") or 0), int(u.get("completion_tokens") or 0)
    return text, _cost(cfg, tin, tout), {"in": tin, "out": tout}


def _call(cfg: JudgeConfig, prompt: str) -> tuple[str, float | None, dict]:
    p = cfg.provider
    if p == "openai":
        base = (cfg.base_url or "https://api.openai.com/v1").rstrip("/")
        return _chat(cfg, prompt, base + "/chat/completions", {"Authorization": "Bearer " + _key(cfg, "OPENAI_API_KEY")})
    if p == "openai-compatible":
        if not cfg.base_url:
            raise RuntimeError("openai-compatible judge needs base_url")
        headers = {}
        try:
            headers["Authorization"] = "Bearer " + _key(cfg, "OPENAI_API_KEY")
        except RuntimeError:
            pass                                              # local servers (Ollama, vLLM) often need no key
        return _chat(cfg, prompt, cfg.base_url.rstrip("/") + "/chat/completions", headers)
    if p == "azure-openai":
        if not cfg.base_url:
            raise RuntimeError("azure-openai judge needs base_url (https://<resource>.openai.azure.com)")
        url = f"{cfg.base_url.rstrip('/')}/openai/deployments/{cfg.model}/chat/completions?api-version={cfg.api_version}"
        return _chat(cfg, prompt, url, {"api-key": _key(cfg, "AZURE_OPENAI_API_KEY")})
    if p == "gemini":
        base = (cfg.base_url or "https://generativelanguage.googleapis.com/v1beta").rstrip("/")
        d = _post(f"{base}/models/{cfg.model}:generateContent",
                  {"contents": [{"role": "user", "parts": [{"text": prompt}]}], "generationConfig": {"temperature": 0}},
                  {"x-goog-api-key": _key(cfg, "GEMINI_API_KEY", "GOOGLE_API_KEY")}, cfg.timeout)
        parts = (((d.get("candidates") or [{}])[0].get("content") or {}).get("parts") or [])
        text = "".join(str(x.get("text", "")) for x in parts)
        u = d.get("usageMetadata") or {}
        tin, tout = int(u.get("promptTokenCount") or 0), int(u.get("candidatesTokenCount") or 0)
        return text, _cost(cfg, tin, tout), {"in": tin, "out": tout}
    if p == "anthropic":
        base = (cfg.base_url or "https://api.anthropic.com").rstrip("/")
        d = _post(base + "/v1/messages", {"model": cfg.model, "max_tokens": 600, "temperature": 0,
                                          "messages": [{"role": "user", "content": prompt}]},
                  {"x-api-key": _key(cfg, "ANTHROPIC_API_KEY"), "anthropic-version": "2023-06-01"}, cfg.timeout)
        text = "".join(b.get("text", "") for b in d.get("content") or [] if b.get("type") == "text")
        u = d.get("usage") or {}
        tin, tout = int(u.get("input_tokens") or 0), int(u.get("output_tokens") or 0)
        return text, _cost(cfg, tin, tout), {"in": tin, "out": tout}
    if p == "claude-cli":
        return _claude_cli(cfg, prompt)
    if p == "command":
        argv = cfg.command if isinstance(cfg.command, list) else shlex.split(str(cfg.command))
        if not argv:
            raise RuntimeError("command judge needs judge.command")
        r = subprocess.run(argv, input=prompt, capture_output=True, text=True, encoding="utf-8",
                           errors="replace", timeout=cfg.timeout)
        if r.returncode != 0:
            raise RuntimeError(f"judge command exited {r.returncode}: {r.stderr.strip()[:200]}")
        out = r.stdout
        try:
            env = json.loads(out)
            if isinstance(env, dict) and "text" in env:
                return str(env["text"]), env.get("cost_usd"), {}
        except json.JSONDecodeError:
            pass
        return out, None, {}
    if p == "fake":
        return _fake(prompt), 0.0, {}
    raise RuntimeError(f"unknown judge provider {p!r}")


def _claude_cli(cfg: JudgeConfig, prompt: str) -> tuple[str, float | None, dict]:
    override = os.environ.get("EVAL_CLAUDE_BIN")
    exe = (json.loads(override) if override and override.lstrip().startswith("[") else [override]) if override \
        else [shutil.which("claude") or "claude"]
    cmd = [*exe, "-p", "--output-format", "json", "--setting-sources", "project", "--strict-mcp-config",
           "--permission-mode", "dontAsk", "--max-budget-usd", "0.50", "--no-session-persistence"]
    if cfg.model:
        cmd += ["--model", cfg.model]
    with tempfile.TemporaryDirectory(prefix="se-judge-") as td:
        p = subprocess.run(cmd, cwd=td, capture_output=True, text=True, encoding="utf-8", errors="replace",
                           timeout=cfg.timeout, input=prompt)   # stdin: material can exceed the Windows argv limit
    try:
        outer = json.loads(p.stdout)
    except json.JSONDecodeError:
        raise RuntimeError("claude-cli judge returned a non-JSON envelope")
    return str(outer.get("result", "")), float(outer.get("total_cost_usd") or 0.0), {}


def _fake(prompt: str) -> str:
    """EVAL_FAKE_JUDGE: a verdict word, 'garbage', or JSON {"default": v, "rules": [{"if": substr, "verdict": v}]}"""
    spec = os.environ.get("EVAL_FAKE_JUDGE", "pass")
    crit = re.search(r"^CRITERION: (.*)$", prompt, re.M)
    crit_text = crit.group(1) if crit else ""
    verdict = spec
    if spec.lstrip().startswith("{"):
        d = json.loads(spec)
        verdict = d.get("default", "pass")
        for r in d.get("rules", []):
            if r["if"] in crit_text or r["if"] in prompt:
                verdict = r["verdict"]
                break
    if verdict == "garbage":
        return "I think it is probably fine."
    return json.dumps({"reasoning": "scripted", "verdict": verdict, "evidence": crit_text[:40]})


# ----------------------------------------------------------------------------- entry points

def judge_item(cfg: JudgeConfig, material: str, item: dict, budget=None) -> Verdict:
    q = item.get("question") or item.get("criterion") or ""
    if budget is not None:
        budget.before_call("judge")
    try:
        text, cost, tokens = _call(cfg, build_prompt(material, item, cfg.max_material))
    except Exception as e:  # noqa: BLE001 - a judge failure is an error verdict, never a pass
        return Verdict(q, "error", evidence=str(e)[:160], cost_usd=0.0)
    if budget is not None:
        budget.add(cost)
    v, reasoning, evidence = parse_reply(text)
    return Verdict(q, v, reasoning, evidence, cost, tokens)


def judge_items(cfg: JudgeConfig, material: str, items: list[dict], budget=None) -> list[Verdict]:
    """One call per criterion, in order."""
    return [judge_item(cfg, material, it, budget) for it in items]
