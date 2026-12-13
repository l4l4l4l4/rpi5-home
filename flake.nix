{
  description = "Sanitized NixOS GitOps configuration for the rpi5-home kiosk";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixos-hardware = {
      url = "github:NixOS/nixos-hardware";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    domovoy = {
      url = "git+file:///home/boobay/projects/my/domovoy";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      nixos-hardware,
      sops-nix,
      domovoy,
    }:
    let
      hostSystem = "aarch64-linux";
      checkSystem = "x86_64-linux";
      checkPkgs = nixpkgs.legacyPackages.${checkSystem};
      esphomeRuntime = (self.nixosConfigurations.rpi5-home.extendModules {
        modules = [
          ({ lib, ... }: { nixpkgs.hostPlatform = lib.mkForce checkSystem; })
        ];
      }).config;
      kioskRuntime =
        (nixpkgs.lib.nixosSystem {
          system = checkSystem;
          modules = [
            ./modules/grafana-kiosk.nix
            { services.grafanaKiosk.enable = true; }
          ];
        }).config.system.build;
      watchdogRuntime =
        (nixpkgs.lib.nixosSystem {
          system = checkSystem;
          modules = [
            ./modules/router-watchdog.nix
            { services.routerWatchdog.enable = true; }
          ];
        }).config.system.build.routerWatchdog;
      meshtasticBridgeRuntime =
        (nixpkgs.lib.nixosSystem {
          system = checkSystem;
          modules = [
            ./modules/meshtastic-bridge.nix
            { services.meshtasticBridge.enable = true; }
          ];
        }).config.system.build.meshtasticBridge;
    in
    {
      nixosConfigurations.rpi5-home = nixpkgs.lib.nixosSystem {
        system = hostSystem;
        specialArgs = { inherit self nixos-hardware domovoy; };
        modules = [
          ./hosts/rpi5-home/default.nix
          sops-nix.nixosModules.sops
          ./modules/domovoy.nix
        ];
      };

      packages.${checkSystem} = {
        esphome = import ./esphome/package.nix { pkgs = checkPkgs; };
        sops = checkPkgs.sops;
        router-watchdog = watchdogRuntime;
        meshtastic-bridge = meshtasticBridgeRuntime;
      };

      checks.${checkSystem} = {
        esphome-runtime = checkPkgs.runCommand "esphome-dashboard-runtime"
          { nativeBuildInputs = [ (checkPkgs.python3.withPackages (p: [ p.aiohttp ])) ]; }
          ''
            python3 -B ${./tests/esphome-runtime.py} ${
              checkPkgs.writeText "esphome-exec-start"
                esphomeRuntime.systemd.services.esphome.serviceConfig.ExecStart
            }
            touch "$out"
          '';
        router-watchdog = checkPkgs.runCommand "router-watchdog-tests"
          { nativeBuildInputs = [ checkPkgs.python3 ]; }
          ''
            cd ${self}
            python3 -B -m unittest discover -s tests -p 'test_router_watchdog.py' -v
            touch "$out"
          '';
        meshtastic-bridge = checkPkgs.runCommand "meshtastic-bridge-tests"
          { nativeBuildInputs = [ checkPkgs.python3 ]; }
          ''
            cd ${self}
            python3 -B -m unittest discover -s tests -p 'test_meshtastic_bridge.py' -v
            touch "$out"
          '';
        esphome-policy = checkPkgs.runCommand "esphome-controller-policy"
          { nativeBuildInputs = [ checkPkgs.stdenv.cc checkPkgs.python3 checkPkgs.git ]; }
          ''
            c++ -std=c++17 -Wall -Wextra -Werror -I${self}/esphome \
              ${./tests/esphome-policy.cpp} -o policy-test
            ./policy-test
            python3 -B ${self}/tests/test_secret_scan.py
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
            cd ${self}
            python3 -B -m unittest discover -s tests/habibi-observer -v
            touch "$out"
          '';
      };

      devShells.${checkSystem}.default = checkPkgs.mkShell {
        packages = [
          checkPkgs.bash
          checkPkgs.gnumake
          checkPkgs.git
          (checkPkgs.python3.withPackages (python: [ python.websocket-client ]))
          checkPkgs.curl
          checkPkgs.openssl
        ];
        KIOSK_EXTENSION = kioskRuntime.grafanaKioskExtension;
        KIOSK_CAGE = "${kioskRuntime.grafanaKioskCage}/bin/cage";
        KIOSK_WLROOTS_LIB = "${checkPkgs.wlroots_0_20}/lib";
        KIOSK_CHROMIUM = "${checkPkgs.chromium}/bin/chromium";
      };

      formatter.${checkSystem} = checkPkgs.writeShellApplication {
        name = "rpi5-home-format";
        runtimeInputs = [
          checkPkgs.findutils
          checkPkgs.nixfmt
        ];
        text = ''
          find . -type f -name '*.nix' -not -path './.git/*' -print0 \
            | xargs -0 --no-run-if-empty nixfmt
        '';
      };
    };
}
