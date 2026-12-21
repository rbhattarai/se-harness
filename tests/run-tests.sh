#!/usr/bin/env bash
# run-tests.sh — repo test suite: manifest integrity, version lockstep, plugin structure,
# generated-variant completeness, script syntax, and open-source hygiene files.
# Runs anywhere bash + python are available (CI: ubuntu-latest; local: Git Bash).
#
# usage: bash tests/run-tests.sh
#   TESTS_COUNT_FILE=<path>  (optional) write the passing-test count to <path> (for CI badge)

set -u
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 2

PY=""
for c in python3 python; do
  if "$c" -c "pass" >/dev/null 2>&1; then PY="$c"; break; fi
done
[ -n "$PY" ] || { echo "ERROR: python not found"; exit 2; }

PASS=0; FAIL=0
check() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1)); echo "FAIL: $desc"
  fi
}

json_valid() { "$PY" -c "import json,sys; json.load(open(sys.argv[1], encoding='utf-8'))" "$1"; }
json_field() { "$PY" -c "
import json,sys
d=json.load(open(sys.argv[1], encoding='utf-8'))
for k in sys.argv[2].split('.'): d=d[k]
assert isinstance(d,str) and d.strip(), 'empty'
print(d)" "$1" "$2"; }
get_field() { awk -v f="$1" '/^---$/{n++; next} n==1 && $0 ~ "^"f": " {sub("^"f": ",""); print; exit}' "$2"; }

# --- manifests: valid JSON ---
for j in .claude-plugin/marketplace.json .github/plugin/marketplace.json \
         plugins/se-harness/.claude-plugin/plugin.json plugins/se-harness-copilot/plugin.json \
         plugins/se-harness-copilot/hooks.json plugins/se-harness/registry/recommendations.json \
         plugins/se-harness/hooks/hooks.json; do
  [ -f "$j" ] && check "valid JSON: $j" json_valid "$j"
done

# --- manifests: required fields ---
for f in name version description license; do
  check "se-harness plugin.json has $f" json_field plugins/se-harness/.claude-plugin/plugin.json "$f"
  check "se-harness-copilot plugin.json has $f" json_field plugins/se-harness-copilot/plugin.json "$f"
done
check "marketplace.json has name" json_field .claude-plugin/marketplace.json name
check "marketplace.json has metadata.version" json_field .claude-plugin/marketplace.json metadata.version
check "marketplace.json has owner.name" json_field .claude-plugin/marketplace.json owner.name

# --- version lockstep: plugin.json == marketplace == build-script heredoc == copilot variant ---
V_PLUGIN=$(json_field plugins/se-harness/.claude-plugin/plugin.json version 2>/dev/null)
V_MARKET=$(json_field .claude-plugin/marketplace.json metadata.version 2>/dev/null)
V_COPILOT=$(json_field plugins/se-harness-copilot/plugin.json version 2>/dev/null)
V_SCRIPT=$(grep -m1 -oE '"version": "[0-9][0-9a-zA-Z.-]*"' plugins/se-harness/scripts/build-copilot-plugin.sh | grep -oE '[0-9][0-9a-zA-Z.-]*')
check "version lockstep: plugin.json == marketplace metadata.version" test "$V_PLUGIN" = "$V_MARKET"
check "version lockstep: plugin.json == build-script heredoc" test "$V_PLUGIN" = "$V_SCRIPT"
check "version lockstep: plugin.json == generated copilot plugin.json" test "$V_PLUGIN" = "$V_COPILOT"

# --- marketplace mirror is byte-identical to the source of truth ---
check "mirror .github/plugin/marketplace.json matches .claude-plugin/" \
  cmp -s .claude-plugin/marketplace.json .github/plugin/marketplace.json

# --- agents: frontmatter contract (build script depends on name/description) ---
for f in plugins/se-harness/agents/*.md; do
  b=$(basename "$f")
  check "agent $b: frontmatter name" test -n "$(get_field name "$f")"
  check "agent $b: frontmatter description" test -n "$(get_field description "$f")"
done

# --- skills: SKILL.md with description, shared verbatim across ecosystems ---
for d in plugins/se-harness/skills/*/; do
  s=$(basename "$d")
  check "skill $s: SKILL.md exists" test -f "$d/SKILL.md"
  check "skill $s: frontmatter description" test -n "$(get_field description "$d/SKILL.md")"
  check "skill $s: copied into copilot variant" cmp -s "$d/SKILL.md" "plugins/se-harness-copilot/skills/$s/SKILL.md"
done

# --- commands: description frontmatter + generated copilot counterparts ---
for f in plugins/se-harness/commands/*.md; do
  c=$(basename "$f" .md)
  check "command $c: frontmatter description" test -n "$(get_field description "$f")"
  check "command $c: copilot command generated" test -f "plugins/se-harness-copilot/commands/$c.md"
  check "command $c: copilot command-skill generated" test -f "plugins/se-harness-copilot/skills/$c/SKILL.md"
  check "command $c: copilot rewrite left no CLAUDE_PLUGIN_ROOT" \
    bash -c "! grep -q 'CLAUDE_PLUGIN_ROOT' 'plugins/se-harness-copilot/commands/$c.md'"
done

# --- generated agents: one .agent.md per source agent ---
for f in plugins/se-harness/agents/*.md; do
  n=$(get_field name "$f")
  check "agent $n: copilot .agent.md generated" test -f "plugins/se-harness-copilot/agents/$n.agent.md"
done

# --- scripts: bash syntax ---
for f in plugins/se-harness/scripts/*.sh tests/run-tests.sh; do
  check "bash -n: $f" bash -n "$f"
done

# --- wiki-lint.sh: functional checks on fixture wikis ---
WL_FIX=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
WL_OUT="$WL_FIX.out"
printf '# Index\n\n- [payments](payments.md) — x\n- [ghost](ghost.md) — x\n' > "$WL_FIX/index.md"
printf '# Log\n' > "$WL_FIX/log.md"
printf '# Payments\n\nSee [[refunds]].\n\n## CONTRADICTION here\n\nsources: X, ingested 2026-07-15\n' > "$WL_FIX/payments.md"
i=0; while [ "$i" -lt 160 ]; do echo "filler $i" >> "$WL_FIX/payments.md"; i=$((i + 1)); done
printf '# Refunds\n' > "$WL_FIX/refunds.md"
printf '# Lonely\n\nsources: Y, ingested 2026-07-10\n' > "$WL_FIX/lonely.md"
printf '# Secrets\n\npassword = "hunter2-value"\n\nsources: Z, ingested 2026-07-12\n' > "$WL_FIX/secrets.md"
bash plugins/se-harness/scripts/wiki-lint.sh "$WL_FIX" > "$WL_OUT" 2>&1
WL_CODE=$?
check "wiki-lint exits 1 on findings" test "$WL_CODE" -eq 1
for tag in MISSING-FROM-INDEX DANGLING-INDEX-LINK ORPHAN NO-SOURCES CONTRADICTION OVERSIZE SECRET-HIT; do
  check "wiki-lint reports $tag" grep -q "$tag" "$WL_OUT"
done
check "wiki-lint never echoes secret content" bash -c "! grep -q hunter2 $WL_OUT"
WL_CLEAN=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
printf '# Index\n\n- [a](a.md) — x\n- [b](b.md) — x\n' > "$WL_CLEAN/index.md"
printf '# Log\n' > "$WL_CLEAN/log.md"
printf '# A\n\nSee [[b]].\n\nsources: X, ingested 2026-07-15\n' > "$WL_CLEAN/a.md"
printf '# B\n\nSee [[a]].\n\nsources: Y, ingested 2026-07-15\n' > "$WL_CLEAN/b.md"
bash plugins/se-harness/scripts/wiki-lint.sh "$WL_CLEAN" > "$WL_OUT" 2>&1
WL_CODE=$?
check "wiki-lint exits 0 when clean" test "$WL_CODE" -eq 0
check "wiki-lint reports clean" grep -q "wiki-lint: clean" "$WL_OUT"
check "wiki-lint exits 2 on missing dir" \
  bash -c 'bash plugins/se-harness/scripts/wiki-lint.sh "$0" >/dev/null 2>&1; test $? -eq 2' "$WL_FIX/nope"
rm -rf "$WL_FIX" "$WL_CLEAN" "$WL_OUT"

# --- workspace-validate.sh: additive schema (phase 1 of the workspace-orchestration plan) ---
WV_FIX=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)

# today's shape (no schemaVersion key) must pass untouched — the backward-compatibility bar
cat > "$WV_FIX/today.yaml" <<'EOF'
workspace:
  name: acme
  topology: multi-repo
  units:
    - { name: frontend, repo: <url>/frontend.git, stack: [angular] }
contracts:
  - name: core-api
    file: docs/api/core-openapi.yaml
    provider: frontend
    consumers: []
EOF
check "workspace-validate: today's shape (no schemaVersion) exits 0" \
  bash plugins/se-harness/scripts/workspace-validate.sh "$WV_FIX/today.yaml"

# a well-formed additive manifest (schemaVersion + components + relationships) passes clean
cat > "$WV_FIX/good.yaml" <<'EOF'
schemaVersion: 2
workspace:
  name: acme
  units:
    - { name: frontend, repo: <url>/frontend.git, stack: [angular] }
    - { name: backend-core, repo: <url>/backend-core.git, stack: [dotnet] }
components:
  - id: storefront-ui
    kind: application
    boundary:
      type: repo
      path: frontend
    role: customer-ui
  - id: cart-api
    kind: service
    boundary:
      type: monorepo-package
      path: backend-core/services/cart-api
    role: backend-service
relationships:
  - from: storefront-ui
    to: cart-api
    type: calls
    evidence: contracts/cart-api.yaml
contracts:
  - name: cart-api
    file: contracts/cart-api.yaml
    provider: cart-api
    consumers: [storefront-ui]
EOF
check "workspace-validate: well-formed additive manifest exits 0" \
  bash plugins/se-harness/scripts/workspace-validate.sh "$WV_FIX/good.yaml"
WV_OUT="$WV_FIX.out"
bash plugins/se-harness/scripts/workspace-validate.sh "$WV_FIX/good.yaml" > "$WV_OUT" 2>&1
check "workspace-validate: well-formed additive manifest reports clean" grep -q "clean" "$WV_OUT"

# shared.methodology (phase 3) — checked regardless of schemaVersion
cat > "$WV_FIX/method-ok.yaml" <<'EOF'
workspace:
  name: acme
  shared:
    methodology: openspec
    org: {}
EOF
check "workspace-validate: valid shared.methodology, no schemaVersion, exits 0" \
  bash plugins/se-harness/scripts/workspace-validate.sh "$WV_FIX/method-ok.yaml"

cat > "$WV_FIX/method-bad.yaml" <<'EOF'
workspace:
  name: acme
  shared:
    methodology: scrum-of-scrums
EOF
bash plugins/se-harness/scripts/workspace-validate.sh "$WV_FIX/method-bad.yaml" > "$WV_OUT" 2>&1
WV_METHOD_CODE=$?
check "workspace-validate: invalid shared.methodology exits 2" test "$WV_METHOD_CODE" -eq 2
check "workspace-validate: invalid shared.methodology is reported" \
  grep -qF "shared.methodology 'scrum-of-scrums' is not one of" "$WV_OUT"
for m in se-harness openspec spec-kit bmad egm; do
  printf 'workspace:\n  name: acme\n  shared:\n    methodology: %s\n' "$m" > "$WV_FIX/method-$m.yaml"
  check "workspace-validate: shared.methodology '$m' is accepted" \
    bash plugins/se-harness/scripts/workspace-validate.sh "$WV_FIX/method-$m.yaml"
done
check "init offers all five methodology choices, including se-harness (built-in) and EGM" \
  bash -c "f=plugins/se-harness/commands/harness-init.md; grep -q 'se-harness (built-in)' \$f && grep -q 'OpenSpec' \$f && grep -q 'Spec Kit' \$f && grep -q 'BMAD' \$f && grep -q 'EGM' \$f && grep -q 'methodology: se-harness' \$f && grep -q 'methodology: egm' \$f"
check "registry: methodologies are se-harness (native), openspec, spec-kit, bmad and egm" \
  "$PY" -c "
import json
m = json.load(open('plugins/se-harness/registry/recommendations.json', encoding='utf-8'))['methodologies']
assert m['se-harness']['kind'] == 'native' and 'none' not in m
assert {'se-harness', 'openspec', 'spec-kit', 'bmad', 'egm'} <= set(m)
e = m['egm']
assert e['kind'] == 'plugin' and e['marketplace'] == 'google/elephant-goldfish-model' and e['plugin'] == 'egm@egm'"

# violations: bad boundary.type, path outside any unit, missing evidence, unknown component id
cat > "$WV_FIX/bad.yaml" <<'EOF'
schemaVersion: 2
workspace:
  name: acme
  units:
    - { name: frontend, repo: <url>/frontend.git, stack: [angular] }
components:
  - id: ghost-service
    kind: service
    boundary:
      type: made-up-type
      path: nowhere/at/all
    role: backend-service
relationships:
  - from: ghost-service
    to: unknown-id
    type: not-a-real-type
EOF
bash plugins/se-harness/scripts/workspace-validate.sh "$WV_FIX/bad.yaml" > "$WV_OUT" 2>&1
WV_CODE=$?
check "workspace-validate: bad manifest exits 2" test "$WV_CODE" -eq 2
for msg in "not one of repo|monorepo-package|module" "does not resolve inside any declared unit" \
           "is not a declared component id" "missing evidence" "not a recognized relationship type"; do
  check "workspace-validate reports: $msg" grep -qF "$msg" "$WV_OUT"
done
check "workspace-validate: missing file exits 1" \
  bash -c 'bash plugins/se-harness/scripts/workspace-validate.sh "$0" >/dev/null 2>&1; test $? -eq 1' \
  "$WV_FIX/nope.yaml"
rm -rf "$WV_FIX" "$WV_OUT"

# --- contract-check.sh keeps working unchanged against a manifest with the additive keys ---
CC_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/plugins/se-harness/scripts/contract-check.sh"
WVG=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
(
  cd "$WVG" && git init -q && git config user.email t@t.co && git config user.name t
  mkdir -p contracts
  cat > workspace.yaml <<'EOF'
schemaVersion: 2
workspace:
  name: acme
  units:
    - { name: frontend, repo: <url>/frontend.git, stack: [angular] }
    - { name: cart-api, repo: <url>/cart-api.git, stack: [dotnet] }
components:
  - id: storefront-ui
    kind: application
    boundary: { type: repo, path: frontend }
    role: customer-ui
relationships: []
contracts:
  - name: cart-api
    file: contracts/cart-api.yaml
    provider: cart-api
    consumers: [frontend]
EOF
  echo "v1" > contracts/cart-api.yaml
  git add -A && git commit -q -m base
) >/dev/null 2>&1
check "contract-check: additive manifest, no contract change, exits 0" \
  bash -c 'cd "$1" && bash "$0" HEAD' "$CC_SCRIPT" "$WVG"
(cd "$WVG" && echo "v2" > contracts/cart-api.yaml && git add -A) >/dev/null 2>&1
(cd "$WVG" && bash "$CC_SCRIPT" HEAD >/dev/null 2>&1); CC_CODE=$?
check "contract-check: additive manifest still flags a real contract change" test "$CC_CODE" -eq 2
rm -rf "$WVG"

# --- workspace-clone.sh: opt-in, confirmed, never-overwrite repo acquisition (phase 2) ---
WC_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/plugins/se-harness/scripts/workspace-clone.sh"
WC_FIX=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
git init -q --bare "$WC_FIX/remote-a.git" >/dev/null 2>&1
mkdir -p "$WC_FIX/ws"
git clone -q "$WC_FIX/remote-a.git" "$WC_FIX/seed" >/dev/null 2>&1
STORED_URL=$(git -C "$WC_FIX/seed" remote get-url origin)
rm -rf "$WC_FIX/seed"
printf '# comment, then a blank line\n\nservice-a=%s\n' "$STORED_URL" > "$WC_FIX/repos.txt"

WC_OUT="$WC_FIX.out"
bash "$WC_SCRIPT" plan "$WC_FIX/repos.txt" "$WC_FIX/ws" > "$WC_OUT" 2>&1
check "workspace-clone: plan exits 0" test $? -eq 0
check "workspace-clone: plan reports missing before any clone" grep -q "service-a  *missing" "$WC_OUT"
check "workspace-clone: plan never touches disk" bash -c "[ ! -e '$WC_FIX/ws/service-a' ]"

bash "$WC_SCRIPT" apply "$WC_FIX/repos.txt" "$WC_FIX/ws" > "$WC_OUT" 2>&1
check "workspace-clone: apply (missing) exits 0" test $? -eq 0
check "workspace-clone: apply actually cloned the repo" test -d "$WC_FIX/ws/service-a/.git"

bash "$WC_SCRIPT" plan "$WC_FIX/repos.txt" "$WC_FIX/ws" > "$WC_OUT" 2>&1
check "workspace-clone: plan reports matches after clone" grep -q "service-a  *matches" "$WC_OUT"

bash "$WC_SCRIPT" apply "$WC_FIX/repos.txt" "$WC_FIX/ws" > "$WC_OUT" 2>&1
check "workspace-clone: re-apply on a matching clone exits 0 (no-op)" test $? -eq 0
check "workspace-clone: re-apply reports already-present, not a re-clone" grep -q "already present" "$WC_OUT"

mkdir -p "$WC_FIX/ws2/service-a" && echo unrelated > "$WC_FIX/ws2/service-a/file.txt"
bash "$WC_SCRIPT" apply "$WC_FIX/repos.txt" "$WC_FIX/ws2" > "$WC_OUT" 2>&1
WC_CODE=$?
check "workspace-clone: collision exits 2" test "$WC_CODE" -eq 2
check "workspace-clone: collision is reported, never touched" test -f "$WC_FIX/ws2/service-a/file.txt"
check "workspace-clone: collision content is untouched" grep -qF unrelated "$WC_FIX/ws2/service-a/file.txt"

check "workspace-clone: missing inventory file exits 1" \
  bash -c "bash '$WC_SCRIPT' plan '$WC_FIX/nope.txt' '$WC_FIX/ws' >/dev/null 2>&1; test \$? -eq 1"
rm -rf "$WC_FIX" "$WC_OUT"

# --- gate-check.sh: HITL gate + phase 5's workspace-plan.md row check ---
GC_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/plugins/se-harness/scripts/gate-check.sh"
GC_FIX=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
gc_payload() { printf '{"tool_name":"Bash","tool_input":{"command":"%s"}}' "$1"; }
AR_SCRIPT="$(dirname "$GC_SCRIPT")/approve-requirement.sh"

(cd "$GC_FIX" && gc_payload "git push origin main" | bash "$GC_SCRIPT") >/dev/null 2>&1
check "gate-check: no .harness dir at all — allowed" test $? -eq 0

mkdir -p "$GC_FIX/.harness/requirements"
(cd "$GC_FIX" && gc_payload "git push origin main" | bash "$GC_SCRIPT") >/dev/null 2>&1
check "gate-check: harness dir, zero requirements — blocked" test $? -eq 2

(cd "$GC_FIX" && gc_payload "ls -la" | bash "$GC_SCRIPT") >/dev/null 2>&1
check "gate-check: non-irreversible command — always allowed" test $? -eq 0

cat > "$GC_FIX/.harness/requirements/REQ-001.md" <<'EOF'
---
id: REQ-001
status: draft
---
EOF
(cd "$GC_FIX" && gc_payload "git push origin main" | bash "$GC_SCRIPT") >/dev/null 2>&1
check "gate-check: REQ exists but draft — blocked" test $? -eq 2

# frontmatter alone is no longer approval: the agent could write that line itself
sed -i.bak 's/status: draft/status: approved/' "$GC_FIX/.harness/requirements/REQ-001.md" && rm -f "$GC_FIX/.harness/requirements/REQ-001.md".bak
(cd "$GC_FIX" && gc_payload "git push origin main" | bash "$GC_SCRIPT") >/dev/null 2>&1
check "gate-check: status: approved without an approval record — blocked" test $? -eq 2
(cd "$GC_FIX" && bash "$AR_SCRIPT" REQ-001 --yes --by tester) >/dev/null 2>&1
(cd "$GC_FIX" && gc_payload "git push origin main" | bash "$GC_SCRIPT") >/dev/null 2>&1
check "gate-check: REQ approved by the human (record), no workspace-plan.md — allowed" test $? -eq 0

mkdir -p "$GC_FIX/.harness/requirements/REQ-001"
cat > "$GC_FIX/.harness/requirements/REQ-001/workspace-plan.md" <<'EOF'
---
req: REQ-001
integration: passed
---
- component: frontend | status: pending | owner: implementer-frontend | outcome: UI done | depends_on: cart-api | evidence: -
- component: cart-api | status: done | owner: implementer-backend | outcome: API done | depends_on: - | evidence: -
EOF
GC_OUT="$GC_FIX.out"
(cd "$GC_FIX" && gc_payload "gh pr create --title x" | bash "$GC_SCRIPT") > "$GC_OUT" 2>&1
GC_CODE=$?
check "gate-check: approved REQ, a pending workspace-plan row — blocked" test "$GC_CODE" -eq 2
check "gate-check: blocked message names the pending component" grep -qF "frontend=pending" "$GC_OUT"
check "gate-check: blocked message leads with the actionable instruction" \
  bash -c "head -1 '$GC_OUT' | grep -qF 'must reach status: done'"

sed -i.bak 's/status: pending/status: done/' "$GC_FIX/.harness/requirements/REQ-001/workspace-plan.md" && rm -f "$GC_FIX/.harness/requirements/REQ-001/workspace-plan.md".bak
(cd "$GC_FIX" && gc_payload "gh pr create --title x" | bash "$GC_SCRIPT") >/dev/null 2>&1
check "gate-check: all workspace-plan rows done — allowed" test $? -eq 0

# phase 7: many incomplete rows must still produce a short, actionable message — the Copilot
# hook adapter truncates a deny reason to 500 chars, so the instruction can't depend on a row
# dump that might get cut off first.
for i in 1 2 3 4 5 6 7 8; do
  echo "- component: svc$i | status: pending | owner: x | outcome: x | depends_on: - | evidence: -" \
    >> "$GC_FIX/.harness/requirements/REQ-001/workspace-plan.md"
done
(cd "$GC_FIX" && gc_payload "git push" | bash "$GC_SCRIPT") > "$GC_OUT" 2>&1
check "gate-check: many incomplete rows still exits 2" test $? -eq 2
check "gate-check: many incomplete rows reports the true total count" grep -qF "(8 total)" "$GC_OUT"
check "gate-check: many incomplete rows message stays well under 500 chars" \
  bash -c "[ \$(wc -c < '$GC_OUT') -lt 500 ]"

# phase 8: all rows done is not enough — the combined integration check must also have passed
rm -rf "$GC_FIX/.harness/requirements/REQ-001" "$GC_FIX/.harness/requirements/REQ-001.md"
mkdir -p "$GC_FIX/.harness/requirements/REQ-002"
cat > "$GC_FIX/.harness/requirements/REQ-002.md" <<'EOF'
---
id: REQ-002
status: approved
---
EOF
cat > "$GC_FIX/.harness/requirements/REQ-002/workspace-plan.md" <<'EOF'
---
req: REQ-002
integration: pending
---
- component: frontend | status: done | owner: a | outcome: x | depends_on: - | evidence: -
- component: cart-api | status: done | owner: b | outcome: x | depends_on: - | evidence: -
EOF
(cd "$GC_FIX" && bash "$AR_SCRIPT" REQ-002 --yes --by tester) >/dev/null 2>&1
(cd "$GC_FIX" && gc_payload "git push" | bash "$GC_SCRIPT") > "$GC_OUT" 2>&1
check "gate-check: all rows done but integration: pending — blocked" test $? -eq 2
check "gate-check: integration-pending message cites §5.4" grep -qF "does not mean the pieces work together" "$GC_OUT"

sed -i.bak 's/integration: pending/integration: failed/' "$GC_FIX/.harness/requirements/REQ-002/workspace-plan.md" && rm -f "$GC_FIX/.harness/requirements/REQ-002/workspace-plan.md".bak
(cd "$GC_FIX" && gc_payload "git push" | bash "$GC_SCRIPT") >/dev/null 2>&1
check "gate-check: integration: failed — blocked" test $? -eq 2

sed -i.bak 's/integration: failed/integration: passed/' "$GC_FIX/.harness/requirements/REQ-002/workspace-plan.md" && rm -f "$GC_FIX/.harness/requirements/REQ-002/workspace-plan.md".bak
(cd "$GC_FIX" && gc_payload "git push" | bash "$GC_SCRIPT") >/dev/null 2>&1
check "gate-check: integration: passed, all rows done — allowed" test $? -eq 0

# a workspace-plan.md with no integration: field at all (pre-phase-8 shape) defaults to not
# passed, never to an implicit pass
cat > "$GC_FIX/.harness/requirements/REQ-002/workspace-plan.md" <<'EOF'
- component: frontend | status: done | owner: a | outcome: x | depends_on: - | evidence: -
EOF
(cd "$GC_FIX" && gc_payload "git push" | bash "$GC_SCRIPT") >/dev/null 2>&1
check "gate-check: missing integration: field defaults to blocked, not an implicit pass" test $? -eq 2
rm -rf "$GC_FIX" "$GC_OUT"

# --- workspace-scan-evidence.sh: §10, full workspace-root scan collector ---
WSE_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/plugins/se-harness/scripts/workspace-scan-evidence.sh"
WSE_FIX=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
WSE_OUT="$WSE_FIX.out"

# mono-repo: path: form with a NESTED path — must resolve to the nested dir, not <name>
cat > "$WSE_FIX/workspace.yaml" <<'EOF'
workspace:
  name: acme
  units:
    - name: example-service
      path: services/example
      stack: []
EOF
mkdir -p "$WSE_FIX/services/example/.harness"
echo 'project: {}' > "$WSE_FIX/services/example/.harness/profile.yaml"
echo '{"name":"example"}' > "$WSE_FIX/services/example/package.json"
bash "$WSE_SCRIPT" "$WSE_FIX" > "$WSE_OUT" 2>&1
check "workspace-scan-evidence: mono-repo exits 0" test $? -eq 0
check "workspace-scan-evidence: resolves nested path:, not just the unit name" \
  grep -qF "UNIT: example-service ($WSE_FIX/services/example)" "$WSE_OUT"
check "workspace-scan-evidence: scans the bootstrapped unit's real manifest" grep -qF '"name":"example"' "$WSE_OUT"

# multi-repo: repo: form (flow style), mixed readiness — one scanned, one not-bootstrapped,
# one not-cloned at all
cat > "$WSE_FIX/workspace.yaml" <<'EOF'
workspace:
  name: acme
  units:
    - { name: frontend, repo: <url>/frontend.git, stack: [angular] }
    - { name: backend-core, repo: <url>/backend-core.git, stack: [dotnet] }
    - { name: not-cloned, repo: <url>/not-cloned.git, stack: [] }
EOF
mkdir -p "$WSE_FIX/frontend/.harness" "$WSE_FIX/backend-core"
echo 'project: {}' > "$WSE_FIX/frontend/.harness/profile.yaml"
bash "$WSE_SCRIPT" "$WSE_FIX" > "$WSE_OUT" 2>&1
check "workspace-scan-evidence: multi-repo exits 0" test $? -eq 0
check "workspace-scan-evidence: reports NOT-BOOTSTRAPPED for a cloned-but-uninitialized unit" \
  grep -qF "NOT-BOOTSTRAPPED" "$WSE_OUT"
check "workspace-scan-evidence: reports NOT-CLONED for a missing unit" grep -qF "NOT-CLONED" "$WSE_OUT"
check "workspace-scan-evidence: summary counts scanned/skipped correctly" \
  grep -qF "scanned: 1, skipped: 2" "$WSE_OUT"

# undeclared directory: already bootstrapped but not in workspace.yaml — must be proposed,
# never silently adopted; node_modules-style noise must never be flagged
mkdir -p "$WSE_FIX/mystery-service/.harness" "$WSE_FIX/node_modules"
echo 'project: {}' > "$WSE_FIX/mystery-service/.harness/profile.yaml"
bash "$WSE_SCRIPT" "$WSE_FIX" > "$WSE_OUT" 2>&1
check "workspace-scan-evidence: flags an undeclared bootstrapped directory" grep -qF "UNDECLARED" "$WSE_OUT"
check "workspace-scan-evidence: never flags node_modules as undeclared" \
  bash -c "! grep -q 'UNDECLARED.*node_modules' '$WSE_OUT'"
rm -rf "$WSE_FIX/mystery-service" "$WSE_FIX/node_modules"

# no workspace.yaml and no repos.txt — usage error, not a silent "nothing to do"
EMPTY_FIX=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
bash "$WSE_SCRIPT" "$EMPTY_FIX" >/dev/null 2>&1
check "workspace-scan-evidence: no manifest at all exits 1" test $? -eq 1
rm -rf "$EMPTY_FIX" "$WSE_FIX" "$WSE_OUT"

# --- render-block.sh: hash baseline + hand-edit detection (upgrade safety) ---
RB="plugins/se-harness/scripts/render-block.sh"
RB_FIX=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
printf 'gen-a
gen-b
' > "$RB_FIX/v1"; printf 'gen-new
gen-b
' > "$RB_FIX/v2"
bash "$RB" "$RB_FIX/T.md" "$RB_FIX/v1" >/dev/null
check "render-block: created block records a sha baseline" grep -qE 'SEAA:GENERATED:END sha=[0-9a-f]{16}' "$RB_FIX/T.md"
check "render-block: --check reports clean after render" test "$(bash "$RB" --check "$RB_FIX/T.md")" = clean
echo "my hand-written note" >> "$RB_FIX/T.md"
bash "$RB" "$RB_FIX/T.md" "$RB_FIX/v2" >/dev/null
check "render-block: untouched block is replaced" grep -q gen-new "$RB_FIX/T.md"
check "render-block: text outside the markers survives a re-render" grep -q "my hand-written note" "$RB_FIX/T.md"
sed -i.bak 's/^gen-b$/HAND-EDITED/' "$RB_FIX/T.md" && rm -f "$RB_FIX/T.md.bak"
check "render-block: --check reports modified after an in-block edit" test "$(bash "$RB" --check "$RB_FIX/T.md")" = modified
bash "$RB" "$RB_FIX/T.md" "$RB_FIX/v1" >/dev/null 2>&1
check "render-block: hand-edited block exits 3 (conflict)" test $? -eq 3
check "render-block: conflict leaves the edited block untouched" grep -q HAND-EDITED "$RB_FIX/T.md"
check "render-block: conflict writes a .seaa.proposed file" test -s "$RB_FIX/T.md.seaa.proposed"
bash "$RB" --force "$RB_FIX/T.md" "$RB_FIX/v1" >/dev/null 2>&1
check "render-block: --force overwrites the edited block" bash -c "! grep -q HAND-EDITED '$RB_FIX/T.md'"
check "render-block: --force saves the edited block to .seaa.bak" grep -q HAND-EDITED "$RB_FIX/T.md.seaa.bak"
printf '<!-- SEAA:GENERATED:START -->
old
<!-- SEAA:GENERATED:END -->
mine
' > "$RB_FIX/L.md"
check "render-block: pre-baseline block is reported legacy" test "$(bash "$RB" --check "$RB_FIX/L.md")" = legacy
bash "$RB" "$RB_FIX/L.md" "$RB_FIX/v1" >/dev/null 2>&1
check "render-block: legacy block is replaced and gains a baseline" grep -qE 'END sha=[0-9a-f]{16}' "$RB_FIX/L.md"
check "render-block: --check on a missing file reports missing" test "$(bash "$RB" --check "$RB_FIX/none.md")" = missing
rm -rf "$RB_FIX"

# --- version stamps documented in the commands that write/read the lockfile ---
check "harness-init writes schema_version into the lockfile" grep -q 'schema_version: 1' plugins/se-harness/commands/harness-init.md
check "harness-sync checks version stamps (Step 0b)" grep -q 'Step 0b' plugins/se-harness/commands/harness-sync.md
for c in harness-init harness-bootstrap harness-scan harness-sync; do
  check "$c handles render-block conflict exit (--force only after asking)" grep -q 'seaa.proposed' plugins/se-harness/commands/$c.md
done

# --- migrate.sh: schema migration chain (upgrade without losing project changes) ---
MG="plugins/se-harness/scripts/migrate.sh"
MFX="tests/fixtures/migrate"
mg_fresh() { rm -rf "$1"; cp -R "$MFX/v1-project" "$1"; }
MG_TMP=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)

# real plugin today: schema 1, no migrations — a v1 project is simply "up to date" + baseline stamp
mg_fresh "$MG_TMP/p"
check "migrate: real chain reports up to date at schema 1" bash -c "bash '$MG' --status '$MG_TMP/p' | grep -q 'up to date'"
bash "$MG" "$MG_TMP/p" >/dev/null 2>&1
check "migrate: up-to-date run stamps schema_version 1 into a legacy lockfile" grep -q '"schema_version": 1' "$MG_TMP/p/.harness/agentstack.lock"
check "migrate: baseline stamp keeps the lockfile valid JSON" json_valid "$MG_TMP/p/.harness/agentstack.lock"
check "migrate: no backup created when there is nothing to migrate" test ! -d "$MG_TMP/p/.harness/backup"

# 1 -> 3 chain
mg_fresh "$MG_TMP/p"
export HARNESS_MIGRATIONS_DIR="$PWD/$MFX/migrations-ok"
check "migrate: --dry-run lists the pending chain" bash -c "bash '$MG' --dry-run '$MG_TMP/p' | grep -q '1-to-2: fixture step'"
check "migrate: --dry-run changes nothing" bash -c "! grep -q schema_version '$MG_TMP/p/.harness/agentstack.lock'"
bash "$MG" "$MG_TMP/p" >/dev/null 2>&1
check "migrate: chain runs 1->2->3 (both markers created)" test -f "$MG_TMP/p/.harness/v2.marker" -a -f "$MG_TMP/p/.harness/v3.marker"
check "migrate: lockfile ends at schema_version 3" grep -q '"schema_version": 3' "$MG_TMP/p/.harness/agentstack.lock"
check "migrate: lockfile keeps its other fields" grep -q '"se_harness": "1.0.0"' "$MG_TMP/p/.harness/agentstack.lock"
check "migrate: lockfile stays valid JSON" json_valid "$MG_TMP/p/.harness/agentstack.lock"
check "migrate: history appended to migrations.log" test "$(wc -l < "$MG_TMP/p/.harness/migrations.log" | tr -d ' ')" = 2
check "migrate: backup tarball written" test -s "$(ls -d "$MG_TMP"/p/.harness/backup/*/ | head -1)files.tar"
check "migrate: user memory survives" grep -q 'USER-NOTE: we deploy on Fridays' "$MG_TMP/p/.harness/memory/MEMORY.md"
check "migrate: user requirement survives" grep -q 'user-written requirement' "$MG_TMP/p/.harness/requirements/REQ-001.md"
check "migrate: hand-written AGENTS.md text survives" grep -q 'HAND-WRITTEN: never use ORM X' "$MG_TMP/p/AGENTS.md"
check "migrate: generated block was re-rendered by the migration" grep -q 'v2 generated text' "$MG_TMP/p/AGENTS.md"
bash "$MG" "$MG_TMP/p" >/dev/null 2>&1
check "migrate: re-running is a no-op (idempotent)" test "$(wc -l < "$MG_TMP/p/.harness/migrations.log" | tr -d ' ')" = 2

