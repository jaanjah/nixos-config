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

# Called the way people do: through a git alias, which sets GIT_DIR.
git config --global alias.sync '!git-sync'

# An origin with a main branch, and a clone at $T/main.
git init -q --bare -b main "$T/origin.git"
git clone -q "$T/origin.git" "$T/main" 2>/dev/null
echo a >"$T/main/a"
printf '.env\nnode_modules/\n.pre-commit-config.yaml\nnotes/\n' >"$T/main/.gitignore"
git -C "$T/main" add a .gitignore
git -C "$T/main" commit -q -m init
git -C "$T/main" push -q -u origin main
# Cloned while empty, like a brand-new repo: no origin/HEAD until sync sets it.

# add_wt <name> [push]: worktree at $T/wt/<name> on feat/<name>, one commit.
add_wt() {
  git -C "$T/main" worktree add -q "$T/wt/$1" -b "feat/$1"
  echo "$1" >"$T/wt/$1/$1"
  git -C "$T/wt/$1" add "$1"
  git -C "$T/wt/$1" commit -q -m "$1"
  [ "${2:-}" = push ] && git -C "$T/wt/$1" push -q -u origin "feat/$1"
  return 0
}

# merged <name>: the PR was merged into main and its remote branch deleted.
git clone -q "$T/origin.git" "$T/srv" 2>/dev/null
merged() {
  git -C "$T/srv" fetch -q origin
  git -C "$T/srv" merge -q --no-ff "origin/feat/$1" -m "merge $1"
  git -C "$T/srv" push -q origin main
  git -C "$T/srv" push -q origin --delete "feat/$1"
}
# abandoned <name>: remote branch deleted without merging (closed PR).
abandoned() { git -C "$T/origin.git" branch -q -D "feat/$1"; }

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
add_wt closed push
abandoned closed
add_wt envfile push
echo SECRET=1 >"$T/wt/envfile/.env"
merged envfile
add_wt deps push
mkdir -p "$T/wt/deps/node_modules/x"
echo x >"$T/wt/deps/node_modules/x/index.js"
merged deps
mkdir -p "$T/solo"
git -C "$T/main" worktree add -q "$T/solo/only" -b feat/only
git -C "$T/solo/only" push -q -u origin feat/only
merged only

(cd "$T/main" && git sync >/dev/null 2>&1)
check sync_exit0 "[ $? -eq 0 ]"
check sync_removes_gone_worktree "[ ! -e '$T/wt/gone' ] && ! has_branch feat/gone"
check sync_keeps_dirty_gone_worktree "[ -e '$T/wt/dirty/wip' ] && has_branch feat/dirty"
check sync_keeps_unpushed_worktree "[ -d '$T/wt/local' ] && has_branch feat/local"
check sync_keeps_live_branch_worktree "[ -d '$T/wt/live' ] && has_branch feat/live"
check sync_deletes_gone_branch_without_worktree "! has_branch feat/plain"
check sync_removes_empty_parent "[ ! -e '$T/solo' ]"
check sync_keeps_unmerged_gone_branch "[ -d '$T/wt/closed' ] && has_branch feat/closed"
check sync_removes_worktree_with_ignored_files "[ ! -e '$T/wt/envfile' ] && ! has_branch feat/envfile"
check sync_removes_worktree_with_only_regenerable_ignored "[ ! -e '$T/wt/deps' ] && ! has_branch feat/deps"
check sync_main_on_default_branch "[ \"\$(git -C '$T/main' branch --show-current)\" = main ]"

# Run from inside linked worktrees: sync works on the main checkout, and
# never removes the worktree it was started in.
add_wt here push
merged here
add_wt other push
merged other
(cd "$T/wt/here" && git sync >/dev/null 2>&1)
check sync_from_worktree_exit0 "[ $? -eq 0 ]"
check sync_from_worktree_removes_others "[ ! -e '$T/wt/other' ]"
check sync_skips_current_worktree "[ -d '$T/wt/here' ] && has_branch feat/here"

# git exports GIT_DIR (the worktree's own git dir) to `!` aliases run from a
# linked worktree; sync must still work on the main checkout.
add_wt aliased push
add_wt other2 push
merged other2
(cd "$T/wt/aliased" && GIT_DIR="$(git rev-parse --absolute-git-dir)" git-sync >/dev/null 2>&1)
check sync_with_alias_git_dir_exit0 "[ $? -eq 0 ]"
check sync_with_alias_git_dir_removes_others "[ ! -e '$T/wt/other2' ]"

# Worktrees are disposable: ignored files go with them; git itself keeps
# dirty and locked ones.
echo 'TOKEN=shared' >"$T/main/.env"
add_wt link push
ln -s /nix/store/nothing-pre-commit-config.json "$T/wt/link/.pre-commit-config.yaml"
merged link
add_wt copied push
cp "$T/main/.env" "$T/wt/copied/.env"
merged copied
add_wt scratch push
mkdir -p "$T/wt/scratch/notes"
echo "only here" >"$T/wt/scratch/notes/todo.md"
merged scratch
add_wt pinned push
git -C "$T/main" worktree lock "$T/wt/pinned"
merged pinned
(cd "$T/main" && git sync >/dev/null 2>&1)
check sync_removes_worktree_with_ignored_symlink "[ ! -e '$T/wt/link' ] && ! has_branch feat/link"
check sync_removes_worktree_with_copy_of_main_file "[ ! -e '$T/wt/copied' ] && ! has_branch feat/copied"
check sync_removes_worktree_with_unique_ignored_file "[ ! -e '$T/wt/scratch' ] && ! has_branch feat/scratch"
check sync_keeps_locked_worktree "[ -d '$T/wt/pinned' ] && has_branch feat/pinned"

# A clone whose git dir lives elsewhere (--separate-git-dir): the main
# checkout is not the git dir's parent folder.
git clone -q --separate-git-dir="$T/sep.git" "$T/origin.git" "$T/sepclone" 2>/dev/null
(cd "$T/sepclone" && git sync >/dev/null 2>&1)
check sync_separate_git_dir_exit0 "[ $? -eq 0 ]"

echo "$passes passed, $fails failed"
[ "$fails" -eq 0 ]
