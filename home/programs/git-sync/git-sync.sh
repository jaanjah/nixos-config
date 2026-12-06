# git sync: bring the main checkout up to date with origin's default branch,
# then delete merged branches whose remote branch is gone, with their
# worktrees. git itself keeps a worktree that holds uncommitted or untracked
# work or is locked (`git worktree lock`); the one you're in is kept too.

here=$(git rev-parse --show-toplevel)
# Run from the main checkout, that's here. From a linked worktree, it's the
# first worktree git lists. (With --separate-git-dir git doesn't record the
# main checkout, so only the first case knows it; the git dir's parent folder
# is wrong either way.)
if [ "$(git rev-parse --absolute-git-dir)" = "$(git rev-parse --path-format=absolute --git-common-dir)" ]; then
  main=$here
else
  main=$(git worktree list --porcelain | sed -n '1s/^worktree //p')
fi
# git exports GIT_DIR to `!` aliases; from a linked worktree it would keep
# every command below working on that worktree.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
cd "$main"

# Ask origin for its default branch: origin/HEAD is missing in a clone of an
# empty repo and stale after the default branch is renamed.
git remote set-head origin --auto >/dev/null
default=$(git symbolic-ref --short refs/remotes/origin/HEAD)
git switch "${default#origin/}"
git pull --prune

git for-each-ref --merged=HEAD refs/heads \
  --format='%(if:equals=[gone])%(upstream:track)%(then)%(refname:short) %(worktreepath)%(end)' |
  while read -r branch wt; do
    [ -n "$branch" ] || continue
    if [ -n "$wt" ]; then
      [ "$wt" = "$here" ] && continue
      git worktree remove "$wt" || continue
      rmdir --ignore-fail-on-non-empty "$(dirname "$wt")"
    fi
    git branch -d "$branch"
  done