# failure mid-chain rolls the WHOLE run back
mg_fresh "$MG_TMP/p"
export HARNESS_MIGRATIONS_DIR="$PWD/$MFX/migrations-fail"
bash "$MG" "$MG_TMP/p" >/dev/null 2>&1
check "migrate: failing step exits 1" test $? -eq 1
check "migrate: rollback restores memory the failed step clobbered" grep -q 'USER-NOTE' "$MG_TMP/p/.harness/memory/MEMORY.md"
check "migrate: rollback removes files the run created" test ! -e "$MG_TMP/p/.harness/v2.marker" -a ! -e "$MG_TMP/p/.harness/v3.marker"
check "migrate: rollback restores the earlier-step block change" grep -q 'v1 generated text' "$MG_TMP/p/AGENTS.md"
check "migrate: rollback leaves schema_version unset" bash -c "! grep -q schema_version '$MG_TMP/p/.harness/agentstack.lock'"

# hand-edited generated block: conflict, rolled back, then --force-blocks takes it
mg_fresh "$MG_TMP/p"
export HARNESS_MIGRATIONS_DIR="$PWD/$MFX/migrations-ok"
printf 'v1 generated text
' > "$MG_TMP/v1blk"
bash plugins/se-harness/scripts/render-block.sh "$MG_TMP/p/AGENTS.md" "$MG_TMP/v1blk" >/dev/null
sed -i.bak 's/^v1 generated text$/MY EDIT INSIDE BLOCK/' "$MG_TMP/p/AGENTS.md" && rm -f "$MG_TMP/p/AGENTS.md.bak"
bash "$MG" "$MG_TMP/p" >/dev/null 2>&1
check "migrate: hand-edited block exits 3" test $? -eq 3
check "migrate: conflict leaves the edit and the schema untouched" bash -c "grep -q 'MY EDIT INSIDE BLOCK' '$MG_TMP/p/AGENTS.md' && ! grep -q schema_version '$MG_TMP/p/.harness/agentstack.lock'"
bash "$MG" --force-blocks "$MG_TMP/p" >/dev/null 2>&1
check "migrate: --force-blocks completes the migration" grep -q '"schema_version": 3' "$MG_TMP/p/.harness/agentstack.lock"
check "migrate: --force-blocks keeps the edit in a .seaa.bak" grep -q 'MY EDIT INSIDE BLOCK' "$MG_TMP/p/AGENTS.md.seaa.bak"

