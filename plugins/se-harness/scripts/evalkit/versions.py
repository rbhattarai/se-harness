"""What produced a score. Every results file carries a `versions` block; comparing two runs whose
versions differ in an unexpected way (a different judge model, an edited rubric) is flagged, because
the scores are then not comparable."""
from __future__ import annotations

import hashlib
import subprocess
from pathlib import Path


def git_state(root: Path) -> dict:
    def g(*a: str) -> str:
        try:
            p = subprocess.run(["git", *a], cwd=root, capture_output=True, text=True, timeout=20)
            return p.stdout.strip() if p.returncode == 0 else ""
        except (OSError, subprocess.SubprocessError):
            return ""
    sha = g("rev-parse", "HEAD")
    dirty = bool(g("status", "--porcelain", "--untracked-files=no"))
    return {"git_sha": sha[:12] if sha else "", "dirty": dirty}


def file_hash(path: Path) -> str:
    """sha256 of a text file with CR removed - the same normalisation eval-approval.sh uses."""
    data = Path(path).read_bytes().replace(b"\r", b"")
    return "sha256:" + hashlib.sha256(data).hexdigest()


def tree_hash(root: Path, globs: list[str]) -> str:
    """One short hash over every matching file (path + CR-stripped content), order-independent."""
    h = hashlib.sha256()
    files: set[Path] = set()
    for gl in globs:
        files.update(p for p in Path(root).glob(gl) if p.is_file())
    for p in sorted(files, key=lambda x: x.as_posix()):
        h.update(p.relative_to(root).as_posix().encode())
        h.update(b"\0")
        h.update(p.read_bytes().replace(b"\r", b""))
        h.update(b"\0")
    return h.hexdigest()[:16]


COMPARABLE_KEYS = ("judge_provider", "judge_model", "judge_prompt", "rubrics", "agent_model", "target_model")


def diff(a: dict, b: dict) -> list[str]:
    """Version fields that changed between two runs and make their scores not directly comparable."""
    out = []
    for k in COMPARABLE_KEYS:
        if k in a or k in b:
            if a.get(k) != b.get(k):
                out.append(f"{k}: {a.get(k)!r} -> {b.get(k)!r}")
    return out
