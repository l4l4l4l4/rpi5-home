"use strict";

const { readFileSync } = require("node:fs");
const { join } = require("node:path");

// Config-node IDs from rpi5-home-dashboard.json. Other devices use editor credentials.
const credentials = new Map([
  ["7270693500000010", "supermini-relay.key"],
  ["7270693500000011", "esp32-cam-scd40.key"]
]);

module.exports = function encryptionKeyFor(id) {
  const file = credentials.get(id);
  if (file === undefined) return undefined;

  const key = readFileSync(join(process.env.CREDENTIALS_DIRECTORY, file), "utf8").trim();
  if (!key) throw new Error(`Empty ESPHome systemd credential: ${file}`);
  return key;
};
