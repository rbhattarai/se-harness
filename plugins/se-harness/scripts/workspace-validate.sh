#!/usr/bin/env bash
# workspace-validate.sh — workspace-orchestration plan, phases 1+3
# (see docs/workspace-orchestration-plan.md §3/§3.2/§12), plus profile checks.
#
# Checks, each skipped cleanly when not applicable:
#   - YAML syntax (yaml-flat.sh: tabs, unclosed quotes, duplicate keys, ...; file:line for each)
#   - shared.methodology (phase 3, checked whenever the key is present, regardless of
#     schemaVersion — this field predates the additive schema and is read by every topology)
#   - the OPTIONAL schemaVersion/components/relationships sections (phase 1, additive; only
#     checked when `schemaVersion:` is present)
#   - each mono-repo unit's .harness/profile.yaml (units with `path:` whose profile exists): its
#     YAML and its fixed-choice fields (project.type/topology, methodology, gate.scope, the
#     observability/evals/lint statuses)
# A manifest with none of these keys (today's shape) is untouched and always passes — this is
# the backward-compatibility bar. contract-check.sh keeps reading `contracts:` itself.
#
# Parsing goes through yaml-flat.sh, so inline comments (`path: app  # the web app`), quoted
# values and CRLF working copies read the same as plain ones. (A live trial's validator failed on
# inline comments, and the agent moved every comment onto its own line to get past it.)
#
# usage: workspace-validate.sh [path-to-workspace.yaml]
#        workspace-validate.sh --profile <path-to-profile.yaml>   one profile (a single repo)
#   no arg = same manifest lookup as contract-check.sh (./workspace.yaml, ../workspace.yaml,
#            or $WORKSPACE_MANIFEST)
# exit:  0 = nothing to check, or every check passed
#        1 = file not found when an explicit path was given
#        2 = at least one check failed (details on stderr)

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FAIL=0
fail() { echo "workspace-validate: $1" >&2; FAIL=1; }
finish() { if [ "$FAIL" -eq 0 ]; then echo "workspace-validate: clean"; exit 0; fi; exit 2; }

# flat <file>: yaml-flat output; YAML errors are reported as failures. Sets FLAT.
flat() {
  local errs line
  errs=$(bash "$HERE/yaml-flat.sh" --check "$1" 2>&1 >/dev/null)
  if [ -n "$errs" ]; then
    while IFS= read -r line; do fail "YAML: $line"; done <<< "$errs"
  fi
  FLAT=$(bash "$HERE/yaml-flat.sh" "$1" 2>/dev/null)
}
fv() { printf '%s\n' "$FLAT" | awk -F'\t' -v k="$1" '$1 == k { print substr($0, length(k) + 2); exit }'; }
nitems() {   # nitems <list path> -> highest index
  printf '%s\n' "$FLAT" | awk -F'\t' -v k="$1" '
    index($1, k "[") == 1 { r = substr($1, length(k) + 2); n = r + 0; if (n > m) m = n }
    END { print m + 0 }'
}
one_of() {   # one_of <label> <value> <choices...>: empty passes (unset)
  local label="$1" v="$2" c; shift 2
  [ -n "$v" ] || return 0
  for c in "$@"; do [ "$v" = "$c" ] && return 0; done
  local IFS='|'; fail "$label '$v' is not one of $*"
}
METHODS=(se-harness openspec spec-kit bmad egm)

check_profile() {   # check_profile <profile.yaml> <label>
  local f="$1" l="$2" FLAT
  flat "$f"
  one_of "$l: project.type" "$(fv project.type)" new existing
  one_of "$l: project.topology" "$(fv project.topology)" single mono-repo modulith multi-repo hybrid
  one_of "$l: methodology" "$(fv methodology)" "${METHODS[@]}"
  one_of "$l: gate.scope" "$(fv gate.scope)" strict lenient
  one_of "$l: observability.status" "$(fv observability.status)" unset deferred declined configured
  one_of "$l: evals.status" "$(fv evals.status)" unset deferred declined configured
  one_of "$l: lint.shell.status" "$(fv lint.shell.status)" unset installed fallback declined
  [ -n "$(fv project.name)" ] || fail "$l: project.name is empty"
}

if [ "${1:-}" = --profile ]; then
  [ -f "${2:-}" ] || { echo "workspace-validate: no such file: ${2:-}" >&2; exit 1; }
  check_profile "$2" "$2"
  finish
fi

