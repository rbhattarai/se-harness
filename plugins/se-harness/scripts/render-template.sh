#!/usr/bin/env bash
# render-template.sh — render a se-harness template (AGENTS.md.tmpl, CLAUDE.md.tmpl, ...) from a
# unit's profile.yaml, deterministically, with no python or node. Before this, init asked the model
# to fill every {{placeholder}} by hand, and a live trial wrote throwaway python generators that
# mishandled an inverted section; the same profile should always give the same AGENTS.md.
#
# usage: render-template.sh [--inner] [--workspace <workspace.yaml>] [--set key=value]...
#                           <template> <profile.yaml>
#   --inner      print only the lines between the SEAA:GENERATED START/END markers: the content
#                render-block.sh splices (it owns the markers)
#   --workspace  values the profile leaves empty come from this manifest's `workspace.shared:`
#                (methodology, org.*, memory.*, observability.*; jira_project, confluence_spaces,
#                sharepoint_sites, nas_doc_paths, nas_video_paths map to sources.*)
#   --set k=v    override or add one value (e.g. --set project.description="Borrower app")
# exit: 0 rendered · 1 usage, a YAML error, a template error, or an unknown/unfilled tag
#
# Template language: the mustache subset the templates use, all values raw (no HTML escaping).
#   {{key.path}}            the value; a list renders as its items joined with ", "
#   {{#key}}…{{/key}}       a list: once per item, where {{.}} is the item and {{field}} a field of
#                           a map item; any other value: once when non-empty and not "false"
#   {{#key?}}…{{/key?}}     once when key is non-empty (a list has items), never iterated: for a
#                           heading above a list, which plain {{#list}} would repeat per item
#   {{^key}}…{{/key}}       once when key is empty
#   {{! comment }}          dropped
# A line holding only a section tag leaves no blank line behind. Derived keys: evals.configured
# (evals.status is configured), lint.shell.enabled (lint.shell.status is installed or fallback).
# `methodology: se-harness` renders as "se-harness (built-in)".

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INNER=0; WS=""; SETS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --inner) INNER=1 ;;
    --workspace) shift; WS="${1:-}" ;;
    --set) shift; case "${1:-}" in *=*) SETS+=("$1") ;; *) echo "render-template: --set needs key=value" >&2; exit 1 ;; esac ;;
    --) shift; break ;;
    -*) echo "render-template: unknown option $1" >&2; exit 1 ;;
    *) break ;;
  esac
  shift
