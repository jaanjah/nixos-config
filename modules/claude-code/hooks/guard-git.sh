# PreToolUse hook for Bash: blocks commits on main/master, any push to
# main/master, and commits whose content gitleaks flags. Exit 2 blocks the
# command and shows the stderr line to Claude. It asks the user (a
# permissionDecision of "ask" on stdout) before a push that publishes a tag,
# deletes a remote branch, force-pushes a branch other than the current one or
# goes to something that isn't a remote of the repo, and before any command
# that runs outside the sandbox in bypass mode, where nothing else checks it.
#
# The command is simulated segment by segment (cd changes the directory for
# what follows), so it is a guard against mistakes, not a sandbox: a command
# that writes a script and runs it gets past any string check. Forms it cannot
# follow (shell -c, eval, --git-dir, GIT_DIR, cd to a path it can't resolve, an
# unterminated heredoc) are refused for commit/push instead of guessed. A
# secret scan that can't run blocks the commit; anything else unexpected
# exits 0 so a broken hook never wedges a session.
# Other pushes are not prompted for: work goes out on a branch and main moves
# only through a merged PR. The real boundary for main is the server's branch
# protection; this hook only knows the names main and master.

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

# ask <reason>: allow the command, but only after the user approves it. The
# first reason wins; block() still overrides it.
ASK=""
ask() {
  [ -n "$ASK" ] || ASK=$1
}

finish() {
  if [ -n "$ASK" ]; then
    jq -nc --arg reason "guard-git: $ASK" \
      '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "ask", permissionDecisionReason: $reason}}'
  fi
  exit 0
}

# Temp files are globals so the EXIT trap also cleans up after block().
REPORTDIR=""
SCANDIR=""
trap 'rm -rf "$REPORTDIR" "$SCANDIR"' EXIT

input=$(cat)
cmd=$(jq -r '.tool_input.command // empty' <<<"$input" 2>/dev/null) || exit 0
cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null) || exit 0
[ -n "$cmd" ] || exit 0
[ -n "$cwd" ] || cwd=$PWD

# In auto mode the classifier reviews a command that leaves the sandbox, and
# in the default modes the user is prompted for it anyway. Bypass mode has
# neither, so ask here.
unsandboxed=$(jq -r '.tool_input.dangerouslyDisableSandbox // false' <<<"$input" 2>/dev/null) || unsandboxed=false
mode=$(jq -r '.permission_mode // empty' <<<"$input" 2>/dev/null) || mode=""
if [ "$unsandboxed" = true ] && [ "$mode" = bypassPermissions ]; then
  ask "this command runs outside the sandbox"
fi

# Cheap exit for the common case: no git at all. Any git command has to be
# parsed, since an alias can hide a commit or push under another name.
grep -qE 'git|commit|push|fetch|pull|ls-remote' <<<"$cmd" || finish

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

# scan <top> <label> <runner...> -- <gitleaks args...>: block if gitleaks
# reports a leak. <runner> is empty, or claude-jail and its options.
scan() {
  local top=$1 label=$2 rc=0 files runner=()
  shift 2
  while [ "$1" != -- ]; do
    runner+=("$1")
    shift
  done
  shift
  REPORTDIR=$(mktemp -d)
  [ "${#runner[@]}" -eq 0 ] || runner+=(--rw "$REPORTDIR")
  "${runner[@]}" gitleaks "$@" --redact --no-banner --log-level error --exit-code 42 \
    --report-format json --report-path "$REPORTDIR/report.json" >/dev/null 2>"$REPORTDIR/err" || rc=$?
  case $rc in
    0) ;;
    42)
      files=$(jq -r --arg strip "${SCAN_STRIP:-}" \
        '[.[].File | ltrimstr($strip)] | unique | join(", ")' "$REPORTDIR/report.json" 2>/dev/null) || files="?"
      block "gitleaks found a likely secret in $label changes ($files) in $top; remove it before committing"
      ;;
    *)
      # Fail closed: a scan that can't run (a broken .gitleaks.toml, say)
      # must not quietly let the commit through.
      block "the secret scan of $label changes failed in $top (gitleaks exit $rc: $(tail -n 1 "$REPORTDIR/err" 2>/dev/null)); fix that before committing"
      ;;
  esac
  rm -rf "$REPORTDIR"
  REPORTDIR=""
}

