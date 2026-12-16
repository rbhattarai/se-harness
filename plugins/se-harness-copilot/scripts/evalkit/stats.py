"""Small, dependency-free statistics for evals.

pass@k  probability that at least one of k trials succeeds   (one success is enough)
pass^k  probability that all k trials succeed                 (consistency; customer-facing agents)
Both use the unbiased estimators over n >= k observed trials with c successes, so a case run
n=5 times can still report k=3. With k == n they reduce to "any passed" and "all passed".
"""
from __future__ import annotations

import math


def _comb(n: int, k: int) -> int:
    return math.comb(n, k) if 0 <= k <= n else 0


def pass_at_k(n: int, c: int, k: int) -> float:
    if n <= 0 or k <= 0:
        return 0.0
    k = min(k, n)
    if n - c < k:
        return 1.0
    return 1.0 - _comb(n - c, k) / _comb(n, k)


def pass_hat_k(n: int, c: int, k: int) -> float:
    if n <= 0 or k <= 0:
        return 0.0
    k = min(k, n)
    return _comb(c, k) / _comb(n, k)


def mcnemar_exact(b: int, c: int) -> float:
    """Two-sided exact McNemar p-value for paired pass/fail outcomes.

    b = cases that passed before and fail now, c = cases that failed before and pass now.
    Only discordant pairs carry information; with none, there is no evidence of a change (p = 1).
    """
    n = b + c
    if n == 0:
        return 1.0
    k = min(b, c)
    tail = sum(_comb(n, i) for i in range(k + 1)) / (2 ** n)
    return min(1.0, 2.0 * tail)


def wilson(successes: int, n: int, z: float = 1.96) -> tuple[float, float]:
    """95% Wilson score interval for a pass rate; honest for small n, unlike mean +/- 2 sd."""
    if n <= 0:
        return (0.0, 1.0)
    p = successes / n
    den = 1 + z * z / n
    centre = (p + z * z / (2 * n)) / den
    half = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / den
    return (max(0.0, centre - half), min(1.0, centre + half))


def rates(confusion: dict[str, int]) -> dict[str, float | None]:
    """Judge-vs-human agreement. confusion keys: tp, fn, tn, fp (positive = human says PASS)."""
    tp, fn, tn, fp = (confusion.get(k, 0) for k in ("tp", "fn", "tn", "fp"))
    return {
        "tpr": tp / (tp + fn) if tp + fn else None,     # of the passes a human saw, share the judge also passed
        "tnr": tn / (tn + fp) if tn + fp else None,     # of the failures a human saw, share the judge also failed
        "n": tp + fn + tn + fp,
    }
