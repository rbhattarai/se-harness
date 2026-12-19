---
id: REQ-000            # unique, threads through branch / commits / PR / story
status: draft          # draft → approved (HUMAN ONLY: approve-requirement.sh) → in-progress → done
size: ""              # S | M | L — scope triage result (step 2b)
parent: ""            # epic REQ id when this is one phase of a larger change
phase: ""             # phase number/name within the parent
story: ""              # Jira story key once created (system of record — A5 #4)
test_cases: []         # XRay/Zephyr keys once created
ai_features: []        # eval features (evals/eval.config.json) this REQ changes; the gate then needs
                       # their req-tagged eval cases to pass on HEAD (`eval-run.sh gate --req`)
egm_design: ""         # methodology: egm only — repo-relative path of the EGM design doc
                       # (docs/designs/<feature>.md); approving this REQ approves that file too
created: YYYY-MM-DD
goal: ""               # one sentence — the user's original ask
---

# REQ-000: <title>

## Context
<Why now. What the memory deep-dive found: impacted code (graph query results), related
PRDs/decisions (wiki pages), prior attempts (session log). Cite sources as [[wiki-links]].>

## Refined requirement
<The unambiguous statement produced after grilling. No untestable words ("fast", "better").>

## Acceptance criteria
- [ ] <testable criterion 1>
- [ ] <testable criterion 2>

## Out of scope
- <explicitly excluded items surfaced during grilling>

## Contract changes
<Only for a workspace: the workspace.yaml contracts this REQ deliberately changes, one per line, by
name or file (e.g. `- loan-api (loan-webapp/openapi.yaml)`). Approval covers this list, and
contract-check.sh lets a push through for exactly these, still naming their consumers. Delete the
section when no contract changes; an undeclared contract change still blocks the push.>

## Impact
<Blast radius: services/modules touched, contracts affected (check workspace provides/consumes),
migration or config changes needed.>

## Open questions
- <anything the user deferred — must be empty before status can be approved>
