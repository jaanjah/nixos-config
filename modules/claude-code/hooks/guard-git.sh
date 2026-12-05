# PreToolUse hook for Bash: blocks commits on main/master, force pushes to
# main/master, and commits whose content gitleaks flags. Exit 2 blocks the
# command and shows the stderr line to Claude.
#
# The command is simulated segment by segment (cd changes the directory for
# what follows), so it is a guard against mistakes, not a sandbox: forms it
# cannot follow (bash -c, eval, --git-dir, GIT_DIR) are refused for
# commit/push instead of guessed. Anything else unexpected exits 0 so a broken
# hook never wedges a session. Plain pushes are left to the `git push` ask
# rule.

# Repo config can make git run commands: core.fsmonitor, and diff/filter
# drivers that .gitattributes selects. Sandboxed commands can write those in
# any repo below the working directory, and hooks run unsandboxed, so pin them
# off for every git call here, gitleaks' included. The empty tree as attribute
# source means no in-tree .gitattributes applies.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0=false
export GIT_ATTR_SOURCE=4b825dc642cb6eb9a060e54bf8d69288fbee4904

block() {
  echo "guard-git: $1" >&2
  exit 2
}

input=$(cat)
cmd=$(jq -r '.tool_input.command // empty' <<<"$input" 2>/dev/null) || exit 0
cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null) || exit 0
[ -n "$cmd" ] || exit 0
[ -n "$cwd" ] || cwd=$PWD

# Cheap exit for the common case: nothing that looks like commit or push.
grep -qE 'commit|push' <<<"$cmd" || exit 0