# guards
mg_fresh "$MG_TMP/p"
export HARNESS_MIGRATIONS_DIR="$PWD/$MFX/migrations-gap"
bash "$MG" "$MG_TMP/p" >/dev/null 2>&1
check "migrate: a gap in the chain exits 1 before changing anything" test $? -eq 1
export HARNESS_MIGRATIONS_DIR="$PWD/$MFX/migrations-ok"
sed -i.bak 's/"se_harness"/"schema_version": 9, "se_harness"/' "$MG_TMP/p/.harness/agentstack.lock" && rm -f "$MG_TMP/p/.harness/agentstack.lock.bak"
bash "$MG" "$MG_TMP/p" >/dev/null 2>&1
check "migrate: project newer than plugin exits 2" test $? -eq 2
mg_fresh "$MG_TMP/p"
mkdir -p "$MG_TMP/empty"
bash "$MG" "$MG_TMP/empty" >/dev/null 2>&1
check "migrate: un-bootstrapped dir exits 2" test $? -eq 2
if command -v git >/dev/null 2>&1; then
  ( cd "$MG_TMP/p" && git init -q . && git add -A 2>/dev/null && git -c user.email=t@t -c user.name=t commit -qm base 2>/dev/null && echo dirty >> AGENTS.md )
  bash "$MG" "$MG_TMP/p" >/dev/null 2>&1
  check "migrate: uncommitted harness files are refused (exit 2)" test $? -eq 2
  bash "$MG" --allow-dirty "$MG_TMP/p" >/dev/null 2>&1
  check "migrate: --allow-dirty overrides the guard" grep -q '"schema_version": 3' "$MG_TMP/p/.harness/agentstack.lock"
fi
unset HARNESS_MIGRATIONS_DIR
rm -rf "$MG_TMP"
check "migrations dir ships a contract README" test -s plugins/se-harness/scripts/migrations/README.md
check "harness-update plumbing: migrate.sh is shipped in the copilot build" test -f plugins/se-harness-copilot/scripts/migrate.sh

# --- /harness-update: wrapper wiring (marketplace first, GitHub fallback, migrate, re-entrant) ---
HU=plugins/se-harness/commands/harness-update.md
check "harness-update: tries the marketplace refresh first" grep -q 'claude plugin marketplace update se-harness' "$HU"
check "harness-update: falls back to the GitHub repo's plugin.json" grep -q 'raw.githubusercontent.com/rbhattarai/se-harness' "$HU"
check "harness-update: installs via claude plugin update at the project's scope" grep -q 'claude plugin update se-harness@se-harness --scope' "$HU"
check "harness-update: is re-entrant (restart, then run again)" grep -qi 'restart' "$HU"
check "harness-update: migrates through migrate.sh" grep -q 'scripts/migrate.sh' "$HU"
check "harness-update: hands off to /harness-sync" grep -q '/harness-sync' "$HU"
check "harness-update: never auto-confirms (-y/--force/--accept-command)" grep -q 'accept-command' "$HU"
check "harness-update: supports --check" grep -q 'argument-hint: \[--check\]' "$HU"
check "harness-update: shipped migrate.sh is the one it references" test -f plugins/se-harness/scripts/migrate.sh

# --- doc-extract.sh: any-format NAS docs, readiness gate, scanned-PDF flag ---
DX="plugins/se-harness/scripts/doc-extract.sh"
DXR="plugins/se-harness/scripts/doc-registry"
# real registry integrity: every referenced extractor is defined, every row well-formed
dx_registry_ok() {
  local ids x
  ids=$(awk -F'\t' '!/^#/ && NF {print $1}' "$DXR/extractors.tsv")
  for x in $(awk -F'\t' '!/^#/ && NF && $2 != "image" {print $3}' "$DXR/formats.tsv" | tr ',' '\n' | sort -u); do
    echo "$ids" | grep -qx "$x" || { echo "undefined extractor: $x"; return 1; }
  done
}
check "doc-registry: every formats.tsv extractor id exists in extractors.tsv" dx_registry_ok
dx_cols() { [ -z "$(awk -F'\t' -v n="$2" '!/^#/ && NF && NF!=n' "$1")" ]; }
check "doc-registry: formats rows have exactly 3 columns" dx_cols "$DXR/formats.tsv" 3
check "doc-registry: extractors rows have exactly 5 columns" dx_cols "$DXR/extractors.tsv" 5
for e in pdf doc docx ppt pptx xls xlsx txt md; do
  check "doc-registry: supports .$e" awk -F'\t' -v e="$e" '$1==e {f=1} END {exit !f}' "$DXR/formats.tsv"
done
dx_narrow() {
  local c; c=$(bash "$DX" --install-cmd markitdown)
  case "$c" in *'markitdown[pdf,docx,pptx,xlsx,xls,outlook]'*) ;; *) return 1 ;; esac
  case "$c" in *'[all]'*) return 1 ;; esac
}
check "doc-registry: MarkItDown install uses narrow extras, not [all]" dx_narrow

# behavior, against a throwaway registry whose tool readiness we control
DX_T=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
mkdir -p "$DX_T/reg" "$DX_T/extra" "$DX_T/tree/sub/deep" "$DX_T/tree/@eaDir"
printf 'md\ttext\tnative\ndocx\toffice\tfake\npdf\tdocument\tfake\nxlsx\toffice\tnever\npng\timage\t-\n' > "$DX_T/reg/formats.tsv"
printf 'native\ttrue\tcat {in}\t-\tplain\nfake\ttest -f "$DX_T/tool"\ttr a-z A-Z < {in}\tINSTALL-FAKE-TOOL\tfake\nnever\tfalse\tcat {in}\tINSTALL-NEVER\tnever ready\n' > "$DX_T/reg/extractors.tsv"
export DOC_REGISTRY_DIR="$DX_T/reg" DX_T
echo "hello docs" > "$DX_T/tree/a.md"; echo "word text" > "$DX_T/tree/b.docx"; echo "deep" > "$DX_T/tree/sub/deep/c.DOCX"
echo x > "$DX_T/tree/pic.png"; echo x > "$DX_T/tree/odd.xyz"; echo x > "$DX_T/tree/sheet.xlsx"
echo x > "$DX_T/tree/~\$b.docx"; echo x > "$DX_T/tree/Thumbs.db"; echo x > "$DX_T/tree/@eaDir/t.docx"
TAB=$(printf '\t')
dx_has() { bash "$DX" --inventory "$@" 2>/dev/null | grep -q "$DX_PAT"; }
DX_PAT="FORMAT${TAB}docx${TAB}2${TAB}[0-9]*${TAB}missing${TAB}fake";           check "doc-extract: unready tool → missing + recommended extractor, recursive, case-insensitive" dx_has "$DX_T/tree"
DX_PAT="JUNK${TAB}2";                                                           check "doc-extract: lock/Thumbs/@eaDir junk dropped and counted" dx_has "$DX_T/tree"
DX_PAT="FORMAT${TAB}md${TAB}1${TAB}[0-9]*${TAB}ready${TAB}native";              check "doc-extract: native format is ready with no install" dx_has "$DX_T/tree"
DX_PAT="FORMAT${TAB}xyz${TAB}1${TAB}[0-9]*${TAB}unsupported";                   check "doc-extract: unknown extension reported unsupported" dx_has "$DX_T/tree"
DX_PAT="FORMAT${TAB}png${TAB}1${TAB}[0-9]*${TAB}flagged-ocr${TAB}-";            check "doc-extract: images flagged for OCR, no extractor offered" dx_has "$DX_T/tree"
DX_PAT="FORMAT${TAB}docx${TAB}2${TAB}[0-9]*${TAB}declined";                     check "doc-extract: --skip-ext marks a declined format" dx_has --skip-ext docx "$DX_T/tree"
DX_PAT="MISSING_PATH";                                                          check "doc-extract: a missing directory is reported, not silently empty" dx_has "$DX_T/nope"
check "doc-extract: --install-cmd prints the registry's install text" test "$(bash "$DX" --install-cmd fake)" = INSTALL-FAKE-TOOL

bash "$DX" --extract "$DX_T/tree/b.docx" >/dev/null 2>&1; check "doc-extract: extract with tool missing exits 4" test $? -eq 4
dx_msg() { bash "$DX" --extract "$DX_T/tree/b.docx" 2>&1 | grep -q INSTALL-FAKE-TOOL; }
check "doc-extract: exit-4 message names the install text" dx_msg
touch "$DX_T/tool"
DX_PAT="FORMAT${TAB}docx${TAB}2${TAB}[0-9]*${TAB}ready${TAB}fake";              check "doc-extract: once the tool exists the format becomes ready" dx_has "$DX_T/tree"
check "doc-extract: extract returns the extractor's text" test "$(bash "$DX" --extract "$DX_T/tree/b.docx")" = "WORD TEXT"
bash "$DX" --extract "$DX_T/tree/odd.xyz" >/dev/null 2>&1; check "doc-extract: unsupported extension exits 5" test $? -eq 5
bash "$DX" --extract "$DX_T/tree/pic.png" >/dev/null 2>&1; check "doc-extract: image exits 7 (flagged, not ingested)" test $? -eq 7
bash "$DX" --extract "$DX_T/tree/sheet.xlsx" >/dev/null 2>&1; check "doc-extract: extractor that is never ready exits 4" test $? -eq 4
bash "$DX" --extract "$DX_T/tree/b.docx" --max-bytes 3 >/dev/null 2>&1; check "doc-extract: over --max-bytes exits 8" test $? -eq 8
printf 'abcdefghij\n' > "$DX_T/tree/long.md"
dx_trunc() { bash "$DX" --extract "$DX_T/tree/long.md" --max-chars 4 | grep -q 'truncated at 4 of'; }
check "doc-extract: --max-chars truncates with a marker" dx_trunc
# scanned PDF: big file, ~no extractable text -> 7 ; text PDF -> 0
head -c 200000 /dev/zero | tr '\0' '1' > "$DX_T/tree/scan.pdf"
printf 'fake\ttest -f "$DX_T/tool"\ttr -cd "a-zA-Z \\n" < {in}\tINSTALL-FAKE-TOOL\tfake\nnever\tfalse\tcat {in}\tINSTALL-NEVER\tnever ready\nnative\ttrue\tcat {in}\t-\tplain\n' > "$DX_T/reg/extractors.tsv"
bash "$DX" --extract "$DX_T/tree/scan.pdf" >/dev/null 2>&1; check "doc-extract: scanned PDF (no letters in 200KB) exits 7" test $? -eq 7
printf 'The quarterly report describes loan origination and the underwriting rules in detail for all products.\n' > "$DX_T/tree/text.pdf"
bash "$DX" --extract "$DX_T/tree/text.pdf" >/dev/null 2>&1; check "doc-extract: text PDF extracts fine (exit 0)" test $? -eq 0
# failing extractor -> 6 (a bad file never aborts a run)
printf 'docx\toffice\tbroken\n' > "$DX_T/extra/formats.tsv"
printf 'broken\ttrue\tfalse {in}\tINSTALL-BROKEN\tfails\n' > "$DX_T/extra/extractors.tsv"
bash "$DX" --extract "$DX_T/tree/b.docx" --registry-extra "$DX_T/extra" >/dev/null 2>&1; check "doc-extract: failing extractor exits 6" test $? -eq 6
# --registry-extra adds a brand-new format with the user's own converter
printf 'abc\tcustom\tmine\n' > "$DX_T/extra/formats.tsv"
printf 'mine\ttrue\ttr a-z A-Z < {in}\t-\tuser converter\n' > "$DX_T/extra/extractors.tsv"
echo "custom fmt" > "$DX_T/tree/x.abc"
DX_PAT="FORMAT${TAB}abc${TAB}1${TAB}[0-9]*${TAB}ready${TAB}mine";               check "doc-extract: --registry-extra makes a new format ready" dx_has --registry-extra "$DX_T/extra" "$DX_T/tree"
check "doc-extract: user converter output is used" test "$(bash "$DX" --extract "$DX_T/tree/x.abc" --registry-extra "$DX_T/extra")" = "CUSTOM FMT"
echo "spaced" > "$DX_T/tree/we ird 'name'.md"
check "doc-extract: awkward file names are quoted safely" test "$(bash "$DX" --extract "$DX_T/tree/we ird 'name'.md")" = spaced
rm -rf "$DX_T"
unset DOC_REGISTRY_DIR DX_T DX_PAT
DX_CR=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
printf 'md\ttext\tnative\r\n' > "$DX_CR/formats.tsv"
printf 'native\ttrue\tcat {in}\t-\tplain\r\n' > "$DX_CR/extractors.tsv"
echo crlf-ok > "$DX_CR/t.md"
check "doc-extract: CRLF-terminated registry rows still resolve" test "$(DOC_REGISTRY_DIR=$DX_CR bash "$DX" --extract "$DX_CR/t.md")" = crlf-ok
rm -rf "$DX_CR"

# command wiring
MW=plugins/se-harness/commands/harness-mem-wiki.md
check "harness-mem-wiki: drives doc-extract.sh" grep -q 'scripts/doc-extract.sh' "$MW"
check "harness-mem-wiki: no longer limited to PDF/Office" bash -c "! grep -q 'Fingerprint each PDF/Office' $MW"
check "harness-mem-wiki: skipping a format ignores only that extension" grep -q 'only that extension' "$MW"
check "harness-mem-wiki: records format decisions in the manifest" grep -q 'formats: {<ext>' "$MW"
check "harness-mem-wiki: scanned PDFs/images need no OCR install; the agent looks at the pictures" bash -c "grep -q 'need no OCR install' '$MW' && grep -q 'doc-extract.sh --images' '$MW'"
check "harness-mem-wiki: supports user-supplied converters" grep -q 'registry-extra' "$MW"

# --- plugin is self-contained: a marketplace install copies ONLY plugins/se-harness/ ---
# (regression: templates/ and registry/ used to live at the repo root, so installed copies of
#  template-hash.sh / new-requirement.sh failed and ${CLAUDE_PLUGIN_ROOT}/../../ paths dangled)
check "plugin ships templates/ and registry/ inside its own directory" \
  test -f plugins/se-harness/templates/AGENTS.md.tmpl -a -f plugins/se-harness/registry/recommendations.json
check "no repo-root templates/ or registry/ left behind" test ! -e templates -a ! -e registry
check "no \${CLAUDE_PLUGIN_ROOT}/../ escape in commands/skills/agents/hooks/scripts" \
  bash -c "! grep -rF '\${CLAUDE_PLUGIN_ROOT}/../' plugins/se-harness --include=*.md --include=*.json --include=*.sh | grep -v 'build-copilot-plugin.sh'"
