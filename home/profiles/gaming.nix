{
  osConfig,
  lib,
  pkgs,
  ...
}:
let
  cfg = osConfig.jaan.profiles.gaming;
  xclicker = pkgs.callPackage ../../packages/xclicker.nix { };
in
{
  config = lib.mkIf cfg.enable {
    home.packages = [
      xclicker
      # WoW: Forever addons (needs 2.24.0+). Add the client as
      # ~/Faugus/battlenet/drive_c/Program Files (x86)/World of Warcraft/_forever_/Wow.exe
      pkgs.wowup-cf
    ];
  };
}
