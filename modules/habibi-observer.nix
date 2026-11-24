{ config, lib, pkgs, ... }:

let
  cfg = config.services.habibiObserver;
  credential = "/var/lib/habibi-observer-secrets/telegram_bot_token.cred";
  provisionCredential = pkgs.writeShellApplication {
    name = "habibi-observer-provision-credential";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.systemd
    ];
    text = builtins.readFile ../assets/habibi-observer/provision-credential.sh;
  };
in
{
  options.services.habibiObserver = {
    chatId = lib.mkOption {
      type = lib.types.strMatching "-?[0-9]{1,20}";
      default = "-1003949963191";
      description = "Telegram chat that receives availability notifications (the shared \"monitoring\" supergroup). The bot must be a member of it.";
    };
    probeName = lib.mkOption {
      type = lib.types.str;
      default = config.networking.hostName;
      description = "Probe location shown in notification messages.";
    };
  };

  config = {
  # Existing Wi-Fi and SSH remain sops-nix boot secrets. The observer token uses a
  # host-bound encrypted systemd credential, never a fabricated SOPS field.
  # Keep preactivation provisioning in the closure without adding unrelated
  # D-Bus/polkit package restart triggers through the global system profile.
  environment.etc."habibi-observer/provision-credential".source =
    "${provisionCredential}/bin/habibi-observer-provision-credential";
  systemd.tmpfiles.rules = [ "d /var/lib/habibi-observer-secrets 0700 root root -" ];

  # Evaluation/build needs no token. The pinned pre-switch API rejects missing
  # ciphertext before activation/unit changes (including dry-activate). Do not
  # abort boot activation: missing credentials must not strand Wi-Fi/SSH secrets.
  system.preSwitchChecks.habibi-observer-credential = ''
      if ! test -s ${credential} || test -L ${credential} ||
         test -L /var/lib/habibi-observer-secrets ||
         ! test "$(${pkgs.coreutils}/bin/stat -c '%u:%g:%a' ${credential})" = "0:0:600" ||
         ! test "$(${pkgs.coreutils}/bin/stat -c '%u:%g:%a' /var/lib/habibi-observer-secrets)" = "0:0:700"; then
        echo 'habibi-observer: release owner must provision protected ciphertext before activation' >&2
        exit 1
      fi
      ${pkgs.systemd}/bin/systemd-creds decrypt --name=telegram_bot_token ${credential} - >/dev/null
  '';

  systemd.services.habibi-observer = {
    description = "Independent representative Habibi HTTP/TLS observer";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    path = [ pkgs.curl ];
    environment.SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
    serviceConfig = {
      Type = "oneshot";
      DynamicUser = true;
      StateDirectory = "habibi-observer";
      StateDirectoryMode = "0700";
      UMask = "0077";
      LoadCredentialEncrypted = "telegram_bot_token:${credential}";
      ExecStart = "${pkgs.python3}/bin/python3 ${../assets/habibi-observer/observer.py} --target https://lalala.ing/ --state-dir /var/lib/habibi-observer --timeout 5 --failures 3 --recoveries 2 --chat-id ${cfg.chatId} --probe-name ${lib.escapeShellArg cfg.probeName}";
      TimeoutStartSec = "20s";
      NoNewPrivileges = true;
      PrivateTmp = true;
      PrivateDevices = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      ProtectKernelTunables = true;
      ProtectKernelModules = true;
      ProtectKernelLogs = true;
      ProtectControlGroups = true;
      ProtectClock = true;
      RestrictAddressFamilies = [
        "AF_UNIX"
        "AF_INET"
        "AF_INET6"
      ];
      CapabilityBoundingSet = "";
      RestrictSUIDSGID = true;
      RestrictRealtime = true;
      LockPersonality = true;
      MemoryDenyWriteExecute = true;
    };
  };

  systemd.timers.habibi-observer = {
    description = "Observe representative Habibi HTTP/TLS availability every 30 seconds";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "30s";
      OnUnitActiveSec = "30s";
      AccuracySec = "1s";
      Unit = "habibi-observer.service";
    };
  };
  };
}
