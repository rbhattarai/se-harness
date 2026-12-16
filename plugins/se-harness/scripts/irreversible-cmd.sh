#!/usr/bin/env bash
# irreversible-cmd.sh — sourced by gate-check.sh, contract-check.sh and the logging hooks (not run
# directly).
#
#   is_irreversible "<shell command>"   0 when the command would push, open/merge a PR, or
#                                       deploy/publish; 1 otherwise. Sets IRR_KIND.
#   is_irreversible_tool "<tool name>"  same question for an MCP tool call (GitHub MCP
#                                       create_pull_request / merge_pull_request / push_files, a
#                                       deploy_* tool, ...), which never passes through Bash.
#   cmd_git_subcommands "<command>"     prints the git subcommand of every simple command in the
#                                       line (one per line) — `git -C x commit` -> commit.
#
# It reads commands the way a shell does, not as a bag of words: split into simple commands,
# drop env assignments / sudo-style wrappers (with their option arguments) / path prefixes, find the
# real program and subcommand, and look through `bash -c '…'` / `eval`. So:
#   caught    git push · git -C . push · /usr/bin/git push · FOO=1 git push · sudo -u ci git push ·
#             timeout 60 git push · nice -n 5 git push · xargs -I{} git push · bash -c 'git push' ·
#             git p''ush · git ${X:-push} · gh pr create/merge · gh workflow run · gh api …/pulls ·
#             npm run deploy · make release · kubectl apply · helm upgrade · npm publish …
#   ignored   echo "git push" · grep -rn "gh pr create" docs/ · git commit -m "explain git push" ·
#             git log --grep="terraform apply"   (the words appear as data, not as the program)
# Best effort by design: no shell parser, so truly obfuscated commands (a python one-liner that
# shells out, a downloaded script piped into sh) can still slip through — the gate is a seatbelt
# against an agent skipping the human, not a sandbox. /harness-init also writes native permission rules
# (templates/claude-settings.json) as the first line of defence.

# After a hit, IRR_KIND says what kind: push | pr | merge | deploy
# (contract-check only cares about push/pr).
IRR_KIND=""


# Options that take a separate argument, per wrapper — `sudo -u bob git push` must land on git.
_irr_wrap_argopts() {   # sets _IRR_ARGOPTS (no subshell)
  _IRR_ARGOPTS=""
  case "$1" in
    sudo) _IRR_ARGOPTS="-u -g -h -p -C -D -r -t -U --user --group --host --prompt" ;;
    doas) _IRR_ARGOPTS="-u -C" ;;
    env) _IRR_ARGOPTS="-u -C --unset --chdir" ;;
    nice) _IRR_ARGOPTS="-n --adjustment" ;;
    ionice) _IRR_ARGOPTS="-c -n -p --class --classdata --pid" ;;
    timeout) _IRR_ARGOPTS="-s -k --signal --kill-after" ;;
    stdbuf) _IRR_ARGOPTS="-i -o -e --input --output --error" ;;
    xargs) _IRR_ARGOPTS="-I -L -n -P -s -d -E -a --replace --max-lines --max-args --max-procs --delimiter --arg-file" ;;
    time) _IRR_ARGOPTS="-f -o --format --output" ;;
    npx|bunx|pnpx) _IRR_ARGOPTS="-p -c --package --call" ;;
  esac
}

# A script/target name that means "ship it": deploy, release, publish (+ deploy:prod, release-dry...).
_irr_ship_name() { [[ "$1" =~ ^(deploy|release|publish)([:._-].*)?$ ]]; }

