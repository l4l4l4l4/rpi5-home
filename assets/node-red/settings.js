"use strict";

const fs = require("fs");
const path = require("path");
const credentials = JSON.parse(fs.readFileSync(
  path.join(process.env.CREDENTIALS_DIRECTORY, "admin.json"), "utf8"));

module.exports = {
  uiHost: "100.80.29.52", // NetBird IP of rpi5-home
  flowFile: "flows.json",
  credentialSecret: credentials.credential_secret,
  adminAuth: {
    type: "credentials",
    users: credentials.users
  },
  contextStorage: { default: { module: "localfilesystem" } },
  // Install additional nodes through Nix, not runtime npm/palette downloads.
  externalModules: {
    autoInstall: false,
    palette: { allowInstall: false, allowUpload: false },
    modules: { allowInstall: false }
  },
  functionExternalModules: false
};