cpr_paths_exist() {
  local bad=0 p rel
  while IFS= read -r p; do
    rel="${p#\$\{CLAUDE_PLUGIN_ROOT\}/}"; rel="${rel%[.,;:)\`]}"; rel="${rel%/}"
    [ -z "$rel" ] && continue
    [ -e "plugins/se-harness/$rel" ] || { echo "dangling: $p"; bad=1; }
  done < <(grep -rhoE '\$\{CLAUDE_PLUGIN_ROOT\}/[A-Za-z0-9_./-]+' plugins/se-harness/commands plugins/se-harness/skills plugins/se-harness/agents 2>/dev/null | sort -u)
  return $bad
}
check "every \${CLAUDE_PLUGIN_ROOT}/<path> the commands name exists inside the plugin" cpr_paths_exist
INST_T=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
cp -R plugins/se-harness "$INST_T/installed"
mkdir -p "$INST_T/proj"
check "installed-copy: template-hash.sh works without the repo around it" \
  bash -c "cd '$INST_T/proj' && bash '$INST_T/installed/scripts/template-hash.sh' | grep -q 'AGENTS.md.tmpl'"
check "installed-copy: new-requirement.sh finds its template" \
  bash -c "cd '$INST_T/proj' && bash '$INST_T/installed/scripts/new-requirement.sh' 'smoke goal' | grep -q 'REQ-001'"
check "installed-copy: SE_HARNESS_TEMPLATES override is honored" \
  bash -c "mv '$INST_T/installed/templates' '$INST_T/elsewhere' && cd '$INST_T/proj' && SE_HARNESS_TEMPLATES='$INST_T/elsewhere' bash '$INST_T/installed/scripts/template-hash.sh' | grep -q 'AGENTS.md.tmpl'"
check "installed-copy: a missing templates dir is a clear error, not a crash" \
  bash -c "cd '$INST_T/proj' && ! bash '$INST_T/installed/scripts/template-hash.sh' 2>&1 | grep -q 'AGENTS.md.tmpl'"
rm -rf "$INST_T"
check "copilot commands point templates at the vendored tools/harness/templates/" \
  bash -c "grep -rq 'tools/harness/templates/' plugins/se-harness-copilot/commands"

# --- observability as a recorded decision: decision-review.sh + the contract the commands rely on ---
DR_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/plugins/se-harness/scripts/decision-review.sh"
DR_FIX=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
# dr_get <dir> <topic> <field#>: 2=status 3=value 4=decided 5=detail
dr_get() { bash "$DR_SCRIPT" "$1" | awk -F'\t' -v t="$2" -v n="$3" '$1 == t { print $n }'; }

mkdir -p "$DR_FIX/none/.harness"
printf 'methodology: openspec\n' > "$DR_FIX/none/.harness/profile.yaml"
check "decision-review: a project with no observability block reads as unset (asked on the next sync)" \
  test "$(dr_get "$DR_FIX/none" observability 2)" = "unset"

mkdir -p "$DR_FIX/lf/.harness"
cat > "$DR_FIX/lf/.harness/profile.yaml" <<'EOF'
methodology: openspec
observability:
  status: configured
  provider: langfuse        # comment must not leak into the value
  host: "http://localhost:3000"
  decided: 2026-10-13
EOF
printf 'LANGFUSE_PUBLIC_KEY=pk-lf-secret-value\nLANGFUSE_SECRET_KEY=\n' > "$DR_FIX/lf/.env.harness"
check "decision-review: configured Langfuse is reported as provider @ host" \
  test "$(dr_get "$DR_FIX/lf" observability 3)" = "langfuse @ http://localhost:3000"
check "decision-review: configured decision carries its date" \
  test "$(dr_get "$DR_FIX/lf" observability 4)" = "2026-10-13"
check "decision-review: reports a missing secret by NAME, with the per-surface caveat" \
  bash -c "case \"\$(bash '$DR_SCRIPT' '$DR_FIX/lf' | awk -F'\t' '\$1==\"observability\"{print \$5}')\" in *'.env.harness: missing LANGFUSE_SECRET_KEY'*'Copilot'*'keychain'*) exit 0;; *) exit 1;; esac"
check "decision-review: never prints a secret value" \
  bash -c "! bash '$DR_SCRIPT' '$DR_FIX/lf' | grep -q 'pk-lf-secret-value'"
printf 'LANGFUSE_PUBLIC_KEY=a\nLANGFUSE_SECRET_KEY=b\n' > "$DR_FIX/lf/.env.harness"
check "decision-review: both keys present -> env ok" \
  test "$(dr_get "$DR_FIX/lf" observability 5)" = ".env.harness: ok"

mkdir -p "$DR_FIX/ws/unit/.harness"
cat > "$DR_FIX/ws/workspace.yaml" <<'EOF'
workspace:
  name: demo
  shared:
    methodology: openspec
    observability:
      status: configured
      provider: langfuse
      host: http://localhost:3000
      decided: 2026-10-13
EOF
printf 'project: {}\n' > "$DR_FIX/ws/unit/.harness/profile.yaml"
check "decision-review: a unit inherits the workspace's shared.observability" \
  test "$(dr_get "$DR_FIX/ws/unit" observability 3)" = "langfuse @ http://localhost:3000"
check "decision-review: a unit inherits the workspace methodology" \
  test "$(dr_get "$DR_FIX/ws/unit" methodology 3)" = "openspec"

mkdir -p "$DR_FIX/def/.harness"
printf 'observability:\n  status: deferred\n' > "$DR_FIX/def/.harness/profile.yaml"
check "decision-review: deferred is reported as deferred" \
  test "$(dr_get "$DR_FIX/def" observability 2)" = "deferred"
printf 'observability:\n  status: declined\n  decided: 2026-10-01\n' > "$DR_FIX/def/.harness/profile.yaml"
check "decision-review: declined is distinct from deferred" \
  test "$(dr_get "$DR_FIX/def" observability 2)" = "declined"
check "decision-review: declined carries its date" \
  test "$(dr_get "$DR_FIX/def" observability 4)" = "2026-10-01"
printf 'observability:\n  status: maybe\n' > "$DR_FIX/def/.harness/profile.yaml"
check "decision-review: an unknown status is flagged invalid, not silently accepted" \
  test "$(dr_get "$DR_FIX/def" observability 2)" = "invalid(maybe)"
printf 'observability:\n  status: configured\n' > "$DR_FIX/def/.harness/profile.yaml"
check "decision-review: configured without a provider is flagged invalid" \
  test "$(dr_get "$DR_FIX/def" observability 2)" = "invalid(configured-without-provider)"
check "decision-review: a null structural driver is reported as deferred, a set one as configured" \
  bash -c "test \"\$(printf 'memory:\n  structural_driver: null\n' > '$DR_FIX/def/.harness/profile.yaml'; bash '$DR_SCRIPT' '$DR_FIX/def' | awk -F'\t' '\$1==\"memory\"{print \$2}')\" = deferred && test \"\$(printf 'memory:\n  structural_driver: Graphify\n' > '$DR_FIX/def/.harness/profile.yaml'; bash '$DR_SCRIPT' '$DR_FIX/def' | awk -F'\t' '\$1==\"memory\"{print \$2}')\" = configured"
mkdir -p "$DR_FIX/sg/.harness"
printf 'memory:\n  structural_driver: sourcegraph\n  sourcegraph:\n    url: "https://sg.example.com"\n    auth: token\n' > "$DR_FIX/sg/.harness/profile.yaml"
check "decision-review: sourcegraph shows its instance URL" \
  bash -c "dr='$DR_SCRIPT'; bash \"\$dr\" '$DR_FIX/sg' | awk -F'\t' '\$1==\"memory\"{print \$3}' | grep -qx 'sourcegraph @ https://sg.example.com'"
check "decision-review: token auth with no token variable is flagged" \
  bash -c "bash '$DR_SCRIPT' '$DR_FIX/sg' | awk -F'\t' '\$1==\"memory\"{print \$5}' | grep -q 'missing SOURCEGRAPH_ACCESS_TOKEN'"
printf 'SOURCEGRAPH_ACCESS_TOKEN=x\n' > "$DR_FIX/sg/.env.harness"
check "decision-review: token auth with the variable set is not flagged" \
  bash -c "! bash '$DR_SCRIPT' '$DR_FIX/sg' | awk -F'\t' '\$1==\"memory\"{print \$5}' | grep -q 'missing'"
rm -f "$DR_FIX/sg/.env.harness"
printf 'memory:\n  structural_driver: sourcegraph\n  sourcegraph:\n    url: "https://sg.example.com"\n    auth: oauth\n' > "$DR_FIX/sg/.harness/profile.yaml"
check "decision-review: OAuth never asks for a token variable" \
  bash -c "! bash '$DR_SCRIPT' '$DR_FIX/sg' | awk -F'\t' '\$1==\"memory\"{print \$5}' | grep -q 'missing'"
printf 'memory:\n  structural_driver: sourcegraph\n' > "$DR_FIX/sg/.harness/profile.yaml"
check "decision-review: sourcegraph without a URL is flagged" \
  bash -c "bash '$DR_SCRIPT' '$DR_FIX/sg' | awk -F'\t' '\$1==\"memory\"{print \$5}' | grep -q 'url not set'"
check "registry: Sourcegraph is a structural-memory choice and its note covers Cloud, self-hosted and token auth" \
  bash -c "grep -q 'Sourcegraph (sourcegraph/sourcegraph' plugins/se-harness/registry/recommendations.json && grep -q 'self-hosted' plugins/se-harness/registry/recommendations.json && grep -q 'SOURCEGRAPH_ACCESS_TOKEN' plugins/se-harness/registry/recommendations.json"
check "templates carry memory.sourcegraph (profile + workspace) and only the token variable NAME" \
  bash -c "grep -q 'sourcegraph:' plugins/se-harness/templates/profile.yaml && grep -q 'sourcegraph:' plugins/se-harness/templates/workspace.yaml && grep -qx 'SOURCEGRAPH_ACCESS_TOKEN=' plugins/se-harness/templates/env.harness.example && grep -q 'Authorization.*token \${SOURCEGRAPH_ACCESS_TOKEN}' plugins/se-harness/templates/mcp.json.tmpl"
check "mcp.json.tmpl is valid JSON and registers codebase-memory with no serve arg and codegraph with the impact tools enabled"   bash -c "python -c \"import json,sys; d=json.load(open('plugins/se-harness/templates/mcp.json.tmpl'))['mcpServers']; assert d['codebase-memory']['args']==[]; assert 'impact' in d['codegraph']['env']['CODEGRAPH_MCP_TOOLS']; assert d['sourcegraph']['type']=='http'\" 2>/dev/null || python3 -c \"import json; d=json.load(open('plugins/se-harness/templates/mcp.json.tmpl'))['mcpServers']; assert d['codebase-memory']['args']==[]; assert 'impact' in d['codegraph']['env']['CODEGRAPH_MCP_TOOLS']; assert d['sourcegraph']['type']=='http'\""
check "every structural-memory driver has a lifecycle command that confirms before installing"   bash -c "for c in codebase-memory codegraph sourcegraph graphify; do test -f plugins/se-harness/commands/harness-mem-\$c.md || exit 1; done; grep -qi 'confirm\|ask' plugins/se-harness/commands/harness-mem-codebase-memory.md && grep -qi 'telemetry' plugins/se-harness/commands/harness-mem-codegraph.md"
# --- demo-loan-app findings: init memory question, workspace .env.harness, app-only graph, hook ---
check "init: structural-memory question fits four options (four drivers, defer through Other)" \
  bash -c "f=plugins/se-harness/commands/harness-init.md; grep -q 'Fit the question in four options' \$f && grep -q '\*\*Graphify\*\*, \*\*CodeGraph\*\*' \$f && grep -q '\*\*codebase-memory-mcp\*\*, \*\*Sourcegraph\*\*' \$f && grep -q 'Defer\*\* is not an option' \$f"
check "init: workspace setup creates the workspace-root .env.harness and gitignores it" \
  bash -c "f=plugins/se-harness/commands/harness-init.md; grep -q 'Workspace-root \`.env.harness\`' \$f && grep -q 'env.harness.workspace.example\` to \`.env.harness\` at the' \$f && grep -q 'workspace-root \`.env.harness\` (both Step 1b point 2)' \$f"
check "mem-graphify: managed .graphifyignore block keeps harness files out, never a whole tools/" \
  bash -c "f=plugins/se-harness/commands/harness-mem-graphify.md; grep -q '# >>> se-harness (managed by /harness-mem-graphify' \$f && grep -qx '   tools/harness/' \$f && grep -qx '   .harness/' \$f && ! grep -qx '   tools/' \$f && grep -q 'graphify update . --no-cluster --force' \$f"
check "mem-graphify: post-commit hook wiring uses the vendored path, never the versioned plugin cache" \
  bash -c "f=plugins/se-harness/commands/harness-mem-graphify.md; grep -q '## Post-commit update hook' \$f && grep -q 'CLAUDE_PROJECT_DIR/tools/harness/graphify-update-hook.sh' \$f && grep -q 'hook-input.sh. and .irreversible-cmd.sh' \$f"
GH_FIX=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
GH_HOOK="$(pwd)/plugins/se-harness/scripts/graphify-update-hook.sh"
mkdir -p "$GH_FIX/bin" "$GH_FIX/repo"
printf '#!/usr/bin/env bash\necho "${PWD##*/} $*" >> "%s/calls.log"\n' "$GH_FIX" > "$GH_FIX/bin/graphify"; chmod +x "$GH_FIX/bin/graphify"
( cd "$GH_FIX/repo" && git init -q && git config user.email t@t && git config user.name t && git config core.autocrlf false \
  && printf 'workspace:\n  units:\n    - name: a\n      path: app-a\n    - name: b\n      path: "app-b/"   # c\ncomponents:\n  - id: x\n    boundary:\n      path: app-c\n' > workspace.yaml \
  && for u in app-a app-b app-c; do mkdir -p $u/.harness $u/graphify-out; printf 'memory:\n  structural_driver: graphify\n' > $u/.harness/profile.yaml; echo '{}' > $u/graphify-out/graph.json; echo x > $u/f.ts; done \
  && git add -A && git commit -qm init && echo y >> app-b/f.ts && echo y >> app-c/f.ts && git commit -qam b ) >/dev/null 2>&1
gh_run() { # <dir> <command-json-string>: run the hook there with the fake graphify, print who got refreshed
  rm -f "$GH_FIX/calls.log"
  ( cd "$1" && printf '{"tool_name":"Bash","tool_input":{"command":"%s"}}' "$2" | PATH="$GH_FIX/bin:$PATH" bash "$GH_HOOK" )
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$GH_FIX/calls.log" ] && break; sleep 0.3; done
  cat "$GH_FIX/calls.log" 2>/dev/null
}
GH_R_ROOT=$(gh_run "$GH_FIX/repo" 'git commit -m x')
GH_R_UNIT=$(gh_run "$GH_FIX/repo/app-a" 'git commit -m x')
GH_R_ECHO=$(gh_run "$GH_FIX/repo" 'echo git commit')
check "graphify hook at a mono-repo root refreshes only the touched units listed in units[].path" test "$GH_R_ROOT" = 'app-b update . --no-cluster'
check "graphify hook inside a unit still refreshes that unit" test "$GH_R_UNIT" = 'app-a update . --no-cluster'
check "graphify hook ignores a command that only mentions git commit" test -z "$GH_R_ECHO"
# The git post-commit hook: sees every commit, the user's own included.
GH_INST="$(pwd)/plugins/se-harness/scripts/install-graphify-git-hook.sh"
GH_NOVENDOR=$(cd "$GH_FIX/repo" && bash "$GH_INST" >/dev/null 2>&1; echo $?)
mkdir -p "$GH_FIX/repo/tools/harness" && cp plugins/se-harness/scripts/graphify-update-hook.sh plugins/se-harness/scripts/hook-input.sh plugins/se-harness/scripts/irreversible-cmd.sh "$GH_FIX/repo/tools/harness/"
GH_INST1=$(cd "$GH_FIX/repo" && bash "$GH_INST")
GH_INST2=$(cd "$GH_FIX/repo" && bash "$GH_INST")
rm -f "$GH_FIX/calls.log"
( cd "$GH_FIX/repo" && echo z >> app-a/f.ts && PATH="$GH_FIX/bin:$PATH" git commit -qam user-commit ) >/dev/null 2>&1
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$GH_FIX/calls.log" ] && break; sleep 0.3; done
GH_R_GIT=$(cat "$GH_FIX/calls.log" 2>/dev/null)
GH_R_AGENT=$(gh_run "$GH_FIX/repo" 'git commit -m x')
check "graphify git hook installer refuses until graphify-update-hook.sh is vendored" test "$GH_NOVENDOR" = 1
check "graphify git hook installer installs once and is idempotent" bash -c "case '$GH_INST1' in installed:*) ;; *) exit 1;; esac; case '$GH_INST2' in 'already installed'*) ;; *) exit 1;; esac; [ \$(grep -c 'se-harness graphify update' '$GH_FIX/repo/.git/hooks/post-commit') = 3 ]"
check "graphify git hook refreshes the touched unit on a plain terminal commit" test "$GH_R_GIT" = 'app-a update . --no-cluster'
check "graphify agent hook stands down when the git hook is installed (no double run)" test -z "$GH_R_AGENT"
GI=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
( cd "$GI" && git init -q && mkdir -p tools/harness && cp "$GH_HOOK" tools/harness/ \
  && printf '#!/bin/bash\necho mine\nexit 0\n' > .git/hooks/post-commit && cp .git/hooks/post-commit "$GI/orig" ) >/dev/null 2>&1