# _irr_resolve "<one simple command>" — sets _IRR_TOK (tokens), _IRR_I (index after the program),
# _IRR_N and _IRR_PROG. Returns 1 when the segment has no program.
_irr_resolve() {
  local seg="$1" t i=0 n wrap=""
  _IRR_TOK=(); _IRR_PROG=""
  # tokenize on whitespace, dropping quote characters (so p''ush -> push, "git" -> git)
  read -r -a _IRR_TOK <<< "$seg"
  n=${#_IRR_TOK[@]}
  for ((i = 0; i < n; i++)); do t="${_IRR_TOK[i]//\'/}"; _IRR_TOK[i]="${t//\"/}"; done   # no subshell per token
  i=0
  while ((i < n)); do
    t="${_IRR_TOK[i]}"
    if [[ -n "$wrap" && "$t" == -* ]]; then
      # wrapper option; skip its argument too when it takes one (and isn't --opt=value / -n5)
      _irr_wrap_argopts "$wrap"
      if [[ "$t" != *=* && " $_IRR_ARGOPTS " == *" $t "* ]]; then i=$((i + 2)); else i=$((i + 1)); fi
      continue
    fi
    if [[ "$wrap" == timeout && "$t" =~ ^[0-9]+(\.[0-9]+)?[smhd]?$ ]]; then
      i=$((i + 1)); wrap="timeout-done"; continue       # timeout's DURATION
    fi
    case "$t" in
      "("|"{"|"!") i=$((i + 1)); continue ;;
      [A-Za-z_]*=*) i=$((i + 1)); continue ;;
      sudo|doas|env|nice|ionice|timeout|stdbuf|xargs|time|nohup|command|exec|builtin|chronic|caffeinate|npx|bunx|pnpx)
        wrap="$t"; i=$((i + 1)); continue ;;
      then|do|else|if|while|until|elif) i=$((i + 1)); continue ;;
      -*) if ((i > 0)); then i=$((i + 1)); continue; fi ;;
    esac
    break
  done
  _IRR_N=$n
  ((i < n)) || return 1
  _IRR_PROG="${_IRR_TOK[i]##*/}"; _IRR_PROG="${_IRR_PROG%.exe}"; _IRR_PROG="${_IRR_PROG%.cmd}"
  _IRR_I=$((i + 1))
  return 0
}

# Find git's subcommand after its global options (-C <dir>, -c <k=v>, --git-dir <p>, --no-pager, ...).
# Sets _IRR_GIT_SUB and its token index _IRR_GIT_I (no subshell, so callers can read both).
_irr_git_sub() {
  local i=$_IRR_I
  while ((i < _IRR_N)); do
    case "${_IRR_TOK[i]}" in
      -C|-c|--git-dir|--work-tree|--namespace|--exec-path) i=$((i + 2)) ;;
      -*) i=$((i + 1)) ;;
      *) break ;;
    esac
  done
  _IRR_GIT_I=$i
  _IRR_GIT_SUB="${_IRR_TOK[i]:-}"
}

