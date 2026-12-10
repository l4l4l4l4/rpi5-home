{
  config,
  lib,
  pkgs,
  ...
}:
let
  palette = pkgs.callPackage ../assets/node-red/palette { };
  assets = ../assets/node-red;
  flowFile = "${config.services.node-red.userDir}/flows.json";
  relayKeyDirectory = "node-red-relay-key";
in
{
  services.node-red = {
    enable = true;
    openFirewall = false;
    withNpmAndGcc = false;
    configFile = "${assets}/settings.js";
  };

  sops.secrets = {
    node_red_admin = {
      sopsFile = ../secrets/node-red.yaml;
      mode = "0400";
      restartUnits = [ "node-red.service" ];
    };
    esphome_cam_api_key.restartUnits = [ "node-red.service" ];
    esphome_device_secrets.restartUnits = [ "node-red.service" ];
  };

  # Extract only the relay API key; the ESPHome YAML also contains Wi-Fi and OTA secrets.
  systemd.services.node-red-relay-key = {
    description = "Prepare the Super Mini Relay API key for Node-RED";
    partOf = [ "node-red.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      RuntimeDirectory = relayKeyDirectory;
      RuntimeDirectoryMode = "0700";
      UMask = "0077";
      NoNewPrivileges = true;
      PrivateNetwork = true;
      ProtectHome = true;
      ProtectSystem = "strict";
    };
    script = ''
      ${lib.getExe pkgs.yq-go} --exit-status --unwrapScalar \
        '.api_encryption_key | select(tag == "!!str" and length > 0)' \
        ${lib.escapeShellArg config.sops.secrets.esphome_device_secrets.path} \
        > "$RUNTIME_DIRECTORY/api.key"
    '';
  };

  systemd.services.node-red = {
    after = [
      "avahi-daemon.service"
      "netbird.service"
      "node-red-relay-key.service"
    ];
    wants = [
      "avahi-daemon.service"
      "netbird.service"
    ];
    requires = [ "node-red-relay-key.service" ];
    environment.RPI5_HOME_NODE_RED_PALETTE = "${palette}/lib/node_modules/rpi5-home-node-red-palette";
    preStart = ''
      ${lib.getExe' pkgs.nodejs "node"} ${assets}/seed-flow.js ${lib.escapeShellArg flowFile}
    '';
    serviceConfig = {
      LoadCredential = [
        "admin.json:${config.sops.secrets.node_red_admin.path}"
        "esp32-cam-scd40.key:${config.sops.secrets.esphome_cam_api_key.path}"
        "supermini-relay.key:/run/${relayKeyDirectory}/api.key"
      ];
      StateDirectoryMode = "0750";
      UMask = "0077";
      RestartSec = 5;
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      ReadWritePaths = [ "/var/lib/node-red" ];
    };
  };
}
