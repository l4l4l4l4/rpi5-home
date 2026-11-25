{ config, pkgs, ... }:
{
  services.esphome = {
    enable = true;
    package = import ../esphome/package.nix { inherit pkgs; deviceBuilder = true; };
    address = "100.80.29.52"; # NetBird IP of rpi5-home
    remoteBuildAddress = config.services.esphome.address;
    openFirewall = false;
    environmentFile = config.sops.secrets.esphome_dashboard_env.path;
    allowedDevices = [ "char-ttyACM" "char-ttyUSB" ];
  };

  sops.secrets.esphome_dashboard_env = {
    mode = "0600";
    restartUnits = [ "esphome.service" ];
  };
  sops.secrets.esphome_device_secrets = {
    owner = "esphome";
    group = "esphome";
    mode = "0400";
    restartUnits = [ "esphome.service" ];
  };

  systemd.services.esphome = {
    after = [ "netbird.service" ];
    wants = [ "netbird.service" ];
    serviceConfig.RestartSec = 5;
    # Seed editable application state only once; never overwrite Dashboard edits.
    preStart = ''
      if [ ! -e /var/lib/esphome/supermini-relay.yaml ]; then
        ${pkgs.coreutils}/bin/install -m 0600 ${../esphome/supermini-relay.yaml} /var/lib/esphome/supermini-relay.yaml
      fi
      if [ ! -e /var/lib/esphome/controller_policy.h ]; then
        ${pkgs.coreutils}/bin/install -m 0600 ${../esphome/controller_policy.h} /var/lib/esphome/controller_policy.h
      fi
      ${pkgs.coreutils}/bin/ln -sfn ${config.sops.secrets.esphome_device_secrets.path} /var/lib/esphome/secrets.yaml
    '';
  };
}
