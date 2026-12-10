{
  config,
  lib,
  pkgs,
  ...
}:
let
  palette = pkgs.callPackage ../assets/node-red/palette { };
  library = "${config.services.node-red.userDir}/lib/flows";
  dashboardFlow = ../assets/node-red/rpi5-home-dashboard.json;
in
{
  services.node-red = {
    enable = true;
    openFirewall = false;
    withNpmAndGcc = false;
    configFile = "${../assets/node-red}/settings.js";
  };

  sops.secrets.node_red_admin = {
    sopsFile = ../secrets/node-red.yaml;
    mode = "0400";
    restartUnits = [ "node-red.service" ];
  };

  systemd.services.node-red = {
    after = [ "netbird.service" ];
    wants = [ "netbird.service" ];
    environment.RPI5_HOME_NODE_RED_PALETTE = "${palette}/lib/node_modules/rpi5-home-node-red-palette";
    preStart = ''
      library=${lib.escapeShellArg library}
      ${lib.getExe' pkgs.coreutils "mkdir"} -p "$library"
      if [ ! -e "$library/rpi5-home-dashboard.json" ]; then
        ${lib.getExe' pkgs.coreutils "install"} -m 0600 ${dashboardFlow} "$library/rpi5-home-dashboard.json"
      fi
    '';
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
