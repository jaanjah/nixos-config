# git sync: switch the main checkout to origin's default branch, pull with
# prune, then clean up what was merged: branches whose upstream is gone and
# that are contained in the default branch, their linked worktrees (left
# alone if they have changes, ignored files that can't be regenerated, or
# you're in one), and the folder a worktree sat in once it's empty.

here=$(git rev-parse --show-toplevel 2>/dev/null) || {
  echo "git sync: not in a git repository" >&2
  exit 1
}
main=$(git worktree list --porcelain | sed -n '1s/^worktree //p')
# git exports GIT_DIR to `!` aliases; from a linked worktree it names that
# worktree's git dir and would keep every command below working on it.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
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
# Ignored content git sync may delete with a worktree: things a build or
# install brings back. Anything else ignored (a copied-in .env) is kept.
regenerable='(^|/)(node_modules|\.direnv|\.superpowers|result|dist|build|coverage|\.cache|\.turbo|\.next|target)(/|$)|\.tsbuildinfo$'

for b in "${gone[@]}"; do
  # A gone upstream alone isn't proof of a merge (a closed PR, or commits
  # added after the push); only clean up what the default branch contains.
  if ! git merge-base --is-ancestor "$b" "$default"; then
    echo "git sync: keeping $b: its remote is gone, but it isn't merged into $default"
    continue
  fi
  wt=$(worktree_of "$b")
  if [ -n "$wt" ]; then
    if [ "$wt" = "$here" ]; then
      echo "git sync: keeping $wt: $b is merged, but you're in it"
      continue
    fi
    # git worktree remove refuses on untracked or modified files, but deletes
    # ignored ones without asking.
    extra=$(git -C "$wt" status --porcelain --ignored=matching 2>/dev/null |
      sed -n 's/^!! //p' | grep -vE "$regenerable" | head -n 3 | paste -sd, -) || true
    if [ -n "$extra" ]; then
      echo "git sync: keeping $wt: $b is merged, but it has ignored files ($extra)" >&2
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
