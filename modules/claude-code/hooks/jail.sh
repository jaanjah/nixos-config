# claude-jail <project-dir> [--ro <path> | --rw <path>]... <command> [args...]
#
# Hooks run outside Claude Code's sandbox with the user's full access, but the
# project's node_modules/.bin tools, and git's repo config, are writable by
# sandboxed commands. Running them here gives them no network, an empty home
# (no SSH or age keys, no keyring sockets), a cleared environment, and write
# access to <project-dir> only, minus the files that would let them out later:
# .git (hooks, config), .claude, .mcp.json and editor settings stay read-only,
# and the files Claude's deny rules hide (.env, secrets/, *.pem, *.key) are
# masked. Only /nix/store is mounted: the nix daemon socket would let a tool
# build a fixed-output derivation, which has network.

refuse() {
  echo "claude-jail: refusing to mount $1" >&2
  exit 1
}

home=$(realpath -m -- "${HOME:-/}")

# allowed <path>: the canonical path, unless it is a system path, home, or
# above home (a planted package.json or .git file must not widen the jail).
allowed() {
  local p
  p=$(realpath -e -- "$1" 2>/dev/null) || refuse "missing path $1"
  case $p in
    / | /nix | /nix/* | /tmp | /etc | /etc/* | /usr | /usr/*) refuse "$p" ;;
  esac
  case $home/ in "$p"/*) refuse "$p" ;; esac
  printf '%s' "$p"
}

rw=$(allowed "$1") || exit 1
shift
extra=()
while [ "$#" -gt 0 ]; do
  case $1 in
    --ro | --rw)
      p=$(allowed "$2") || exit 1
      if [ "$1" = --ro ]; then extra+=(--ro-bind "$p" "$p"); else extra+=(--bind "$p" "$p"); fi
      shift 2
      ;;
    *) break ;;
  esac
done

args=(
  --unshare-all
  --die-with-parent
  --new-session
  --clearenv
  --setenv PATH "$PATH"
  --setenv HOME /tmp
  --setenv LANG C.UTF-8
  --setenv GIT_OPTIONAL_LOCKS 0
  --ro-bind /nix/store /nix/store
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
# Extra mounts first, then the project, then its protected entries, so no
# later mount can make those writable again.
args+=("${extra[@]}" --bind "$rw" "$rw")
for x in .git .claude .mcp.json .vscode .idea; do
  if [ -e "$rw/$x" ] || [ -L "$rw/$x" ]; then
    args+=(--ro-bind "$rw/$x" "$rw/$x")
  fi
done
while IFS= read -r -d '' f; do
  args+=(--ro-bind /dev/null "$f")
done < <(find "$rw" \( -name node_modules -o -name .git \) -prune -o -type f \
  \( -name .env -o -name '.env.*' -o -name '*.pem' -o -name '*.key' \) -print0 2>/dev/null)
[ -d "$rw/secrets" ] && args+=(--tmpfs "$rw/secrets")
args+=(--chdir "$rw")

exec bwrap "${args[@]}" -- "$@"