GI_ADD=$(cd "$GI" && bash "$GH_INST" >/dev/null 2>&1; sed -n '1p;5,$p' .git/hooks/post-commit)
GI_DEL=$(cd "$GI" && bash "$GH_INST" --uninstall >/dev/null 2>&1; cmp -s .git/hooks/post-commit "$GI/orig" && echo same)
GI_PY=$(cd "$GI" && printf '#!/usr/bin/env python3\nprint(1)\n' > .git/hooks/post-commit && bash "$GH_INST" >/dev/null 2>&1; echo "$? $(grep -c 'se-harness' .git/hooks/post-commit)")
check "graphify git hook installer keeps the user's own hook, block right after the shebang" test "$GI_ADD" = "$(printf '#!/bin/bash\necho mine\nexit 0')"
check "graphify git hook --uninstall gives back the user's hook byte for byte" test "$GI_DEL" = same
check "graphify git hook installer leaves a non-shell hook alone (exit 2)" test "$GI_PY" = '2 0'
rm -rf "$GI"
check "mem-graphify: the update hook is a git post-commit hook, agent hook only as fallback" \
  bash -c "f=plugins/se-harness/commands/harness-mem-graphify.md; grep -q 'install-graphify-git-hook.sh' \$f && grep -q 'Agent fallback (only if the user declines the git hook)' \$f && ! grep -q 'commits made in the user.s own terminal aren.t seen' \$f"
check "copilot plugin ships templates/ and registry/ (no framework clone needed)"   test -f plugins/se-harness-copilot/templates/profile.yaml -a -f plugins/se-harness-copilot/registry/recommendations.json
check "copilot commands read templates/registry from tools/harness/, not a sibling clone (init's fallback mention aside)"   bash -c "! grep -l '\.\./se-harness/plugins/se-harness/\(templates\|registry\)' plugins/se-harness-copilot/commands/*.md"
check "scripts run from a vendored tools/harness/ layout find templates beside them"   bash -c "T=\$(mktemp -d); mkdir -p \$T/.harness/requirements \$T/tools/harness; cp -R plugins/se-harness-copilot/scripts/. \$T/tools/harness/; cp -R plugins/se-harness-copilot/templates plugins/se-harness-copilot/registry \$T/tools/harness/; cd \$T && bash tools/harness/new-requirement.sh x >/dev/null && bash tools/harness/template-hash.sh >/dev/null"
check "export-agents works from a vendored tools/harness/ layout (agents beside the scripts, NAME.agent.md)"   bash -c "T=\$(mktemp -d); mkdir -p \$T/tools/harness; cp -R plugins/se-harness-copilot/scripts/. \$T/tools/harness/; cp -R plugins/se-harness-copilot/agents \$T/tools/harness/agents; cd \$T && bash tools/harness/export-agents.sh cursor . >/dev/null && test -f .cursor/rules/architect.mdc"
rm -rf "$DR_FIX"

check "profile template carries the observability decision block" \
  bash -c "grep -q '^observability:' plugins/se-harness/templates/profile.yaml && grep -q 'status: unset' plugins/se-harness/templates/profile.yaml"
check "workspace template carries shared.observability" \
  bash -c "grep -q '^    observability:' plugins/se-harness/templates/workspace.yaml"
check "workspace env template names the Langfuse keys (values empty)" \
  bash -c "grep -qx 'LANGFUSE_PUBLIC_KEY=' plugins/se-harness/templates/env.harness.workspace.example && grep -qx 'LANGFUSE_SECRET_KEY=' plugins/se-harness/templates/env.harness.workspace.example"
check "registry: every observability provider declares a kind; per-surface ones have claude and copilot" \
  "$PY" -c "
import json
o = json.load(open('plugins/se-harness/registry/recommendations.json', encoding='utf-8'))['observability']
for n, p in o['providers'].items():
    assert p['kind'] in ('plugin', 'manual', 'per-surface'), n
    if p['kind'] == 'per-surface':
        assert {'claude', 'copilot'} <= set(p['surfaces']), n
assert {'langfuse', 'dash0', 'other'} <= set(o['providers'])"
check "registry: Langfuse for Claude Code = the real marketplace + plugin, keys kept out of .env.harness" \
  "$PY" -c "
import json
p = json.load(open('plugins/se-harness/registry/recommendations.json', encoding='utf-8'))['observability']['providers']['langfuse']
c = p['surfaces']['claude']
assert p['verified'] is True and p['host_default'] == 'http://localhost:3000' and p['health_path']
assert c['marketplace'] == 'langfuse/Claude-Observability-Plugin'
assert c['plugin'] == 'langfuse-observability@langfuse-observability'
assert 'LANGFUSE_BASE_URL' in c['config_keys'] and 'LANGFUSE_HOST' not in c['config_keys']
assert c['keys_in_env_harness'] is False"
check "registry: Langfuse for Copilot is OTLP env config (no plugin), keys come from .env.harness" \
  "$PY" -c "
import json
c = json.load(open('plugins/se-harness/registry/recommendations.json', encoding='utf-8'))['observability']['providers']['langfuse']['surfaces']['copilot']
assert c['kind'] == 'otel-env' and 'plugin' not in c and c['otlp_path'] == '/api/public/otel'
assert c['env']['COPILOT_OTEL_ENABLED'] == 'true' and c['keys_in_env_harness'] is True
assert 'OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT' in c['optional'] and 'OPT-IN' in c['optional']['OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT']"
check "bootstrap documents --reconfigure for observability, memory and methodology" \
  bash -c "f=plugins/se-harness/commands/harness-bootstrap.md; grep -q -- '--reconfigure' \$f && grep -q 'Reconfigure mode' \$f && grep -q 'Observability setup' \$f && grep -q 'deferred' \$f"
check "sync re-asks deferred decisions and points at --reconfigure" \
  bash -c "f=plugins/se-harness/commands/harness-sync.md; grep -q 'decision-review.sh' \$f && grep -q -- '--reconfigure observability' \$f"
check "copilot variant carries decision-review.sh and the reconfigure docs" \
  bash -c "test -f plugins/se-harness-copilot/scripts/decision-review.sh && grep -q -- '--reconfigure' plugins/se-harness-copilot/commands/harness-bootstrap.md"

check "registry: Dash0 for Claude Code = official-marketplace plugin, user scope, token kept out of .env.harness"   "$PY" -c "
import json
p = json.load(open('plugins/se-harness/registry/recommendations.json', encoding='utf-8'))['observability']['providers']['dash0']
c = p['surfaces']['claude']
assert p['kind'] == 'per-surface' and p['verified'] is True
assert c['plugin'] == 'dash0@claude-plugins-official' and '--scope user' in c['install'][0]
assert c['keys_in_env_harness'] is False and 'AUTH_TOKEN' in c['config_keys'] and 'OTLP_URL' in c['config_keys']
assert 'worktree' in c['scope_note'] and 'twice' in c['alt_identity']
assert p['surfaces']['copilot']['kind'] == 'manual'"
check "bootstrap documents the Dash0 flow (official marketplace, one identity, keychain token)"   bash -c "f=plugins/se-harness/commands/harness-bootstrap.md; grep -q 'dash0@claude-plugins-official' \$f && grep -q 'dash0-agent-plugin@dash0' \$f && grep -q 'ingest-only' \$f && ! grep -q 'unverified plugin name' \$f"
DR_D=$(mktemp -d 2>/dev/null || mktemp -d -t seharness); mkdir -p "$DR_D/.harness"
printf 'observability:
  status: configured
  provider: dash0
  host: "https://ingress.eu-west-1.aws.dash0.com"
' > "$DR_D/.harness/profile.yaml"
check "decision-review: Dash0 says its token lives in the plugin, not .env.harness"   bash -c "bash '$DR_SCRIPT' '$DR_D' | awk -F'\t' '\$1==\"observability\"{print \$5}' | grep -q 'keychain/config'"
rm -rf "$DR_D"

# --- langfuse-otel-env.sh: Copilot CLI -> Langfuse via native OpenTelemetry (no plugin exists) ---
OT_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/plugins/se-harness/scripts/langfuse-otel-env.sh"
OT_FIX=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
mkdir -p "$OT_FIX/.harness"
printf 'observability:\n  status: configured\n  provider: langfuse\n  host: "http://localhost:3000/"\n' > "$OT_FIX/.harness/profile.yaml"
printf "LANGFUSE_PUBLIC_KEY=pk-lf-aaa\nLANGFUSE_SECRET_KEY='sk-lf-bbb'\n" > "$OT_FIX/.env.harness"
OT_AUTH=$(printf '%s' 'pk-lf-aaa:sk-lf-bbb' | base64 | tr -d '\n')
ot_out() { (cd "$OT_FIX" && bash "$OT_SCRIPT" "$@" 2>/dev/null); }
check "otel-env: endpoint is the recorded host + /api/public/otel (trailing slash tolerated)" \
  bash -c "cd '$OT_FIX' && bash '$OT_SCRIPT' 2>/dev/null | grep -qx \"export OTEL_EXPORTER_OTLP_ENDPOINT='http://localhost:3000/api/public/otel'\""
check "otel-env: header is Basic base64(public:secret) plus the ingestion-version flag" \
  bash -c "cd '$OT_FIX' && bash '$OT_SCRIPT' 2>/dev/null | grep -qx \"export OTEL_EXPORTER_OTLP_HEADERS='Authorization=Basic $OT_AUTH,x-langfuse-ingestion-version=4'\""
check "otel-env: enables Copilot's exporter" \
  bash -c "cd '$OT_FIX' && bash '$OT_SCRIPT' 2>/dev/null | grep -qx 'export COPILOT_OTEL_ENABLED=true'"
check "otel-env: content capture is OFF unless asked for" \
  bash -c "cd '$OT_FIX' && ! bash '$OT_SCRIPT' 2>/dev/null | grep -q CAPTURE_MESSAGE_CONTENT"
check "otel-env: --capture-content opts in" \
  bash -c "cd '$OT_FIX' && bash '$OT_SCRIPT' --capture-content 2>/dev/null | grep -qx 'export OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT=true'"
check "otel-env: --host overrides the recorded host" \
  bash -c "cd '$OT_FIX' && bash '$OT_SCRIPT' --host https://langfuse.internal 2>/dev/null | grep -q \"ENDPOINT='https://langfuse.internal/api/public/otel'\""
check "otel-env: the secret never appears in clear text on stdout or stderr" \
  bash -c "cd '$OT_FIX' && ! bash '$OT_SCRIPT' --capture-content 2>&1 | grep -q 'sk-lf-bbb'"
check "otel-env: the output is eval-safe (sets exactly the documented variables)" \
  bash -c "cd '$OT_FIX' && eval \"\$(bash '$OT_SCRIPT' 2>/dev/null)\" && test \"\$COPILOT_OTEL_ENABLED\" = true && test \"\$OTEL_EXPORTER_OTLP_ENDPOINT\" = http://localhost:3000/api/public/otel"
rm -f "$OT_FIX/.env.harness"
check "otel-env: missing keys -> exit 1 and NOTHING on stdout (a failed eval is a no-op)" \
  bash -c "cd '$OT_FIX' && out=\$(bash '$OT_SCRIPT' 2>/dev/null); rc=\$?; test \$rc -eq 1 && test -z \"\$out\""
check "otel-env: keys already in the environment are honored" \
  bash -c "cd '$OT_FIX' && LANGFUSE_PUBLIC_KEY=pk-lf-aaa LANGFUSE_SECRET_KEY=sk-lf-bbb bash '$OT_SCRIPT' 2>/dev/null | grep -q 'Basic $OT_AUTH'"
rm -rf "$OT_FIX"
check "bootstrap tells Claude Code users to configure keys via /plugin configure, not .env.harness" \
  bash -c "f=plugins/se-harness/commands/harness-bootstrap.md; grep -q '/plugin configure langfuse-observability@langfuse-observability' \$f && grep -q 'langfuse/Claude-Observability-Plugin' \$f && grep -q 'no plugin' \$f && grep -q 'langfuse-otel-env.sh' \$f"

# --- v1.5 hardening: shared hook input, classifier gaps, human-only approval, scoping, logs ---
HX="$(pwd)/plugins/se-harness/scripts"
hx_bash()    { printf '{"tool_name":"Bash","tool_input":{"command":"%s"}}' "$1"; }
hx_copilot() { printf '{"toolName":"bash","toolArgs":"{\\"command\\":\\"%s\\"}"}' "$1"; }
hx_irr()     { bash -c ". '$HX/irreversible-cmd.sh'; is_irreversible \"\$1\"" _ "$1"; }
hx_tool()    { bash -c ". '$HX/irreversible-cmd.sh'; is_irreversible_tool \"\$1\"" _ "$1"; }
hx_parse()   { printf '%s' "$1" | bash -c ". '$HX/hook-input.sh'; hook_read_input; hook_parse V=$2; printf '%s' \"\$V\""; }

# hook-input.sh: every surface's payload shape yields the same command (python and grep fallback)
check "hook-input: Claude shape"       test "$(hx_parse "$(hx_bash 'git push origin main')" command)" = "git push origin main"
check "hook-input: Copilot CLI toolArgs string" test "$(hx_parse "$(hx_copilot 'git push origin main')" command)" = "git push origin main"
check "hook-input: snake_case coding agent" test "$(hx_parse '{"tool_name":"bash","tool_input":{"command":"gh pr create"}}' command)" = "gh pr create"
check "hook-input: fallback parser (no python) reads Copilot CLI shape" \
  bash -c "out=\$(printf '%s' '$(hx_copilot 'git push')' | PATH=/usr/bin:/bin bash -c \". '$HX/hook-input.sh'; hook_read_input; hook_parse V=command; printf '%s' \\\"\\\$V\\\"\"); test \"\$out\" = 'git push'"
check "hook-input: values carry no CR (Windows python)" \
  bash -c "v=\$(printf '%s' '{\"tool_name\":\"Bash\"}' | bash -c \". '$HX/hook-input.sh'; hook_read_input; hook_parse V=tool_name; printf '[%s]' \\\"\\\$V\\\"\"); test \"\$v\" = '[Bash]'"

# classifier: common forms that used to slip through, and lookalikes that must not block
for c in 'timeout 60 git push' 'nice -n 5 git push' 'sudo -u ci git push' 'xargs -I{} git push' \
         'gh pr merge 12 --merge' 'gh workflow run deploy.yml' 'npm run deploy' 'make deploy' \
         'pnpm release:prod' 'git subtree push --prefix d origin x' 'kubectl delete ns prod' \
         'gh api -X PUT repos/o/r/pulls/3/merge' 'mvn -B deploy' 'cargo publish'; do
  check "classifier blocks: $c" hx_irr "$c"
done
for c in 'echo "git push"' 'git commit -m "explain git push"' 'npm run test' 'make build' \
         'timeout 5 make test' 'env -u X FOO=1 git status' 'kubectl get pods' 'gh pr view 3'; do
  check "classifier allows: $c" bash -c "! . '$HX/irreversible-cmd.sh' || ! is_irreversible \"\$1\"" _ "$c"
done
for t in mcp__github__create_pull_request mcp__github__merge_pull_request mcp__github__push_files mcp__vercel__deploy_to_vercel; do
  check "classifier blocks MCP tool: $t" hx_tool "$t"
done
for t in mcp__github__get_pull_request mcp__vercel__get_deploy_logs mcp__fs__delete_file; do
  check "classifier allows MCP tool: $t" bash -c "! . '$HX/irreversible-cmd.sh' || ! is_irreversible_tool \"\$1\"" _ "$t"
done

# prefilter: irr_maybe is the zero-fork early-allow in front of the hooks, so it must be a SUPERSET of
# the classifier — every command/tool the classifier blocks must still reach the full check.
HX_IRR_BLOCKS=('timeout 60 git push' 'nice -n 5 git push' 'sudo -u ci git push' 'xargs -I{} git push'
  'gh pr merge 12 --merge' 'gh pr create --fill' 'gh workflow run deploy.yml' 'npm run deploy' 'make deploy'
  'pnpm release:prod' 'git subtree push --prefix d origin x' 'kubectl delete ns prod' 'kubectl apply -f k.yaml'
  'gh api -X PUT repos/o/r/pulls/3/merge' 'mvn -B deploy' 'cargo publish' 'terraform apply' 'terraform destroy'
  'helm upgrade a b' 'helm uninstall a' 'docker push img' 'gh release create v1' 'gh release upload v1 f'
  'git p\x27\x27ush origin main' 'vercel deploy --prod' 'fly deploy' 'npx wrangler deploy' 'pulumi up'
  'gem push x.gem' 'dotnet nuget push p.nupkg' 'gradle publishToMavenLocal' 'git send-pack origin main')
check "prefilter irr_maybe is a superset of every blocked command (Claude and Copilot shapes)" \
  bash -c ". '$HX/irreversible-cmd.sh'; for c in \"\$@\"; do c=\$(printf '%b' \"\$c\"); is_irreversible \"\$c\" || { echo \"not blocked: \$c\"; exit 1; }
    irr_maybe \"{\\\"tool_input\\\":{\\\"command\\\":\\\"\$c\\\"}}\" || { echo \"prefilter missed: \$c\"; exit 1; }
    irr_maybe \"{\\\"toolArgs\\\":\\\"{\\\\\\\"command\\\\\\\":\\\\\\\"\$c\\\\\\\"}\\\"}\" || { echo \"prefilter missed (copilot): \$c\"; exit 1; }; done" _ "${HX_IRR_BLOCKS[@]}"
check "prefilter irr_maybe passes every blocked MCP tool" \
  bash -c ". '$HX/irreversible-cmd.sh'; for t in mcp__github__create_pull_request mcp__github__merge_pull_request mcp__github__push_files mcp__github__create_or_update_file mcp__vercel__deploy_to_vercel; do irr_maybe \"{\\\"tool_name\\\":\\\"\$t\\\"}\" || exit 1; done"
check "prefilter irr_maybe treats JSON whitespace escapes as separators (git<TAB>push)" \
  bash -c ". '$HX/irreversible-cmd.sh'; irr_maybe '{\"command\":\"git\\tpush origin main\"}' && irr_maybe '{\"command\":\"git\\u0009push\"}'"
check "prefilter irr_maybe skips everyday commands" \
  bash -c ". '$HX/irreversible-cmd.sh'; for c in 'ls -la' 'git status' 'npm test' 'cat README.md' 'grep -rn foo src' 'git diff HEAD~1' 'pytest -q'; do ! irr_maybe \"{\\\"tool_input\\\":{\\\"command\\\":\\\"\$c\\\"}}\" || { echo \"not skipped: \$c\"; exit 1; }; done"

