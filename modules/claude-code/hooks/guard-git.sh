# PreToolUse hook for Bash: blocks commits on main/master, force pushes to
# main/master, and commits that gitleaks flags. Exit 2 blocks the command and
# shows the stderr line to Claude. Anything unexpected exits 0 so a broken
# hook never wedges a session; plain pushes are left to the `git push` ask
# rule.

block() {
  echo "guard-git: $1" >&2
  exit 2
}

input=$(cat)
cmd=$(jq -r '.tool_input.command // empty' <<<"$input" 2>/dev/null) || exit 0
cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null) || exit 0
[ -n "$cmd" ] || exit 0
[ -n "$cwd" ] || cwd=$PWD

# A git invocation (optionally with -C/-c options) running <subcommand>.
git_re() {
  printf '%s' "(^|[;&|(]|[[:space:]])git([[:space:]]+-[Cc][[:space:]]+[^[:space:]]+)*[[:space:]]+$1([[:space:]]|$)"
}

grep -qE "$(git_re commit)|$(git_re push)" <<<"$cmd" || exit 0

# resolve <path> <base>: absolute path, ~ expanded, quotes stripped.
resolve() {
  local p=${1//[\"\']/}
  case $p in
    [~]) p=$HOME ;;
    [~]/*) p=$HOME/${p#[~]/} ;;
  esac
  case $p in
    /*) printf '%s' "$p" ;;
    *) printf '%s' "$2/$p" ;;
  esac
}

# The repo the command targets: the last `cd <dir>`, then `git -C <dir>`.
dir=$cwd
cd_arg=$(grep -oE "(^|[;&|(])[[:space:]]*cd[[:space:]]+[^[:space:];&|)]+" <<<"$cmd" | tail -n 1 | sed -E 's/.*cd[[:space:]]+//') || true
[ -n "$cd_arg" ] && dir=$(resolve "$cd_arg" "$dir")
c_arg=$(grep -oE "git[[:space:]]+-C[[:space:]]+[^[:space:];&|)]+" <<<"$cmd" | tail -n 1 | sed -E 's/.*-C[[:space:]]+//') || true
[ -n "$c_arg" ] && dir=$(resolve "$c_arg" "$dir")

git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 0
top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || exit 0
branch=$(git -C "$dir" symbolic-ref --quiet --short HEAD 2>/dev/null) || branch=""

is_main() {
  [ "$1" = main ] || [ "$1" = master ]
}

if grep -qE "$(git_re commit)" <<<"$cmd"; then
  if is_main "$branch"; then
    block "committing on '$branch' is not allowed; create a branch from origin/main first"
  fi

  # Scan what the commit will contain. `-a`/`--all` also commits unstaged
  # changes to tracked files, so scan those too.
  scans=(--staged)
  args=$(grep -oE "$(git_re commit).*" <<<"$cmd" | head -n 1) || true
  if grep -qE "[[:space:]](--all|-[A-Za-z]*a[A-Za-z]*)([[:space:]]|$)" <<<"$args"; then
    scans+=(--unstaged)
  fi
  report=$(mktemp)
  trap 'rm -f "$report"' EXIT
  for scan in "${scans[@]}"; do
    opts=(--pre-commit)
    [ "$scan" = --staged ] && opts+=(--staged)
    rc=0
    gitleaks git "${opts[@]}" --redact --no-banner --log-level error \
      --exit-code 42 --report-format json --report-path "$report" "$top" \
      >/dev/null 2>&1 || rc=$?
    if [ "$rc" -eq 42 ]; then
      files=$(jq -r '[.[].File] | unique | join(", ")' "$report" 2>/dev/null) || files="?"
      block "gitleaks found a likely secret in the changes to commit ($files); remove it before committing"
    fi
  done
fi

if grep -qE "$(git_re push)" <<<"$cmd"; then
  # Arguments after `push`, up to the next shell operator.
  rest=$(grep -oE "$(git_re push).*" <<<"$cmd" | head -n 1 | sed -E 's/.*[[:space:]]push([[:space:]]|$)//; s/[;&|].*//') || true
  read -ra words <<<"$rest"
  force=0
  positional=()
  for w in "${words[@]}"; do
    case $w in
      --force | --force-with-lease | --force-with-lease=*) force=1 ;;
      --*) ;;
      -*f*) force=1 ;;
      -*) ;;
      *) positional+=("$w") ;;
    esac
  done
  refspecs=("${positional[@]:1}")
  to_main=0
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
fi

exit 0