# _irr_segment "<one simple command>"
_irr_segment() {
  _irr_resolve "$1" || return 1
  local i=$_IRR_I n=$_IRR_N prog=$_IRR_PROG sub k
  local tok=("${_IRR_TOK[@]}")

  case "$prog" in
    bash|sh|zsh|dash|ksh)
      # bash -c '<cmd>' : judge the inner command
      for ((k = i; k < n; k++)); do
        case "${tok[k]}" in
          -c|-lc|-ic|-cl|-ci) is_irreversible "${tok[*]:$((k + 1))}" --keep-kind; return $? ;;
        esac
      done
      return 1 ;;
    eval) is_irreversible "${tok[*]:$i}" --keep-kind; return $? ;;
    git)
      _irr_git_sub; sub=$_IRR_GIT_SUB
      case "$sub" in
        push|send-pack) IRR_KIND="push"; return 0 ;;
        subtree) [[ "${tok[_IRR_GIT_I + 1]:-}" == push ]] && { IRR_KIND="push"; return 0; } ;;
        *'$'*|*'`'*) IRR_KIND="push"; return 0 ;;     # subcommand hidden behind an expansion: can't prove it's safe
      esac
      return 1 ;;
    gh)
      local a="${tok[i]:-}" b="${tok[i + 1]:-}" rest="${tok[*]:$i}"
      [[ "$a $b" == "pr create" ]] && { IRR_KIND="pr"; return 0; }
      [[ "$a $b" == "pr merge" ]] && { IRR_KIND="merge"; return 0; }
      [[ "$a $b" == "release create" || "$a $b" == "release upload" ]] && { IRR_KIND="deploy"; return 0; }
      [[ "$a $b" == "workflow run" ]] && { IRR_KIND="deploy"; return 0; }
      if [[ "$a" == api ]]; then
        # REST merge: PUT …/pulls/N/merge
        [[ "$rest" =~ /pulls/[0-9]+/merge ]] && [[ "$rest" =~ (-X[[:space:]]*PUT|--method[[:space:]]+PUT) ]] && { IRR_KIND="merge"; return 0; }
        # REST calls that create a PR / release: POST (explicit method, or implied by -f/-F fields)
        [[ "$rest" =~ /(pulls|releases)([[:space:]/]|$) ]] && [[ "$rest" =~ (-X[[:space:]]*POST|--method[[:space:]]+POST|[[:space:]]-[fF][[:space:]]|--(raw-)?field) ]] && { IRR_KIND="pr"; return 0; }
      fi
      return 1 ;;
    docker|podman)
      local rest="${tok[*]:$i}"
      [[ "${tok[i]:-}" == push ]] && return 0
      [[ "${tok[i]:-}" == compose && "${tok[i + 1]:-}" == push ]] && return 0
      [[ "$rest" =~ (^|[[:space:]])(buildx[[:space:]]+)?build.*[[:space:]]--push([[:space:]]|$) ]] && return 0
      return 1 ;;
    docker-compose) [[ "${tok[i]:-}" == push ]] && return 0; return 1 ;;
    terraform|tofu) [[ "${tok[i]:-}" == apply || "${tok[i]:-}" == destroy ]] && return 0; return 1 ;;
    pulumi) [[ "${tok[i]:-}" == up || "${tok[i]:-}" == destroy ]] && return 0; return 1 ;;
    cdk|sam) [[ "${tok[i]:-}" == deploy || "${tok[i]:-}" == destroy ]] && return 0; return 1 ;;
    kubectl|oc)
      case "${tok[i]:-}" in apply|create|replace|patch|delete|rollout|scale|set|edit) return 0 ;; esac
      return 1 ;;
    helm) case "${tok[i]:-}" in upgrade|install|uninstall|rollback) return 0 ;; esac; return 1 ;;
    vercel|netlify|firebase|flyctl|fly|wrangler|serverless|sls)
      for ((k = i; k < n; k++)); do [[ "${tok[k]}" == deploy || "${tok[k]}" == publish ]] && return 0; done; return 1 ;;
    npm|pnpm|yarn|bun)
      [[ "${tok[i]:-}" == publish ]] && return 0
      # npm run deploy · pnpm run release:prod · yarn deploy · bun run publish
      if [[ "${tok[i]:-}" == run || "${tok[i]:-}" == run-script ]]; then
        for ((k = i + 1; k < n; k++)); do [[ "${tok[k]}" == -* ]] && continue; _irr_ship_name "${tok[k]}" && return 0; break; done
      elif [[ "$prog" != npm ]]; then
        _irr_ship_name "${tok[i]:-}" && return 0
      fi
      return 1 ;;
    make|gmake|just|task|mage|rake)
      for ((k = i; k < n; k++)); do
        case "${tok[k]}" in -*|*=*) continue ;; esac
        _irr_ship_name "${tok[k]}" && return 0
      done
      return 1 ;;
    cargo|poetry|uv|hatch|flit) [[ "${tok[i]:-}" == publish ]] && return 0; return 1 ;;
    twine) [[ "${tok[i]:-}" == upload ]] && return 0; return 1 ;;
    gem) [[ "${tok[i]:-}" == push ]] && return 0; return 1 ;;
    dotnet) [[ "${tok[i]:-}" == nuget && "${tok[i + 1]:-}" == push ]] && return 0; return 1 ;;
    mvn|mvnw)
      for ((k = i; k < n; k++)); do [[ "${tok[k]}" == deploy || "${tok[k]}" == release:perform ]] && return 0; done; return 1 ;;
    gradle|gradlew)
      for ((k = i; k < n; k++)); do [[ "${tok[k]}" =~ ^:?([A-Za-z0-9_-]+:)*publish ]] && return 0; done; return 1 ;;
    aws|gcloud)
      for ((k = i; k < n; k++)); do [[ "${tok[k]}" == deploy ]] && return 0; done; return 1 ;;
    az)
      for ((k = i; k < n; k++)); do [[ "${tok[k]}" == deploy || "${tok[k]}" == up ]] && return 0; done; return 1 ;;
  esac
  return 1
}

