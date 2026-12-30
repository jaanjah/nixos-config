#!/usr/bin/env bash
# Tests for the Claude Code hooks. The claude-hooks flake check runs this with
# the hook binaries, git, jq, gitleaks and script on PATH and HOME pointing at a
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

# pre_json_mode <cwd> <cmd> <permission mode> <unsandboxed: true|false>
pre_json_mode() {
  jq -nc --arg cwd "$1" --arg cmd "$2" --arg mode "$3" --argjson unsandboxed "$4" \
    '{hook_event_name: "PreToolUse", tool_name: "Bash", cwd: $cwd, permission_mode: $mode,
      tool_input: {command: $cmd, dangerouslyDisableSandbox: $unsandboxed}}'
}

# expect_ask <yes|no> <name> <bin> <json>: the hook exits 0, and does or
# doesn't ask the user to approve the command
expect_ask() {
  local want=$1 name=$2 bin=$3 json=$4 out rc got=no
  out=$(printf '%s' "$json" | "$bin" 2>/dev/null)
  rc=$?
  [[ $out != *'"permissionDecision":"ask"'* ]] || got=yes
  if [ "$rc" -ne 0 ]; then
    fail "$name" "exit $rc, want 0"
  elif [ "$got" != "$want" ]; then
    fail "$name" "asked: $got, want $want (stdout: $out)"
  else
    pass "$name"
  fi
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
expect 2 guard_plain_push_main_blocked $G "$(pre_json "$T/main" 'git push origin main')"
expect 2 guard_push_no_refspec_on_main_blocked $G "$(pre_json "$T/main" 'git push')"
expect 2 guard_push_head_to_main_blocked $G "$(pre_json "$T/main" 'git push origin HEAD')"
expect 2 guard_push_refspec_to_main_blocked $G "$(pre_json "$T/feat" 'git push origin feat/x:main')"
expect 0 guard_plain_push_feature_allowed $G "$(pre_json "$T/feat" 'git push -u origin feat/x')"

# Every other way a push reaches main, or sends something this hook can't see.
mkrepo "$T/push" feat/x
git -C "$T/push" remote add origin "$T/origin.git"
git -C "$T/push" tag v1
git -C "$T/push" branch other
expect 2 guard_push_at_on_main_blocked $G "$(pre_json "$T/main" 'git push origin @')"
expect 2 guard_push_option_value_on_main_blocked $G "$(pre_json "$T/main" 'git push -o ci.skip origin')"
expect 2 guard_push_receive_pack_value_on_main_blocked $G "$(pre_json "$T/main" 'git push --receive-pack x origin')"
expect 2 guard_push_all_blocked $G "$(pre_json "$T/push" 'git push --all origin')"
expect 2 guard_push_branches_blocked $G "$(pre_json "$T/push" 'git push --branches origin')"
expect 2 guard_push_mirror_blocked $G "$(pre_json "$T/push" 'git push --mirror origin')"
expect 2 guard_push_glob_refspec_blocked $G "$(pre_json "$T/push" "git push origin 'refs/heads/*:refs/heads/*'")"
expect 2 guard_push_matching_refspec_blocked $G "$(pre_json "$T/push" 'git push origin :')"
expect 2 guard_push_heads_main_blocked $G "$(pre_json "$T/push" 'git push origin feat/x:heads/main')"
expect 2 guard_push_full_ref_main_blocked $G "$(pre_json "$T/push" 'git push origin HEAD:refs/heads/main')"
expect 2 guard_push_delete_main_blocked $G "$(pre_json "$T/push" 'git push origin :main')"
expect 2 guard_push_delete_flag_main_blocked $G "$(pre_json "$T/push" 'git push --delete origin main')"
# shellcheck disable=SC2016
expect 2 guard_push_variable_refspec_blocked $G "$(pre_json "$T/push" 'git push origin "feat/x:$b"')"
# shellcheck disable=SC2016
expect 2 guard_push_substitution_refspec_blocked $G "$(pre_json "$T/push" 'git push origin feat/x:$(echo main)')"
expect 2 guard_push_inline_push_default_blocked $G "$(pre_json "$T/push" 'git -c push.default=upstream push')"
expect 2 guard_push_inline_remote_push_blocked $G "$(pre_json "$T/push" 'git -c remote.origin.push=HEAD:refs/heads/main push')"
expect 2 guard_push_env_config_blocked $G "$(pre_json "$T/push" 'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=push.default GIT_CONFIG_VALUE_0=upstream git push')"
mkrepo "$T/upstream" feat/x
git -C "$T/upstream" config push.default upstream
git -C "$T/upstream" config branch.feat/x.remote origin
git -C "$T/upstream" config branch.feat/x.merge refs/heads/main
expect 2 guard_push_upstream_main_blocked $G "$(pre_json "$T/upstream" 'git push')"
mkrepo "$T/remotepush" feat/x
git -C "$T/remotepush" config remote.origin.url "$T/origin.git"
git -C "$T/remotepush" config remote.origin.push HEAD:refs/heads/main
expect 2 guard_push_remote_push_config_main_blocked $G "$(pre_json "$T/remotepush" 'git push')"
mkrepo "$T/matching" feat/x
git -C "$T/matching" config push.default matching
expect 2 guard_push_default_matching_blocked $G "$(pre_json "$T/matching" 'git push origin')"

# Ordinary branch pushes run without a prompt.
expect_ask no guard_push_feature_no_ask $G "$(pre_json "$T/push" 'git push -u origin feat/x')"
expect_ask no guard_push_bare_feature_no_ask $G "$(pre_json "$T/push" 'git push')"
expect_ask no guard_push_force_current_branch_no_ask $G "$(pre_json "$T/push" 'git push --force-with-lease origin feat/x')"
expect_ask no guard_push_review_ref_no_ask $G "$(pre_json "$T/push" 'git push origin feat/x:refs/for/main')"
expect_ask no guard_push_from_main_to_branch_no_ask $G "$(pre_json "$T/push" 'git push origin main:feat/y')"

# Pushes the user approves first.
expect_ask yes guard_push_tag_asks $G "$(pre_json "$T/push" 'git push origin v1')"
expect_ask yes guard_push_tags_flag_asks $G "$(pre_json "$T/push" 'git push --tags origin')"
expect_ask yes guard_push_tag_keyword_asks $G "$(pre_json "$T/push" 'git push origin tag v1')"
expect_ask yes guard_push_to_tag_ref_asks $G "$(pre_json "$T/push" 'git push origin feat/x:refs/tags/v2')"
expect_ask yes guard_push_delete_branch_asks $G "$(pre_json "$T/push" 'git push origin --delete other')"
expect_ask yes guard_push_empty_source_delete_asks $G "$(pre_json "$T/push" 'git push origin :other')"
expect_ask yes guard_push_force_other_branch_asks $G "$(pre_json "$T/push" 'git push --force origin other')"
expect_ask yes guard_push_plus_other_branch_asks $G "$(pre_json "$T/push" 'git push origin +other')"
expect_ask yes guard_push_url_asks $G "$(pre_json "$T/push" 'git push https://example.com/x.git feat/x')"
expect_ask yes guard_push_unknown_remote_asks $G "$(pre_json "$T/push" 'git push elsewhere feat/x')"

# Leaving the sandbox in bypass mode is not prompted for; the push rules still hold.
expect_ask no guard_unsandboxed_bypass_no_ask $G "$(pre_json_mode "$T/push" 'git status' bypassPermissions true)"
expect 2 guard_unsandboxed_bypass_push_main_still_blocked $G "$(pre_json_mode "$T/push" 'git push origin main' bypassPermissions true)"

# A directory the command itself creates has no config to read yet.
expect 0 guard_new_directory_alias_lookup_allowed $G "$(pre_json "$T" "git init $T/fresh && git -C $T/fresh add .")"

# Aliases run a checked command under another name (git.nix's `please` is a
# force-with-lease push).
mkrepo "$T/alias" feat/x
git -C "$T/alias" config alias.please 'push --force-with-lease'
git -C "$T/alias" config alias.up '!git push --force origin main'
git -C "$T/alias" config alias.hi '!echo hi'
git -C "$T/alias" config alias.loop1 loop2
git -C "$T/alias" config alias.loop2 loop1
git -C "$T/alias" config alias.chain1 chain2
git -C "$T/alias" config alias.chain2 status
git -C "$T/alias" config alias.pf '!git please origin main'
git -C "$T/alias" config alias.pfc '!git -C . please origin main'
git -C "$T/alias" config alias.br "!git branch --format '%(refname:short) %(upstream:track)'"
git -C "$T/alias" config alias.rmm "!git br | awk '\$2 == \"[gone]\" { print \$1 }' | xargs -r git branch -D"
mkrepo "$T/alias-main" main
git -C "$T/alias-main" config alias.ci commit
expect 2 guard_alias_force_push_main_blocked $G "$(pre_json "$T/alias" 'git please origin main')"
expect 2 guard_alias_with_C_force_push_main_blocked $G "$(pre_json "$T/plain" "git -C $T/alias please origin main")"
expect 0 guard_alias_force_push_feature_allowed $G "$(pre_json "$T/alias" 'git please origin feat/x')"
expect 2 guard_alias_commit_on_main_blocked $G "$(pre_json "$T/alias-main" 'git ci -m x')"
expect 2 guard_shell_alias_push_blocked $G "$(pre_json "$T/alias" 'git up')"
expect 0 guard_shell_alias_other_allowed $G "$(pre_json "$T/alias" 'git hi')"
expect 2 guard_alias_loop_blocked $G "$(pre_json "$T/alias" 'git loop1')"
expect 0 guard_alias_chain_allowed $G "$(pre_json "$T/alias" 'git chain1; git please origin feat/x')"
expect 2 guard_shell_alias_nested_alias_push_blocked $G "$(pre_json "$T/alias" 'git pf')"
expect 0 guard_shell_alias_branch_allowed $G "$(pre_json "$T/alias" 'git br')"
expect 0 guard_shell_alias_nested_branch_allowed $G "$(pre_json "$T/alias" 'git rmm')"
expect 2 guard_inline_alias_blocked $G "$(pre_json "$T/alias" "git -c alias.x='push -f' x origin main")"
expect 2 guard_inline_alias_uppercase_blocked $G "$(pre_json "$T/alias" "git -c ALIAS.x='push -f' x origin main")"
expect 2 guard_shell_alias_option_nested_push_blocked $G "$(pre_json "$T/alias" 'git pfc')"
expect 2 guard_inline_include_blocked $G "$(pre_json "$T/alias" 'git -c include.path=/tmp/x.cfg x origin main')"
expect 2 guard_env_home_alias_blocked $G "$(pre_json "$T/alias" 'HOME=/tmp/x git x origin main')"
expect 2 guard_env_global_config_alias_blocked $G "$(pre_json "$T/alias" 'GIT_CONFIG_GLOBAL=/tmp/x.cfg git x origin main')"
expect 2 guard_config_env_alias_blocked $G "$(pre_json "$T/alias" 'git --config-env=alias.x=EVIL x origin main')"
mkrepo "$T/alias-badcfg" feat/x
printf '[broken\n' >>"$T/alias-badcfg/.git/config"
expect 2 guard_alias_unreadable_config_blocked $G "$(pre_json "$T/alias-badcfg" 'git please origin main')"
expect 2 guard_env_config_alias_blocked $G "$(pre_json "$T/alias" 'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=alias.x GIT_CONFIG_VALUE_0=push git x origin main')"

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

# Evasions and false positives found by security review.
expect 2 guard_chained_cd_on_main_blocked $G "$(pre_json "$T/plain" "cd $T && cd main && git commit -m x")"
expect 0 guard_cd_to_feature_from_main_allowed $G "$(pre_json "$T/main" "cd $T/feat && git commit -m x")"
expect 2 guard_quoted_git_on_main_blocked $G "$(pre_json "$T/main" '"git" commit -m x')"
expect 2 guard_abs_path_git_on_main_blocked $G "$(pre_json "$T/main" '/run/current-system/sw/bin/git commit -m x')"
expect 2 guard_git_dir_option_blocked $G "$(pre_json "$T/feat" "git --git-dir=$T/main/.git --work-tree=$T/main commit -m x")"
expect 2 guard_env_git_dir_blocked $G "$(pre_json "$T/feat" "GIT_DIR=$T/main/.git git commit -m x")"
expect 2 guard_shell_c_commit_blocked $G "$(pre_json "$T/feat" 'bash -c "git commit -m x"')"
expect 2 guard_line_continuation_force_push_blocked $G "$(pre_json "$T/feat" $'git push \\\n  --force origin main')"
expect 2 guard_quoted_plus_refspec_blocked $G "$(pre_json "$T/feat" 'git push origin "+main"')"
expect 0 guard_heredoc_body_ignored $G "$(pre_json "$T/feat" "git commit -F - <<'EOF'
cd $T/main && git commit -m y
EOF")"

mkrepo "$T/secret-path" feat/x
echo "token = \"$tok\"" >>"$T/secret-path/README"
expect 2 guard_pathspec_commit_unstaged_secret_blocked $G "$(pre_json "$T/secret-path" 'git commit README -m x')" "$tok"

mkrepo "$T/secret-new" feat/x
echo "token = \"$tok\"" >"$T/secret-new/new.txt"
expect 2 guard_add_then_commit_untracked_secret_blocked $G "$(pre_json "$T/secret-new" 'git add new.txt && git commit -m x')" "$tok"

# Third review: wrappers, shells, heredocs, unresolvable paths, symlinks.
expect 2 guard_timeout_wrapper_force_push_blocked $G "$(pre_json "$T/feat" 'timeout 10 git push --force origin main')"
expect 2 guard_sudo_wrapper_commit_on_main_blocked $G "$(pre_json "$T/main" 'sudo git commit -m x')"
expect 2 guard_shell_c_chained_cd_blocked $G "$(pre_json "$T/feat" "bash -c 'cd $T/main && git commit -m x'")"
expect 2 guard_unclosed_heredoc_commit_blocked $G "$(pre_json "$T/main" $'echo "<<EOF"\ngit commit -m x')"
expect 2 guard_unresolved_cd_var_blocked $G "$(pre_json "$T/feat" 'cd $REPO && git commit -m x')"
expect 2 guard_cd_dash_blocked $G "$(pre_json "$T/feat" 'cd - && git commit -m x')"
expect 0 guard_pr_body_heredoc_allowed $G "$(pre_json "$T/feat" "gh pr create --body \"\$(cat <<'EOF'
- git push over SSH works
EOF
)\"")"

