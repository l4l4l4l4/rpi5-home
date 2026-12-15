{
  sources ? import ./npins,
  domovoy ? (if sources ? domovoy then sources.domovoy else ../domovoy),
  rev ? null,
  checkSystem ? builtins.currentSystem,
}:
let
  checkPkgs = import sources.nixpkgs { system = checkSystem; };
  evalConfig = import "${sources.nixpkgs}/nixos/lib/eval-config.nix";
  repoSrc = checkPkgs.lib.cleanSourceWith {
    src = ./.;
    filter =
      path: type:
      let
        rel = checkPkgs.lib.removePrefix (toString ./. + "/") (toString path);
      in
      !(
        checkPkgs.lib.hasPrefix ".git" rel
        || checkPkgs.lib.hasPrefix "esphome/.esphome" rel
        || checkPkgs.lib.hasPrefix "esphome/.credentials" rel
        || rel == "esphome/secrets.yaml"
        || rel == "result"
        || checkPkgs.lib.hasPrefix "result-" rel
      );
  };

  nixos = import ./system.nix { inherit sources domovoy rev; };

  esphomeRuntime =
    (nixos.extendModules {
      modules = [
        (
          { lib, ... }:
          {
            nixpkgs.hostPlatform = lib.mkForce checkSystem;
          }
        )
      ];
    }).config;

  kioskRuntime =
    (evalConfig {
      system = checkSystem;
      modules = [
        ./modules/grafana-kiosk.nix
        { services.grafanaKiosk.enable = true; }
      ];
    }).config.system.build;

  watchdogRuntime =
    (evalConfig {
      system = checkSystem;
      modules = [
        ./modules/router-watchdog.nix
        { services.routerWatchdog.enable = true; }
      ];
    }).config.system.build.routerWatchdog;

  meshtasticBridgeRuntime =
    (evalConfig {
      system = checkSystem;
      modules = [
        ./modules/meshtastic-bridge.nix
        { services.meshtasticBridge.enable = true; }
      ];
    }).config.system.build.meshtasticBridge;

  checks = {
    esphome-runtime =
      checkPkgs.runCommand "esphome-dashboard-runtime"
        {
          nativeBuildInputs = [ (checkPkgs.python3.withPackages (p: [ p.aiohttp ])) ];
        }
        ''
          python3 -B ${./tests/esphome-runtime.py} ${
            checkPkgs.writeText "esphome-exec-start"
              esphomeRuntime.systemd.services.esphome.serviceConfig.ExecStart
          }
          touch "$out"
        '';

    router-watchdog =
      checkPkgs.runCommand "router-watchdog-tests"
        {
          nativeBuildInputs = [ checkPkgs.python3 ];
        }
        ''
          cd ${repoSrc}
          python3 -B -m unittest discover -s tests -p 'test_router_watchdog.py' -v
          touch "$out"
        '';

    meshtastic-bridge =
      checkPkgs.runCommand "meshtastic-bridge-tests"
        {
          nativeBuildInputs = [ checkPkgs.python3 ];
        }
        ''
          cd ${repoSrc}
          python3 -B -m unittest discover -s tests -p 'test_meshtastic_bridge.py' -v
          touch "$out"
        '';

    esphome-policy =
      checkPkgs.runCommand "esphome-controller-policy"
        {
          nativeBuildInputs = [
            checkPkgs.stdenv.cc
            checkPkgs.python3
            checkPkgs.git
          ];
        }
        ''
          c++ -std=c++17 -Wall -Wextra -Werror -I${repoSrc}/esphome \
            ${./tests/esphome-policy.cpp} -o policy-test
          ./policy-test
          python3 -B ${repoSrc}/tests/test_secret_scan.py
          touch "$out"
        '';

    habibi-observer =
      checkPkgs.runCommand "habibi-observer-fixture"
        {
          nativeBuildInputs = [
            checkPkgs.python3
            checkPkgs.curl
            checkPkgs.openssl
            checkPkgs.git
          ];
        }
        ''
          cd ${repoSrc}
          python3 -B -m unittest discover -s tests/habibi-observer -v
          touch "$out"
        '';
  };
in
{
  inherit nixos checks;
  toplevel = nixos.config.system.build.toplevel;
  allChecks = checkPkgs.linkFarmFromDrvs "rpi5-home-checks" (builtins.attrValues checks);

  esphome = import ./esphome/package.nix { pkgs = checkPkgs; };
  sops = checkPkgs.sops;
  router-watchdog = watchdogRuntime;
  meshtastic-bridge = meshtasticBridgeRuntime;

  fmt = checkPkgs.writeShellApplication {
    name = "rpi5-home-format";
    runtimeInputs = [
      checkPkgs.findutils
      checkPkgs.nixfmt
    ];
    text = ''
      find . -type f -name '*.nix' -not -path './.git/*' -not -path './npins/*' -print0 \
        | xargs -0 --no-run-if-empty nixfmt
    '';
  };

  shell = checkPkgs.mkShell {
    packages = [
      checkPkgs.bash
      checkPkgs.gnumake
      checkPkgs.git
      checkPkgs.npins
      (checkPkgs.python3.withPackages (python: [ python.websocket-client ]))
      checkPkgs.curl
      checkPkgs.openssl
    ];
    KIOSK_EXTENSION = kioskRuntime.grafanaKioskExtension;
    KIOSK_CAGE = "${kioskRuntime.grafanaKioskCage}/bin/cage";
    KIOSK_WLROOTS_LIB = "${checkPkgs.wlroots_0_20}/lib";
    KIOSK_CHROMIUM = "${checkPkgs.chromium}/bin/chromium";
  };
}
