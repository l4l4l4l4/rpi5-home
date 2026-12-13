{
  config,
  lib,
  modulesPath,
  nixos-hardware,
  pkgs,
  self,
  ...
}:

let
  bluetoothAudio = pkgs.writeShellApplication {
    name = "bluetooth-audio";
    runtimeInputs = [
      pkgs.bluez
      pkgs.systemd
    ];
    text = ''
      case "''${1:-status}" in
        on) sudo systemctl start bluetooth-audio.service ;;
        off) sudo systemctl stop bluetooth-audio.service ;;
        status)
          systemctl --no-pager status bluetooth-audio.service || true
          bluetoothctl show || true
          ;;
        *) echo "Usage: bluetooth-audio {on|off|status}" >&2; exit 2 ;;
      esac
    '';
  };
  bluetoothController = pkgs.writeShellApplication {
    name = "bluetooth-controller-setup";
    runtimeInputs = [
      pkgs.bluez
      pkgs.coreutils
    ];
    text = ''
      # BCM4345C0 reports the Broadcom default address. This kernel marks that
      # address invalid, so BlueZ hides the controller until userspace confirms
      # it. Existing pairings are stored under the same address.
      i=0
      while [ "$i" -lt 30 ]; do
        if hciconfig hci0 >/dev/null 2>&1; then
          break
        fi
        i=$((i + 1))
        sleep 1
      done
      hciconfig hci0 >/dev/null 2>&1
      if ! bluetoothctl show >/dev/null 2>&1; then
        btmgmt -t 5 public-addr 43:45:C0:00:1F:AC
      fi
    '';
  };
  bluetoothAudioRouter = pkgs.writeShellApplication {
    name = "bluetooth-audio-router";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
      pkgs.pipewire
    ];
    text = ''
      loopback_pid=""
      source_name=""
      cleanup() { [[ -z "$loopback_pid" ]] || kill "$loopback_pid" 2>/dev/null || true; }
      trap cleanup EXIT INT TERM
      while true; do
        current_source="$(${pkgs.pipewire}/bin/pw-dump | ${pkgs.jq}/bin/jq -r '
          first(.[] | select(.type == "PipeWire:Interface:Node")
          | select(.info.props["media.class"] == "Audio/Source")
          | select(.info.props["device.api"] == "bluez5")
          | .info.props["node.name"]) // empty')"
        if [[ "$current_source" != "$source_name" ]]; then
          cleanup
          loopback_pid=""
          source_name="$current_source"
        fi
        if [[ -n "$source_name" ]] && { [[ -z "$loopback_pid" ]] || ! kill -0 "$loopback_pid" 2>/dev/null; }; then
          pw-loopback --name bluetooth-to-duo-capture --capture "$source_name" \
            --playback alsa_output.usb-Roland_UA-22-00.analog-stereo &
          loopback_pid=$!
        fi
        sleep 1
      done
    '';
  };
  userZshRc = pkgs.writeText "rpi5-home-zshrc" ''
    [[ ''${_RPI5_USER_ZSH_LOADED-} == 1 ]] && return
    typeset -g _RPI5_USER_ZSH_LOADED=1
    HISTFILE="$HOME/.zsh_history"
    HISTSIZE=200000
    SAVEHIST=200000
    setopt EXTENDED_HISTORY HIST_EXPIRE_DUPS_FIRST HIST_IGNORE_DUPS HIST_IGNORE_SPACE SHARE_HISTORY
    bindkey -v
    () {
      local FZF_CTRL_T_COMMAND="" FZF_ALT_C_COMMAND=""
      source ${pkgs.fzf}/share/fzf/key-bindings.zsh
    }
    bindkey -M emacs '^R' fzf-history-widget
    bindkey -M viins '^R' fzf-history-widget
  '';