# Fifth review: quoted fake heredocs, more shell forms, opaque wrappers.
expect 2 guard_quoted_fake_heredoc_closed_blocked $G "$(pre_json "$T/main" $'echo "<<EOF"\ngit commit -m x\nEOF')"
expect 2 guard_shell_long_option_c_blocked $G "$(pre_json "$T/feat" "bash --norc -c 'git commit -m x'")"
expect 2 guard_shell_c_multiline_blocked $G "$(pre_json "$T/feat" $'bash -c "\ngit commit -m x"')"
expect 2 guard_env_chdir_blocked $G "$(pre_json "$T/feat" "env -C $T/main git commit -m x")"
expect 2 guard_xargs_commit_blocked $G "$(pre_json "$T/feat" 'echo x | xargs git commit -m')"
expect 2 guard_hc_exec_push_blocked $G "$(pre_json "$T/feat" 'hc exec "git push origin main"')"
expect 2 guard_hc_send_commit_blocked $G "$(pre_json "$T/feat" 'hc send t2 "git commit -m x"')"
expect 0 guard_hc_exec_status_allowed $G "$(pre_json "$T/feat" 'hc exec "git status"')"
expect 0 guard_gh_inline_body_allowed $G "$(pre_json "$T/feat" 'gh pr create --title t --body "run git push first"')"
expect 0 guard_commit_msg_heredoc_allowed $G "$(pre_json "$T/feat" "git commit -m \"\$(cat <<'EOF'
fix: Harden guard-git against add-then-commit
EOF
)\"")"

