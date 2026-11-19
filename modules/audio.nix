{
  services.pulseaudio.enable = false;
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;

    # The FiiO USB DAC re-enumerates ~6 s after every S3 resume; meanwhile
    # WirePlumber fell back to the GPU's HDMI/DP audio (the monitors, which
    # are never used for sound) and took all streams with it. With that
    # device gone, streams wait on the dummy sink and follow the FiiO back.
    wireplumber.extraConfig."51-disable-gpu-hdmi-audio" = {
      "monitor.alsa.rules" = [
        {
          matches = [ { "device.name" = "alsa_card.pci-0000_03_00.1"; } ];
          actions.update-props."device.disabled" = true;
        }
      ];
    };
  };
}