# unquote <word>: drop quotes and backslashes.
unquote() {
  local w=${1//[\"\']/}
  printf '%s' "${w//\\/}"
}

# resolve <path> <base>: absolute path with ~ expanded.
resolve() {
  local p
  p=$(unquote "$1")
  case $p in
    [~]) p=$HOME ;;
    [~]/*) p=$HOME/${p#[~]/} ;;
  esac
  case $p in
    /*) printf '%s' "$p" ;;
    *) printf '%s' "$2/$p" ;;
  esac
}

is_main() {
  [ "$1" = main ] || [ "$1" = master ]
}

# scan <top> <label> <gitleaks args...>: block if gitleaks reports a leak.
scan() {
  local top=$1 label=$2 report rc=0 files
  shift 2
  report=$(mktemp)
  gitleaks "$@" --redact --no-banner --log-level error --exit-code 42 \
    --report-format json --report-path "$report" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 42 ]; then
    files=$(jq -r --arg strip "${SCAN_STRIP:-}" \
      '[.[].File | ltrimstr($strip)] | unique | join(", ")' "$report" 2>/dev/null) || files="?"
    rm -f "$report"
    block "gitleaks found a likely secret in $label changes ($files) in $top; remove it before committing"
  fi
  rm -f "$report"
}

# check_commit <dir>
check_commit() {
  local dir=$1 top branch tmp
  git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
  top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || return 0
  branch=$(git -C "$dir" symbolic-ref --quiet --short HEAD 2>/dev/null) || branch=""
  if is_main "$branch"; then
    block "committing on '$branch' is not allowed; create a branch from origin/main first"
  fi

  # Everything the command could commit: staged and unstaged changes to
  # tracked files (pathspec commits, -a), and untracked files a preceding
  # `git add` in the same command could stage. Ignored files are skipped.
  scan "$top" staged git --pre-commit --staged "$top"
  scan "$top" unstaged git --pre-commit "$top"
  tmp=$(mktemp -d)
  git -C "$top" ls-files -z --others --exclude-standard 2>/dev/null | head -z -n 2000 |
    (cd "$top" && xargs -0 -r cp --parents -t "$tmp" 2>/dev/null) || true
  if [ -n "$(ls -A "$tmp")" ]; then
    SCAN_STRIP=$tmp/ scan "$top" untracked dir --max-target-megabytes 5 "$tmp"
  fi
  rm -rf "$tmp"
}

# check_push <dir> <args after push...>
check_push() {
  local dir=$1 branch w r dst force=0 to_main=0
  shift
  branch=$(git -C "$dir" symbolic-ref --quiet --short HEAD 2>/dev/null) || branch=""
  local positional=()
  for w in "$@"; do
    w=$(unquote "$w")
    case $w in
      --force | --force-with-lease | --force-with-lease=*) force=1 ;;
      --*) ;;
      -*f*) force=1 ;;
      -*) ;;
      *) positional+=("$w") ;;
    esac
  done
  local refspecs=("${positional[@]:1}")
  for r in "${refspecs[@]}"; do
    [[ $r == +* ]] && force=1
    dst=${r#+}
    dst=${dst##*:}
    dst=${dst#refs/heads/}
    if is_main "$dst" || { [ "$dst" = HEAD ] && is_main "$branch"; }; then
      to_main=1
    fi
  done
  if [ "${#refspecs[@]}" -eq 0 ] && is_main "$branch"; then
    to_main=1
  fi
  if [ "$force" -eq 1 ] && [ "$to_main" -eq 1 ]; then
    block "force-pushing to main/master is not allowed"
  fi
}

# check_git <dir> <env-unsupported 0|1> <args after git...>
check_git() {
  local dir=$1 env_bad=$2 sub="" a i=0
  shift 2
  local args=("$@") opt_bad=""
  while [ "$i" -lt "${#args[@]}" ]; do
    a=$(unquote "${args[i]}")
    case $a in
      -C)
        dir=$(resolve "${args[i + 1]:-.}" "$dir")
        i=$((i + 2))
        ;;
      -c)
        i=$((i + 2))
        ;;
      --git-dir* | --work-tree*)
        opt_bad=$a
        i=$((i + 1))
        ;;
      -*) i=$((i + 1)) ;;
      *)
        sub=$a
        break
        ;;
    esac
  done
  case $sub in
    commit | push) ;;
    *) return 0 ;;
  esac
  [ -z "$opt_bad" ] || block "git $sub with ${opt_bad%%=*} can't be checked; use cd or git -C instead"
  [ "$env_bad" -eq 0 ] || block "git $sub with GIT_DIR/GIT_WORK_TREE can't be checked; use cd or git -C instead"
  if [ "$sub" = commit ]; then
    check_commit "$dir"
  else
    check_push "$dir" "${args[@]:i+1}"
  fi
}

# Join line continuations, then drop heredoc bodies (commit messages and the
# like are data, not commands).
cmd=${cmd//$'\\\n'/ }
lines=()
term=""
while IFS= read -r line; do
  if [ -n "$term" ]; then
    [ "${line#"${line%%[!$'\t']*}"}" = "$term" ] && term=""
    continue
  fi
  lines+=("$line")
  if [[ $line =~ (^|[^\<])\<\<-?[[:space:]]*[\"\']?([A-Za-z_][A-Za-z0-9_]*) ]]; then
    term=${BASH_REMATCH[2]}
  fi
done <<<"$cmd"

dir=$cwd
for line in "${lines[@]}"; do
  # Split on shell operators. Quotes are not honoured, which can only cost a
  # spurious segment, never hide a real git invocation.
  while IFS= read -r seg; do
    read -ra w <<<"$seg"
    [ "${#w[@]}" -gt 0 ] || continue
    i=0
    env_bad=0
    # Leading VAR=value assignments and command wrappers.
    while [ "$i" -lt "${#w[@]}" ]; do
      word=$(unquote "${w[i]}")
      if [[ $word =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
        case $word in GIT_DIR=* | GIT_WORK_TREE=*) env_bad=1 ;; esac
      elif [[ $word =~ ^(command|exec|env|nice|nohup|time|builtin)$ ]]; then
        :
      else
        break
      fi
      i=$((i + 1))
    done
    [ "$i" -lt "${#w[@]}" ] || continue
    exe=$(unquote "${w[i]}")
    exe=${exe##*/}
    case $exe in
      cd | pushd)
        dir=$(resolve "${w[i + 1]:-~}" "$dir")
        ;;
      bash | sh | zsh | fish | dash | eval | xargs | source | .)
        if grep -qE 'git.*(commit|push)' <<<"$seg"; then
          block "run git commit/push directly, not through $exe, so it can be checked"
        fi
        ;;
      git)
        check_git "$dir" "$env_bad" "${w[@]:i+1}"
        ;;
    esac
  done < <(sed -E 's/(&&|\|\||[;|&()])/\n/g' <<<"$line")
done

exit 0