# check_commit <dir>
check_commit() {
  local dir=$1 top branch common jail
  git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
  top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || return 0
  branch=$(git -C "$dir" symbolic-ref --quiet --short HEAD 2>/dev/null) || branch=""
  # The first commit of a new repo (no refs at all yet) has nowhere else to
  # go; an unborn main next to other branches is not a new repo.
  if is_main "$branch" && { git -C "$dir" rev-parse -q --verify HEAD >/dev/null 2>&1 ||
    [ -n "$(git -C "$dir" for-each-ref --count=1 2>/dev/null)" ]; }; then
    block "committing on '$branch' is not allowed; create a branch from origin/main first"
  fi

  # Everything the command could commit: staged and unstaged changes to
  # tracked files (pathspec commits, -a), and untracked files a preceding
  # `git add` in the same command could stage. Ignored files are skipped.
  #
  # gitleaks' git scans run git diff, which repo config and
  # $GIT_DIR/info/attributes can turn into running a command, so they run in
  # claude-jail. A worktree's git dir lives outside it and is mounted
  # read-only.
  jail=(claude-jail "$top")
  common=$(git -C "$top" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || common=""
  [ -z "$common" ] || common=$(realpath -e -- "$common" 2>/dev/null) || common=""
  # A .git file can point anywhere that looks like a git dir; only mount a
  # real .git directory, and refuse the rest rather than skip their scan.
  case $common in
    "" | "$top"/*) ;;
    */.git) jail+=(--ro "$common") ;;
    *) block "the git dir $common is outside the project and not a .git directory, so the secret scan can't run; commit from a normal clone or worktree" ;;
  esac
  scan "$top" staged "${jail[@]}" -- git --pre-commit --staged "$top"
  scan "$top" unstaged "${jail[@]}" -- git --pre-commit "$top"
  SCANDIR=$(mktemp -d)
  git -C "$top" ls-files -z --others --exclude-standard 2>/dev/null | head -z -n 2000 |
    while IFS= read -r -d '' f; do
      # Regular files only: a symlink is committed as a link, not its target.
      [ -f "$top/$f" ] && [ ! -L "$top/$f" ] && printf '%s\0' "$f"
    done | (cd "$top" && xargs -0 -r cp -P --parents -t "$SCANDIR" 2>/dev/null) || true
  if [ -n "$(ls -A "$SCANDIR")" ]; then
    SCAN_STRIP=$SCANDIR/ scan "$top" untracked -- dir --max-target-megabytes 5 "$SCANDIR"
  fi
  rm -rf "$SCANDIR"
  SCANDIR=""
}

