# `git sync`, packaged so git.nix and the git-sync flake check share it.
{ pkgs }:
pkgs.writeShellApplication {
  name = "git-sync";
  runtimeInputs = with pkgs; [
    coreutils
    diffutils
    findutils
    gawk
    git
    gnugrep
    gnused
  ];
  text = builtins.readFile ./git-sync.sh;
}