# approval: a git repo with one REQ; approval only via the human script, bound to its sections
HXF=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
(
  cd "$HXF" && git init -q -b main && git config user.name Tester && git config user.email t@example.com
  mkdir -p .harness/requirements
  printf -- '---\nid: REQ-001\nstatus: draft\n---\n\n# REQ-001: CSV export\n\n## Context\nold\n\n## Refined requirement\nExport loans as CSV.\n\n## Acceptance criteria\n- [ ] header row\n\n## Out of scope\n- PDF\n' > .harness/requirements/REQ-001.md
  git add -A && git commit -qm "REQ-001: draft"
) >/dev/null 2>&1
# payloads with nested quoting live in files: what you read here is exactly what the hook gets
HXP=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
cat > "$HXP/win-write.json" <<'EOF'
{"tool_name":"Write","tool_input":{"file_path":"C:\\p\\.harness\\approvals\\REQ-001.approval","content":"x"}}
EOF
cat > "$HXP/copilot-edit.json" <<'EOF'
{"toolName":"str_replace_editor","toolArgs":"{\"command\":\"create\",\"path\":\".harness/requirements/REQ-001.md\",\"file_text\":\"---\\nstatus: approved\\n---\\n\"}"}
EOF
cat > "$HXP/copilot-view.json" <<'EOF'
{"toolName":"view","toolArgs":"{\"path\":\"api.yaml\"}"}
EOF
cat > "$HXP/edit-moment.json" <<'EOF'
{"tool_name":"Edit","tool_input":{"file_path":"legacy.js","old_string":"a","new_string":"import m from \"moment\""}}
EOF
cat > "$HXP/edit-dot.json" <<'EOF'
{"tool_name":"Edit","tool_input":{"file_path":"legacy.js","old_string":"a","new_string":"import u from \"@acme/utilsXv2\""}}
EOF
hx_gate()  { (cd "$HXF" && printf '%s' "$1" | bash "$HX/gate-check.sh" >/dev/null 2>&1); }
hx_guard() { (cd "$HXF" && printf '%s' "$1" | bash "$HX/approval-guard.sh" >/dev/null 2>&1); }

check "gate: Copilot CLI push of a draft REQ is blocked (was fail-open)" bash -c "! (cd '$HXF' && printf '%s' '$(hx_copilot 'git push')' | bash '$HX/gate-check.sh' >/dev/null 2>&1)"
check "gate: Copilot adapter turns the block into deny JSON (both shapes, valid JSON)" \
  bash -c "cd '$HXF' && printf '%s' '$(hx_copilot 'git push')' | bash '$HX/copilot-hook-adapter.sh' pre '$HX/gate-check.sh' | \"$PY\" -c 'import json,sys; d=json.load(sys.stdin); assert d[\"permissionDecision\"]==\"deny\" and d[\"hookSpecificOutput\"][\"permissionDecision\"]==\"deny\"'"
check "gate: MCP create_pull_request is gated" bash -c "! (cd '$HXF' && printf '%s' '{\"tool_name\":\"mcp__github__create_pull_request\",\"tool_input\":{}}' | bash '$HX/gate-check.sh' >/dev/null 2>&1)"

check "guard: agent running approve-requirement.sh is blocked" bash -c "! (cd '$HXF' && printf '%s' '$(hx_bash 'bash tools/harness/approve-requirement.sh REQ-001 --yes')' | bash '$HX/approval-guard.sh' 2>/dev/null)"
check "guard: read-only approve-requirement.sh status is allowed" hx_guard "$(hx_bash 'bash tools/harness/approve-requirement.sh status')"
check "guard: sed setting status: approved is blocked" bash -c "! (cd '$HXF' && printf '%s' '$(hx_bash 'sed -i s/status: draft/status: approved/ .harness/requirements/REQ-001.md')' | bash '$HX/approval-guard.sh' 2>/dev/null)"
check "guard: rm of .harness/approvals is blocked" bash -c "! (cd '$HXF' && printf '%s' '$(hx_bash 'rm -rf .harness/approvals')' | bash '$HX/approval-guard.sh' 2>/dev/null)"
check "guard: reading an approval record is allowed" hx_guard "$(hx_bash 'cat .harness/approvals/REQ-001.approval')"
check "guard: Edit writing status: approved into a REQ is blocked" bash -c "! (cd '$HXF' && printf '%s' '{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$HXF/.harness/requirements/REQ-001.md\",\"old_string\":\"status: draft\",\"new_string\":\"status: approved\"}}' | bash '$HX/approval-guard.sh' 2>/dev/null)"
check "guard: Edit moving a REQ to in-progress is allowed" hx_guard "{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$HXF/.harness/requirements/REQ-001.md\",\"old_string\":\"a\",\"new_string\":\"status: in-progress\"}}"
check "guard: Write into .harness/approvals (Windows path) is blocked" bash -c "! (cd '$HXF' && bash '$HX/approval-guard.sh' < '$HXP/win-write.json' 2>/dev/null)"
check "guard: Copilot editor tool approving a REQ is blocked" bash -c "! (cd '$HXF' && bash '$HX/approval-guard.sh' < '$HXP/copilot-edit.json' 2>/dev/null)"

(cd "$HXF" && sed -i.bak 's/^status: draft/status: approved/' .harness/requirements/REQ-001.md && rm -f .harness/requirements/REQ-001.md.bak) >/dev/null 2>&1
check "gate: frontmatter-only approval (no record) is blocked" bash -c "! (cd '$HXF' && printf '%s' '$(hx_bash 'git push')' | bash '$HX/gate-check.sh' 2>/dev/null)"
check "approve-requirement: refuses without a terminal or --yes" bash -c "! (cd '$HXF' && bash '$HX/approve-requirement.sh' REQ-001 </dev/null >/dev/null 2>&1)"
(cd "$HXF" && bash "$HX/approve-requirement.sh" REQ-001 --yes --by "Tester") >/dev/null 2>&1
check "approve-requirement: writes the record with fingerprint and approver" \
  bash -c "grep -q '^fingerprint: sha256:[0-9a-f]\{64\}' '$HXF/.harness/approvals/REQ-001.approval' && grep -q '^approved_by: Tester' '$HXF/.harness/approvals/REQ-001.approval'"
check "gate: human-approved REQ (scoped by HEAD's message) allows push" hx_gate "$(hx_bash 'git push')"
(cd "$HXF" && sed -i.bak 's/- \[ \] header row/- [x] header row/; s/^old$/new context/' .harness/requirements/REQ-001.md && rm -f .harness/requirements/REQ-001.md.bak)
check "gate: ticking a criterion / editing Context keeps the approval valid" hx_gate "$(hx_bash 'git push')"
(cd "$HXF" && sed -i.bak 's/header row/header row and footer/' .harness/requirements/REQ-001.md && rm -f .harness/requirements/REQ-001.md.bak)
check "gate: changing acceptance criteria after approval makes it stale (blocked)" bash -c "! (cd '$HXF' && printf '%s' '$(hx_bash 'git push')' | bash '$HX/gate-check.sh' 2>/dev/null)"
check "approve-requirement status reports stale" bash -c "cd '$HXF' && bash '$HX/approve-requirement.sh' status | grep -q 'REQ-001.*stale'"
(cd "$HXF" && bash "$HX/approve-requirement.sh" REQ-001 --yes) >/dev/null 2>&1
check "gate: re-approval after the change unlocks again" hx_gate "$(hx_bash 'git push')"
(cd "$HXF" && git checkout -qb feat/REQ-002-other) >/dev/null 2>&1
check "gate: a branch for REQ-002 is not unlocked by REQ-001's approval" bash -c "! (cd '$HXF' && printf '%s' '$(hx_bash 'git push')' | bash '$HX/gate-check.sh' 2>/dev/null)"
(cd "$HXF" && git checkout -q main && git commit -q --allow-empty -m "chore: tidy") >/dev/null 2>&1
check "gate: unscoped push, lenient (no gate.scope) — any approved REQ unlocks" hx_gate "$(hx_bash 'git push')"
(cd "$HXF" && printf 'gate:\n  scope: strict\n' > .harness/profile.yaml)
check "gate: unscoped push, gate.scope: strict — blocked" bash -c "! (cd '$HXF' && printf '%s' '$(hx_bash 'git push')' | bash '$HX/gate-check.sh' 2>/dev/null)"
check "hook log: decisions are recorded as valid JSON lines" \
  bash -c "test -s '$HXF/.harness/logs/hooks.jsonl' && \"$PY\" -c 'import json,sys; [json.loads(l) for l in open(sys.argv[1], encoding=\"utf-8\")]' '$HXF/.harness/logs/hooks.jsonl' && grep -q '\"decision\":\"block\"' '$HXF/.harness/logs/hooks.jsonl'"

# EGM: approving a REQ that names an egm_design approves that design too
EGF=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
(
  cd "$EGF" && git init -q -b main && git config user.name Tester && git config user.email t@example.com
  mkdir -p .harness/requirements docs/designs
  printf -- '---\nid: REQ-001\nstatus: draft\negm_design: docs/designs/csv-export.md\n---\n\n# REQ-001: CSV export\n\n## Refined requirement\nExport loans as CSV.\n\n## Acceptance criteria\n- [ ] header row\n\n## Out of scope\n- PDF\n' > .harness/requirements/REQ-001.md
  printf '# CSV export\n\n*   **Status:** Proposed\n\n## Goals\n- header row\n\n## Detailed Implementation\n- src/export.ts: new\n' > docs/designs/csv-export.md
  git add -A && git commit -qm "REQ-001: draft"
) >/dev/null 2>&1
eg_gate() { (cd "$EGF" && printf '%s' "$(hx_bash 'git push')" | bash "$HX/gate-check.sh" >/dev/null 2>&1); }
check "egm: req_linked_files lists the REQ's egm_design" \
  bash -c "cd '$EGF' && . '$HX/req-approval.sh' && test \"\$(req_linked_files .harness/requirements/REQ-001.md)\" = docs/designs/csv-export.md"
check "egm: approve-requirement shows the design among what is being approved" \
  bash -c "cd '$EGF' && out=\$(bash '$HX/approve-requirement.sh' REQ-001 --yes --by Tester 2>&1) && printf '%s' \"\$out\" | grep -q 'docs/designs/csv-export.md'"
check "egm: approved REQ + unchanged design allows push" eg_gate
(cd "$EGF" && printf -- '- src/export.ts: also stream\n' >> docs/designs/csv-export.md)
check "egm: editing the design after approval makes it stale (blocked)" bash -c "! (cd '$EGF' && printf '%s' '$(hx_bash 'git push')' | bash '$HX/gate-check.sh' 2>/dev/null)"
(cd "$EGF" && bash "$HX/approve-requirement.sh" REQ-001 --yes) >/dev/null 2>&1
check "egm: re-approval after the design change unlocks again" eg_gate
(cd "$EGF" && sed -i.bak 's/Status:\*\* Proposed/Status:** Approved/' docs/designs/csv-export.md && rm -f docs/designs/csv-export.md.bak)
check "egm: the design's own Status line flipping to Approved keeps the approval valid" \
  bash -c "grep -q 'Status:\*\* Approved' '$EGF/docs/designs/csv-export.md' && cd '$EGF' && printf '%s' '$(hx_bash 'git push')' | bash '$HX/gate-check.sh' >/dev/null 2>&1"
(cd "$EGF" && mv docs/designs/csv-export.md docs/designs/moved.md)
check "egm: a moved/missing design reads as stale, not as approved" bash -c "! (cd '$EGF' && printf '%s' '$(hx_bash 'git push')' | bash '$HX/gate-check.sh' 2>/dev/null)"
check "egm: an egm_design outside the repo is never read into the fingerprint" \
  bash -c "cd '$EGF' && . '$HX/req-approval.sh' && for d in ../secret.md /etc/passwd 'C:/x.md'; do printf -- '---\nid: REQ-009\negm_design: %s\n---\n' \"\$d\" > .harness/requirements/REQ-009.md; test -z \"\$(req_linked_files .harness/requirements/REQ-009.md)\" || exit 1; done"

# EGM delegation wiring: /harness-goal drives draft → goldfish review → drift; setup is gated
check "goal: EGM path drafts via egm-draft, reviews before Gate 1, records egm_design" \
  bash -c "f=plugins/se-harness/commands/harness-goal.md; grep -q 'Methodology is EGM' \$f && grep -q 'egm-draft' \$f && grep -q 'egm-review' \$f && grep -q 'egm-resolve' \$f && grep -q 'egm_design: docs/designs/<feature>.md' \$f && grep -q 'discussion_summary.md' \$f"
check "goal: EGM skills are followed in-thread with EGM's own plugin root" \
  bash -c "f=plugins/se-harness/commands/harness-goal.md; grep -q 'disable-model-invocation' \$f && grep -q \"EGM's plugin root, not se-harness's\" \$f && grep -q 'EGM artifact directory: .harness/requirements/REQ-NNN/egm' \$f"
check "goal: EGM tasks come from Detailed Implementation; drift report runs in step 5" \
  bash -c "f=plugins/se-harness/commands/harness-goal.md; grep -q 'Detailed Implementation Plan' \$f && grep -q 'Verification Plan' \$f && grep -q 'egm-drift-report' \$f && grep -q 'Unexplained deviation' \$f"
check "goal: EGM falls back to the built-in loop for size S and Copilot CLI" \
  bash -c "grep -q 'For \*\*size S\*\* do the same' plugins/se-harness/commands/harness-goal.md"
check "methodology-egm: version check, Copilot stop, whole-plugin install, lockfile" \
  bash -c "f=plugins/se-harness/commands/harness-methodology-egm.md; grep -q '2.1.271' \$f && grep -q 'does \*\*not\*\* support' \$f && grep -q 'claude plugin install egm@egm' \$f && grep -q 'agentstack.lock' \$f && grep -q 'only after they confirm' \$f"
check "bootstrap hands EGM off to /harness-methodology-egm" \
  bash -c "grep -q 'Exception: the EGM component' plugins/se-harness/commands/harness-bootstrap.md && grep -q 'harness-methodology-egm' plugins/se-harness/registry/recommendations.json"

# memory-log-commit: logs what happened, not what the command text looked like
mkdir -p "$HXF/.harness/memory"
HXDAY="$HXF/.harness/memory/daily/$(date +%Y-%m-%d).md"
(cd "$HXF" && hx_bash 'echo git commit' | bash "$HX/memory-log-commit.sh")
check "memlog: echo \"git commit\" is not a commit" test ! -f "$HXDAY"
(cd "$HXF" && git commit -q --allow-empty -m "feat: real subject" && hx_bash 'git commit -m whatever' | bash "$HX/memory-log-commit.sh") >/dev/null 2>&1
check "memlog: a real commit logs HEAD's subject and sha" bash -c "grep -q 'committed: feat: real subject (' '$HXDAY'"
(cd "$HXF" && hx_bash 'git commit -m whatever' | bash "$HX/memory-log-commit.sh")
check "memlog: the same commit is logged once" test "$(grep -c 'feat: real subject' "$HXDAY")" -eq 1
(cd "$HXF" && GIT_COMMITTER_DATE="2001-01-01T00:00:00Z" git commit -q --allow-empty -m "old one" && hx_bash 'git commit -m failed' | bash "$HX/memory-log-commit.sh") >/dev/null 2>&1
check "memlog: HEAD not moved recently (failed commit) — nothing logged" bash -c "! grep -q 'old one' '$HXDAY'"
(cd "$HXF" && printf '%s' '{"tool_name":"Bash","tool_input":{"command":"gh pr create --fill"},"tool_response":{"stdout":"https://github.com/o/r/pull/42\n"}}' | bash "$HX/memory-log-commit.sh")
check "memlog: gh pr create logs the PR URL from the output" bash -c "grep -q 'opened PR https://github.com/o/r/pull/42' '$HXDAY'"

# contract-check under Copilot: non-shell tool calls never trigger it (used to block every call)
check "contract-check: a non-shell tool call is ignored even with a manifest" \
  bash -c "cd '$HXF' && printf 'contracts:\n  - name: api\n    file: api.yaml\n' > workspace.yaml && echo x > api.yaml && bash '$HX/contract-check.sh' < '$HXP/copilot-view.json'"

# org-validate: scans what the edit wrote, and patterns are literal
(cd "$HXF" && printf 'banned:moment:use dayjs\nbanned:@acme/utils.v2:use @acme/core\n' > .harness/org-rules.txt && printf "import moment from 'moment'\n" > legacy.js)
check "org-validate: unrelated edit to a legacy file doesn't re-warn" \
  bash -c "cd '$HXF' && printf '%s' '{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"legacy.js\",\"old_string\":\"a\",\"new_string\":\"const x = 1\"}}' | bash '$HX/org-validate.sh' 2>/dev/null"
check "org-validate: an edit that adds the banned import warns" \
  bash -c "cd '$HXF' && ! bash '$HX/org-validate.sh' < '$HXP/edit-moment.json' 2>/dev/null"
check "org-validate: a dot in a pattern is literal" \
  bash -c "cd '$HXF' && bash '$HX/org-validate.sh' < '$HXP/edit-dot.json' 2>/dev/null"

# run-state: start, phases, resume, close
(cd "$HXF" && bash "$HX/run-state.sh" start "csv export" && bash "$HX/run-state.sh" bind REQ-001 \
  && bash "$HX/run-state.sh" phase grill started && bash "$HX/run-state.sh" phase grill "done" && bash "$HX/run-state.sh" phase deep-dive started) >/dev/null 2>&1
