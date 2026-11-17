{ pkgs, deviceBuilder ? false }:
let
  builder =
    if pkgs.stdenv.hostPlatform.isAarch64 then
      pkgs.esphome-device-builder.overrideAttrs (old: {
        # pytest-xdist appends --numprocesses=$NIX_BUILD_CORES after pytestFlags,
        # so -n 1 does not stick. On this pin that is 12 workers against a 30s
        # pytest-timeout; the timeout signal fires while formatting the failure
        # and crashes xdist. Serializing the collected suite under aarch64
        # emulation is not a usable system build. Version check still runs.
        # This package uses structuredAttrs: setup hooks only see `env`.
        env = (old.env or { }) // {
          dontUsePytestCheck = true;
        };
      })
    else
      pkgs.esphome-device-builder;
  package = if deviceBuilder then builder else pkgs.esphome;
  executable = if deviceBuilder then "esphome-device-builder" else "esphome";
in
pkgs.writeShellScriptBin executable ''
  # The pinned PlatformIO interpreter contains its dependencies, but not itself.
  # SDK installer subprocesses also import platformio.project.config.
  export PYTHONPATH="${pkgs.platformio-core}/${pkgs.python3.sitePackages}''${PYTHONPATH:+:$PYTHONPATH}"
  ${pkgs.lib.optionalString deviceBuilder ''
    export ESPHOME_USERNAME="''${ESPHOME_USERNAME:-''${USERNAME-}}"
    export ESPHOME_PASSWORD="''${ESPHOME_PASSWORD:-''${PASSWORD-}}"
    : "''${ESPHOME_USERNAME:?Dashboard username is required}"
    : "''${ESPHOME_PASSWORD:?Dashboard password is required}"
    unset USERNAME PASSWORD
  ''}
  exec ${pkgs.lib.getExe package} "$@"
''
