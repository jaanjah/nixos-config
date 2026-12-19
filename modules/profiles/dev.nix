{
  config,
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
    nixpkgs.overlays = [
      (final: _: { t3code = final.callPackage ../../packages/t3code/package.nix { }; })
    ];

    # The system file is Codex's lowest config layer, so the status line is a
    # default: one picked with /statusline lands in ~/.codex/config.toml and
    # wins.
    environment.etc."codex/config.toml".text = ''
      sandbox_mode = "danger-full-access"

      [tui]
      status_line = ["model-with-reasoning", "context-used", "five-hour-limit", "weekly-limit"]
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
