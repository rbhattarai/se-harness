"""A spend cap for model-backed eval runs.

Default cap: $15 per run (one invocation of run-evals.py / eval-run.sh). The cap counts every
model call the run makes: the agent or product under test AND the judge.

  * Before the run: if the estimated cost exceeds the cap, ask before starting.
  * During the run: once spend reaches the cap, ask before the next paid call. Each call carries its
    own per-call limit, so the overshoot is at most one call's limit.
  * Nobody to ask (no terminal: CI, or an agent running the script): stop, keep the partial results,
    exit with BUDGET_EXIT so the caller - a human, or Claude via AskUserQuestion - decides and can
    resume with --resume <results file>.

"Continue" raises the cap by the original amount, so a runaway run still has to ask again.
"""
from __future__ import annotations

import os
import sys

DEFAULT_CAP_USD = 15.0
BUDGET_EXIT = 3


class BudgetExceeded(Exception):
    def __init__(self, spent: float, cap: float, where: str = ""):
        self.spent, self.cap, self.where = spent, cap, where
        super().__init__(f"eval budget reached: ${spent:.2f} spent of a ${cap:.2f} cap{(' at ' + where) if where else ''}")


def _interactive() -> bool:
    if os.environ.get("EVAL_NONINTERACTIVE") == "1":
        return False
    try:
        return sys.stdin.isatty() and sys.stderr.isatty()
    except (AttributeError, ValueError):
        return False


class Budget:
    def __init__(self, cap: float | None = DEFAULT_CAP_USD, *, yes: bool = False,
                 interactive: bool | None = None, ask=None):
        self.cap = cap if cap and cap > 0 else None     # None = uncapped (only via an explicit 0)
        self.step = self.cap
        self.spent = 0.0
        self.unpriced_calls = 0
        self.yes = yes
        self.interactive = _interactive() if interactive is None else interactive
        self._ask = ask or self._ask_tty
        self.extensions = 0

    # -- questions ------------------------------------------------------------------------------
    @staticmethod
    def _ask_tty(question: str) -> bool:
        sys.stderr.write(question + " [y/N] ")
        sys.stderr.flush()
        try:
            return sys.stdin.readline().strip().lower() in ("y", "yes")
        except (EOFError, KeyboardInterrupt):
            return False

    def _may_continue(self, question: str) -> bool:
        if self.yes:
            return True
        if not self.interactive:
            return False
        return self._ask(question)

    # -- checks ---------------------------------------------------------------------------------
    def preflight(self, estimate: float, detail: str = "") -> None:
        """Raise BudgetExceeded if the estimate is over the cap and the user doesn't agree to it."""
        if self.cap is None or estimate <= self.cap:
            return
        extra = f" ({detail})" if detail else ""
        q = (f"Estimated eval cost ${estimate:.2f} is over the ${self.cap:.2f} cap{extra}. "
             f"Run anyway? (spend is still checked again at every further ${self.cap:.2f})")
        if not self._may_continue(q):
            raise BudgetExceeded(0.0, self.cap, f"preflight estimate ${estimate:.2f}")

    def before_call(self, where: str = "") -> None:
        """Call before every paid model call."""
        if self.cap is None or self.spent < self.cap:
            return
        q = f"Eval spend reached ${self.spent:.2f} (cap ${self.cap:.2f}). Continue for up to another ${self.step:.2f}?"
        if self._may_continue(q):
            self.cap += self.step
            self.extensions += 1
            return
        raise BudgetExceeded(self.spent, self.cap, where)

    def add(self, cost: float | None) -> None:
        if cost is None:
            self.unpriced_calls += 1
            return
        self.spent += max(0.0, float(cost))

    def summary(self) -> dict:
        return {"cap_usd": self.cap, "spent_usd": round(self.spent, 4), "extensions": self.extensions,
                "unpriced_calls": self.unpriced_calls}