check "run-state: resume names the unfinished phase" bash -c "cd '$HXF' && bash '$HX/run-state.sh' resume | grep -q 'resume deep-dive'"
check "run-state: a second start while one is open is refused" bash -c "cd '$HXF' && ! bash '$HX/run-state.sh' start other 2>/dev/null"
check "run-state: unknown phase is refused" bash -c "cd '$HXF' && ! bash '$HX/run-state.sh' phase bogus done 2>/dev/null"
(cd "$HXF" && bash "$HX/approve-requirement.sh" REQ-001 --yes --by Approver) >/dev/null 2>&1
check "run-state: the human's approval lands as gate1 in the bound run" bash -c "cd '$HXF' && bash '$HX/run-state.sh' show REQ-001 | grep -q 'gate1.*passed.*by Approver'"
(cd "$HXF" && bash "$HX/run-state.sh" close "done") >/dev/null 2>&1
check "run-state: nothing to resume after close" bash -c "cd '$HXF' && ! bash '$HX/run-state.sh' resume >/dev/null"
check "run-state: events are valid JSON lines" \
  bash -c "\"$PY\" -c 'import json,sys,glob; [json.loads(l) for f in glob.glob(sys.argv[1]+\"/.harness/runs/*/events.jsonl\") for l in open(f, encoding=\"utf-8\")]' '$HXF'"
rm -rf "$HXF" "$HXP"

# hook manifests: one list of hooks, three files that must agree
check "hooks.json: every referenced script exists" \
  bash -c "for s in \$(grep -oE 'scripts/[a-z-]+\.sh' plugins/se-harness/hooks/hooks.json | sort -u); do test -f plugins/se-harness/\$s || exit 1; done"
check "copilot-hooks.json runs every Claude tool hook (UserPromptSubmit excepted)" \
  bash -c "for s in \$(grep -oE 'scripts/[a-z-]+\.sh' plugins/se-harness/hooks/hooks.json | grep -v inject-context | sed 's|scripts/||' | sort -u); do grep -q \"tools/harness/\$s\" plugins/se-harness/templates/copilot-hooks.json || exit 1; done"
check "copilot plugin hooks.json is the template with plugin-root paths" \
  bash -c "diff <(sed 's|tools/harness/|./scripts/|g' plugins/se-harness/templates/copilot-hooks.json) plugins/se-harness-copilot/hooks.json"
check "claude-settings.json template is valid JSON with ask + deny rules" \
  "$PY" -c "import json; d=json.load(open('plugins/se-harness/templates/claude-settings.json', encoding='utf-8'))['permissions']; assert 'Bash(git push:*)' in d['ask'] and d['deny']"

# --- shared agent text: one fragment, marked copies, no drift ---
check "agent fragments: every marked copy matches templates/fragments/" bash plugins/se-harness/scripts/sync-agent-fragments.sh --check
check "agent fragments: drift in one agent is detected" \
  bash -c "T=\$(mktemp -d); cp -R plugins/se-harness/agents plugins/se-harness/templates \$T/; sed -i.bak 's/Load the conventions first/Load conventions/' \$T/agents/architect.md; ! bash plugins/se-harness/scripts/sync-agent-fragments.sh --check \$T 2>/dev/null"
check "agent fragments: load-conventions is shared by the implementers" \
  bash -c "for a in implementer-backend implementer-frontend db-engineer unit-tester architect; do grep -q 'se-harness:fragment load-conventions' plugins/se-harness/agents/\$a.md || exit 1; done"

# --- structural memory: one interface (skill), consumers ask for operations ---
check "structural-memory skill defines status/query/impact/refresh" \
  bash -c "f=plugins/se-harness/skills/structural-memory/SKILL.md; for op in status query impact refresh; do grep -q \"^### \\\`\$op\" \$f || exit 1; done"
check "structural-memory skill has a row per driver" \
  bash -c "f=plugins/se-harness/skills/structural-memory/SKILL.md; for d in graphify codebase-memory-mcp codegraph sourcegraph; do [ \$(grep -c \"^| \$d \" \$f) -ge 4 ] || exit 1; done"
for f in commands/harness-goal.md agents/architect.md commands/harness-conventions.md; do
  check "driver-agnostic consumer: $f names no specific driver" \
    bash -c "! grep -qiE 'graphify|codegraph|codebase-memory|sourcegraph' plugins/se-harness/$f"
done
check "goal loop uses the structural-memory operations" \
  bash -c "grep -q 'structural-memory' plugins/se-harness/commands/harness-goal.md && grep -q '\*\*\`impact\`\*\*' plugins/se-harness/commands/harness-goal.md"

# --- goal loop wiring: run state + human approval ---
check "goal loop resumes via run-state.sh before starting" grep -q 'run-state.sh resume' plugins/se-harness/commands/harness-goal.md
check "goal loop binds the REQ and records gates 2/3" \
  bash -c "f=plugins/se-harness/commands/harness-goal.md; grep -q 'run-state.sh bind REQ-NNN' \$f && grep -q 'gate gate2 passed' \$f && grep -q 'gate gate3 passed' \$f"
check "goal loop never has the agent set status: approved" \
  bash -c "f=plugins/se-harness/commands/harness-goal.md; grep -q 'approve-requirement.sh REQ-NNN' \$f && ! grep -qi 'record \`approved\` verbatim' \$f"
check "init installs native permission rules and the approvals dir" \
  bash -c "f=plugins/se-harness/commands/harness-init.md; grep -q 'claude-settings.json' \$f && grep -q '.harness/approvals/' \$f"
check "update offers approval adoption for pre-1.5 projects (via the stable launcher)" grep -q 'se-harness.sh approve-requirement adopt' plugins/se-harness/commands/harness-update.md

# --- shell lint: shellcheck when present, `bash -n` fallback with a NOTICE when its install fails ---
LS_SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/plugins/se-harness/scripts"
LS_T=$(mktemp -d)
mkdir -p "$LS_T/bin" "$LS_T/lad" "$LS_T/up" "$LS_T/proj/.harness"
printf '#!/bin/sh\necho "fake installer failed" >&2\nexit 1\n' > "$LS_T/bin/winget"
printf '#!/bin/sh\nexit 0\n' > "$LS_T/bin/brew"   # "succeeds" but installs nothing
chmod +x "$LS_T/bin/winget" "$LS_T/bin/brew"
printf '#!/bin/bash\necho ok\n' > "$LS_T/proj/good.sh"
(cd "$LS_T/proj" && git init -q . 2>/dev/null)
# An environment with no shellcheck anywhere: plain PATH plus the fakes, empty winget/scoop dirs.
# LINT_SHELL_SHELLCHECK= (set, empty) hides a system shellcheck: ubuntu runners ship one in /usr/bin.
ls_env() { env PATH="$LS_T/bin:/usr/bin:/bin" LOCALAPPDATA="$LS_T/lad" USERPROFILE="$LS_T/up" LINT_SHELL_SHELLCHECK= "$@"; }
ls_uname() { # run install-shellcheck.sh as if on another OS: a fake uname first on PATH
  printf '#!/bin/sh\necho %s\n' "$1" > "$LS_T/bin/uname"; chmod +x "$LS_T/bin/uname"; }

ls_uname MINGW64_NT-10.0
ls_env bash "$LS_SCRIPTS/install-shellcheck.sh" >"$LS_T/out" 2>&1; LS_RC=$?
check "install-shellcheck: failed winget install exits 4 (fallback), not 0 or 1" test "$LS_RC" -eq 4
check "install-shellcheck: notifies the user it fell back to bash -n" grep -q "falling back to the syntax-only check (bash -n)" "$LS_T/out"
check "install-shellcheck: names the failed installer and its exit" grep -q "winget: failed (exit 1)" "$LS_T/out"
check "install-shellcheck: gives the manual install command" grep -q "winget install --id koalaman.shellcheck" "$LS_T/out"
ls_uname Darwin
ls_env bash "$LS_SCRIPTS/install-shellcheck.sh" >"$LS_T/out" 2>&1; LS_RC=$?
check "install-shellcheck: installer exits 0 but no binary -> still fallback (exit 4)" test "$LS_RC" -eq 4
check "install-shellcheck: says the binary is still missing" grep -q "exited 0 but shellcheck still not found" "$LS_T/out"
ls_uname Linux
ls_env bash "$LS_SCRIPTS/install-shellcheck.sh" >"$LS_T/out" 2>&1
check "install-shellcheck: never uses sudo" bash -c "! grep -q '^running: sudo' '$LS_T/out'"
rm -f "$LS_T/bin/uname"

(cd "$LS_T/proj" && ls_env bash "$LS_SCRIPTS/lint-shell.sh") >"$LS_T/out" 2>&1; LS_RC=$?
check "lint-shell: no shellcheck -> bash -n fallback passes a clean repo" test "$LS_RC" -eq 0
check "lint-shell: fallback prints a NOTICE on every run" grep -q "NOTICE: shellcheck is not installed" "$LS_T/out"
check "lint-shell: fallback is recorded in .harness/state" grep -q '"checker":"bash -n"' "$LS_T/proj/.harness/state/lint-shell.json"
printf '#!/bin/bash\nif then\n' > "$LS_T/proj/bad.sh"
(cd "$LS_T/proj" && ls_env bash "$LS_SCRIPTS/lint-shell.sh") >"$LS_T/out" 2>&1; LS_RC=$?
check "lint-shell: fallback still fails on a syntax error" test "$LS_RC" -eq 1
(cd "$LS_T/proj" && ls_env bash "$LS_SCRIPTS/lint-shell.sh" --exclude 'bad.sh') >/dev/null 2>&1
check "lint-shell: --exclude skips matching paths" test $? -eq 0
(cd "$LS_T/proj" && ls_env bash "$LS_SCRIPTS/lint-shell.sh" --strict) >/dev/null 2>&1; LS_RC=$?
check "lint-shell: --strict refuses the fallback (exit 127)" test "$LS_RC" -eq 127
check "registry: lint.shell records the bash -n fallback" \
  "$PY" -c "import json; d=json.load(open('plugins/se-harness/registry/recommendations.json',encoding='utf-8')); assert 'bash -n' in d['lint']['shell']['fallback']"
check "bootstrap: a failed shellcheck install must be reported, not stop the run" \
  grep -q "the install failed; do not stop the bootstrap" plugins/se-harness/commands/harness-bootstrap.md
check "sync: re-offers shellcheck while the fallback is in use" grep -q "Fallback still in use" plugins/se-harness/commands/harness-sync.md
rm -rf "$LS_T"

# --- privacy invariant: plugins make no network calls (see PRIVACY.md) ---
check "no network calls in plugin scripts" \
  bash -c "! grep -rlE 'curl |wget |Invoke-WebRequest|Invoke-RestMethod' plugins/*/scripts/"

# --- live-trial gaps (demo-loan-app screenshots) ---
SX="$(pwd)/plugins/se-harness/scripts"
# contract-check: an approved REQ's "## Contract changes" lets exactly those contracts through
CCF=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
( cd "$CCF" && git init -q && git config user.email t@t && git config user.name t && git config core.autocrlf false \
  && printf 'contracts:\n  - name: loan-api\n    file: api/openapi.yaml\n    provider: a\n    consumers: [b]\n  - name: other\n    file: api/other.yaml\n    provider: x\n    consumers: [y]\n' > workspace.yaml \
  && mkdir -p api .harness/requirements .harness/approvals && echo a > api/openapi.yaml && echo a > api/other.yaml && git add -A && git commit -qm init \
  && printf -- '---\nid: REQ-002\nstatus: draft\n---\n# REQ-002\n## Refined requirement\nx\n## Acceptance criteria\n- [ ] y\n## Out of scope\n- z\n## Contract changes\n- loan-api (api/openapi.yaml)\n' > .harness/requirements/REQ-002.md \
  && git checkout -qb feat/REQ-002-x && bash "$SX/approve-requirement.sh" REQ-002 --yes && echo b >> api/openapi.yaml && git commit -qam "REQ-002 x" ) >/dev/null 2>&1
