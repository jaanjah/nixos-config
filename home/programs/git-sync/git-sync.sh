# git sync: switch the main checkout to origin's default branch, pull with
# prune, then clean up what was merged: linked worktrees whose branch's
# upstream is gone (left alone if they have changes or you're in one), the
# folder they sat in once it's empty, and the merged branches themselves.

here=$(git rev-parse --show-toplevel 2>/dev/null) || {
  echo "git sync: not in a git repository" >&2
  exit 1
}
main=$(git worktree list --porcelain | sed -n '1s/^worktree //p')
cd "$main"

default=$(git remote show origin | sed -n '/HEAD branch/s/.*: //p')
if [ -z "$default" ]; then
  echo "git sync: can't tell origin's default branch" >&2
  exit 1
fi
git switch "$default"
git pull --prune

# worktree_of <branch>: path of the worktree that has <branch> checked out.
worktree_of() {
  git worktree list --porcelain |
    awk -v ref="refs/heads/$1" '/^worktree /{ path = substr($0, 10) } $0 == "branch " ref { print path }'
}

mapfile -t gone < <(git for-each-ref --format='%(refname:short) %(upstream:track)' refs/heads |
  awk '$2 == "[gone]" { print $1 }')
for b in "${gone[@]}"; do
  wt=$(worktree_of "$b")
  if [ -n "$wt" ]; then
    if [ "$wt" = "$here" ]; then
      echo "git sync: keeping $wt: $b is merged, but you're in it"
      continue
    fi
    if ! git worktree remove "$wt"; then
      echo "git sync: keeping $wt: $b is merged, but the worktree has changes" >&2
      continue
    fi
    rmdir --ignore-fail-on-non-empty "$(dirname "$wt")"
    echo "git sync: removed worktree $wt"
  fi
  git branch -D "$b"
done
git worktree prune
