#!/usr/bin/env bash
# yaml-flat.sh — flatten the YAML subset se-harness writes (profile.yaml, workspace.yaml) into one
# `path<TAB>value` line per scalar, with no python, node or yq. render-template.sh reads it, and it
# doubles as a syntax check: on Windows `python` may be a Store stub and PyYAML is often missing, so
# a live trial had no way to validate a profile at all.
#
# usage: yaml-flat.sh <file.yaml>            print the flattened lines; exit 1 (after printing) on
#                                            any structural error, each reported as file:line: what
#        yaml-flat.sh --check <file.yaml>    errors only, nothing on stdout
#
# Paths: nested maps join with `.`; list items are `key[1]`, `key[2]`, … (1-based), and a list of
# maps gives `key[1].name`. Every declared key prints, so an empty list, `{}`, null or a key whose
# children follow prints with an empty value: the key exists, with nothing in it.
#
# Supported (what the templates use): block maps, block lists of scalars or maps, inline lists
# `[a, "b c"]`, `{}`, plain/'single'/"double"-quoted scalars, null/~, full-line and trailing
# comments, CRLF. Refused with an error: tabs in indentation, block scalars (| >), multi-line flow
# collections, nested inline maps, anchors/aliases, duplicate keys, unclosed quotes. One-line
# inline maps (`- { name: x, stack: [a] }`) are flattened like block maps.

