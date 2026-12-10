"use strict";

const fs = require("fs");
const path = require("path");
const credentials = JSON.parse(fs.readFileSync(
  path.join(process.env.CREDENTIALS_DIRECTORY, "admin.json"), "utf8"));
const palette = process.env.RPI5_HOME_NODE_RED_PALETTE;
const { compare } = require(path.join(palette, "node_modules/bcryptjs"));
const dashboardAuth = require("./dashboard-auth");

module.exports = {
  uiHost: "100.80.29.52", // NetBird IP of rpi5-home
  flowFile: "flows.json",
  credentialSecret: credentials.credential_secret,
  adminAuth: {
    type: "credentials",
    users: credentials.users
  },
  nodesDir: palette,
  dashboard: dashboardAuth(credentials.users, compare),
  contextStorage: { default: { module: "localfilesystem" } },
  // Install additional nodes through Nix, not runtime npm/palette downloads.
  externalModules: {
    autoInstall: false,
    palette: { allowInstall: false, allowUpload: false },
    modules: { allowInstall: false }
  },
  functionExternalModules: false
};
