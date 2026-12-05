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
}
