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
pkgs.runCommand executable { } ''
  mkdir -p "$out/bin"
  {
    echo "#!${pkgs.runtimeShell} -e"
    # The pinned PlatformIO interpreter contains its dependencies, but not itself.
    # SDK installer subprocesses also import platformio.project.config.
    echo 'export PYTHONPATH="${pkgs.platformio-core}/${pkgs.python3.sitePackages}''${PYTHONPATH:+:$PYTHONPATH}"'
    ${pkgs.lib.optionalString deviceBuilder ''
      cat <<'EOF'
export ESPHOME_USERNAME="''${ESPHOME_USERNAME:-''${USERNAME-}}"
export ESPHOME_PASSWORD="''${ESPHOME_PASSWORD:-''${PASSWORD-}}"
: "''${ESPHOME_USERNAME:?Dashboard username is required}"
: "''${ESPHOME_PASSWORD:?Dashboard password is required}"
unset USERNAME PASSWORD
EOF
    ''}
    # Work around upstream nixpkgs double-quoting of makeWrapperArgs values
    # (which sets PROTOCOL_BUFFERS_PYTHON_IMPLEMENTATION="'python'" and breaks protobuf/validate_tz).
    sed -E \
      -e '1d' \
      -e "s|^export PROTOCOL_BUFFERS_PYTHON_IMPLEMENTATION=.*|export PROTOCOL_BUFFERS_PYTHON_IMPLEMENTATION='python'|" \
      -e "s|^export ESPHOME_USE_SUBPROCESS=.*|export ESPHOME_USE_SUBPROCESS=|" \
      "${pkgs.lib.getExe package}"
  } > "$out/bin/${executable}"
  chmod +x "$out/bin/${executable}"
''