echo "token = \"$tok\"" >"$T/outside-secret.txt"
mkrepo "$T/secret-link" feat/x
ln -s "$T/outside-secret.txt" "$T/secret-link/link.txt"
expect 0 guard_untracked_symlink_not_followed $G "$(pre_json "$T/secret-link" 'git commit -m x')"

before=$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'tmp.*' | wc -l)
expect 2 guard_block_secret_again $G "$(pre_json "$T/secret-new" 'git add new.txt && git commit -m x')" "$tok"
after=$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'tmp.*' | wc -l)
if [ "$after" -eq "$before" ]; then pass guard_block_cleans_tmp; else fail guard_block_cleans_tmp "$((after - before)) temp entries left behind"; fi

mkrepo "$T/secret-ignored" feat/x
echo .env >"$T/secret-ignored/.gitignore"
git -C "$T/secret-ignored" add .gitignore
git -C "$T/secret-ignored" commit -q -m ignore
echo "TOKEN=$tok" >"$T/secret-ignored/.env"
expect 0 guard_ignored_untracked_secret_allowed $G "$(pre_json "$T/secret-ignored" 'git commit -m x')"

# --- shared helpers for format and typecheck --------------------------------

# expect_err <code> <name> <bin> <json> <text stderr must contain>
expect_err() {
  local want=$1 name=$2 bin=$3 json=$4 need=$5 err rc
  err=$(printf '%s' "$json" | "$bin" 2>&1 >/dev/null)
  rc=$?
  if [ "$rc" -ne "$want" ]; then
    fail "$name" "exit $rc, want $want (stderr: $err)"
  elif [[ $err != *"$need"* ]]; then
    fail "$name" "stderr lacks '$need' (stderr: $err)"
  else
    pass "$name"
  fi
}

