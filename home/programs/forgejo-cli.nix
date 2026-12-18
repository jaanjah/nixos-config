{ pkgs, ... }:
let
  # fj keeps its token in a plaintext keys.json, one login per host. Instead,
  # each run seeds a throwaway one on tmpfs from KWallet (service=forgejo
  # user=<login>, same entries as the git credential helper in git.nix).
  # FJ_USER picks the identity: ~/.claude/settings.json sets agent-claude,
  # ~/.codex/config.toml agent-codex (see git.nix).
  wrapper = pkgs.writeShellApplication {
    name = "fj";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      user=''${FJ_USER:-jaan}
      token=$(${pkgs.libsecret}/bin/secret-tool lookup service forgejo user "$user") || true
      if [ -z "$token" ]; then
        echo "fj: no Forgejo token for '$user' in KWallet; add one with:" >&2
        echo "  secret-tool store --label 'Forgejo $user' service forgejo user $user" >&2
        exit 1
      fi
      data=$(mktemp -d "''${XDG_RUNTIME_DIR:-/tmp}/fj.XXXXXX")
      trap 'rm -rf "$data"' EXIT
      printf '%s' "$token" \
        | XDG_DATA_HOME=$data ${pkgs.forgejo-cli}/bin/fj -H https://git.tailb30ba6.ts.net auth add-token >/dev/null
      # A caller that names the host itself (T3 Code runs `fj --host <url>
      # whoami`) must not get a second one: fj rejects a repeated --host.
      host=(-H https://git.tailb30ba6.ts.net)
      case "''${1:-}" in
        -H | --host | --host=*) host=() ;;
      esac
      XDG_DATA_HOME=$data ${pkgs.forgejo-cli}/bin/fj "''${host[@]}" "$@"
    '';
  };
in
{
  home.packages = [
    # Wrapper first so its bin/fj wins; forgejo-cli still provides completions.
    (pkgs.symlinkJoin {
      name = "fj";
      paths = [
        wrapper
        pkgs.forgejo-cli
      ];
    })
    pkgs.libsecret
  ];
}
