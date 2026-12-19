{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.jaan.profiles.dev;
in
{
  imports = [ ../claude-code ];

  options.jaan.profiles.dev.enable = lib.mkEnableOption "developer tooling (system packages)";

  config = lib.mkIf cfg.enable {
    # T3 Code 0.1.16, vendored from the open nixpkgs update until it merges.
    # nixpkgs has 0.1.8, and its lockfile cannot be installed with nixpkgs'
    # pnpm 12.9 without the workaround in packages/t3code/unwrapped.nix. Home
    # Manager uses the system pkgs, so home/profiles/dev.nix gets this too.
    # When the PR lands and flake.lock is updated, delete this overlay and
    # packages/t3code.
    # @link https://github.com/NixOS/nixpkgs/pull/589125
    #
    # Claude Code and Codex come from llm-agents.nix. Replacing the nixpkgs
    # attributes moves every user at once: the packages here and in
    # home/profiles/dev.nix, T3 Code and the Herdr role wrappers.
    nixpkgs.overlays = [
      inputs.llm-agents.overlays.shared-nixpkgs
      (final: _: {
        inherit (final.llm-agents) claude-code codex;
        t3code = final.callPackage ../../packages/t3code/package.nix { };
      })
    ];

    # nixpkgs' Codex patches the shared daemon off; llm-agents.nix keeps
    # upstream's default (on). See --no-daemon in home/programs/herdr.
    # @link https://github.com/openai/codex/issues/48195
    environment.etc."codex/config.toml".text = ''
      sandbox_mode = "danger-full-access"

      [features]
      daemon_auto_start = false
    '';

    environment.systemPackages = with pkgs; [
      binutils
      bun
      ccusage
      claude-code
      gh
      gnumake
      hydra-check
      libgcc
      marksman
      nasm
      nh
      typescript-language-server

      argocd
      cntb
      fzf
      hcloud
      kubectl
      kubectx
      kubernetes-helm
      ovhcloud-cli
      stern
      talosctl
    ];
  };
}