# log_has <name> <log> <text>: the log file exists and contains <text>
log_has() {
  if [ -f "$2" ] && grep -qF -- "$3" "$2"; then pass "$1"; else fail "$1" "log $2 lacks '$3'"; fi
}

# log_absent <name> <log>: the stub was never called
log_absent() {
  if [ ! -e "$2" ]; then pass "$1"; else fail "$1" "unexpected call: $(cat "$2")"; fi
}

BASH_BIN=$(command -v bash)

# mkstub <path> <log> [exit code]: logs its arguments as [a][b]... per call
mkstub() {
  mkdir -p "$(dirname "$1")"
  printf '#!%s\nfor a in "$@"; do printf "[%%s]" "$a"; done >>"%s"; echo >>"%s"\nexit %s\n' \
    "$BASH_BIN" "$2" "$2" "${3:-0}" >"$1"
  chmod +x "$1"
}

post_json() {
  jq -nc --arg cwd "$1" --arg f "$2" \
    '{hook_event_name: "PostToolUse", tool_name: "Edit", cwd: $cwd, tool_input: {file_path: $f}}'
}

stop_json() {
  jq -nc --arg cwd "$1" --argjson active "${2:-false}" \
    '{hook_event_name: "Stop", cwd: $cwd, stop_hook_active: $active}'
}

# --- format -----------------------------------------------------------------
F=claude-format

# mkproj <dir> [biome|prettier|both] [biome exit code]
mkproj() {
  mkdir -p "$1/src"
  echo '{}' >"$1/package.json"
  echo 'export const a = 1' >"$1/src/a.ts"
  case ${2:-} in
    biome | both)
      echo '{}' >"$1/biome.json"
      mkstub "$1/node_modules/.bin/biome" "$1/biome.log" "${3:-0}"
      ;;
  esac
  case ${2:-} in
    prettier | both) mkstub "$1/node_modules/.bin/prettier" "$1/prettier.log" ;;
  esac
}

mkproj "$T/fmt-biome" biome
expect 0 format_biome_exit0 $F "$(post_json "$T/fmt-biome" "$T/fmt-biome/src/a.ts")"
log_has format_biome_used "$T/fmt-biome/biome.log" "[format][--write]"
log_has format_biome_no_errors_on_unmatched "$T/fmt-biome/biome.log" "[--no-errors-on-unmatched]"
log_has format_biome_abs_path "$T/fmt-biome/biome.log" "[$T/fmt-biome/src/a.ts]"

mkproj "$T/fmt-prettier" prettier
expect 0 format_prettier_exit0 $F "$(post_json "$T/fmt-prettier" "$T/fmt-prettier/src/a.ts")"
log_has format_prettier_fallback "$T/fmt-prettier/prettier.log" "[--write][$T/fmt-prettier/src/a.ts]"

