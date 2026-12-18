# Git hooks for the agent gitconfigs (claude.gitconfig, codex.gitconfig): a
# commit-msg hook that stamps every agent commit with the model and effort
# that wrote it. core.hooksPath replaces a repo's own hooks, so every other
# client-side hook name gets a forwarder to the repo's real hook.
{ pkgs }:
let
  runtimeInputs = with pkgs; [
    coreutils
    findutils
    git
    gnugrep
    jq
  ];

  commitMsg = pkgs.writeShellApplication {
    name = "agent-commit-msg";
    inherit runtimeInputs;
    text = builtins.readFile ./commit-msg.sh;
  };

  forward = pkgs.writeShellApplication {
    name = "agent-forward-hook";
    inherit runtimeInputs;
    text = builtins.readFile ./forward.sh;
  };

  # Every client-side hook git runs (githooks(5)), except commit-msg.
  forwarded = [
    "applypatch-msg"
    "pre-applypatch"
    "post-applypatch"
    "pre-commit"
    "pre-merge-commit"
    "prepare-commit-msg"
    "post-commit"
    "pre-rebase"
    "post-checkout"
    "post-merge"
    "pre-push"
    "pre-auto-gc"
    "post-rewrite"
    "reference-transaction"
    "push-to-checkout"
    "post-index-change"
  ];
in
pkgs.runCommand "agent-git-hooks" { } ''
  mkdir -p $out
  ln -s ${commitMsg}/bin/agent-commit-msg $out/commit-msg
  ${pkgs.lib.concatMapStringsSep "\n" (
    name: "ln -s ${forward}/bin/agent-forward-hook $out/${name}"
  ) forwarded}
''
