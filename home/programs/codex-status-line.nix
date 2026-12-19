# One-time migration of the Codex status line, packaged so the dev profile
# and the codex-status-line flake check share it. ~/.codex/config.toml wins
# over /etc/codex/config.toml (modules/profiles/dev.nix) and was first set to
# the limits without the model. Only that exact line changes; any other
# status line, and every other setting, stays as it is.
# shortcut: also undoes a later pick of exactly those three items, delete this
# once draakon has switched.
{ pkgs }:
pkgs.writeShellApplication {
  name = "codex-status-line";
  runtimeInputs = with pkgs; [
    gnugrep
    gnused
  ];
  text = ''
    config=$HOME/.codex/config.toml
    old='^status_line = \["context-used", "five-hour-limit", "weekly-limit"\]$'
    new='status_line = ["model-with-reasoning", "context-used", "five-hour-limit", "weekly-limit"]'
    if grep -q "$old" "$config" 2>/dev/null; then
      sed -i --follow-symlinks "s/$old/$new/" "$config"
    fi
  '';
}