CC_DECL=$(cd "$CCF" && bash "$SX/contract-check.sh" HEAD~1 >/dev/null 2>&1; echo $?)
CC_UNDECL=$(cd "$CCF" && echo b >> api/other.yaml && git commit -qam more >/dev/null 2>&1; bash "$SX/contract-check.sh" HEAD~2 >/dev/null 2>&1; echo $?)
CC_STALE=$(cd "$CCF" && git reset -q --hard HEAD~1 && sed -i.bak 's/^- loan-api (api\/openapi.yaml)$/- loan-api\n- other/' .harness/requirements/REQ-002.md && rm -f .harness/requirements/*.bak && echo c >> api/other.yaml && git commit -qam m2 >/dev/null 2>&1; bash "$SX/contract-check.sh" HEAD~2 >/dev/null 2>&1; echo $?)
check "contract-check: a contract the approved REQ declares under Contract changes passes" test "$CC_DECL" = 0
check "contract-check: an undeclared contract change still blocks" test "$CC_UNDECL" = 2
check "contract-check: adding to Contract changes after approval makes it stale and blocks" test "$CC_STALE" = 2
rm -rf "$CCF"
# approval-guard: redirects to /dev/null aren't writes; real writes still blocked
AGF=$(mktemp -d 2>/dev/null || mktemp -d -t seharness); mkdir -p "$AGF/.harness/approvals" "$AGF/.harness/requirements"
ag() { ( cd "$AGF" && printf '{"tool_name":"Bash","tool_input":{"command":"%s"}}' "$1" | bash "$SX/approval-guard.sh" >/dev/null 2>&1 ); echo $?; }
check "guard: a read-only look with 2>/dev/null is allowed" test "$(ag 'ls .harness/approvals 2>/dev/null')" = 0
check "guard: a write with 2>/dev/null in it is still blocked" test "$(ag 'echo x 2>/dev/null > .harness/approvals/f')" = 2
mkdir -p "$AGF/tools/harness" && cp "$SX/se-harness.sh" "$AGF/tools/harness/"
AG_MSG=$(cd "$AGF" && printf '{"tool_name":"Bash","tool_input":{"command":"bash x/approve-requirement.sh REQ-1"}}' | bash "$SX/approval-guard.sh" 2>&1 >/dev/null)
check "guard: the approve command it shows is the stable launcher, not the versioned cache path" bash -c "printf '%s' \"\$1\" | grep -q 'bash tools/harness/se-harness.sh approve-requirement <REQ-ID>'" _ "$AG_MSG"
check "guard: the agent can't run approve-requirement through the launcher" test "$(ag 'bash tools/harness/se-harness.sh approve-requirement REQ-1')" = 2
rm -rf "$AGF"
check "se-harness.sh launcher runs the sibling script" bash -c "cd '$SX' && bash se-harness.sh approve-requirement status >/dev/null 2>&1; [ \$? -ne 127 ] && ! bash se-harness.sh 'x;rm' >/dev/null 2>&1"
# harness-check: plugin enabled at a parent (mono-repo root) counts
HCF=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
( cd "$HCF" && git init -q && mkdir -p .claude app/.harness/requirements && echo '{"enabledPlugins":{"se-harness@se-harness":true}}' > .claude/settings.json && echo '<!-- se-harness -->' > app/AGENTS.md ) >/dev/null 2>&1
HC_OUT=$(cd "$HCF/app" && CLAUDE_CONFIG_DIR="$HCF/nouser" bash "$SX/eval-run.sh" harness-check 2>&1)
check "harness-check: se-harness enabled at the mono-repo root counts for a unit" bash -c "printf '%s' \"\$1\" | grep -q 'PASS hooks:'" _ "$HC_OUT"
rm -rf "$HCF"
# doc-extract --images: embedded pictures out of a .docx
DXF=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
"$PY" -c "import zipfile,sys; z=zipfile.ZipFile(sys.argv[1],'w'); z.writestr('word/document.xml','<w/>'); z.writestr('word/media/image1.png','x'); z.writestr('word/media/image2.emf','x'); z.close()" "$DXF/t.docx" 2>/dev/null
DX_OUT=$(bash "$SX/doc-extract.sh" --images "$DXF/t.docx" -o "$DXF/out" 2>/dev/null | sed 's#.*/##')
check "doc-extract --images unpacks a .docx's viewable pictures (skips emf)" test "$DX_OUT" = image1.png
rm -rf "$DXF"
# graphify hook: a CodeGraph unit with a graphify: key in its profile is not refreshed
GUF=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
mkdir -p "$GUF/bin" "$GUF/u/.harness" "$GUF/u/graphify-out"
printf '#!/usr/bin/env bash\ntouch "%s/called"\n' "$GUF" > "$GUF/bin/graphify"; chmod +x "$GUF/bin/graphify"
printf 'memory:\n  structural_driver: codegraph\n  graphify:\n    llm_labels: false\n' > "$GUF/u/.harness/profile.yaml"; echo '{}' > "$GUF/u/graphify-out/graph.json"
( cd "$GUF/u" && PATH="$GUF/bin:$PATH" bash "$SX/graphify-update-hook.sh" --git-post-commit ) >/dev/null 2>&1; sleep 1
check "graphify hook reads structural_driver exactly (a graphify: key alone doesn't count)" test ! -e "$GUF/called"
rm -rf "$GUF"
# docs
C=plugins/se-harness/commands
check "question rules (four options, no None in multiSelect, no 'type in Other' option) in init/bootstrap/scan/conventions" \
  bash -c "for f in harness-init harness-bootstrap harness-scan harness-conventions; do grep -q '^## How to ask' $C/\$f.md && grep -q 'No \"None\" option in a multiSelect' $C/\$f.md || exit 1; done"
check "scan/conventions/bootstrap take --unit <name>, matched exactly" \
  bash -c "for f in harness-scan harness-conventions harness-bootstrap; do grep -q '^argument-hint:.*--unit <name>' $C/\$f.md && grep -q 'Never fuzzy-match' $C/\$f.md || exit 1; done"
check "cloud: oci is an allowed value (profile, init, registry)" \
  bash -c "grep -q 'oci' plugins/se-harness/templates/profile.yaml && grep -q 'gcp / oci' $C/harness-init.md && grep -q '\"oci\"' plugins/se-harness/registry/recommendations.json"
check "graphify runs with GRAPHIFY_BACKEND=none unless the user opted into LLM labels" \
  bash -c "grep -q 'GRAPHIFY_BACKEND=none' $C/harness-mem-graphify.md && grep -q 'GRAPHIFY_BACKEND=none graphify update' plugins/se-harness/scripts/graphify-update-hook.sh && grep -q 'llm_labels: false' plugins/se-harness/templates/profile.yaml"
check "no plugin file shows a --config form carrying a Langfuse key" \
  bash -c "! grep -rn -- '--config LANGFUSE_SECRET_KEY\|--config LANGFUSE_PUBLIC_KEY' plugins/se-harness docs"
check "bootstrap: port check before a localhost host; Prettier/line-ending blocks; MCP env credentials" \
  bash -c "f=$C/harness-bootstrap.md; grep -q 'Port check before offering a localhost host' \$f && grep -q '.prettierignore' \$f && grep -q 'text eol=lf' \$f && grep -q 'GITHUB_PERSONAL_ACCESS_TOKEN' \$f"
check "init/bootstrap: no AI feature means scaffold only, no judge/CI/secret" \
  bash -c "grep -q 'no AI feature found, recommend \"not yet\"' $C/harness-init.md && grep -q 'No AI feature yet' $C/harness-bootstrap.md"
check "init: workspace root gets requirements/, approvals/ and the launcher" \
  bash -c "grep -q 'approvals/.gitkeep. there' $C/harness-init.md && grep -q 'tools/harness/se-harness.sh' $C/harness-init.md"
check "wiki: MCP-loaded check, bare ATLASSIAN_BASE_URL, pictures, transcript glossary" \
  bash -c "f=$C/harness-mem-wiki.md; grep -q 'Are the MCP tools loaded in this session' \$f && grep -q 'is the bare site URL' \$f && grep -q 'doc-extract.sh --images' \$f && grep -q 'Domain terms get misheard' \$f"
check "goal: tracker/branch preflight, story transitions, test issue type, approval and memory commits" \
  bash -c "f=$C/harness-goal.md; grep -q '### 0c. Tracker and branch readiness' \$f && grep -q 'Keep the story.s status moving' \$f && grep -q 'Test cases need a test issue type' \$f && grep -q 'Then commit the approval yourself' \$f && grep -q 'chore(memory): REQ-NNN session' \$f && grep -q 'close it as finished' \$f"
check "AGENTS.md template: offer /harness-goal, never stash/switch unasked, scratch data" \
  bash -c "grep -q 'never build new work on another REQ' plugins/se-harness/templates/AGENTS.md.tmpl && grep -q 'scratch copy of any local data' plugins/se-harness/templates/AGENTS.md.tmpl"


# --- trial-2 findings (fresh 1.6.0 install in demo-loan-app) ---
T2=$(mktemp -d 2>/dev/null || mktemp -d -t seharness)
# approval-guard reads code, not text: quoted words, commit messages and heredoc bodies don't trigger it
mkdir -p "$T2/g/.harness/approvals" "$T2/g/.harness/requirements"
agj() { ( cd "$T2/g" && "$PY" -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":sys.argv[1]}}))' "$1" \
  | bash "$SX/approval-guard.sh" >/dev/null 2>&1 ); echo $?; }
check "guard: a commit message with <email> (a '>' in quotes) is allowed" \
  test "$(agj 'git commit -m "feat: x

Co-Authored-By: Bot <noreply@example.com>"')" = 0
check "guard: a heredoc body that only mentions approve-eval-change is allowed" \
  test "$(agj "$(printf 'cat > notes.md <<EOF\nrun approve-eval-change.sh later\nEOF')")" = 0
check "guard: grep for the script name is allowed" test "$(agj 'grep -rn approve-requirement.sh docs/')" = 0
check "guard: approve-requirement status is allowed" test "$(agj 'bash tools/harness/approve-requirement.sh status')" = 0
check "guard: running it through a variable is blocked" \
  test "$(agj 'S=tools/harness/approve-requirement.sh; bash $S REQ-1 --yes')" = 2
check "guard: approve-eval-change run directly is blocked" test "$(agj 'bash x/approve-eval-change.sh feat')" = 2
check "guard: a python heredoc writing an approval is blocked" \
  test "$(agj "$(printf "python - <<EOF\nopen('.harness/approvals/REQ-1.approval','w').write('x')\nEOF")")" = 2
check "guard: a redirect into .harness/approvals is still blocked" test "$(agj 'echo x > ".harness/approvals/f"')" = 2

# run-state: the log needs evidence; gate3 can be not-applicable with a reason
mkdir -p "$T2/r/.harness" && ( cd "$T2/r" && git init -q && bash "$SX/run-state.sh" start "t" ) >/dev/null 2>&1
rs() { ( cd "$T2/r" && bash "$SX/run-state.sh" "$@" >/dev/null 2>&1 ); echo $?; }
check "run-state: done without started is refused" test "$(rs phase grill "done")" != 0
check "run-state: skipped without a note is refused" test "$(rs phase triage skipped)" != 0
rs phase refine started >/dev/null
check "run-state: done for an evidence phase without --evidence is refused" test "$(rs phase refine "done")" != 0
check "run-state: --evidence that doesn't exist is refused" test "$(rs phase refine "done" --evidence nope.md)" != 0
echo x > "$T2/r/REQ-001.md"
check "run-state: done with real evidence is accepted" test "$(rs phase refine "done" --evidence REQ-001.md)" = 0
check "run-state: gate3 not-applicable needs a reason" test "$(rs gate gate3 not-applicable)" != 0
check "run-state: gate1 can't be not-applicable" test "$(rs gate gate1 not-applicable why)" != 0
check "run-state: gate3 not-applicable with a reason is accepted" test "$(rs gate gate3 not-applicable 'library, nothing deploys')" = 0
check "run-state: summary shows the evidence and the n/a reason" \
  bash -c "cd '$T2/r' && out=\$(bash '$SX/run-state.sh' show) && printf '%s' \"\$out\" | grep -q 'REQ-001.md' && printf '%s' \"\$out\" | grep -q 'because'"

# contract-check: globs, shared-data, CRLF manifest, and a warning when relationships have no contracts
mkdir -p "$T2/c" && ( cd "$T2/c" && git init -q && git config user.email t@t && git config user.name t && git config core.autocrlf false \
  && mkdir -p api data && echo a > api/v1.yaml && echo '[]' > data/loans.json \
  && printf 'contracts:\r\n  - name: api   # the loan API\r\n    file: "api/*.yaml"\r\n    provider: a\r\n    consumers: [b]\r\n  - name: loans-store\r\n    kind: shared-data\r\n    file: data/loans.json\r\n    provider: a\r\n    consumers: [b]\r\n' > workspace.yaml \
  && git add -A && git commit -qm init ) >/dev/null 2>&1
CC_GLOB=$(cd "$T2/c" && echo b >> api/v1.yaml && git commit -qam g >/dev/null 2>&1; bash "$SX/contract-check.sh" HEAD~1 >/dev/null 2>&1; echo $?)
CC_DATA=$(cd "$T2/c" && echo '[1]' > data/loans.json && git commit -qam d >/dev/null 2>&1; bash "$SX/contract-check.sh" HEAD~1 >/dev/null 2>&1; echo $?)
check "contract-check: a glob contract on a CRLF manifest with comments catches a change" test "$CC_GLOB" = 2
check "contract-check: a shared-data contract catches a change to the data file" test "$CC_DATA" = 2
mkdir -p "$T2/w" && ( cd "$T2/w" && git init -q && git config user.email t@t && git config user.name t \
  && printf 'contracts: []\nrelationships:\n  - from: a\n    to: b\n    type: calls\n' > workspace.yaml && echo x > f && git add -A && git commit -qm i && echo y >> f && git commit -qam j ) >/dev/null 2>&1
CC_WARN=$(cd "$T2/w" && bash "$SX/contract-check.sh" HEAD~1 2>&1 >/dev/null; echo "rc=$?")
check "contract-check: relationships with no contracts warn and don't block" \
  bash -c "printf '%s' \"\$1\" | grep -q 'no contracts' && printf '%s' \"\$1\" | grep -q 'rc=0'" _ "$CC_WARN"

# yaml-flat: the one YAML reader; errors name file:line
printf 'a:\n  b: "x # y"   # c\n  l: [p, q]\n  m:\n    - { name: n, stack: [s] }\n' > "$T2/ok.yaml"
check "yaml-flat: quotes, comments, inline lists and list-of-map items" \
  bash -c "out=\$(bash '$SX/yaml-flat.sh' '$T2/ok.yaml') && printf '%s\n' \"\$out\" | grep -qx 'a.b	x # y' && printf '%s\n' \"\$out\" | grep -qx 'a.l\[2\]	q' && printf '%s\n' \"\$out\" | grep -qx 'a.m\[1\].name	n'"
printf 'a:\n  b: 1\n  b: 2\n' > "$T2/dup.yaml"
check "yaml-flat: a duplicate key is an error with file:line" \
  bash -c "! bash '$SX/yaml-flat.sh' --check '$T2/dup.yaml' 2>'$T2/e' && grep -q 'dup.yaml:3' '$T2/e'"
printf 'a:\n\tb: 1\n' > "$T2/tab.yaml"
check "yaml-flat: a tab indent is an error" bash -c "! bash '$SX/yaml-flat.sh' --check '$T2/tab.yaml' 2>/dev/null"
check "yaml-flat: the shipped profile and workspace templates parse" \
  bash -c "bash '$SX/yaml-flat.sh' --check plugins/se-harness/templates/profile.yaml && bash '$SX/yaml-flat.sh' --check plugins/se-harness/templates/workspace.yaml"

# render-template: AGENTS.md renders from the profile with no tag left over
RT_OUT=$(bash "$SX/render-template.sh" --set project.name=demo plugins/se-harness/templates/AGENTS.md.tmpl plugins/se-harness/templates/profile.yaml 2>/dev/null)
check "render-template: AGENTS.md renders with no {{ left" bash -c "[ -n \"\$1\" ] && ! printf '%s' \"\$1\" | grep -q '{{'" _ "$RT_OUT"
check "render-template: no guardrails section when guardrails is empty" bash -c "! printf '%s' \"\$1\" | grep -q '^## Guardrails'" _ "$RT_OUT"
sed 's/^  guardrails: \[\][^\r]*/  guardrails: [no prod data, no PII in logs]/' plugins/se-harness/templates/profile.yaml > "$T2/prof-g.yaml"
check "render-template: the guardrails heading appears once, with each rule" \
  bash -c "out=\$(bash '$SX/render-template.sh' plugins/se-harness/templates/AGENTS.md.tmpl '$T2/prof-g.yaml') && [ \"\$(printf '%s\n' \"\$out\" | grep -c '^## Guardrails')\" = 1 ] && printf '%s' \"\$out\" | grep -q -- '- no PII in logs'"
check "render-template: --inner leaves out the START/END markers" \
  bash -c "! bash '$SX/render-template.sh' --inner plugins/se-harness/templates/AGENTS.md.tmpl plugins/se-harness/templates/profile.yaml | grep -q 'SEAA:GENERATED'"
printf '# {{project.nmae}}\n' > "$T2/typo.tmpl"
check "render-template: an unknown tag is an error" bash -c "! bash '$SX/render-template.sh' '$T2/typo.tmpl' plugins/se-harness/templates/profile.yaml 2>/dev/null"

# workspace-validate: inline comments in a CRLF manifest, and --profile
printf 'units:   # the repos\r\n  - name: web   # front end\r\n    path: web\r\n' > "$T2/ws.yaml"
check "workspace-validate: a CRLF manifest with inline comments is clean" bash "$SX/workspace-validate.sh" "$T2/ws.yaml"
check "workspace-validate --profile: the shipped profile template passes (with a name)" \
  bash -c "sed 's/^  name: \"\"/  name: demo/' plugins/se-harness/templates/profile.yaml > '$T2/p.yaml' && bash '$SX/workspace-validate.sh' --profile '$T2/p.yaml'"
sed 's/^  scope: .*/  scope: loose/' "$T2/p.yaml" > "$T2/p-bad.yaml"
check "workspace-validate --profile: a bad enum value fails" bash -c "! bash '$SX/workspace-validate.sh' --profile '$T2/p-bad.yaml' >/dev/null 2>&1"

# graphify hook at a mono-repo root: refreshes touched units, then merges the workspace graph
mkdir -p "$T2/m/bin" "$T2/m/graphify-out"
printf '#!/usr/bin/env bash\necho "$*" >> "%s/calls"\ncase "$1" in merge-graphs) for a; do [ "$p" = --out ] && echo "{}" > "$a"; p=$a; done ;; esac\n' "$T2/m" > "$T2/m/bin/graphify"; chmod +x "$T2/m/bin/graphify"
( cd "$T2/m" && git init -q && git config user.email t@t && git config user.name t \
  && printf 'units:\n  - name: a\n    path: a\n  - name: b\n    path: b\n' > workspace.yaml && echo '{"old":1}' > graphify-out/graph.json \
  && for u in a b; do mkdir -p $u/.harness $u/graphify-out && printf 'memory:\n  structural_driver: graphify\n' > $u/.harness/profile.yaml && echo '{}' > $u/graphify-out/graph.json && echo x > $u/f; done \
  && git add -A && git commit -qm i && echo y >> a/f && git commit -qam j \
  && PATH="$T2/m/bin:$PATH" bash "$SX/graphify-update-hook.sh" --git-post-commit ) >/dev/null 2>&1
for _ in 1 2 3 4 5 6 7 8 9 10; do grep -q merge-graphs "$T2/m/calls" 2>/dev/null && break; sleep 1; done; sleep 1
check "graphify hook: a mono-repo commit refreshes the unit it touched" grep -q update "$T2/m/calls"
check "graphify hook: then the workspace graph is merged and replaced" \
  bash -c "grep -q merge-graphs '$T2/m/calls' && ! grep -q old '$T2/m/graphify-out/graph.json'"

# doc-extract / transcribe: tool report and usage errors
check "doc-extract --check-tools lists pdftoppm, pdfinfo and faster-whisper" \
  bash -c "out=\$(bash '$SX/doc-extract.sh' --check-tools 2>/dev/null); for t in pdftoppm pdfinfo faster-whisper; do printf '%s' \"\$out\" | grep -q \"TOOL	\$t\" || exit 1; done"
bash "$SX/transcribe.sh" >/dev/null 2>&1; check "transcribe: no arguments is a usage error (exit 1)" test $? -eq 1
bash "$SX/transcribe.sh" "$T2/none.mp4" "$T2/o.txt" >/dev/null 2>&1; check "transcribe: a missing media file exits 1" test $? -eq 1
bash "$SX/transcribe.sh" --probe >/dev/null 2>&1; TR_RC=$?
check "transcribe --probe exits 0 (found) or 3 (not found)" bash -c "[ $TR_RC = 0 ] || [ $TR_RC = 3 ]"

# eval scaffold leaves the CI workflow out (it is its own opt-in)
( cd "$T2" && mkdir s && cd s && bash "$SX/eval-run.sh" scaffold ) >/dev/null 2>&1
check "eval scaffold: creates evals/ but not evals/ci/" bash -c "test -f '$T2/s/evals/eval.config.json' && test ! -e '$T2/s/evals/ci'"
rm -rf "$T2"

# docs for the trial-2 fixes
check "goal: evidence table, size-S direct path, verify recipe, gate3 n/a, close after merge" \
  bash -c "f=$C/harness-goal.md; grep -q -- '--evidence' \$f && grep -q 'verify.command' \$f && grep -q 'not-applicable' \$f && grep -q 'close REQ-NNN' \$f"
check "init/scan/bootstrap/conventions: option descriptions say what each choice does" \
  bash -c "for f in harness-init harness-bootstrap harness-scan harness-conventions; do grep -q 'so the user can choose from the question alone' $C/\$f.md || exit 1; done"
check "init/scan: guardrail violations become scratchpad items" \
  bash -c "grep -q 'Needs fixing' $C/harness-scan.md && grep -q 'SCRATCHPAD.md' $C/harness-scan.md && grep -q 'Needs fixing' $C/harness-init.md"
check "commands render AGENTS.md/CLAUDE.md with render-template.sh" \
  bash -c "for f in harness-init harness-scan harness-sync harness-bootstrap harness-conventions; do grep -q 'render-template.sh' $C/\$f.md || exit 1; done"
check "wiki: --check-tools, partial PDFs recorded, transcribe.sh" \
  bash -c "f=$C/harness-mem-wiki.md; grep -q 'check-tools' \$f && grep -q 'pages_total' \$f && grep -q 'transcribe.sh' \$f"
check "profile template has a verify: recipe" grep -q '^verify:' plugins/se-harness/templates/profile.yaml

# --- open-source hygiene: files exist and license ships with each plugin ---
for f in LICENSE plugins/se-harness/LICENSE plugins/se-harness-copilot/LICENSE \
         PRIVACY.md CONTRIBUTING.md CODE_OF_CONDUCT.md README.md; do
  check "file exists: $f" test -s "$f"
done
check "hooks.json (copilot) declares version 1" \
  "$PY" -c "import json; assert json.load(open('plugins/se-harness-copilot/hooks.json'))['version'] == 1"

echo "-----------------------------------------"
echo "$PASS passing, $FAIL failing"
[ -n "${TESTS_COUNT_FILE:-}" ] && echo "$PASS" > "$TESTS_COUNT_FILE"
[ "$FAIL" -eq 0 ]
