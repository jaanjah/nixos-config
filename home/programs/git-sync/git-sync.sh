# git sync: switch the main checkout to origin's default branch, pull with
# prune, then clean up what was merged: branches whose upstream is gone and
# that are contained in the default branch, their linked worktrees, and the
# folder a worktree sat in once it's empty.
#
# Worktrees are disposable; a merged one is kept only when removing it would
# lose something or disturb someone: uncommitted or untracked work, an
# ignored file that exists nowhere else, or a process (a shell, a Claude
# session) working in it.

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

# in_use <dir>: name and pid of a process whose working directory is inside
# <dir>, if any.
in_use() {
  local p cwd
  for p in /proc/[0-9]*; do
    cwd=$(readlink "$p/cwd" 2>/dev/null) || continue
    if [ "$cwd" = "$1" ] || [[ $cwd == "$1"/* ]]; then
      printf '%s, pid %s' "$(cat "$p/comm" 2>/dev/null)" "${p#/proc/}"
      return 0
    fi
  done
  return 1
}

# lost_files <worktree>: ignored files that removing the worktree would lose,
# at most three. Links, regenerable output and identical copies of the main
# checkout's files (a copied-in .env) can be restored.
lost_files() {
  local wt=$1 entry f rel
  git -C "$wt" ls-files -z --others --ignored --exclude-standard --directory 2>/dev/null |
    while IFS= read -r -d '' entry; do
      [[ $entry =~ $regenerable ]] && continue
      [ -L "$wt/${entry%/}" ] && continue
      find "$wt/$entry" -type f -print0 2>/dev/null |
        while IFS= read -r -d '' f; do
          rel=${f#"$wt"/}
          [[ $rel =~ $regenerable ]] && continue
          cmp -s "$f" "$main/$rel" 2>/dev/null && continue
          printf '%s\n' "$rel"
        done
    done | head -n 3 | paste -sd, -
}

# worktree_of <branch>: path of the worktree that has <branch> checked out.
worktree_of() {
  git worktree list --porcelain |
    awk -v ref="refs/heads/$1" '/^worktree /{ path = substr($0, 10) } $0 == "branch " ref { print path }'
}

mapfile -t gone < <(git for-each-ref --format='%(refname:short) %(upstream:track)' refs/heads |
  awk '$2 == "[gone]" { print $1 }')
# Ignored content that a build, install or dev shell brings back.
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
    if user=$(in_use "$wt"); then
      echo "git sync: keeping $wt: $b is merged, but $user is working in it" >&2
      continue
    fi
    # git worktree remove refuses on untracked or modified files, but deletes
    # ignored ones without asking.
    lost=$(lost_files "$wt") || true
    if [ -n "$lost" ]; then
      echo "git sync: keeping $wt: $b is merged, but these ignored files exist only there: $lost" >&2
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
