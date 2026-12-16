# Targets: how the evals call each AI feature

A target is a small adapter, in the project's own language, that the runner starts once per trial:

- **stdin**: the case as JSON: `{"id": ..., "input": {...}, "expect": {...}, "tags": {...}}`.
  The case's `reference` is never sent.
- **stdout**: one JSON object. Only `output` is required:

```json
{"output": "text or JSON",
 "tool_calls": [{"name": "lookup_order", "args": {"id": "A-1"}}],
 "context": [{"id": "policy-12", "text": "..."}],
 "state": {"ticket": {"status": "resolved"}},
 "turns": 3,
 "usage": {"input_tokens": 812, "output_tokens": 95},
 "cost_usd": 0.0021}
```

Call the real entry point of the feature (the same function production calls), with production
prompts and settings. Don't re-implement the feature here, or you'll be testing a copy.

Python:
```python
#!/usr/bin/env python3
import json, sys
from app.support import answer          # the real entry point
case = json.load(sys.stdin)
r = answer(case["input"]["question"])   # return tool calls / retrieved docs / usage if you can
print(json.dumps({"output": r.text, "context": r.sources, "usage": r.usage}))
```

Node/TypeScript (`node --import tsx targets/support-answer.ts`):
```ts
import { answer } from "../../src/support/answer";
const input = JSON.parse(require("fs").readFileSync(0, "utf8"));
answer(input.input.question).then((r) => console.log(JSON.stringify({ output: r.text, usage: r.usage })));
```

Register it in `eval.config.json` under `features.<name>.target.command`, with the feature's model
`family` and `model` (so the judge can be chosen from a different family).
