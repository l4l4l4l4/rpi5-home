{ buildNpmPackage, lib }:

buildNpmPackage {
  pname = "rpi5-home-node-red-palette";
  version = "1.0.0";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./package.json
      ./package-lock.json
    ];
  };
  npmDepsHash = "sha256-S3YMAHC2mvFSdfmqRZ4tfHTFxwjgHIzo6IodnypEIoE=";
  npmFlags = [ "--ignore-scripts" ];
  dontNpmBuild = true;

  # Keep editor endpoints authenticated and read managed device keys from systemd.
  postConfigure = ''
    esphome_nodes=node_modules/node-red-contrib-esphome/build/nodes
    substituteInPlace "$esphome_nodes/api.js" \
      --replace-fail "NODE_PATH + 'discovery', (" "NODE_PATH + 'discovery', RED.auth.needsPermission('flows.read'), (" \
      --replace-fail "NODE_PATH + 'entities', (" "NODE_PATH + 'entities', RED.auth.needsPermission('flows.read'), ("
    install -m 0644 ${./esphome-credentials.js} "$esphome_nodes/esphome-credentials.js"
    substituteInPlace "$esphome_nodes/device.js" \
      --replace-fail '"use strict";' '"use strict";
    const encryptionKeyFor = require("./esphome-credentials");' \
      --replace-fail 'if (self.credentials.encryptionkey) {' 'const encryptionKey = encryptionKeyFor(self.id) ?? self.credentials.encryptionkey;
            if (encryptionKey) {' \
      --replace-fail 'encryptionKey: self.credentials.encryptionkey' 'encryptionKey'
  '';
}
