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
  sops.secrets.esphome_cam_api_key = {
    sopsFile = ../secrets/esphome-esp32-cam-scd40.yaml;
    key = "api_encryption_key";
    inherit (config.sops.secrets.esphome_device_secrets)
      owner
      group
      mode
      restartUnits
      ;
  };

  systemd.services.esphome = {
    after = [ "netbird.service" ];
    wants = [ "netbird.service" ];
    serviceConfig.RestartSec = 5;
    # Seed editable application state only once; never overwrite Dashboard edits.
    preStart =
      lib.concatMapStrings seed [
        ../esphome/supermini-relay.yaml
        ../esphome/controller_policy.h
        ../esphome/esp32-cam-scd40.yaml
      ]
      + ''
        ${coreutils}/ln -sfn ${config.sops.secrets.esphome_device_secrets.path} ${stateDir}/secrets.yaml
        ${coreutils}/install -d -m 0700 ${stateDir}/.credentials
        ${coreutils}/ln -sfn ${config.sops.secrets.esphome_cam_api_key.path} ${stateDir}/.credentials/esp32-cam-scd40.key
      '';
  };
}