# check_push <dir> <args after push...>: block a push that reaches main or
# master, or that this hook can't follow; ask for the ones named in the header.
check_push() {
  local dir=$1 branch w r src dst del f force=0 forced=0 delete=0 to_main=0 skip=0
  local remote remotes mode
  shift
  branch=$(git -C "$dir" symbolic-ref --quiet --short HEAD 2>/dev/null) || branch=""
  local positional=()
  for w in "$@"; do
    w=$(unquote "$w")
    if [ "$skip" -eq 1 ]; then
      skip=0
      continue
    fi
    case $w in
      --force | --force-with-lease | --force-with-lease=*) force=1 ;;
      --all | --branches | --mirror) block "git push $w pushes every branch, main included; push one branch by name" ;;
      --tags | --follow-tags) ask "git push $w publishes tags" ;;
      --delete) delete=1 ;;
      --repo | --repo=*)
        ask "git push $w goes to a repository this hook can't check"
        [ "$w" != --repo ] || skip=1
        ;;
      # Options whose value is the next word, not the remote.
      -o | --push-option | --receive-pack | --exec) skip=1 ;;
      --*) ;;
      -*)
        [[ $w != *f* ]] || force=1
        [[ $w != *d* ]] || delete=1
        ;;
      *) positional+=("$w") ;;
    esac
  done
  forced=$force
  remote=${positional[0]:-}
  if [ -n "$remote" ]; then
    remotes=$(git -C "$dir" remote 2>/dev/null) || remotes=""
    grep -qxF -- "$remote" <<<"$remotes" || ask "git push goes to $remote, which is not a remote of this repository"
  fi
  local refspecs=("${positional[@]:1}")
  if [ "${#refspecs[@]}" -eq 0 ]; then
    # Config decides what a push without refspecs sends.
    if is_main "$branch"; then
      to_main=1
    fi
    mode=$(git -C "$dir" config --get push.default 2>/dev/null) || mode=""
    case $mode in
      matching) block "push.default=matching pushes main too; push one branch by name" ;;
      upstream | tracking)
        r=$(git -C "$dir" config --get "branch.$branch.merge" 2>/dev/null) || r=""
        if is_main "${r#refs/heads/}"; then
          to_main=1
        fi
        ;;
    esac
    while IFS= read -r r; do
      [ -z "$r" ] || refspecs+=("$r")
    done < <(git -C "$dir" config --get-regexp '^remote\..*\.push$' 2>/dev/null | cut -d' ' -f2-)
  fi
  for r in "${refspecs[@]}"; do
    if [ "$r" = tag ]; then
      ask "git push publishes a tag"
      continue
    fi
    case $r in
      *'$'* | *'`'* | *'*'*) block "git push refspec '$r' can't be checked; name the branch literally" ;;
    esac
    f=$force
    if [[ $r == +* ]]; then
      f=1
      forced=1
      r=${r#+}
    fi
    case $r in
      *:*)
        src=${r%%:*}
        dst=${r#*:}
        ;;
      *)
        src=$r
        dst=$r
        ;;
    esac
    [ -n "$src$dst" ] || block "git push ':' pushes every matching branch, main included; push one branch by name"
    [ -n "$dst" ] || block "git push refspec '$r' has no destination, so it can't be checked"
    del=$delete
    [ -n "$src" ] || del=1
    case $dst in
      HEAD | @) dst=$branch ;;
    esac
    # git also accepts heads/<name> and tags/<name> as a destination.
    dst=${dst#refs/}
    case $dst in
      tags/*)
        ask "git push publishes or changes the tag ${dst#tags/}"
        continue
        ;;
      heads/*) dst=${dst#heads/} ;;
    esac
    if is_main "$dst"; then
      to_main=1
    fi
    if [ -n "$src" ] && git -C "$dir" show-ref --verify --quiet "refs/tags/$src" 2>/dev/null &&
      ! git -C "$dir" show-ref --verify --quiet "refs/heads/$src" 2>/dev/null; then
      ask "git push publishes the tag $src"
    fi
    if [ "$del" -eq 1 ]; then
      ask "git push deletes the remote branch $dst"
    elif [ "$f" -eq 1 ] && [ "$dst" != "$branch" ]; then
      ask "git push force-pushes $dst, which is not the current branch"
    fi
  done
  if [ "$to_main" -eq 1 ]; then
    [ "$forced" -eq 0 ] || block "force-pushing to main/master is not allowed"
    block "pushing to main/master is not allowed; push a branch and open a PR"
  fi
}

# check_gitdir <dir> <subcommand>: refuse network git commands whose git dir
# isn't the work tree's own .git or a worktree's real .git. These run outside
# the sandbox, and a .git/commondir pointing elsewhere in the work tree would
# make them run hooks a sandboxed command planted there.
check_gitdir() {
  local top common
  top=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) || return 0
  top=$(realpath -e -- "$top" 2>/dev/null) || return 0
  common=$(git -C "$top" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || return 0
  common=$(realpath -e -- "$common" 2>/dev/null) || return 0
  case $common in
    "$top/.git") ;;
    "$top"/*) block "git $2: the git dir is redirected to $common inside the work tree, where hooks could be planted; refusing" ;;
    */.git) ;;
    *) block "git $2: the git dir $common is not a .git directory; refusing" ;;
  esac
}

