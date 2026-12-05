# claude-jail <project-dir> [--ro <path> | --rw <path>]... <command> [args...]
#
# Hooks run outside Claude Code's sandbox with the user's full access, but the
# project's node_modules/.bin tools, and git's repo config, are writable by
# sandboxed commands. Running them here gives them no network, an empty home
# (no SSH or age keys, no keyring sockets), a cleared environment, and write
# access to <project-dir> only, minus the files that would let them out later:
# .git (hooks, config), .claude, .mcp.json and editor settings stay read-only.

refuse() {
  echo "claude-jail: refusing to jail with $1 writable" >&2
  exit 1
}

rw=$(realpath -e -- "$1" 2>/dev/null) || refuse "missing directory $1"
shift
home=$(realpath -m -- "${HOME:-/}")
case $rw in
  / | /nix | /nix/* | /tmp | /etc | /etc/* | /usr | /usr/*) refuse "$rw" ;;
esac
# Never home itself or anything above it: a planted package.json or repo at
# ~ must not make all of home the "project".
case $home/ in "$rw"/*) refuse "$rw" ;; esac

args=(
  --unshare-all
  --die-with-parent
  --new-session
  --clearenv
  --setenv PATH "$PATH"
  --setenv HOME /tmp
  --setenv LANG C.UTF-8
  --setenv GIT_OPTIONAL_LOCKS 0
  --ro-bind /nix /nix
  --dev /dev
  --proc /proc
  --tmpfs /tmp
)
# System paths node, Biome and nix-ld need; never /home, /run/user or /root.
for p in /etc /usr /bin /lib64 /run/current-system; do
  [ -e "$p" ] && args+=(--ro-bind "$p" "$p")
done
# nix-ld lets npm's prebuilt binaries (Biome) load on NixOS.
for v in NIX_LD NIX_LD_LIBRARY_PATH; do
  [ -n "${!v:-}" ] && args+=(--setenv "$v" "${!v}")
done
args+=(--bind "$rw" "$rw")
for x in .git .claude .mcp.json .vscode .idea; do
  if [ -e "$rw/$x" ] || [ -L "$rw/$x" ]; then
    args+=(--ro-bind "$rw/$x" "$rw/$x")
  fi
done

while [ "$#" -gt 0 ]; do
  case $1 in
    --ro)
      args+=(--ro-bind "$2" "$2")
      shift 2
      ;;
    --rw)
      args+=(--bind "$2" "$2")
      shift 2
      ;;
    *) break ;;
  esac
done
args+=(--chdir "$rw")

exec bwrap "${args[@]}" -- "$@"
