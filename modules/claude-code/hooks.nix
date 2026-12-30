# Claude Code hook scripts, built into the store so the managed settings can
# reference them and nothing writable by the user can change them.
{ pkgs }:
let
  jail = pkgs.writeShellApplication {
    name = "claude-jail";
    runtimeInputs = with pkgs; [
      bubblewrap
      coreutils
      findutils
    ];
    text = builtins.readFile ./hooks/jail.sh;
  };
in
{
  inherit jail;
  guard-git = pkgs.writeShellApplication {
    name = "claude-guard-git";
    runtimeInputs = with pkgs; [
      coreutils
      git
      gitleaks
      gnugrep
      gnused
      jq
      jail
    ];
    text = builtins.readFile ./hooks/guard-git.sh;
  };
  format = pkgs.writeShellApplication {
    name = "claude-format";
    runtimeInputs = with pkgs; [
      coreutils
      jq
      jail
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
      jail
    ];
    text = builtins.readFile ./hooks/typecheck.sh;
  };
  resume = pkgs.writeShellApplication {
    name = "claude-resume";
    runtimeInputs = with pkgs; [
      coreutils
      jq
      procps
    ];
    text = builtins.readFile ./hooks/resume.sh;
  };
}
