{ config, lib, ... }:
{
  options.jaan.profiles.communication.enable = lib.mkEnableOption "communication apps (chat, email)";

  config = lib.mkIf config.jaan.profiles.communication.enable {
    # Local IMAP/SMTP for Proton Mail (127.0.0.1:1143). Its vault key lives in
    # KWallet, which already serves org.freedesktop.secrets, so no `path`.
    services.protonmail-bridge.enable = true;
  };
}