# inline_alias <name=value>: refuse a `-c`/`--config-env` that defines an
# alias or includes a config file, which this hook can't look up. Config
# keys ignore case.
inline_alias() {
  local key=${1,,}
  case ${key#"${key%%[![:space:]]*}"} in
    alias.* | include.* | includeif.*) block "git -c ${key%%.*}.* adds config this hook can't check; run git directly" ;;
  esac
}

# push_config <name=value>: whether a `-c` changes what a push sends or where.
push_config() {
  local key=${1,,}
  case ${key#"${key%%[![:space:]]*}"} in
    push.* | remote.* | branch.* | url.*) return 0 ;;
  esac
  return 1
}

# alias_of <dir> <name>: set ALIAS to the alias's expansion (the last one
# set, as git uses); status 1 when there is none. An unreadable config
# blocks. A directory that doesn't exist yet (one the same command creates)
# can only have global aliases. Not called in $(...), where block would only
# leave the subshell.
alias_of() {
  local rc=0
  if [ -d "$1" ]; then
    ALIAS=$(git -C "$1" config --get "alias.$2" 2>/dev/null) || rc=$?
  else
    ALIAS=$(git config --global --get "alias.$2" 2>/dev/null) || rc=$?
  fi
  case $rc in
    0) ;;
    1) return 1 ;;
    *) block "git $2: can't read git config to check for an alias; run git directly" ;;
  esac
}

# check_shell_alias <dir> <depth> <body>: refuse a shell alias that runs git
# commit or push, directly or through another alias it calls as `git <name>`.
check_shell_alias() {
  local dir=$1 depth=$2 body=$3 rest words w k
  [ "$depth" -lt 10 ] || block "git aliases nest too deep to check; run git directly"
  if grep -qE '(^|[^[:alnum:]_-])(commit|push)([^[:alnum:]_-]|$)' <<<"$body"; then
    block "a git shell alias runs git commit/push; run git directly"
  fi
  # Each `git …` in the body: skip global options to the subcommand, and
  # follow it if it is another alias.
  while IFS= read -r rest; do
    read -ra words <<<"$rest"
    for ((k = 0; k < ${#words[@]}; k++)); do
      w=$(unquote "${words[k]}")
      case $w in
        -c | --config-env) inline_alias "$(unquote "${words[k + 1]:-}")" && k=$((k + 1)) ;;
        -C | --git-dir | --work-tree | --namespace | --exec-path) k=$((k + 1)) ;;
        -*) ;;
        *)
          if alias_of "$dir" "$w"; then
            check_shell_alias "$dir" "$((depth + 1))" "git ${ALIAS#!}"
          fi
          break
          ;;
      esac
    done
  done < <(grep -oE '(^|[^[:alnum:]_-])git([[:space:]][^|;&()]*)?' <<<"$body" | sed -E 's/^[^[:alnum:]_-]?git//')
}

