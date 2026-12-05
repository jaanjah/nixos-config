# Stop hook: when TypeScript files changed against HEAD, runs the project's own
# `tsc --noEmit`, and on type errors exits 2 so Claude goes back to fix them.
# Only one forced continuation: with stop_hook_active set, Claude may stop.
# tsc runs in claude-jail because sandboxed commands can rewrite
# node_modules/.bin, and git runs with repo-configured commands pinned off.

export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.fsmonitor GIT_CONFIG_VALUE_0=false
export GIT_ATTR_SOURCE=4b825dc642cb6eb9a060e54bf8d69288fbee4904

input=$(cat)
active=$(jq -r '.stop_hook_active // false' <<<"$input" 2>/dev/null) || exit 0
[ "$active" = true ] && exit 0
cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null) || exit 0
[ -n "$cwd" ] || exit 0

root=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) || exit 0
tsc=$root/node_modules/.bin/tsc
[ -f "$root/tsconfig.json" ] && [ -x "$tsc" ] || exit 0

# Modified tracked files plus new untracked ones. git diff can run a clean
# filter that .git/info/attributes selects, so both listings run in the jail;
# a worktree's git dir is mounted read-only if it is a real .git directory.
jail=(claude-jail "$root")
common=$(git -C "$root" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || exit 0
common=$(realpath -e -- "$common" 2>/dev/null) || exit 0
case $common in
  "$root"/*) ;;
  */.git) jail+=(--ro "$common") ;;
  *) exit 0 ;;
esac
# Collected before grepping: `grep -q` on a live pipe can SIGPIPE git and,
# under pipefail, read as no match.
files=$({
  "${jail[@]}" git -C "$root" diff --name-only HEAD
  "${jail[@]}" git -C "$root" ls-files --others --exclude-standard
} 2>/dev/null) || true
grep -qE '\.(ts|tsx|mts|cts)$' <<<"$files" || exit 0

out=$(claude-jail "$root" "$tsc" --noEmit -p "$root" 2>&1) && exit 0
# Only real type errors block; a tsc that can't start is not Claude's to fix.
grep -qE 'error TS[0-9]+' <<<"$out" || exit 0
{
  echo "typecheck: tsc --noEmit failed; fix these errors before finishing:"
  tail -n 40 <<<"$out"
} >&2
exit 2