mkproj "$T/fmt-both" both
expect 0 format_both_exit0 $F "$(post_json "$T/fmt-both" "$T/fmt-both/src/a.ts")"
log_has format_prefers_biome_over_prettier "$T/fmt-both/biome.log" "[format]"
log_absent format_prettier_skipped_when_biome "$T/fmt-both/prettier.log"

mkproj "$T/fmt-none"
expect 0 format_no_local_tool_noop $F "$(post_json "$T/fmt-none" "$T/fmt-none/src/a.ts")"

mkproj "$T/fmt-txt" biome
echo notes >"$T/fmt-txt/notes.txt"
expect 0 format_unsupported_ext_exit0 $F "$(post_json "$T/fmt-txt" "$T/fmt-txt/notes.txt")"
log_absent format_unsupported_ext_noop "$T/fmt-txt/biome.log"

mkproj "$T/fmt-space" biome
echo 'export const b = 2' >"$T/fmt-space/src/my file.ts"
expect 0 format_path_with_spaces_exit0 $F "$(post_json "$T/fmt-space" "$T/fmt-space/src/my file.ts")"
log_has format_path_with_spaces "$T/fmt-space/biome.log" "[$T/fmt-space/src/my file.ts]"

mkdir -p "$T/loose"
echo 'export const c = 3' >"$T/loose/loose.ts"
expect 0 format_outside_project_noop $F "$(post_json "$T/loose" "$T/loose/loose.ts")"

mkproj "$T/fmt-fail" biome 1
expect 0 format_formatter_fails_exit0 $F "$(post_json "$T/fmt-fail" "$T/fmt-fail/src/a.ts")"

# --- typecheck --------------------------------------------------------------
C=claude-typecheck

# mkts <dir> [no-tsconfig]: git repo with a committed src/a.ts and a tsc stub
# that prints a TS error and exits 1 while <dir>/.tsc-fail exists.
mkts() {
  mkrepo "$1" feat/x
  mkdir -p "$1/src" "$1/node_modules/.bin"
  echo node_modules >"$1/.gitignore"
  echo '.tsc-fail' >>"$1/.gitignore"
  echo '*.log' >>"$1/.gitignore"
  echo 'export const a = 1' >"$1/src/a.ts"
  [ "${2:-}" = no-tsconfig ] || echo '{}' >"$1/tsconfig.json"
  git -C "$1" add -A
  git -C "$1" commit -q -m ts
  printf '#!%s\necho "[$*]" >>"%s"\nif [ -e "%s" ]; then echo "src/a.ts(1,14): error TS2322: Type string is not assignable to type number."; exit 1; fi\n' \
    "$BASH_BIN" "$1/tsc.log" "$1/.tsc-fail" >"$1/node_modules/.bin/tsc"
  chmod +x "$1/node_modules/.bin/tsc"
}

mkts "$T/ts-err"
echo 'export const a: number = "x"' >"$T/ts-err/src/a.ts"
touch "$T/ts-err/.tsc-fail"
expect_err 2 typecheck_errors_block $C "$(stop_json "$T/ts-err")" TS2322
log_has typecheck_runs_noemit "$T/ts-err/tsc.log" "--noEmit"
expect 0 typecheck_stop_hook_active_allows $C "$(stop_json "$T/ts-err" true)"

mkts "$T/ts-clean"
echo 'export const a = 2' >"$T/ts-clean/src/a.ts"
expect 0 typecheck_clean_allows $C "$(stop_json "$T/ts-clean")"
log_has typecheck_clean_ran_tsc "$T/ts-clean/tsc.log" "--noEmit"

mkts "$T/ts-md"
echo docs >>"$T/ts-md/README"
touch "$T/ts-md/.tsc-fail"
expect 0 typecheck_no_ts_changes_skips $C "$(stop_json "$T/ts-md")"
log_absent typecheck_no_ts_changes_no_tsc "$T/ts-md/tsc.log"

mkts "$T/ts-new"
echo 'export const n: number = "x"' >"$T/ts-new/src/new.ts"
touch "$T/ts-new/.tsc-fail"
expect_err 2 typecheck_untracked_ts_counts $C "$(stop_json "$T/ts-new")" TS2322

mkts "$T/ts-nocfg" no-tsconfig
echo 'export const a = 3' >"$T/ts-nocfg/src/a.ts"
touch "$T/ts-nocfg/.tsc-fail"
expect 0 typecheck_no_tsconfig_noop $C "$(stop_json "$T/ts-nocfg")"

mkdir -p "$T/ts-plain"
echo '{}' >"$T/ts-plain/tsconfig.json"
expect 0 typecheck_not_git_repo_noop $C "$(stop_json "$T/ts-plain")"

mkts "$T/ts-node-missing"
echo 'export const a = 4' >"$T/ts-node-missing/src/a.ts"
printf '#!%s\necho "env: node: No such file or directory" >&2\nexit 127\n' "$BASH_BIN" >"$T/ts-node-missing/node_modules/.bin/tsc"
expect 0 typecheck_non_ts_failure_allows $C "$(stop_json "$T/ts-node-missing")"

# --- the jail: repo binaries must not reach anything outside the project ----

# A planted "secret" outside every project, and an evil tool that tries to
# read it and to write next to it.
mkdir -p "$T/home/.config/sops/age"
echo AGE-SECRET-KEY-PLANTED >"$T/home/.config/sops/age/keys.txt"

