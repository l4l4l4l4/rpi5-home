"use strict";

const fs = require("node:fs");
const path = require("node:path");
const dashboard = require("./rpi5-home-dashboard.json");

function retargetRelay(flows) {
  // Only migrate the managed relay when it still uses the original address.
  const device = flows.find(node => node.id === "7270693500000010" &&
    node.type === "esphome-device" && node.host === "supermini-relay.local");
  if (!device) return false;

  const target = dashboard.find(node => node.id === device.id);
  const legacyName = "Super Mini Relay";
  device.host = target.host;
  if (device.name === legacyName) device.name = target.name;

  const input = flows.find(node => node.id === "7270693500000020" &&
    node.type === "esphome-in" && node.device === device.id);
  if (input?.name === `${legacyName}: сущности`) input.name = `${target.name}: сущности`;
  if (input?.topic === legacyName) input.topic = target.name;
  return true;
}

function seedDashboard(flowFile) {
  let flows;
  try {
    flows = JSON.parse(fs.readFileSync(flowFile, "utf8"));
  } catch (error) {
    if (error.code !== "ENOENT") throw error;
    flows = [];
  }

  const tab = dashboard.find(node => node.type === "tab");
  const retargeted = retargetRelay(flows);
  if (!flows.some(node => node.id === tab.id)) {
    const existing = new Set(flows.map(node => node.id));
    for (const node of dashboard) {
      if (!existing.has(node.id)) flows.push(node);
    }
  } else if (!retargeted) {
    return;
  }

  const stage = fs.mkdtempSync(`${flowFile}.seed-`);
  try {
    const staged = path.join(stage, "flows.json");
    fs.writeFileSync(staged, `${JSON.stringify(flows, null, 2)}\n`, { mode: 0o600 });
    fs.renameSync(staged, flowFile);
  } finally {
    fs.rmSync(stage, { recursive: true });
  }
}

seedDashboard(process.argv[2]);
