# claude-jail <writable-dir> <command> [args...]
#
# Hooks run outside Claude Code's sandbox with the user's full access, but the
# project's node_modules/.bin tools are writable by sandboxed commands. Running
# them here instead gives them no network, an empty home (no SSH or age keys,
# no keyring sockets), a cleared environment, and write access to
# <writable-dir> only.

rw=$1
shift

args=(
  --unshare-all
  --die-with-parent
  --new-session
  --clearenv
  --setenv PATH "$PATH"
  --setenv HOME /tmp
  --setenv LANG C.UTF-8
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
args+=(--bind "$rw" "$rw" --chdir "$rw")

exec bwrap "${args[@]}" -- "$@"
