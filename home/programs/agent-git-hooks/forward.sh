# Runs the repo's own hook of the same name. Installed under every client-side
# hook name in the agent hooks directory, which core.hooksPath makes git use
# instead of <repo>/.git/hooks. A repo that sets core.hooksPath itself (husky)
# wins over the global setting, so none of this runs there.
name=$(basename "$0")
common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || exit 0
hook="$common/hooks/$name"
[ -f "$hook" ] && [ -x "$hook" ] || exit 0
exec "$hook" "$@"
