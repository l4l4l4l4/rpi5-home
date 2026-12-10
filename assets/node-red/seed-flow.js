"use strict";

const fs = require("node:fs");
const path = require("node:path");
const dashboard = require("./rpi5-home-dashboard.json");

function seedDashboard(flowFile) {
  let flows;
  try {
    flows = JSON.parse(fs.readFileSync(flowFile, "utf8"));
  } catch (error) {
    if (error.code !== "ENOENT") throw error;
    flows = [];
  }

  const tab = dashboard.find(node => node.type === "tab");
  if (flows.some(node => node.id === tab.id)) return;

  const existing = new Set(flows.map(node => node.id));
  for (const node of dashboard) {
    if (!existing.has(node.id)) flows.push(node);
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
