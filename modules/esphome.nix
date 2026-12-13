{ config, lib, pkgs, ... }:
let
  stateDir = "/var/lib/esphome";
  coreutils = "${pkgs.coreutils}/bin";
  seed = source: ''
    if [ ! -e ${stateDir}/${baseNameOf source} ]; then
      ${coreutils}/install -m 0600 ${source} ${stateDir}/${baseNameOf source}
    fi
  '';
in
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
    preStart =
      lib.concatMapStrings seed [
        ../esphome/plant-relay.yaml
        ../esphome/controller_policy.h
        ../esphome/co2led.yaml
        ../esphome/heltec-mesh.yaml
        ../esphome/heltec_mesh_policy.h
      ]
      + ''
        ${coreutils}/ln -sfn ${config.sops.secrets.esphome_device_secrets.path} ${stateDir}/secrets.yaml
      '';
  };
}
