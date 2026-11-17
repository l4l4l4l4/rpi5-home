{ config, ... }:
{
  services.node-red = {
    enable = true;
    openFirewall = false;
    withNpmAndGcc = false;
    configFile = ../assets/node-red/settings.js;
  };

  sops.secrets.node_red_admin = {
    sopsFile = ../secrets/node-red.yaml;
    mode = "0400";
    restartUnits = [ "node-red.service" ];
  };

  systemd.services.node-red = {
    after = [ "tailscaled.service" ];
    wants = [ "tailscaled.service" ];
    serviceConfig = {
      LoadCredential = [ "admin.json:${config.sops.secrets.node_red_admin.path}" ];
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