done
[ $# -eq 2 ] || { sed -n '7,15p' "$0" >&2; exit 1; }
TMPL="$1"; PROF="$2"
[ -f "$TMPL" ] || { echo "render-template: no template $TMPL" >&2; exit 1; }
[ -f "$PROF" ] || { echo "render-template: no profile $PROF" >&2; exit 1; }
[ -z "$WS" ] || [ -f "$WS" ] || { echo "render-template: no workspace manifest $WS" >&2; exit 1; }

DATA=$(mktemp 2>/dev/null || mktemp -t seharness); trap 'rm -f "$DATA"' EXIT
{
  bash "$HERE/yaml-flat.sh" "$PROF" | sed 's/^/P	/' || exit 1
  [ -z "$WS" ] || bash "$HERE/yaml-flat.sh" "$WS" | sed -n 's/^workspace\.shared\./W	/p' || exit 1
  for s in "${SETS[@]+"${SETS[@]}"}"; do printf 'S\t%s\t%s\n' "${s%%=*}" "${s#*=}"; done
} > "$DATA" || { echo "render-template: fix the YAML errors above first" >&2; exit 1; }
# yaml-flat's exit status is lost in the pipes above: re-check the files on their own.
bash "$HERE/yaml-flat.sh" --check "$PROF" || exit 1
[ -z "$WS" ] || bash "$HERE/yaml-flat.sh" --check "$WS" || exit 1

awk -v INNER="$INNER" -v TF="$TMPL" '
function err(m) { printf "render-template: %s: %s\n", TF, m > "/dev/stderr"; bad = 1 }
function base(p,   i) { i = index(p, "["); return i ? substr(p, 1, i - 1) : p }
function count_lists(p,   s, pre, i, j, lp, n) {
  s = p; pre = ""
  while ((i = index(s, "[")) > 0) {
    j = index(s, "]"); lp = pre substr(s, 1, i - 1); n = substr(s, i + 1, j - i - 1) + 0
    if (n > CNT[lp]) CNT[lp] = n
    pre = lp "[" n "]"; s = substr(s, j + 1)
  }
}
function setv(p, v) { V[p] = v; count_lists(p) }
function exists(p) { return (p in V) || CNT[p] > 0 }
function resolve(k, ctx) {
  if (k == ".") return ctx
  if (ctx != "" && exists(ctx "." k)) return ctx "." k
  return k
}
function truthy(p) { if (CNT[p] > 0) return 1; return (p in V) && V[p] != "" && V[p] != "false" }
function value(k, ctx,   p, i, o) {
  p = resolve(k, ctx)
  if (ctx == "" && !exists(p) && !(k in KNOWN)) UNKNOWN[k] = 1   # a missing field of a list item is just empty
  if (CNT[p] > 0) { o = ""; for (i = 1; i <= CNT[p]; i++) o = o (i > 1 ? ", " : "") V[p "[" i "]"]; return o }
  if (p == "methodology" && V[p] == "se-harness") return "se-harness (built-in)"
  return V[p]
}
function find_close(t, name,   d, off, s, L, a, b, c, m) {
  d = 1; off = 0; s = t; L = length(name) + 5
  while (1) {
    c = index(s, "{{/" name "}}"); if (!c) return 0
    a = index(s, "{{#" name "}}"); b = index(s, "{{^" name "}}")
    m = (a && (!b || a < b)) ? a : b
    if (m && m < c) { d++; off += m + L - 1; s = substr(s, m + L); continue }
    if (--d == 0) return off + c
    off += c + L - 1; s = substr(s, c + L)
  }
}
function render(t, ctx,   o, i, j, tag, typ, name, pos, body, q, rp, k) {
  o = ""
  while ((i = index(t, "{{")) > 0) {
    o = o substr(t, 1, i - 1); t = substr(t, i + 2)
    j = index(t, "}}"); if (!j) { err("unclosed {{"); return o }
    tag = substr(t, 1, j - 1); t = substr(t, j + 2)
    gsub(/^[ \t]+|[ \t]+$/, "", tag); typ = substr(tag, 1, 1)
    if (typ == "!") continue
    if (typ == "/") { err("{{" tag "}} closes nothing"); continue }
    if (typ != "#" && typ != "^") { o = o value(tag, ctx); continue }
    name = substr(tag, 2)
    pos = find_close(t, name)
    if (!pos) { err("{{" tag "}} is never closed"); return o }
    body = substr(t, 1, pos - 1); t = substr(t, pos + length(name) + 5)
    q = (name ~ /\?$/); if (q) name = substr(name, 1, length(name) - 1)
    rp = resolve(name, ctx)
    if (ctx == "" && !exists(rp) && !(name in KNOWN)) UNKNOWN[name] = 1
    if (typ == "^") { if (!truthy(rp)) o = o render(body, ctx) }
    else if (!q && CNT[rp] > 0) { for (k = 1; k <= CNT[rp]; k++) o = o render(body, rp "[" k "]") }
    else if (truthy(rp)) o = o render(body, ctx)
  }
  return o t
}
FNR == NR {
  split($0, f, "\t"); src = f[1]; p = f[2]; v = substr($0, length(src) + length(p) + 3)
  if (src == "P") { setv(p, v); if (v != "") HAVE[base(p)] = 1; KNOWN[p] = 1; KNOWN[base(p)] = 1 }
  else if (src == "W") {
    if (p ~ /^(jira_project|confluence_spaces|sharepoint_sites|nas_doc_paths|nas_video_paths)([.[]|$)/) p = "sources." p
    WK[++nw] = p; WV[nw] = v
  } else { SK[++ns] = p; SV[ns] = v }
  next
}
{ sub(/\r$/, "")
  if ($0 ~ /^[ \t]*\{\{[#^\/!][^}]*\}\}[ \t]*$/) { t = $0; gsub(/^[ \t]+|[ \t]+$/, "", t); TPL = TPL t }
  else TPL = TPL $0 "\n" }
END {
  for (i = 1; i <= nw; i++) if (!(base(WK[i]) in HAVE)) { setv(WK[i], WV[i]); KNOWN[base(WK[i])] = 1 }
  for (i = 1; i <= ns; i++) {
    if (CNT[SK[i]] > 0) for (k = 1; k <= CNT[SK[i]]; k++) delete V[SK[i] "[" k "]"]
    CNT[SK[i]] = 0; setv(SK[i], SV[i]); KNOWN[SK[i]] = 1
  }
  V["evals.configured"] = (V["evals.status"] == "configured") ? "true" : ""
  V["lint.shell.enabled"] = (V["lint.shell.status"] ~ /^(installed|fallback)$/) ? "true" : ""
  KNOWN["evals.configured"] = KNOWN["lint.shell.enabled"] = KNOWN["project.description"] = 1
  out = render(TPL, "")
  for (k in UNKNOWN) err("{{" k "}} is not in the profile (a typo, or pass it with --set " k "=...)")
  if (index(out, "{{")) err("a {{tag}} was left unrendered")
  if (bad) exit 1
  if (!INNER) { printf "%s", out; exit 0 }
  n = split(out, L, "\n"); s = e = 0
  for (i = 1; i <= n; i++) { if (!s && L[i] ~ /SEAA:GENERATED:START/) s = i; else if (s && L[i] ~ /SEAA:GENERATED:END/) { e = i; break } }
  if (!s || !e) { err("--inner: no SEAA:GENERATED START/END markers"); exit 1 }
  for (i = s + 1; i < e; i++) print L[i]
}
' "$DATA" "$TMPL"