in
{
  imports = [
    "${modulesPath}/installer/sd-card/sd-image-aarch64.nix"
    ../../modules/grafana-kiosk.nix
    ../../modules/habibi-observer.nix
    ../../modules/esphome.nix
    ../../modules/meshtastic-bridge.nix
    ../../modules/router-watchdog.nix
    ../../modules/lan-audio.nix
  ];

  services.routerWatchdog.enable = true;
  services.meshtasticBridge.enable = true;

  # Pinned dbus.packages includes system.path, and the version command embeds
  # this string. Keep the deployed revision here so a source-only observer
  # activation does not restart D-Bus or polkit. The real revision is the etc
  # script below, not this frozen package input.
  system.configurationRevision = "7cb8f1da2fdd64d1d19186f55f2498bc2c21b6da";

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    trusted-users = [
      "root"
      "boobay"
    ];
  };

  networking = {
    hostName = "rpi5-home";
    useDHCP = lib.mkDefault true;
    wireless = {
      enable = true;
      userControlled = true;
      # Credentials are provisioned at every boot by sops-nix (see the `sops`
      # block below). `ext:` values are resolved by wpa_supplicant's external
      # password backend, so no secret enters the Nix store or this repository.
      secretsFile = "/run/secrets/wpa_supplicant.conf";
      networks = {
        "ZvezApart 5Ghz" = {
          pskRaw = "ext:psk_home";
          priority = 100;
        };
        "ZvezApart" = {
          pskRaw = "ext:psk_home";
          priority = 10;
        };
      };
    };
    # Prefer wired Ethernet; only bring Wi-Fi up when no Ethernet carrier is present.
    dhcpcd.runHook = ''
      if [ "$interface" = "end0" ] || [ "$interface" = "eth0" ]; then
        case "$reason" in
          CARRIER|BOUND|RENEW|REBIND|REBOOT)
            ${pkgs.systemd}/bin/systemctl stop --no-block wpa_supplicant.service || true
            for iface in wld0 wlan0; do
              [ -d "/sys/class/net/$iface" ] && ${pkgs.iproute2}/bin/ip link set "$iface" down || true
            done
            ;;
          NOCARRIER)
            for iface in wld0 wlan0; do
              [ -d "/sys/class/net/$iface" ] && ${pkgs.iproute2}/bin/ip link set "$iface" up || true
            done
            ${pkgs.systemd}/bin/systemctl start --no-block wpa_supplicant.service || true
            ;;
        esac
      fi
    '';
  };

  services.netbird.enable = true;
  # NetBird ACLs gate wt0; tailscale used to open its own netfilter chain.
  networking.firewall.trustedInterfaces = [ "wt0" ];

  services.grafanaKiosk.enable = true;

  hardware.enableRedistributableFirmware = true;
  hardware.deviceTree = {
    name = "broadcom/bcm2712-rpi-5-b.dtb";
    filter = "bcm2712-rpi-5-b.dtb";
    overlays = [
      {
        name = "vc4-kms-v3d-pi5";
        dtboFile = "${config.boot.kernelPackages.kernel}/dtbs/overlays/vc4-kms-v3d-pi5.dtbo";
      }
      {
        name = "pi5-fan";
        # U-Boot loads the generation DTB after firmware fan detection.
        dtsText = ''
          /dts-v1/;
          /plugin/;
          / {
            compatible = "brcm,bcm2712";
            fragment@0 {
              target = <&fan>;
              __overlay__ { status = "okay"; };
            };
            fragment@1 {
              target = <&rp1_pwm1>;
              __overlay__ { status = "okay"; };
            };
          };
        '';
      }
    ];
  };
  boot = {
    # The generic aarch64 kernel lacks the Pi 5 RP1 PWM driver.
    kernelPackages = pkgs.linuxPackagesFor (
      pkgs.callPackage ../../assets/pi5-kernel.nix { inherit nixos-hardware; }
    );
    zfs.forceImportRoot = false;
    # sd-image enables hardware.enableAllHardware, and stage-1 TPM2 requests
    # tpm-crb. The Pi vendor kernel builds neither those Rockchip/Allwinner
    # modules nor CRB TPM; modprobe fails the initrd closure on them.
    initrd.availableKernelModules = {
      dw-hdmi = lib.mkForce false;
      dw-mipi-dsi = lib.mkForce false;
      pcie-rockchip-host = lib.mkForce false;
      phy-rockchip-pcie = lib.mkForce false;
      pwm-sun4i = lib.mkForce false;
      rockchip-rga = lib.mkForce false;
      rockchipdrm = lib.mkForce false;
      sun4i-drm = lib.mkForce false;
      sun8i-mixer = lib.mkForce false;
      tpm-crb = lib.mkForce false;
    };
    initrd.systemd.tpm2.enable = false;
    kernelParams = lib.mkForce [
      "8250.nr_uarts=11"
      "console=ttyAMA10,9600"
      "console=tty0"
      "nohibernate"
      "root=fstab"
      "loglevel=7"
      "lsm=landlock,yama,bpf"
    ];
  };

  hardware.bluetooth = {
    enable = true;
    powerOnBoot = true;
    settings.General = {
      Name = "Raspberry Pi Audio";
      Class = "0x200414";
      ControllerMode = "bredr";
      DiscoverableTimeout = 0;
      PairableTimeout = 0;
      AlwaysPairable = true;
      FastConnectable = true;
      JustWorksRepairing = "always";
    };
  };

  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    pulse.enable = true;
    wireplumber.enable = true;
    wireplumber.extraConfig."20-bluetooth-audio"."monitor.bluez.properties"."bluez5.roles" = [
      "a2dp_sink"
    ];
    extraConfig.pipewire."10-clock"."context.properties" = {
      "default.clock.rate" = 44100;
      "default.clock.allowed-rates" = [ 44100 ];
      # Prefer stable playback over Bluetooth clients' low-latency requests.
      "default.clock.min-quantum" = 1024;
    };
  };

  systemd.user.services.pipewire-pulse.wantedBy = [ "default.target" ];
  systemd.user.services.bluetooth-audio-router = {
    description = "Route Bluetooth audio sources to DUO-CAPTURE EX";
    wantedBy = [ "default.target" ];
    after = [
      "pipewire.service"
      "wireplumber.service"
    ];
    wants = [
      "pipewire.service"
      "wireplumber.service"
    ];
    serviceConfig = {
      ExecStart = "${bluetoothAudioRouter}/bin/bluetooth-audio-router";
      Restart = "on-failure";
      RestartSec = 2;
    };
  };
  systemd.services.bluetooth-audio = {
    description = "Discoverable Bluetooth audio receiver";
    wantedBy = [ "multi-user.target" ];
    requires = [ "bluetooth.service" ];
    after = [ "bluetooth.service" ];
    serviceConfig = {
      Type = "simple";
      ExecStartPre = "${bluetoothController}/bin/bluetooth-controller-setup";
      ExecStart = "${pkgs.bluez-tools}/bin/bt-agent -c NoInputNoOutput";
      ExecStartPost = [
        "${pkgs.bluez}/bin/bluetoothctl power on"
        "${pkgs.bluez}/bin/bluetoothctl pairable on"
        "${pkgs.bluez}/bin/bluetoothctl discoverable on"
      ];
      ExecStopPost = [
        "-${pkgs.bluez}/bin/bluetoothctl discoverable off"
        "-${pkgs.bluez}/bin/bluetoothctl pairable off"
        "-${pkgs.bluez}/bin/bluetoothctl power off"
      ];
    };
  };

  services.avahi = {
    enable = true;
    nssmdns4 = true;
    openFirewall = true;
    settings.publish = {
      "disable-publishing" = false;
      "publish-addresses" = true;
      "publish-workstation" = true;
    };
  };

  systemd.services.wlan0-power-management = {
    description = "Disable Wi-Fi power management for network audio streaming";
    wantedBy = [ "multi-user.target" ];
    requires = [ "sys-subsystem-net-devices-wlan0.device" ];
    after = [
      "wpa_supplicant.service"
      "sys-subsystem-net-devices-wlan0.device"
    ];
    path = [ pkgs.iw ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      echo on > /sys/class/net/wlan0/power/control
      iw dev wlan0 set power_save off
    '';
  };

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
      AuthorizedKeysFile = ".ssh/authorized_keys /run/secrets/%u-authorized_keys";
    };
  };

  users = {
    # Access is provided only by the runtime AuthorizedKeysFile above.
    allowNoPasswordLogin = true;
    mutableUsers = false;
    users.root.hashedPassword = "!";
    users.boobay = {
      isNormalUser = true;
      shell = pkgs.zsh;
      extraGroups = [
        "wheel"
        "audio"
        "video"
      ];
      linger = true;
      hashedPassword = "!";
    };
  };
  security.sudo.wheelNeedsPassword = false;

  # Secrets live encrypted in secrets/rpi5-home.yaml and are installed into
  # /run/secrets at every activation (including boot) by sops-nix. The device
  # decrypts with an age key derived from its SSH host key; the operator's
  # workstation key in .sops.yaml can decrypt as well.
  sops = {
    defaultSopsFile = ../../secrets/rpi5-home.yaml;
    age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
    secrets = {
      # wpa_supplicant external-password file: `psk_home=<passphrase>`.
      "wpa_supplicant.conf" = {
        group = "wpa_supplicant";
        mode = "0640";
        restartUnits = [ "wpa_supplicant.service" ];
      };
      # Public SSH authorized key for the boobay user (read by sshd as root).
      "boobay-authorized_keys" = {
        mode = "0644";
      };
    };
  };

  environment.systemPackages = [
    bluetoothAudio
    pkgs.curl
    pkgs.fzf
    pkgs.git
    pkgs.vim
    pkgs.btop
  ];
  environment.etc."habibi-observer/nixos-version" = {
    text = ''
      #!${pkgs.runtimeShell}
      set -euo pipefail
      case "''${1:-}" in
        --configuration-revision) printf '%s\n' '${self.rev or self.dirtyRev or ""}' ;;
        --json)
          printf '%s\n' '${
            builtins.toJSON {
              configurationRevision = self.rev or self.dirtyRev or null;
              nixosVersion = config.system.nixos.version;
              nixpkgsRevision = config.system.nixos.revision;
            }
          }'
          ;;
        *)
          printf '%s\n' '${config.system.nixos.version}'
          ;;
      esac
    '';
    mode = "0555";
  };
  documentation.enable = false;
  programs.command-not-found.enable = false;
  environment.etc."zsh/boobay.zshrc".source = userZshRc;
  # Copy only when absent; an existing personal startup file stays untouched.
  systemd.tmpfiles.settings.user-zsh."${config.users.users.boobay.home}/.zshrc".C = {
    mode = "0600";
    user = "boobay";
    group = config.users.users.boobay.group;
    argument = "${pkgs.writeText "rpi5-home-zsh-loader" "source /etc/zsh/boobay.zshrc\n"}";
  };
  programs.zsh = {
    enable = true;
    interactiveShellInit = lib.mkAfter ''
      if [[ $USERNAME == boobay ]]; then
        source /etc/zsh/boobay.zshrc
      fi
    '';
  };
  system.stateVersion = "26.05";
}
