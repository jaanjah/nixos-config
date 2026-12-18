{
  osConfig,
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = osConfig.jaan.profiles.dev;
in
{
  imports = lib.optionals cfg.enable [
    ../programs/uv.nix
    ../programs/zed
  ];

  config = lib.mkIf cfg.enable {
    home.packages = with pkgs; [
      nodejs_24
      python315
      (lib.meta.lowPrio python314)
      uv

      nil
      nixd

      go
      gopls

      package-version-server

      # T3 Code: desktop/web GUI over the coding-agent CLIs. It drives the
      # installed `claude`, so the managed settings, sandbox and hooks still
      # apply. Update it through nixpkgs, not the in-app updater.
      t3code

      herdr-desktop
    ];

    home.sessionPath = [
      "${config.home.homeDirectory}/.npm-global/bin"
    ];

    home.sessionVariables = {
      NPM_CONFIG_PREFIX = "${config.home.homeDirectory}/.npm-global";
    };
  };
}
