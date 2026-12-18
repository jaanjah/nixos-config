# Runs the repo's own hook of the same name. Installed under every client-side
# hook name in the agent hooks directory, which core.hooksPath makes git use
# instead of <repo>/.git/hooks. A repo that sets core.hooksPath itself (husky,
# git-hooks.nix) wins over the global setting, so agent sessions also pin it
# through GIT_CONFIG_COUNT in their environment.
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
name=$(basename "$0")
common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || exit 0
hook="$common/hooks/$name"
[ -f "$hook" ] && [ -x "$hook" ] || exit 0
exec "$hook" "$@"
