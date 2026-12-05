# PostToolUse hook for Edit|Write: formats the edited file with the project's
# own Biome, or Prettier in older projects. Never a global binary and never
# npx/bunx, which can fetch the latest version from npm. The tool runs in
# claude-jail because sandboxed commands can rewrite node_modules/.bin. Always
# exits 0: a formatter failure must not interrupt Claude.

input=$(cat)
file=$(jq -r '.tool_input.file_path // empty' <<<"$input" 2>/dev/null) || exit 0
cwd=$(jq -r '.cwd // empty' <<<"$input" 2>/dev/null) || exit 0
[ -n "$file" ] || exit 0
[[ $file == /* ]] || file=$cwd/$file
[ -f "$file" ] || exit 0

case ${file##*.} in
  ts | tsx | mts | cts | js | jsx | mjs | cjs | json | jsonc | css) biome_ok=1 ;;
  md | yaml | yml) biome_ok=0 ;;
  *) exit 0 ;;
esac

# Project root: the nearest ancestor holding a package.json.
root=$(dirname "$file")
while [ ! -f "$root/package.json" ]; do
  [ "$root" = / ] && exit 0
  root=$(dirname "$root")
done

bin=$root/node_modules/.bin
if [ "$biome_ok" -eq 1 ] && { [ -f "$root/biome.json" ] || [ -f "$root/biome.jsonc" ]; } && [ -x "$bin/biome" ]; then
  claude-jail "$root" "$bin/biome" format --write --no-errors-on-unmatched "$file" >/dev/null 2>&1 || true
elif [ -x "$bin/prettier" ]; then
  claude-jail "$root" "$bin/prettier" --write "$file" >/dev/null 2>&1 || true
fi
exit 0
