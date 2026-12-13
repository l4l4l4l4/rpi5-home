{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.meshtasticBridge;
  python = pkgs.python3.withPackages (p: [ p.paho-mqtt ]);
  package = pkgs.writeShellApplication {
    name = "meshtastic-bridge";
    runtimeInputs = [ python ];
    text = ''
      exec ${python}/bin/python3 -u ${../assets/meshtastic-bridge.py} "$@"
    '';
  };
in
{
  options.services.meshtasticBridge = {
    enable = lib.mkEnableOption "Meshtastic JSON to Domovoy MQTT Discovery bridge";
    mqttHost = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "MQTT broker hostname or IP.";
    };
    mqttPort = lib.mkOption {
      type = lib.types.port;
      default = 1883;
      description = "MQTT broker TCP port.";
    };
    discoveryPrefix = lib.mkOption {
      type = lib.types.str;
      default = "homeassistant";
      description = "MQTT discovery topic prefix consumed by Domovoy.";
    };
    rootTopic = lib.mkOption {
      type = lib.types.str;
      default = "msh";
      description = "Meshtastic MQTT root topic.";
    };
    region = lib.mkOption {
      type = lib.types.str;
      default = "EU_868";
      description = "Meshtastic regional topic segment.";
    };
    discoverChannels = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "Srbija"
        "MediumFast"
      ];
      description = "Meshtastic channels bridged into Domovoy discovery.";
    };
    trackedNodes = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Optional allowlist of remote Meshtastic node IDs (!hex). Empty allows all on discoverChannels up to maxTrackedNodes.";
    };
    ignoreNodeIds = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Node IDs (!hex) excluded from remote discovery.";
    };
    maxTrackedNodes = lib.mkOption {
      type = lib.types.ints.positive;
      default = 32;
      description = "Maximum number of remote nodes kept in MQTT discovery (LRU eviction).";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.meshtastic-bridge = {
      description = "Bridge Meshtastic MQTT JSON telemetry to Domovoy MQTT discovery";
      wantedBy = [ "multi-user.target" ];
      wants = [ "mosquitto.service" ];
      after = [ "mosquitto.service" ];
      environment = {
        MQTT_HOST = cfg.mqttHost;
        MQTT_PORT = toString cfg.mqttPort;
        DISCOVERY_PREFIX = cfg.discoveryPrefix;
        ROOT_TOPIC = cfg.rootTopic;
        REGION = cfg.region;
        DISCOVER_CHANNELS = lib.concatStringsSep "," cfg.discoverChannels;
        TRACKED_NODES = lib.concatStringsSep "," cfg.trackedNodes;
        IGNORE_NODE_IDS = lib.concatStringsSep "," cfg.ignoreNodeIds;
        MAX_TRACKED_NODES = toString cfg.maxTrackedNodes;
        PYTHONDONTWRITEBYTECODE = "1";
      };
      serviceConfig = {
        ExecStart = "${package}/bin/meshtastic-bridge";
        DynamicUser = true;
        StateDirectory = "meshtastic-bridge";
        StateDirectoryMode = "0700";
        UMask = "0077";
        Restart = "on-failure";
        RestartSec = "5s";
        TimeoutStopSec = "15s";
        NoNewPrivileges = true;
        CapabilityBoundingSet = [ ];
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
    system.build.meshtasticBridge = package;
  };
}
