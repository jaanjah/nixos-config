#!/usr/bin/env bash
# Tests for the agent git hooks. The agent-git-hooks flake check runs this
# with git and jq on PATH, HOOKS set to the hooks directory and HOME pointing
# at a throwaway directory.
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

git config --global core.hooksPath "$HOOKS"
git init -q -b main "$T/repo"
cd "$T/repo" || exit 1

# commit <message>: commit an empty change and print the message.
commit() {
  git commit -q --allow-empty -m "$1" && git log -1 --format=%B
}

# A fake Claude transcript: a synthetic message after the real one.
mkdir -p "$HOME/.claude/projects/-x"
{
  echo '{"type":"assistant","message":{"model":"claude-opus-5-5"}}'
  echo '{"type":"user","message":{"content":"hi"}}'
  echo '{"type":"assistant","message":{"model":"claude-sonnet-5-5"}}'
  echo '{"type":"assistant","message":{"model":"<synthetic>"}}'
} >"$HOME/.claude/projects/-x/sid-1.jsonl"

# A fake Codex rollout: the last turn_context wins.
mkdir -p "$HOME/.codex/sessions/2026/12/18"
{
  echo '{"type":"turn_context","payload":{"model":"gpt-5.4","effort":"low"}}'
  echo '{"type":"event_msg","payload":{}}'
  echo '{"type":"turn_context","payload":{"model":"gpt-5.5","effort":"xhigh"}}'
} >"$HOME/.codex/sessions/2026/12/18/rollout-2026-12-18T10-00-00-tid-1.jsonl"

msg=$(commit "feat: Plain")
check "no agent env: no trailers" '! grep -q "^Agent-" <<<"$msg"'

msg=$(CLAUDECODE=1 CLAUDE_CODE_SESSION_ID=sid-1 CLAUDE_EFFORT=high commit "feat: Claude")
check "claude: model from the last real assistant message" 'grep -qx "Agent-Model: claude-sonnet-5-5" <<<"$msg"'
check "claude: effort from CLAUDE_EFFORT" 'grep -qx "Agent-Effort: high" <<<"$msg"'

msg=$(CLAUDECODE=1 CLAUDE_CODE_SESSION_ID=sid-1 commit "feat: Claude without effort")
check "claude: missing effort is n/a" 'grep -qx "Agent-Effort: n/a" <<<"$msg"'

msg=$(CLAUDECODE=1 CLAUDE_CODE_SESSION_ID=missing CLAUDE_EFFORT=max commit "feat: Claude without transcript")
check "claude: missing transcript is unknown" 'grep -qx "Agent-Model: unknown" <<<"$msg"'

msg=$(CODEX_THREAD_ID=tid-1 commit "feat: Codex")
check "codex: model from the last turn_context" 'grep -qx "Agent-Model: gpt-5.5" <<<"$msg"'
check "codex: effort from the last turn_context" 'grep -qx "Agent-Effort: xhigh" <<<"$msg"'

msg=$(CLAUDECODE=1 CLAUDE_CODE_SESSION_ID=sid-1 CLAUDE_EFFORT=high commit "feat: Trailers

Co-Authored-By: Someone <a@example.com>")
check "existing trailers are kept" 'grep -qx "Co-Authored-By: Someone <a@example.com>" <<<"$msg"'
check "trailers join the existing block" '[ "$(grep -c "^$" <<<"$msg")" -le 2 ]'

# The repo's own hooks still run through core.hooksPath.
mkdir -p .git/hooks
printf '#!/bin/sh\nprintf %%s "${PREK_HOME:-default}" >"%s/pre-commit-ran"\n' "$T" >.git/hooks/pre-commit
printf '#!/bin/sh\ngrep -q blocked "$1" && exit 1\nexit 0\n' >.git/hooks/commit-msg
chmod +x .git/hooks/pre-commit .git/hooks/commit-msg
commit "chore: Hooks" >/dev/null
check "repo pre-commit hook still runs" '[ -e "$T/pre-commit-ran" ]'
check "outside the sandbox prek keeps its default home" '[ "$(cat "$T/pre-commit-ran")" = default ]'
# As in the sandbox: the default home is read-only.
chmod a-w "$HOME/.cache/prek"
PREK_HOME=/planted commit "chore: Sandboxed hooks" >/dev/null
check "in the sandbox prek gets the agent home" '[ "$(cat "$T/pre-commit-ran")" = "$HOME/.cache/prek-agent" ]'
chmod u+w "$HOME/.cache/prek"

# A repo's own core.hooksPath loses to the one pinned in the environment.
git config core.hooksPath .git/hooks
msg=$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$HOOKS" \
  CLAUDECODE=1 CLAUDE_CODE_SESSION_ID=sid-1 CLAUDE_EFFORT=high commit "feat: Pinned")
check "pinned hooksPath beats the repo's" 'grep -qx "Agent-Model: claude-sonnet-5-5" <<<"$msg"'
git config --unset core.hooksPath
check "repo commit-msg hook can still reject" '! git commit -q --allow-empty -m "chore: blocked" 2>/dev/null'

echo "$passes passed, $fails failed"
[ "$fails" -eq 0 ]