# Split a command line into simple commands, one per line.
_irr_segments() {
  local cmd="$1"
  # JSON-escaped newlines/tabs arrive as backslash sequences; treat them as separators/spaces
  cmd="${cmd//\\n/;}"; cmd="${cmd//\\t/ }"
  printf '%s' "$cmd" | tr '\n\t' ';  ' | sed -E 's/&&|\|\||[;|&]/\n/g'
}

# irr_maybe "<raw text>" — zero-fork prefilter for the hooks: 1 only when the text cannot contain
# anything is_irreversible / is_irreversible_tool would flag, so the hook can allow without parsing.
# A SUPERSET by construction (every trigger word, after removing the quotes and backslashes that
# obfuscation like `p''ush` relies on, plus any git line with an expansion); tests/run-tests.sh
# checks it against every command the classifier blocks. Keep it in step with _irr_segment.
_IRR_MAYBE_RE='(^|[^A-Za-z0-9])(push|send-pack|merge|create|upload|run|pulls|releases|apply|destroy|up|deploy|replace|patch|delete|rollout|scale|set|edit|upgrade|install|uninstall|rollback|publish|release|perform|push_files|create_or_update_file)'
irr_maybe() {
  # JSON whitespace escapes (\t \n \r \uXXXX) separate words: make them spaces before quotes and
  # backslashes are dropped, or `git\tpush` would collapse to `gittpush` and slip past.
  local t="${1//\\[tnrfb]/ }"
  t="${t//\\u[0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f][0-9A-Fa-f]/ }"
  t="${t//[\'\"\\]/}"
  [[ "$t" =~ $_IRR_MAYBE_RE ]] && return 0
  [[ "$t" == *git* && ( "$t" == *'$'* || "$t" == *'`'* ) ]] && return 0
  return 1
}

# is_irreversible "<full command line>"
is_irreversible() {
  local seg
  [[ "${2:-}" == --keep-kind ]] || IRR_KIND=""
  while IFS= read -r seg; do
    [[ -n "${seg//[[:space:]]/}" ]] || continue
    if _irr_segment "$seg"; then [[ -n "$IRR_KIND" ]] || IRR_KIND="deploy"; return 0; fi
  done <<< "$(_irr_segments "$1")"
  return 1
}

# is_irreversible_tool "<tool name>" — MCP tools that push, open/merge a PR, or deploy/publish.
is_irreversible_tool() {
  local low t verb=0 ship=0
  IRR_KIND=""
  low=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  case "$low" in
    *merge_pull_request*|*merge-pull-request*) IRR_KIND="merge" ;;
    *create_pull_request*|*create-pull-request*) IRR_KIND="pr" ;;
    *push_files*|*push-files*|*create_or_update_file*|*create-or-update-file*) IRR_KIND="push" ;;
    *github*delete_file*|*gitlab*delete_file*) IRR_KIND="push" ;;
    *create_release*|*create-release*) IRR_KIND="deploy" ;;
  esac
  [ -n "$IRR_KIND" ] && return 0
  # A `deploy` / `publish` word in the tool name, unless it is a read (get_deploy_logs, list_...).
  for t in $(printf '%s' "$low" | tr '_.-' '   '); do
    case "$t" in
      deploy|publish) ship=1 ;;
      get|list|search|read|describe|fetch|status|logs|show|view|find) verb=1 ;;
    esac
  done
  if [ "$ship" -eq 1 ] && [ "$verb" -eq 0 ]; then IRR_KIND="deploy"; return 0; fi
  return 1
}

# cmd_git_subcommands "<full command line>" — the git subcommand of each simple command.
cmd_git_subcommands() {
  local seg
  while IFS= read -r seg; do
    [[ -n "${seg//[[:space:]]/}" ]] || continue
    _irr_resolve "$seg" || continue
    [[ "$_IRR_PROG" == git ]] && { _irr_git_sub; printf '%s\n' "$_IRR_GIT_SUB"; }
  done <<< "$(_irr_segments "$1")"
}
