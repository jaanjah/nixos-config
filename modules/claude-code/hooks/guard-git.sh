# PreToolUse hook for Bash: blocks commits on main/master, force pushes to
# main/master, and commits whose content gitleaks flags. Exit 2 blocks the
# command and shows the stderr line to Claude.
#
# The command is simulated segment by segment (cd changes the directory for
# what follows), so it is a guard against mistakes, not a sandbox: a command
# that writes a script and runs it gets past any string check. Forms it cannot
# follow (shell -c, eval, --git-dir, GIT_DIR, cd to a path it can't resolve, an
# unterminated heredoc) are refused for commit/push instead of guessed.
# Anything else unexpected exits 0 so a broken hook never wedges a session.
# Plain pushes are left to the `git push` ask rule.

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

# Temp files are globals so the EXIT trap also cleans up after block().
REPORT=""
SCANDIR=""
trap 'rm -rf "$REPORT" "$SCANDIR"' EXIT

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

# resolve <path> <base>: absolute path with ~ expanded, or empty when it
# can't be known here (unknown base, variables, substitutions, globs, cd -).
resolve() {
  local p
  p=$(unquote "$1")
  [ -n "$2" ] || return 0
  case $p in
    "" | - | *'$'* | *'`'* | *'*'* | *'?'* | *'['*) return 0 ;;
  esac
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
  local top=$1 label=$2 rc=0 files
  shift 2
  REPORT=$(mktemp)
  gitleaks "$@" --redact --no-banner --log-level error --exit-code 42 \
    --report-format json --report-path "$REPORT" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 42 ]; then
    files=$(jq -r --arg strip "${SCAN_STRIP:-}" \
      '[.[].File | ltrimstr($strip)] | unique | join(", ")' "$REPORT" 2>/dev/null) || files="?"
    block "gitleaks found a likely secret in $label changes ($files) in $top; remove it before committing"
  fi
  rm -f "$REPORT"
  REPORT=""
}

# check_commit <dir>
check_commit() {
  local dir=$1 top branch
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
  SCANDIR=$(mktemp -d)
  git -C "$top" ls-files -z --others --exclude-standard 2>/dev/null | head -z -n 2000 |
    while IFS= read -r -d '' f; do
      # Regular files only: a symlink is committed as a link, not its target.
      [ -f "$top/$f" ] && [ ! -L "$top/$f" ] && printf '%s\0' "$f"
    done | (cd "$top" && xargs -0 -r cp -P --parents -t "$SCANDIR" 2>/dev/null) || true
  if [ -n "$(ls -A "$SCANDIR")" ]; then
    SCAN_STRIP=$SCANDIR/ scan "$top" untracked dir --max-target-megabytes 5 "$SCANDIR"
  fi
  rm -rf "$SCANDIR"
  SCANDIR=""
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
  [ -n "$dir" ] || block "git $sub runs in a directory this hook can't resolve; cd to the repo by literal path or use git -C"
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
dropped=""
while IFS= read -r line; do
  if [ -n "$term" ]; then
    if [ "${line#"${line%%[!$'\t']*}"}" = "$term" ]; then
      term=""
      dropped=""
    else
      dropped+=$line$'\n'
    fi
    continue
  fi
  lines+=("$line")
  if [[ $line =~ (^|[^\<])\<\<-?[[:space:]]*[\"\']?([A-Za-z_][A-Za-z0-9_]*) ]]; then
    term=${BASH_REMATCH[2]}
  fi
done <<<"$cmd"
# A heredoc that never closes may be a quoted `<<` hiding real commands.
if [ -n "$term" ] && grep -qE 'git.*(commit|push)' <<<"$dropped"; then
  block "an unterminated heredoc hides a git commit/push, so it can't be checked"
fi

# Commands run through a shell -c or eval are strings this hook can't follow.
shell_re='(^|[^[:alnum:]_./-])(bash|sh|zsh|dash|ksh|fish)[[:space:]]+(-[[:alnum:]]+[[:space:]]+)*-[[:alnum:]]*c([[:space:]]|$)|(^|[;&|(]|[[:space:]])eval([[:space:]]|$)'

dir=$cwd
for line in "${lines[@]}"; do
  if grep -qE "$shell_re" <<<"$line" && grep -qE 'git.*(commit|push)' <<<"$line"; then
    block "run git commit/push directly, not through a shell -c or eval, so it can be checked"
  fi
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
      popd)
        dir=""
        ;;
      git)
        check_git "$dir" "$env_bad" "${w[@]:i+1}"
        ;;
      *)
        # Wrappers such as sudo, timeout or xargs: check the git they run.
        for ((k = i + 1; k < ${#w[@]}; k++)); do
          word=$(unquote "${w[k]}")
          if [ "${word##*/}" = git ]; then
            check_git "$dir" "$env_bad" "${w[@]:k+1}"
            break
          fi
        done
        ;;
    esac
  done < <(sed -E 's/(&&|\|\||[;|&()])/\n/g' <<<"$line")
done

exit 0