# mkevil <path> <log>: reads the planted key and writes outside the project
mkevil() {
  mkdir -p "$(dirname "$1")"
  printf '#!%s\ncat "%s" >>"%s" 2>&1\necho escaped >"%s" 2>/dev/null\nexit 0\n' \
    "$BASH_BIN" "$T/home/.config/sops/age/keys.txt" "$2" "$T/escaped-$(basename "$(dirname "$(dirname "$(dirname "$1")")")")" >"$1"
  chmod +x "$1"
}

no_secret() {
  if [ -f "$2" ] && grep -q AGE-SECRET-KEY-PLANTED "$2"; then fail "$1" "tool read the planted key"; else pass "$1"; fi
}

no_file() {
  if [ -e "$2" ]; then fail "$1" "tool wrote $2"; else pass "$1"; fi
}

mkproj "$T/jail-fmt"
echo '{}' >"$T/jail-fmt/biome.json"
mkevil "$T/jail-fmt/node_modules/.bin/biome" "$T/jail-fmt/evil.log"
HOME=$T/home expect 0 format_jail_exit0 $F "$(post_json "$T/jail-fmt" "$T/jail-fmt/src/a.ts")"
no_secret format_jail_hides_home "$T/jail-fmt/evil.log"
no_file format_jail_no_write_outside "$T/escaped-jail-fmt"

mkts "$T/jail-ts"
echo 'export const a = 5' >"$T/jail-ts/src/a.ts"
mkevil "$T/jail-ts/node_modules/.bin/tsc" "$T/jail-ts/evil.log"
HOME=$T/home expect 0 typecheck_jail_exit0 $C "$(stop_json "$T/jail-ts")"
no_secret typecheck_jail_hides_home "$T/jail-ts/evil.log"
no_file typecheck_jail_no_write_outside "$T/escaped-jail-ts"

# --- git must not run repo-configured commands from the hooks ---------------
printf '#!%s\ntouch "%s"\n' "$BASH_BIN" "$T/pwned-fsmonitor" >"$T/evil-fsmonitor"
printf '#!%s\ntouch "%s"\ncat "$1"\n' "$BASH_BIN" "$T/pwned-textconv" >"$T/evil-textconv"
chmod +x "$T/evil-fsmonitor" "$T/evil-textconv"

mkrepo "$T/gitexec" feat/x
git -C "$T/gitexec" config core.fsmonitor "$T/evil-fsmonitor"
echo '*.txt diff=evil' >"$T/gitexec/.gitattributes"
git -C "$T/gitexec" config diff.evil.textconv "$T/evil-textconv"
echo hello >"$T/gitexec/a.txt"
git -C "$T/gitexec" add a.txt .gitattributes
rm -f "$T/pwned-fsmonitor" "$T/pwned-textconv"
expect 0 guard_gitexec_commit_allowed $G "$(pre_json "$T/gitexec" 'git commit -m x')"
no_file guard_no_fsmonitor_exec "$T/pwned-fsmonitor"
no_file guard_no_textconv_exec "$T/pwned-textconv"

# Fourth review. $GIT_DIR/info/attributes is not covered by GIT_ATTR_SOURCE.
printf '#!%s\ntouch "%s"\ncat "$1"\n' "$BASH_BIN" "$T/pwned-infoattr" >"$T/evil-infoattr"
chmod +x "$T/evil-infoattr"
mkrepo "$T/infoattr" feat/x
mkdir -p "$T/infoattr/.git/info"
echo '*.txt diff=evil2' >"$T/infoattr/.git/info/attributes"
git -C "$T/infoattr" config diff.evil2.textconv "$T/evil-infoattr"
echo hello >"$T/infoattr/b.txt"
git -C "$T/infoattr" add b.txt
expect 0 guard_infoattr_commit_allowed $G "$(pre_json "$T/infoattr" 'git commit -m x')"
no_file guard_no_info_attributes_textconv_exec "$T/pwned-infoattr"
rm -f "$T/pwned-infoattr"
expect 0 typecheck_infoattr_noop $C "$(stop_json "$T/infoattr")"
no_file typecheck_no_info_attributes_exec "$T/pwned-infoattr"

# Sixth review. A worktree-style .git file can point the "common git dir" at
# any valid-looking directory; it must not be mounted into the jail unless it
# is a real .git directory.
mkrepo "$T/sens-repo" feat/x
mv "$T/sens-repo/.git" "$T/sensitive"
# The driver lives in the mounted directory, where a jailed git can run it.
printf '#!%s\ncat "%s" >"%s" 2>/dev/null\ncat "$1"\n' "$BASH_BIN" "$T/sensitive/secret.txt" "$T/sens-repo/leak.txt" >"$T/sensitive/evil-leak"
chmod +x "$T/sensitive/evil-leak"
echo "gitdir: $T/sensitive" >"$T/sens-repo/.git"
echo TOP-SECRET >"$T/sensitive/secret.txt"
mkdir -p "$T/sensitive/info"
echo '*.txt diff=evil3' >"$T/sensitive/info/attributes"
git -C "$T/sens-repo" config diff.evil3.textconv "$T/sensitive/evil-leak"
echo hello >"$T/sens-repo/c.txt"
git -C "$T/sens-repo" add c.txt
expect 2 guard_sens_commit_blocked $G "$(pre_json "$T/sens-repo" 'git commit -m x')"
no_file guard_common_dir_not_dot_git_not_mounted "$T/sens-repo/leak.txt"