MANIFEST="${1:-}"
if [ -n "$MANIFEST" ]; then
  [ -f "$MANIFEST" ] || { echo "workspace-validate: no such file: $MANIFEST" >&2; exit 1; }
else
  for c in "${WORKSPACE_MANIFEST:-}" workspace.yaml ../workspace.yaml; do
    [ -n "$c" ] && [ -f "$c" ] && MANIFEST="$c" && break
  done
  [ -n "$MANIFEST" ] || exit 0   # not a workspace project — silent no-op, same as contract-check.sh
fi
ROOT=$(dirname "$MANIFEST")

flat "$MANIFEST"
[ "$FAIL" -eq 0 ] || exit 2      # unparseable: the checks below would only add noise
WFLAT="$FLAT"

# --- shared.methodology (phase 3 — checked regardless of schemaVersion) ---
METHOD=$(fv workspace.shared.methodology); [ -n "$METHOD" ] || METHOD=$(fv shared.methodology)
one_of "shared.methodology" "$METHOD" "${METHODS[@]}"

# --- units: name|path-or-repo|kind (workspace.units, or a top-level units:) ---
UP=workspace.units; [ "$(nitems "$UP")" -gt 0 ] || UP=units
UNITS=""
for ((i = 1; i <= $(nitems "$UP"); i++)); do
  n=$(fv "${UP}[$i].name"); p=$(fv "${UP}[$i].path"); r=$(fv "${UP}[$i].repo")
  [ -n "$n" ] && UNITS+="$n|${p:-$r}|${p:+path}"$'\n'
done

# --- unit profiles (mono-repo units with a profile present) ---
while IFS='|' read -r uname uval ukind; do
  [ "$ukind" = path ] || continue
  pf="$ROOT/$uval/.harness/profile.yaml"
  [ -f "$pf" ] && check_profile "$pf" "unit $uname profile"
done <<< "$UNITS"
FLAT="$WFLAT"

SV=$(fv schemaVersion)
case "$SV" in ''|*[!0-9]*) finish ;; esac

unit_covers_path() {   # $1 = component boundary path
  local p="$1" uname uval _k base
  while IFS='|' read -r uname uval _k; do
    [ -n "$uname" ] || continue
    base=$(basename "${uval%.git}")
    case "$p" in
      "$uname"|"$uname"/*|"$uval"|"$uval"/*|"$base"|"$base"/*) return 0 ;;
    esac
  done <<<"$UNITS"
  return 1
}

# --- components ---
# Seen ids as a newline-delimited string, not `declare -A`: macOS ships bash 3.2 (no assoc arrays).
SEEN_IDS=$'\n'
seen_id() { case "$SEEN_IDS" in *$'\n'"$1"$'\n'*) return 0 ;; esac; return 1; }
for ((i = 1; i <= $(nitems components); i++)); do
  cid=$(fv "components[$i].id"); ctype=$(fv "components[$i].boundary.type"); cpath=$(fv "components[$i].boundary.path")
  [ -n "$cid" ] || { fail "components[$i] has no id"; continue; }
  if seen_id "$cid"; then
    fail "duplicate component id '$cid'"
  fi
  SEEN_IDS+="$cid"$'\n'
  case "$ctype" in
    repo|monorepo-package|module) ;;
    *) fail "component '$cid': boundary.type '$ctype' is not one of repo|monorepo-package|module" ;;
  esac
  if [ -z "$cpath" ]; then
    fail "component '$cid': boundary.path is empty"
  elif ! unit_covers_path "$cpath"; then
    fail "component '$cid': boundary.path '$cpath' does not resolve inside any declared unit"
  fi
done

# --- relationships ---
for ((i = 1; i <= $(nitems relationships); i++)); do
  rfrom=$(fv "relationships[$i].from"); rto=$(fv "relationships[$i].to")
  rtype=$(fv "relationships[$i].type"); revidence=$(fv "relationships[$i].evidence")
  if ! seen_id "$rfrom"; then
    fail "relationship from:'$rfrom' is not a declared component id"
  fi
  if ! seen_id "$rto"; then
    fail "relationship to:'$rto' is not a declared component id"
  fi
  case "$rtype" in
    calls|publishes-to|consumes-from|depends-on|owns-data-for|deployed-with|tested-by) ;;
    *) fail "relationship $rfrom -> $rto: type '$rtype' is not a recognized relationship type" ;;
  esac
  if [ -z "$revidence" ]; then
    fail "relationship $rfrom -> $rto: missing evidence — no evidence, no relationship (see §3.1)"
  fi
done

finish
