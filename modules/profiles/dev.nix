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
