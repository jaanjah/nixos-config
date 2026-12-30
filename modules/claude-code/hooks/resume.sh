# SessionStart hook: tells the terminal how to bring this session back
# (OSC 7577). herdr-core restarts a kept terminal's program from that after a
# reboot, a crash or a core stop; without it the pane comes back as a shell.
# https://www.superlogical.com/rex/docs/build/program-resume

[ -n "${OSC7577_TOKEN:-}" ] || exit 0
session=$(jq -r '.session_id // empty')
[[ $session =~ ^[0-9a-f-]{36}$ && ${CLAUDE_PROJECT_DIR:-} == /* ]] || exit 0

# The record belongs to the claude process, not to this hook: the terminal
# drops it when its owner exits. `.claude-wrapped` is the nixpkgs wrapper.
pid=$PPID
until [[ $(ps -o comm= -p "$pid") =~ ^\.?claude(-wrapped)?$ ]]; do
  pid=$(ps -o ppid= -p "$pid" | tr -d ' ')
  [ "${pid:-0}" -gt 1 ] || exit 0
done
tty=$(ps -o tty= -p "$pid" | tr -d ' ')
[ -w "/dev/$tty" ] || exit 0

# Claude Code restores a resumed session's model and permission mode itself,
# but not its effort, and the fish alias that sets it does not apply to a
# resume command. A run with any other argument is not reported: --tools,
# --settings and the like are not restored either, so the session would come
# back with more access than it had, and -p or --init-only have nothing to
# come back to.
# https://code.claude.com/docs/en/sessions
mapfile -d '' -t cmd <"/proc/$pid/cmdline"
# An npm install runs `node …/claude`: the arguments start after the name.
i=0
until [[ ${cmd[i]:-} =~ (^|/)claude$ ]]; do
  [ "$i" -lt "${#cmd[@]}" ] || exit 0
  i=$((i + 1))
done
argv=(claude)
for ((i++; i < ${#cmd[@]}; i++)); do
  case ${cmd[i]} in
    --effort)
      i=$((i + 1))
      argv+=(--effort "${cmd[i]:-}")
      ;;
    --effort=*) argv+=("${cmd[i]}") ;;
    --model | --resume | -r) [[ ${cmd[i + 1]:--} == -* ]] || i=$((i + 1)) ;;
    --model=* | --resume=* | --continue | -c) ;;
    *) exit 0 ;;
  esac
done
argv+=(--resume "$session")

b64() {
  printf %s "$1" | base64 -w0
}
args=$(for arg in "${argv[@]}"; do
  b64 "$arg"
  echo
done | paste -sd,)
body="pid=$pid:time=$(date +%s):argv=$args:cwd=$(b64 "$CLAUDE_PROJECT_DIR")"
# printf is a builtin: the token never shows up in a process list.
mac=$(printf '%s:%s' "$body" "$OSC7577_TOKEN" | sha256sum | cut -d' ' -f1)
printf '\033]7577;%s:mac=%s\a' "$body" "$mac" >"/dev/$tty"