set -u
CHECK=0
[ "${1:-}" = --check ] && { CHECK=1; shift; }
[ $# -ge 1 ] || { echo "usage: yaml-flat.sh [--check] <file.yaml>" >&2; exit 1; }
[ -f "$1" ] || { echo "yaml-flat: no such file: $1" >&2; exit 1; }

awk -v F="$1" -v CHECK="$CHECK" '
function err(m) { printf "%s:%d: %s\n", F, NR, m > "/dev/stderr"; bad = 1 }
function out(p, v) { if (!CHECK) printf "%s\t%s\n", p, v }
function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s }
# A quote opens a quoted scalar only where one can start (after start, space, [ , : or -), so an
# apostrophe inside plain text ("it'"'"'s") is not a quote.
function strip_comment(s,   i, c, q, p) {
  q = ""
  for (i = 1; i <= length(s); i++) {
    c = substr(s, i, 1)
    if (q != "") {
      if (q == "\"" && c == "\\") { i++; continue }
      if (c == q) q = ""
      continue
    }
    p = (i == 1) ? " " : substr(s, i - 1, 1)
    if ((c == "\"" || c == "\047") && p ~ /[ \t\[,:-]/) { q = c; continue }
    if (c == "#" && p ~ /[ \t]/) return substr(s, 1, i - 1)
  }
  if (q != "") err("unclosed " (q == "\"" ? "double" : "single") " quote")
  return s
}
function unesc(s,   o, i, c) {
  o = ""
  for (i = 1; i <= length(s); i++) {
    c = substr(s, i, 1)
    if (c == "\\" && i < length(s)) {
      i++; c = substr(s, i, 1)
      if (c == "n" || c == "t") c = " "
    }
    o = o c
  }
  return o
}
function scalar(v) {
  v = trim(v)
  if (v ~ /^".*"$/ && length(v) >= 2) return unesc(substr(v, 2, length(v) - 2))
  if (v ~ /^\047.*\047$/ && length(v) >= 2) { v = substr(v, 2, length(v) - 2); gsub(/\047\047/, "\047", v); return v }
  if (v == "null" || v == "~") return ""
  if (v ~ /^[&*][A-Za-z0-9_-]+/) err("anchors/aliases (& *) are not supported")
  return v
}
function item(p, n, v) { v = scalar(v); if (v != "") out(p "[" n "]", v) }
function inline_list(p, v,   inner, n, i, c, q, cur) {
  inner = substr(v, 2, length(v) - 2); n = 0; cur = ""; q = ""
  for (i = 1; i <= length(inner); i++) {
    c = substr(inner, i, 1)
    if (q != "") { cur = cur c; if (c == q) q = ""; continue }
    if (c == "\"" || c == "\047") { q = c; cur = cur c; continue }
    if (c == "[" || c == "{") { err("nested flow collections are not supported"); return }
    if (c == ",") { if (trim(cur) != "") item(p, ++n, cur); cur = ""; continue }
    cur = cur c
  }
  if (trim(cur) != "") item(p, ++n, cur)
}
# { name: x, repo: "y", stack: [a, b] } on one line: scalar or [list] values, no deeper nesting.
function inline_map(p, v,   inner, i, c, q, lvl, cur, n, parts, j, k, val, x) {
  inner = substr(v, 2, length(v) - 2); cur = ""; q = ""; lvl = 0; n = 0
  for (i = 1; i <= length(inner); i++) {
    c = substr(inner, i, 1)
    if (q != "") { cur = cur c; if (c == q) q = ""; continue }
    if (c == "\"" || c == "\047") { q = c; cur = cur c; continue }
    if (c == "{") { err("nested inline maps are not supported"); return }
    if (c == "[") lvl++
    if (c == "]") lvl--
    if (c == "," && lvl == 0) { parts[++n] = cur; cur = ""; continue }
    cur = cur c
  }
  if (trim(cur) != "") parts[++n] = cur
  for (j = 1; j <= n; j++) {
    x = trim(parts[j]); if (x == "") continue
    k = index(x, ":"); if (!k) { err("expected key: value inside { }: " x); return }
    val = trim(substr(x, k + 1)); k = trim(substr(x, 1, k - 1)); gsub(/^["\047]|["\047]$/, "", k)
    if (val ~ /^\[/) { out(p "." k, ""); inline_list(p "." k, val) } else out(p "." k, scalar(val))
  }
}
function push(k, ind, p) { depth++; kind[depth] = k; sind[depth] = ind; spath[depth] = p; cnt[depth] = 0 }
function iskey(s) { return s ~ /^("[^"]+"|\047[^\047]+\047|[A-Za-z0-9_$.\/][^:]*):([ \t]|$)/ }
function keyline(s, parent, keyind,   i, k, v, p) {
  if (substr(s, 1, 1) == "\"" || substr(s, 1, 1) == "\047") {
    i = index(substr(s, 2), substr(s, 1, 1)) + 1; k = substr(s, 2, i - 2); v = substr(s, i + 2)
  } else { i = index(s, ":"); k = trim(substr(s, 1, i - 1)); v = substr(s, i + 1) }
  v = trim(v)
  p = (parent == "") ? k : parent "." k
  if (p in seen) err("duplicate key: " p)
  seen[p] = 1
  if (v == "") { out(p, ""); push("key", keyind, p); return }
  if (v ~ /^\[/) { if (v !~ /\]$/) err("a [list] must close on the same line"); else { out(p, ""); inline_list(p, v) }; return }
  if (v ~ /^\{/) { if (v !~ /\}$/) err("a {map} must close on the same line"); else { out(p, ""); inline_map(p, v) }; return }
  if (v ~ /^[|>][-+0-9]*$/) { err("block scalars (| or >) are not supported: use one quoted line"); return }
  out(p, scalar(v))
}
{
  sub(/\r$/, "")
  line = $0
  if (line ~ /^ *\t/) { err("tab in indentation (use spaces)"); next }
  if (line ~ /^[ \t]*(#.*)?$/ || line ~ /^(---|\.\.\.)[ \t]*$/) next
  line = strip_comment(line)
  if (line ~ /^[ \t]*$/) next
  match(line, /^ */); ind = RLENGTH
  c = substr(line, ind + 1); sub(/[ \t]+$/, "", c)
  isitem = (c == "-" || c ~ /^- /)
  while (depth > 0) {
    if (kind[depth] == "item") { if (ind >= sind[depth]) break }
    else { if (ind > sind[depth]) break; if (ind == sind[depth] && isitem) break }
    depth--
  }
  parent = (depth > 0) ? spath[depth] : ""
  if (isitem) {
    if (depth == 0 || kind[depth] != "key") { err("list item with no parent key"); next }
    n = ++cnt[depth]; ip = parent "[" n "]"
    rest = c; sub(/^-[ ]*/, "", rest)
    col = ind + length(c) - length(rest)
    if (rest == "") { push("item", ind + 1, ip); next }
    if (rest ~ /^- /) { err("nested lists are not supported"); next }
    if (iskey(rest)) { push("item", col, ip); keyline(rest, ip, col); next }
    if (rest ~ /^\[/) { err("nested lists are not supported"); next }
    if (rest ~ /^\{/) { if (rest !~ /\}$/) err("a {map} must close on the same line"); else inline_map(ip, rest); next }
    item(parent, n, rest); next
  }
  if (depth > 0 && kind[depth] == "key" && cnt[depth] > 0) { err("a key after list items at the same level"); next }
  if (!iskey(c)) { err("expected \"key: value\", got: " c); next }
  keyline(c, parent, ind)
}
END { exit bad ? 1 : 0 }
' "$1"
