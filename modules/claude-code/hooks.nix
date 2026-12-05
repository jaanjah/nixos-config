# Claude Code hook scripts, built into the store so the managed settings can
# reference them and nothing writable by the user can change them.
{ pkgs }:
{
  guard-git = pkgs.writeShellApplication {
    name = "claude-guard-git";
    runtimeInputs = with pkgs; [
      coreutils
      git
      gitleaks
      gnugrep
      gnused
      jq
    ];
    text = builtins.readFile ./hooks/guard-git.sh;
  };
  format = pkgs.writeShellApplication {
    name = "claude-format";
    runtimeInputs = with pkgs; [
      coreutils
      jq
    ];
    text = builtins.readFile ./hooks/format.sh;
  };
  typecheck = pkgs.writeShellApplication {
    name = "claude-typecheck";
    runtimeInputs = with pkgs; [
      coreutils
      git
      gnugrep
      jq
    ];
    text = builtins.readFile ./hooks/typecheck.sh;
  };
}
