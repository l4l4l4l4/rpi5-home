{ config, lib, pkgs, ... }:
let
  name = "rpi5-home";
  lanInterfaces = [ "wlan0" "wld0" "end0" "eth0" ];
  sink = "alsa_output.usb-Roland_UA-22-00.analog-stereo";
  # Undrained avahi-compat sockets fill the uid D-Bus quota and disconnect
  # every other AirPlay publisher. Keep those two connections read.
  uxplay = pkgs.uxplay.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      ../assets/uxplay-drain-dnssd.patch
      ../assets/uxplay-video-only.patch
    ];
  });
  dlnaRenderer = pkgs.gmrender-resurrect.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ../assets/gmrender-release-video.patch ];
  });
  airplayConfig = (pkgs.formats.libconfig { }).generate "lan-airplay.conf" {
    general = {
      inherit name;
      output_backend = "pipewire";
      mdns_backend = "avahi";
      port = 5000;
      udp_port_base = 6001;
      udp_port_range = 10;
      audio_backend_buffer_desired_length_in_seconds = 0.08;
    };
    pipewire = {
      application_name = "Shairport Sync";
      node_name = "Shairport Sync";
      sink_target = sink;
    };
  };
  receiver = target: description: command: {
    inherit description;
    wantedBy = [ target ];
    partOf = [ target ];
    after = [ "pipewire-pulse.service" "wireplumber.service" ];
    wants = [ "pipewire-pulse.service" "wireplumber.service" ];
    # User units are installed globally; only the existing audio session owns them.
    unitConfig.ConditionUser = config.services.grafanaKiosk.user;
    environment.PULSE_SINK = sink;
    serviceConfig = {
      ExecStart = command;
      Restart = "on-failure";
      RestartSec = 5;
      UMask = "0077";
    };
  };
in
{
  # Share Avahi's hostname and per-interface addresses instead of running a
  # competing responder that can advertise the tailnet address on the LAN.
  services.avahi.settings.server.allow-interfaces = lanInterfaces;
  services.avahi.settings.publish.disable-user-service-publishing = false;

  # No passwords: every client on the physical LAN can control playback.
  # Keep the new unauthenticated listeners closed on VPN/other interfaces.
  networking.firewall.interfaces = lib.genAttrs lanInterfaces (_: {
    allowedTCPPorts = [ 5000 49494 ];
    allowedTCPPortRanges = [ { from = 7100; to = 7102; } ];
    allowedUDPPorts = [ 1900 ];
    allowedUDPPortRanges = [
      { from = 6001; to = 6010; }
      { from = 7100; to = 7102; }
    ];
  });

  systemd.user.services = {
    airplay = receiver "default.target" "AirPlay audio receiver" (
      "${pkgs.shairport-sync}/bin/shairport-sync --configfile=${airplayConfig}"
    );
    airplay-video = receiver "kiosk-cast.target" "AirPlay screen mirroring receiver" (
      "${uxplay}/bin/uxplay -rc /dev/null -n 'rpi5-home TV' -nh"
      + " -m 02:51:e7:13:d4:2c -p 7100 -vs waylandsink -fs -as 0"
      + " -nc no -nofreeze -reset 15"
    );
    dlna-video = receiver "kiosk-cast.target" "DLNA audio/video renderer" (
      "${dlnaRenderer}/bin/gmediarender --friendly-name='rpi5-home TV'"
      + " --uuid=51e713d4-2c3b-4d80-8aec-cb33c10feee8 --port=49494"
      + " --gstout-audiosink=pulsesink --gstout-audiodevice=${sink}"
      + " --gstout-videosink=waylandsink --gstout-initial-volume-db=-20"
      + " --logfile=/dev/stdout"
    );
  };
}
