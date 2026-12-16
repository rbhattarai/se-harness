# Failure modes

Error analysis for this project's AI features: read real traces (or eval trials), write one short
note per failure (open coding), then group the notes into the modes below (axial coding). Each mode
that matters becomes a rubric item and at least one case. Update the counts after each review.

| Mode | Feature | Category | Count | Example (case / trace id) | Rubric item | Status |
|---|---|---|---|---|---|---|
| _e.g. answers from memory instead of the retrieved policy_ | support-answer | groundedness | 7 | trace:4f2a… | grounded_in_context | covered |

Categories to check every review: judgment, groundedness, execution (tools), completion (claims done
when it isn't), propagation (an early mistake carried forward).