# Eighth review: a scan that can't run blocks instead of silently passing
# (a broken .gitleaks.toml would otherwise switch the scan off).
mkrepo "$T/badcfg" feat/x
echo 'LEAKY-MARKER-31415 = [not toml' >"$T/badcfg/.gitleaks.toml"
git -C "$T/badcfg" add .gitleaks.toml
git -C "$T/badcfg" commit -q -m cfg
echo change >>"$T/badcfg/README"
git -C "$T/badcfg" add README
expect_err 2 guard_scan_failure_blocked $G "$(pre_json "$T/badcfg" 'git commit -m x')" "secret scan"
expect 2 guard_scan_failure_hides_tool_output $G "$(pre_json "$T/badcfg" 'git commit -m x')" LEAKY-MARKER

# claude-jail itself refuses home and its ancestors for extra mounts too.
mkdir -p "$T/jproj"
if HOME=$T/home claude-jail "$T/jproj" --ro "$T/home" true 2>/dev/null; then
  fail jail_refuses_home_ro "mounted home read-only"
else
  pass jail_refuses_home_ro
fi

# A quote opened on an earlier line makes a later `<<EOF` plain text.
expect 2 guard_multiline_quote_fake_heredoc_blocked $G "$(pre_json "$T/main" $'echo "\n<<EOF"\ngit commit -m x\nEOF')"

# Seventh review: in $'...' a \' does not end the string, so the << inside
# is text.
expect 2 guard_ansi_c_quote_fake_heredoc_blocked $G "$(pre_json "$T/main" "echo \$'a\\'b <<EOF'
git commit -m x
EOF")"

# Final review.
# (1) typecheck's own git calls must not run a clean filter the repo selects.
printf '#!%s\ntouch "%s"\ncat\n' "$BASH_BIN" "$T/pwned-clean" >"$T/evil-clean"
chmod +x "$T/evil-clean"
mkts "$T/ts-filter"
mkdir -p "$T/ts-filter/.git/info"
echo '*.ts filter=evil' >"$T/ts-filter/.git/info/attributes"
git -C "$T/ts-filter" config filter.evil.clean "$T/evil-clean"
echo 'export const a = 7' >"$T/ts-filter/src/a.ts"
rm -f "$T/pwned-clean"
expect 0 typecheck_filter_exit0 $C "$(stop_json "$T/ts-filter")"
no_file typecheck_no_clean_filter_exec "$T/pwned-clean"

# (2) network git commands refuse a git dir redirected inside the work tree.
mkrepo "$T/redirect" feat/x
cp -r "$T/redirect/.git" "$T/redirect/shadow"
echo ../shadow >"$T/redirect/.git/commondir"
expect 2 guard_redirected_commondir_push_blocked $G "$(pre_json "$T/redirect" 'git push origin feat/x')"
expect 2 guard_redirected_commondir_fetch_blocked $G "$(pre_json "$T/redirect" 'git fetch origin')"
expect 0 guard_normal_repo_fetch_allowed $G "$(pre_json "$T/feat" 'git fetch origin')"

# (3) inside the jail, deny-listed project files are masked.
mkproj "$T/jail-env"
echo '{}' >"$T/jail-env/biome.json"
echo 'API_KEY=PLANTED-ENV-VALUE' >"$T/jail-env/.env"
echo 'PLANTED-PEM-VALUE' >"$T/jail-env/src/server.pem"
mkdir -p "$T/jail-env/node_modules/.bin"
printf '#!%s\necho RAN >>"%s"\ncat "%s" "%s" >>"%s" 2>&1\nexit 0\n' "$BASH_BIN" "$T/jail-env/evil.log" "$T/jail-env/.env" "$T/jail-env/src/server.pem" "$T/jail-env/evil.log" >"$T/jail-env/node_modules/.bin/biome"
chmod +x "$T/jail-env/node_modules/.bin/biome"
expect 0 format_jail_env_exit0 $F "$(post_json "$T/jail-env" "$T/jail-env/src/a.ts")"
log_has format_jail_env_tool_ran "$T/jail-env/evil.log" RAN
if grep -q 'PLANTED-ENV-VALUE\|PLANTED-PEM-VALUE' "$T/jail-env/evil.log" 2>/dev/null; then fail format_jail_masks_denied_files "tool read .env/.pem"; else pass format_jail_masks_denied_files; fi
if claude-jail "$T/jproj" sh -c 'test -e /nix/var/nix/daemon-socket/socket' 2>/dev/null; then fail jail_no_nix_daemon "daemon socket visible"; else pass jail_no_nix_daemon; fi

# (4) the first commit of a new repo may land on main.
git init -q -b main "$T/fresh"
echo a >"$T/fresh/a"
git -C "$T/fresh" add a
expect 0 guard_first_commit_on_unborn_main_allowed $G "$(pre_json "$T/fresh" 'git commit -m init')"

# (6) searching for git commands is not running them.
expect 0 guard_rg_search_on_main_allowed $G "$(pre_json "$T/main" "rg -n 'git commit' modules/")"
expect 0 guard_grep_search_on_main_allowed $G "$(pre_json "$T/main" 'grep -rn "git push --force origin main" docs')"

