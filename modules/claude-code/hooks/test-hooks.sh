#!/usr/bin/env bash
# Tests for the Claude Code hooks. The claude-hooks flake check runs this with
# the hook binaries, git, jq and gitleaks on PATH and HOME pointing at a
# throwaway directory.
set -uo pipefail

passes=0
fails=0
T=$(mktemp -d)

pass() {
  passes=$((passes + 1))
  echo "PASS $1"
}

fail() {
  fails=$((fails + 1))
  echo "FAIL $1: $2"
}

# expect <code> <name> <bin> <json> [text stderr must not contain]
expect() {
  local want=$1 name=$2 bin=$3 json=$4 forbid=${5:-} err rc
  err=$(printf '%s' "$json" | "$bin" 2>&1 >/dev/null)
  rc=$?
  if [ "$rc" -ne "$want" ]; then
    fail "$name" "exit $rc, want $want (stderr: $err)"
  elif [ -n "$forbid" ] && [[ $err == *"$forbid"* ]]; then
    fail "$name" "stderr leaks forbidden text"
  else
    pass "$name"
  fi
}

pre_json() {
  jq -nc --arg cwd "$1" --arg cmd "$2" \
    '{hook_event_name: "PreToolUse", tool_name: "Bash", cwd: $cwd, tool_input: {command: $cmd}}'
}

# mkrepo <dir> <branch>: repo with one commit on <branch>
mkrepo() {
  git init -q -b "$2" "$1"
  echo base >"$1/README"
  git -C "$1" add README
  git -C "$1" commit -q -m init
}

# Assembled at runtime so no file in this repo matches the GitHub PAT pattern.
p=ghp
tok="${p}_aB3dE5fG7hJ9kL1mN3pQ5rS7tU9vW1xY3zA5"

# --- guard-git -------------------------------------------------------------
G=claude-guard-git

mkrepo "$T/main" main
mkrepo "$T/master" master
mkrepo "$T/feat" feat/x

expect 2 guard_commit_on_main_blocked $G "$(pre_json "$T/main" 'git commit -m x')"
expect 2 guard_commit_on_master_blocked $G "$(pre_json "$T/master" 'git commit -m x')"
expect 0 guard_commit_on_feature_allowed $G "$(pre_json "$T/feat" 'git commit -m x')"
expect 2 guard_cd_other_repo_on_main_blocked $G "$(pre_json "$T/feat" "cd $T/main && git commit -m x")"
expect 2 guard_git_C_on_main_blocked $G "$(pre_json "$T/feat" "git -C $T/main commit -m x")"

expect 2 guard_force_push_main_blocked $G "$(pre_json "$T/feat" 'git push --force origin main')"
expect 2 guard_force_push_short_main_blocked $G "$(pre_json "$T/feat" 'git push -f origin main')"
expect 2 guard_force_with_lease_main_blocked $G "$(pre_json "$T/feat" 'git push --force-with-lease origin main')"
expect 2 guard_plus_refspec_main_blocked $G "$(pre_json "$T/feat" 'git push origin +main')"
expect 2 guard_force_push_no_refspec_on_main_blocked $G "$(pre_json "$T/main" 'git push --force')"
expect 0 guard_force_push_feature_allowed $G "$(pre_json "$T/feat" 'git push --force origin feat/x')"
expect 0 guard_plain_push_allowed $G "$(pre_json "$T/main" 'git push origin main')"

mkrepo "$T/secret" feat/x
echo "token = \"$tok\"" >"$T/secret/config.txt"
git -C "$T/secret" add config.txt
expect 2 guard_staged_secret_blocked $G "$(pre_json "$T/secret" 'git commit -m x')" "$tok"

mkrepo "$T/secret-all" feat/x
echo "token = \"$tok\"" >>"$T/secret-all/README"
expect 2 guard_commit_all_unstaged_secret_blocked $G "$(pre_json "$T/secret-all" 'git commit -am x')" "$tok"

mkdir -p "$T/plain"
expect 0 guard_not_git_repo_allowed $G "$(pre_json "$T/plain" 'git commit -m x')"

mkrepo "$T/detached" main
git -C "$T/detached" checkout -q --detach
expect 0 guard_detached_head_allowed $G "$(pre_json "$T/detached" 'git commit -m x')"

git init -q -b feat/x "$T/empty"
expect 0 guard_no_commits_feature_allowed $G "$(pre_json "$T/empty" 'git commit -m x')"

expect 0 guard_non_git_command_allowed $G "$(pre_json "$T/main" 'ls -la')"

# ---------------------------------------------------------------------------
echo "$passes passed, $fails failed"
[ "$fails" -eq 0 ]
