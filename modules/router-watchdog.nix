{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.routerWatchdog;
  package = pkgs.writeShellApplication {
    name = "router-watchdog";
    runtimeInputs = [
      pkgs.python3
      pkgs.iputils
      pkgs.getent
    ];
    text = ''
      exec ${pkgs.python3}/bin/python3 -u ${../assets/router-watchdog.py} "$@"
    '';
  };
in
{
  options.services.routerWatchdog = {
    enable = lib.mkEnableOption "CGA2121 internet outage recovery";
    routerUrl = lib.mkOption {
      type = lib.types.str;
      default = "http://192.168.0.1";
      description = "LAN origin of the Technicolor CGA2121 admin interface.";
    };
    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Runtime environment file for nonempty ROUTER_USERNAME/ROUTER_PASSWORD; never a store path.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.environmentFile == null || !(lib.hasPrefix "/nix/store/" cfg.environmentFile);
        message = "Router credentials must stay outside the Nix store.";
      }
    ];
    systemd.services.router-watchdog = {
      description = "Confirm internet outage and restart CGA2121 once";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      environment = {
        ROUTER_URL = cfg.routerUrl;
        ROUTER_USERNAME = "";
        ROUTER_PASSWORD = "";
        PROBE_ADDRESSES = "1.1.1.1 8.8.8.8 9.9.9.9";
        DNS_NAME = "example.com";
        FAILURE_SECONDS = "10";
        RECOVERY_SECONDS = "60";
        PING = "${pkgs.iputils}/bin/ping";
        GETENT = "${pkgs.getent}/bin/getent";
        PYTHONDONTWRITEBYTECODE = "1";
      };
      serviceConfig = {
        ExecStart = "${package}/bin/router-watchdog";
        EnvironmentFile = lib.mkIf (cfg.environmentFile != null) cfg.environmentFile;
        DynamicUser = true;
        StateDirectory = "router-watchdog";
        StateDirectoryMode = "0700";
        UMask = "0077";
        Restart = "on-failure";
        RestartSec = "10s";
        TimeoutStopSec = "20s";
        NoNewPrivileges = true;
        CapabilityBoundingSet = [ "CAP_NET_RAW" ];
        AmbientCapabilities = [ "CAP_NET_RAW" ];
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        ProtectControlGroups = true;
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
        ];
        RestrictSUIDSGID = true;
        LockPersonality = true;
      };
    };
    system.build.routerWatchdog = package;
  };
}
