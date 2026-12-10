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

  # The ESPHome node's editor endpoints must use Node-RED's admin authorization.
  postConfigure = ''
    substituteInPlace node_modules/node-red-contrib-esphome/build/nodes/api.js \
      --replace-fail "NODE_PATH + 'discovery', (" "NODE_PATH + 'discovery', RED.auth.needsPermission('flows.read'), (" \
      --replace-fail "NODE_PATH + 'entities', (" "NODE_PATH + 'entities', RED.auth.needsPermission('flows.read'), ("
  '';
}