# check_git <dir> <env flags: 1 GIT_DIR/GIT_WORK_TREE, 2 GIT_CONFIG_*> <opaque wrapper or ""> <args after git...>
check_git() {
  local dir=$1 env_bad=$2 opaque=$3 sub="" a i=0 orig_dir=$1
  local depth=${ALIAS_DEPTH:-0}
  shift 3
  local args=("$@") opt_bad="" cfg_push=""
  while [ "$i" -lt "${#args[@]}" ]; do
    a=$(unquote "${args[i]}")
    case $a in
      -C)
        dir=$(resolve "${args[i + 1]:-.}" "$dir")
        i=$((i + 2))
        ;;
      -c | --config-env)
        inline_alias "$(unquote "${args[i + 1]:-}")"
        ! push_config "$(unquote "${args[i + 1]:-}")" || cfg_push=1
        i=$((i + 2))
        ;;
      --config-env=*)
        inline_alias "${a#--config-env=}"
        ! push_config "${a#--config-env=}" || cfg_push=1
        i=$((i + 1))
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
    commit | push | fetch | pull | ls-remote) ;;
    "") return 0 ;;
    *)
      # An alias runs another command under its own name (`please = push
      # --force-with-lease`), so check what it expands to. Without a
      # resolvable directory only global aliases are known.
      [ $((env_bad & 2)) -eq 0 ] || block "git $sub with GIT_CONFIG_* may run an alias this hook can't see; run git directly"
      local exp
      alias_of "${dir:-/}" "$sub" || return 0
      [ "$depth" -lt 10 ] || block "git $sub nests aliases too deep to check; run git directly"
      if [[ $ALIAS == !* ]]; then
        check_shell_alias "${dir:-/}" "$((depth + 1))" "${ALIAS#!}"
        return 0
      fi
      read -ra exp <<<"$ALIAS"
      ALIAS_DEPTH=$((depth + 1)) check_git "$orig_dir" "$env_bad" "$opaque" "${args[@]:0:i}" "${exp[@]}" "${args[@]:i+1}"
      return 0
      ;;
  esac
  [ -z "$opaque" ] || block "git $sub through $opaque can't be checked; run git directly"
  [ -z "$opt_bad" ] || block "git $sub with ${opt_bad%%=*} can't be checked; use cd or git -C instead"
  [ $((env_bad & 1)) -eq 0 ] || block "git $sub with GIT_DIR/GIT_WORK_TREE can't be checked; use cd or git -C instead"
  [ -n "$dir" ] || block "git $sub runs in a directory this hook can't resolve; cd to the repo by literal path or use git -C"
  case $sub in
    commit) check_commit "$dir" ;;
    push)
      [ -z "$cfg_push" ] || block "git push with -c push/remote/branch/url config can't be checked; run it without -c"
      [ $((env_bad & 2)) -eq 0 ] || block "git push with GIT_CONFIG_* can't be checked; run it without them"
      check_gitdir "$dir" push
      check_push "$dir" "${args[@]:i+1}"
      ;;
    *) check_gitdir "$dir" "$sub" ;;
  esac
}

# ctx_after <context> <text>: the quoting context after reading <text>, as a
# stack of q (single quotes), a ($'...' strings, where \' does not close),
# d (double quotes), s ($( substitution) and p (plain parentheses); empty
# means top level. A `<<` only starts a heredoc
# at top level or inside a substitution, also one inside double quotes (the
# usual `git commit -m "$(cat <<'EOF'` form).
ctx_after() {
  local c=$1 t=$2 i ch top n=${#2}
  for ((i = 0; i < n; i++)); do
    ch=${t:i:1}
    top=${c: -1}
    if [ "$top" = q ]; then
      if [ "$ch" = "'" ]; then c=${c%?}; fi
      continue
    fi
    if [ "$top" = a ]; then
      if [ "$ch" = "\\" ]; then
        i=$((i + 1))
      elif [ "$ch" = "'" ]; then
        c=${c%?}
      fi
      continue
    fi
    if [ "$ch" = "\\" ]; then
      i=$((i + 1))
    elif [ "$ch" = '$' ] && [ "${t:i+1:1}" = "(" ]; then
      c+=s
      i=$((i + 1))
    elif [ "$ch" = '$' ] && [ "${t:i+1:1}" = "'" ] && [ "$top" != d ]; then
      c+=a
      i=$((i + 1))
    elif [ "$ch" = '"' ]; then
      if [ "$top" = d ]; then c=${c%?}; else c+=d; fi
    elif [ "$top" != d ]; then
      if [ "$ch" = "'" ]; then
        c+=q
      elif [ "$ch" = "(" ]; then
        c+=p
      elif [ "$ch" = ")" ] && [ -n "$c" ]; then
        c=${c%?}
      fi
    fi
  done
  printf '%s' "$c"
}

# Join line continuations, then drop heredoc bodies (commit messages and the
# like are data, not commands).
cmd=${cmd//$'\\\n'/ }
lines=()
term=""
dropped=""
ctx=""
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
    word=${BASH_REMATCH[2]}
    prefix=${line%%"${BASH_REMATCH[0]}"*}${BASH_REMATCH[1]}
    at=$(ctx_after "$ctx" "$prefix")
    case ${at: -1} in
      q | a | d) ;;
      *) term=$word ;;
    esac
  fi
  ctx=$(ctx_after "$ctx" "$line")
