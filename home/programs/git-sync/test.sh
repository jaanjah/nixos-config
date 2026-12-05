#!/usr/bin/env bash
# Tests for git-sync. The git-sync flake check runs this with git-sync and git
# on PATH and HOME pointing at a throwaway directory.
set -uo pipefail

passes=0
fails=0
T=$(mktemp -d)

check() {
  if eval "$2"; then
    passes=$((passes + 1))
    echo "PASS $1"
  else
    fails=$((fails + 1))
    echo "FAIL $1"
  fi
}

has_branch() { git -C "$T/main" show-ref --verify --quiet "refs/heads/$1"; }

# An origin with a main branch, and a clone at $T/main.
git init -q --bare -b main "$T/origin.git"
git clone -q "$T/origin.git" "$T/main" 2>/dev/null
echo a >"$T/main/a"
git -C "$T/main" add a
git -C "$T/main" commit -q -m init
git -C "$T/main" push -q -u origin main

# add_wt <name> [push]: worktree at $T/wt/<name> on feat/<name>, one commit.
add_wt() {
  git -C "$T/main" worktree add -q "$T/wt/$1" -b "feat/$1"
  echo "$1" >"$T/wt/$1/$1"
  git -C "$T/wt/$1" add "$1"
  git -C "$T/wt/$1" commit -q -m "$1"
  [ "${2:-}" = push ] && git -C "$T/wt/$1" push -q -u origin "feat/$1"
  return 0
}

# merged <name>: the PR was merged and its remote branch deleted.
merged() { git -C "$T/origin.git" branch -q -D "feat/$1"; }

add_wt gone push
merged gone
add_wt dirty push
echo wip >"$T/wt/dirty/wip"
merged dirty
add_wt local
add_wt live push
git -C "$T/main" branch -q feat/plain
git -C "$T/main" push -q -u origin feat/plain
merged plain
mkdir -p "$T/solo"
git -C "$T/main" worktree add -q "$T/solo/only" -b feat/only
git -C "$T/solo/only" push -q -u origin feat/only
merged only

(cd "$T/main" && git-sync >/dev/null 2>&1)
check sync_exit0 "[ $? -eq 0 ]"
check sync_removes_gone_worktree "[ ! -e '$T/wt/gone' ] && ! has_branch feat/gone"
check sync_keeps_dirty_gone_worktree "[ -e '$T/wt/dirty/wip' ] && has_branch feat/dirty"
check sync_keeps_unpushed_worktree "[ -d '$T/wt/local' ] && has_branch feat/local"
check sync_keeps_live_branch_worktree "[ -d '$T/wt/live' ] && has_branch feat/live"
check sync_deletes_gone_branch_without_worktree "! has_branch feat/plain"
check sync_removes_empty_parent "[ ! -e '$T/solo' ]"
check sync_main_on_default_branch "[ \"\$(git -C '$T/main' branch --show-current)\" = main ]"

# Run from inside linked worktrees: sync works on the main checkout, and
# never removes the worktree it was started in.
add_wt here push
merged here
add_wt other push
merged other
(cd "$T/wt/here" && git-sync >/dev/null 2>&1)
check sync_from_worktree_exit0 "[ $? -eq 0 ]"
check sync_from_worktree_removes_others "[ ! -e '$T/wt/other' ]"
check sync_skips_current_worktree "[ -d '$T/wt/here' ] && has_branch feat/here"

echo "$passes passed, $fails failed"
[ "$fails" -eq 0 ]
