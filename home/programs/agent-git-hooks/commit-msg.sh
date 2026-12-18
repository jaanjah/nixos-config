# commit-msg hook for agent sessions: adds Agent-Model and Agent-Effort
# trailers, then runs the repo's own commit-msg hook. Outside an agent session
# (neither CODEX_THREAD_ID nor CLAUDECODE is set) it adds nothing.
#
# Codex sets CODEX_THREAD_ID; the session's rollout file has a turn_context
# record per turn with the model and effort in use.
# Claude Code sets CLAUDECODE, CLAUDE_CODE_SESSION_ID and CLAUDE_EFFORT (only
# for models that take an effort); the model comes from the last assistant
# message of the session transcript. A subagent on another model is still
# stamped with the main session's model.
file=$1
model=""
effort=""
agent=""

if [ -n "${CODEX_THREAD_ID:-}" ]; then
  agent=codex
  rollout=$(find "${CODEX_HOME:-$HOME/.codex}/sessions" -name "*-$CODEX_THREAD_ID.jsonl" -print -quit 2>/dev/null) || rollout=""
  if [ -n "$rollout" ]; then
    ctx=$(grep '"type":"turn_context"' "$rollout" 2>/dev/null | tail -n 1) || ctx=""
    if [ -n "$ctx" ]; then
      model=$(jq -r '.payload.model // empty' <<<"$ctx" 2>/dev/null) || model=""
      effort=$(jq -r '.payload.effort // empty' <<<"$ctx" 2>/dev/null) || effort=""
    fi
  fi
elif [ -n "${CLAUDECODE:-}" ]; then
  agent=claude
  effort=${CLAUDE_EFFORT:-}
  if [ -n "${CLAUDE_CODE_SESSION_ID:-}" ]; then
    transcript=$(find "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects" -name "$CLAUDE_CODE_SESSION_ID.jsonl" -print -quit 2>/dev/null) || transcript=""
    if [ -n "$transcript" ]; then
      model=$(grep '"type":"assistant"' "$transcript" 2>/dev/null |
        jq -r '.message.model // empty | select(. != "<synthetic>")' 2>/dev/null | tail -n 1) || model=""
    fi
  fi
fi

if [ -n "$agent" ]; then
  git interpret-trailers --in-place --if-exists replace \
    --trailer "Agent-Model: ${model:-unknown}" \
    --trailer "Agent-Effort: ${effort:-n/a}" \
    "$file"
fi

# prek (git-hooks.nix's hook runner) locks and caches under its home. The
# default one is read-only in Claude Code's sandbox, and letting the sandbox
# write it would let it plant hook environments your own commits then run. So
# inside the sandbox prek gets a home of its own, and outside it (a push or
# fetch, which the sandbox excludes) the default one, which sandboxed code
# can't have touched. An inherited PREK_HOME is not trusted either way.
unset PREK_HOME
if ! { mkdir -p "$HOME/.cache/prek" && [ -w "$HOME/.cache/prek" ]; } 2>/dev/null; then
  export PREK_HOME=$HOME/.cache/prek-agent
fi

# The repo's own hook gets the final message.
common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || exit 0
hook="$common/hooks/commit-msg"
[ -f "$hook" ] && [ -x "$hook" ] || exit 0
exec "$hook" "$@"