done <<<"$cmd"
# A heredoc that never closes may be a quoted `<<` hiding real commands.
if [ -n "$term" ] && grep -qE 'git.*(commit|push)' <<<"$dropped"; then
  block "an unterminated heredoc hides a git commit/push, so it can't be checked"
fi

# Commands run through a shell -c or eval are strings this hook can't follow.
# Checked over the whole command: the string may span lines.
shell_re='(^|[^[:alnum:]_./-])(bash|sh|zsh|dash|ksh|fish)([[:space:]]+-{1,2}[[:alnum:]-]+)*[[:space:]]+-[[:alnum:]]*c([[:space:]]|$)|(^|[;&|(]|[[:space:]])eval([[:space:]]|$)'
all=$(printf '%s\n' "${lines[@]}")
if grep -qE "$shell_re" <<<"$all" && grep -qE 'git.*(commit|push)' <<<"$all"; then
  block "run git commit/push directly, not through a shell -c or eval, so it can be checked"
fi

# Text tools only ever mention git (rg 'git commit', gh with a PR body).
text_re='^(rg|grep|egrep|fgrep|ag|ack|gh|echo|printf|cat|less|more|head|tail|wc|sort|uniq|jq|bat|man|tldr)$'
# Wrappers whose git runs as if called directly. Other commands are checked
# when git is their first plain argument (strace -f git commit), not a quoted
# pattern (mytool --pattern 'git commit').
transparent_re='^(sudo|doas|timeout|stdbuf|ionice|taskset|chrt|caffeinate)$'
# Wrappers that change where or whether git runs in ways this hook can't
# model: refused for commit/push.
opaque_re='^(xargs|ssh|su|runuser|nix-shell|nix|flock|parallel|watch|script|setsid|chroot|unshare|nsenter|firejail|bwrap|systemd-run)$'
env_chdir_re='(^|[[:space:]])env([[:space:]]+[^[:space:]]+)*[[:space:]]+(-C|--chdir|-S|--split-string)'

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
        case $word in
          GIT_DIR=* | GIT_WORK_TREE=*) env_bad=$((env_bad | 1)) ;;
          # Each of these can define an alias or move the config files.
          GIT_CONFIG_PARAMETERS=* | GIT_CONFIG_COUNT=* | GIT_CONFIG_KEY_*=* | GIT_CONFIG_VALUE_*=* | \
            GIT_CONFIG=* | GIT_CONFIG_GLOBAL=* | GIT_CONFIG_SYSTEM=* | GIT_CONFIG_NOSYSTEM=* | \
            HOME=* | XDG_CONFIG_HOME=*) env_bad=$((env_bad | 2)) ;;
        esac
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
        check_git "$dir" "$env_bad" "" "${w[@]:i+1}"
        ;;
      *)
        # Wrappers such as sudo or timeout: check the git they run.
        opaque=""
        [[ $exe =~ $opaque_re ]] && opaque=$exe
        grep -qE "$env_chdir_re" <<<"$seg" && opaque="env -C"
        if [ -z "$opaque" ] && [[ $exe =~ $text_re ]]; then
          continue
        fi
        known=0
        if [ -n "$opaque" ] || [[ $exe =~ $transparent_re ]]; then known=1; fi
        for ((k = i + 1; k < ${#w[@]}; k++)); do
          raw=${w[k]}
          word=$(unquote "$raw")
          if [ "${word##*/}" = git ]; then
            if [ "$known" -eq 1 ] || [[ $raw != [\"\']* ]]; then
              check_git "$dir" "$env_bad" "$opaque" "${w[@]:k+1}"
            fi
            break
          fi
          # Unknown commands: stop at the first argument that isn't an option
          # or a number; git later on is data, not the command.
          if [ "$known" -eq 0 ] && [[ $word != -* ]] && ! [[ $word =~ ^[0-9]+$ ]]; then
            break
          fi
        done
        ;;
    esac
  done < <(sed -E 's/(&&|\|\||[;|&()])/\n/g' <<<"$line")
done

finish
