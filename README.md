# rpi5-home

Declarative NixOS configuration (`aarch64-linux`) for a Raspberry Pi 5 home appliance.

It combines audio routing, a resilient Wayland kiosk, local home-automation services, ESPHome device management, and a LAN router watchdog using classic Nix and `npins` (no flakes).

## Layout

- `npins/` — pinned `nixpkgs`, `nixos-hardware`, and `sops-nix` sources (`npins show`, `npins update`).
- `system.nix` — NixOS `eval-config.nix` entrypoint for `nixos-rebuild --no-flake --file ./system.nix`.
- `default.nix` / `shell.nix` — helper packages, checks, formatter, and dev shell.
- `hosts/rpi5-home/` — host hardware, boot, networking, and service wiring.
- `modules/lan-audio.nix` — PipeWire, BlueZ (LDAC sink), ROC network audio receiver, and USB DAC routing.
- `modules/grafana-kiosk.nix` — Cage/Chromium playlist kiosk with an embedded local outage page, bounded health probing, and exponential restart supervision.
- `modules/domovoy.nix` — local MQTT dashboard and SQLite historian (uses `sources.domovoy` when pinned in `npins`, otherwise `../domovoy`).
- `modules/esphome.nix` — ESPHome device management and runtime secret wiring.
- `modules/meshtastic-bridge.nix` — Meshtastic bridge service.
- `modules/router-watchdog.nix` — dual-protocol (ICMP + TCP/443) external connectivity monitor with a persistent fsync'd one-attempt latch before requesting a LAN gateway reboot.
- `modules/habibi-observer.nix` — local node telemetry observer.
- `esphome/` — declarative ESPHome device definitions.
- `secrets/` — `sops-nix` age-encrypted secrets.

## Secrets

Runtime credentials live in `secrets/` encrypted with `sops` (age).
Secrets are decrypted to runtime paths by `sops-nix` or extracted locally with `umask 077` for ESPHome builds; plaintext credentials never enter the Nix store.

## Validation and deployment

```sh
make eval          # evaluate system.build.toplevel derivation
make build         # build full aarch64-linux system closure
make check         # run all test derivations
make fmt           # format Nix expressions
make deploy        # build and switch on TARGET (default: boobay@rpi5-home.local)
```

Direct deploy command (without `make`):

```sh
nixos-rebuild switch --no-flake --file ./system.nix \
  --build-host boobay@rpi5-home.local \
  --target-host boobay@rpi5-home.local \
  --elevate=sudo
```

ESPHome firmware helpers (`DEVICE` defaults to `plant-relay`):

```sh
make validate DEVICE=plant-relay
make compile  DEVICE=plant-relay
make flash    DEVICE=plant-relay PORT=plant-relay.local
make logs     DEVICE=plant-relay
```

Router watchdog note: the watchdog requires 5 seconds of continuous total failure across `1.1.1.1`, `8.8.8.8`, and `9.9.9.9` before attempting a gateway restart, writes a persistent latch at `/var/lib/router-watchdog/reboot-pending` so it will never reboot-loop during an ISP outage, and only rearms after 30 seconds of continuous recovery.