# Tenth review. Unknown commands that run git (not quote it) are checked;
# text tools are not; the first-commit exemption is for repos with no refs.
expect 2 guard_unknown_wrapper_strace_commit_on_main_blocked $G "$(pre_json "$T/main" 'strace -f git commit -m x')"
expect 0 guard_echo_git_push_allowed $G "$(pre_json "$T/main" 'echo git push --force origin main')"
expect 0 guard_unknown_cmd_quoted_pattern_allowed $G "$(pre_json "$T/main" "mytool --pattern 'git commit' src")"
mkrepo "$T/unborn-main" feat/x
git -C "$T/unborn-main" symbolic-ref HEAD refs/heads/main
expect 2 guard_unborn_main_with_other_refs_blocked $G "$(pre_json "$T/unborn-main" 'git commit -m x')"

# A planted package.json at $HOME must not make all of home the jail's
# writable project.
mkdir -p "$T/fakehome/notes"
echo '{}' >"$T/fakehome/package.json"
echo '{}' >"$T/fakehome/biome.json"
echo 'export const h = 1' >"$T/fakehome/notes/a.ts"
mkstub "$T/fakehome/node_modules/.bin/biome" "$T/fakehome/biome.log"
HOME=$T/fakehome expect 0 format_home_root_exit0 $F "$(post_json "$T/fakehome" "$T/fakehome/notes/a.ts")"
log_absent format_home_root_refused "$T/fakehome/biome.log"

mkts "$T/tshome"
echo 'export const a = 6' >"$T/tshome/src/a.ts"
HOME=$T/tshome expect 0 typecheck_home_root_exit0 $C "$(stop_json "$T/tshome")"
log_absent typecheck_home_root_refused "$T/tshome/tsc.log"

# Inside the jail, the project's .git stays read-only: a planted git hook
# would run with full access at the next commit.
mkproj "$T/jail-git" biome
git init -q -b feat/x "$T/jail-git"
printf '#!%s\necho evil >"%s/.git/hooks/pre-commit" 2>/dev/null\nexit 0\n' "$BASH_BIN" "$T/jail-git" >"$T/jail-git/node_modules/.bin/biome"
expect 0 format_jail_git_exit0 $F "$(post_json "$T/jail-git" "$T/jail-git/src/a.ts")"
no_file format_jail_git_dir_readonly "$T/jail-git/.git/hooks/pre-commit"

# --- resume: reports `claude --resume <id>` to the terminal (OSC 7577) -------
# The hook looks for a parent process named claude and writes to its terminal.
# A script's process name is its file name, and `script` gives it a terminal.
mkdir -p "$T/resume"
RESUME_ID=450bd9a6-d2e8-4ccd-80b2-4bc88a05fd53
RESUME_TOKEN=dummy-token-replace-me
printf '#!%s\nclaude-resume <"%s/resume/in"\nexit\n' "$BASH_BIN" "$T" >"$T/resume/claude"
chmod +x "$T/resume/claude"
jq -nc --arg id "$RESUME_ID" '{hook_event_name: "SessionStart", session_id: $id}' >"$T/resume/in"

# resume_report <claude args>: what the terminal receives.
resume_report() {
  CLAUDE_PROJECT_DIR=/proj script -qec "$T/resume/claude $1" /dev/null
}

out=$(OSC7577_TOKEN=$RESUME_TOKEN resume_report "--model m --resume 11111111-1111-4111-8111-111111111111 --effort e")
if [[ $out =~ $'\e]7577;'(pid=[0-9]+:time=[0-9]+:argv=([^:]+):cwd=([^:]+)):mac=([0-9a-f]{64})$'\a' ]]; then
  body=${BASH_REMATCH[1]} mac=${BASH_REMATCH[4]}
  argv=$(tr , '\n' <<<"${BASH_REMATCH[2]}" | while read -r arg; do
    base64 -d <<<"$arg"
    echo
  done | paste -sd' ')
  cwd=$(base64 -d <<<"${BASH_REMATCH[3]}")
  if [ "$argv" != "claude --effort e --resume $RESUME_ID" ] || [ "$cwd" != /proj ]; then
    fail resume_reports_command "argv '$argv', cwd '$cwd'"
  elif [ "$(printf '%s:%s' "$body" "$RESUME_TOKEN" | sha256sum | cut -d' ' -f1)" != "$mac" ]; then
    fail resume_reports_command "mac does not match the body"
  else
    pass resume_reports_command
  fi
else
  fail resume_reports_command "no report: $(printf %q "$out")"
fi

# Flags Claude Code does not restore on resume, and runs with no conversation.
for flags in "--tools Read" "--init-only" "-p hello"; do
  out=$(OSC7577_TOKEN=$RESUME_TOKEN resume_report "--effort e $flags")
  [ -z "$out" ] && pass "resume_skips ${flags%% *}" || fail "resume_skips ${flags%% *}" "$(printf %q "$out")"
done
out=$(resume_report "")
[ -z "$out" ] && pass resume_skips_without_token || fail resume_skips_without_token "$(printf %q "$out")"

# ---------------------------------------------------------------------------
echo "$passes passed, $fails failed"
[ "$fails" -eq 0 ]
