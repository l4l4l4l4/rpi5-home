/* Cache complete dashboard documents, not routes in Grafana's React shell.
 * The visible document owns the clock; this worker may be suspended between
 * switches. Only extension-owned tabs in the original window can be activated.
 */
importScripts("playlist-config.js");

const config = kioskPlaylistConfig;
const key = "grafana-kiosk-surfaces-v2";
const loading = new Map();
const filter = { urls: [`${config.origin}/*`] };
const delay = milliseconds => new Promise(resolve => setTimeout(resolve, milliseconds));
let pending = Promise.resolve();

chrome.webRequest.onBeforeRequest.addListener(request => {
  const load = loading.get(request.tabId);
  if (load && request.type !== "websocket") {
    load.requests.add(request.requestId);
    load.changed = Date.now();
  }
}, filter);
function requestFinished(request) {
  const load = loading.get(request.tabId);
  if (load) {
    load.requests.delete(request.requestId);
    load.changed = Date.now();
  }
}
chrome.webRequest.onCompleted.addListener(requestFinished, filter);
chrome.webRequest.onErrorOccurred.addListener(requestFinished, filter);

async function state() {
  return (await chrome.storage.session.get(key))[key];
}
async function ownedActive(current, senderId) {
  const [active] = await chrome.tabs.query({ active: true, windowId: current.windowId });
  return active && (current.tabs.some(tab => tab.id === active.id) ||
    (!current.started && active.id === current.bootstrapId)) &&
    (senderId === undefined || active.id === senderId);
}
function isDashboard(url, path) {
  const route = new URL(url);
  return route.origin === config.origin &&
    (route.pathname === path || route.pathname.startsWith(`${path}/`)) &&
    route.searchParams.has("kiosk");
}
async function warm(current, tab) {
  if (!await ownedActive(current)) throw new Error("Kiosk window is no longer active");
  const path = `/d/${encodeURIComponent(tab.uid)}`;
  const url = `${config.origin}${path}?kiosk`;
  const load = { requests: new Set(), changed: Date.now() };
  loading.set(tab.id, load);
  try {
    await chrome.tabs.update(tab.id, { active: true, url });
    const deadline = Date.now() + 45000;
    while (Date.now() < deadline) {
      const actual = await chrome.tabs.get(tab.id);
      if (!await ownedActive(current, tab.id)) throw new Error("Kiosk tab was deselected");
      if (actual.status === "complete" && isDashboard(actual.url, path) &&
          load.requests.size === 0 && Date.now() - load.changed >= 300) {
        await chrome.tabs.sendMessage(tab.id, { type: "paint" });
        return;
      }
      await delay(100);
    }
    throw new Error(`Dashboard did not finish loading: ${tab.uid}`);
  } finally {
    loading.delete(tab.id);
  }
}
async function start(message, sender) {
  if (!isDashboard(sender.url, `/d/${encodeURIComponent(config.primaryUid)}`)) {
    throw new Error("Invalid playlist owner");
  }
  const uids = message.uids;
  if (!Array.isArray(uids) || uids.length < 2 || uids[0] !== config.primaryUid ||
      uids.some(uid => typeof uid !== "string" || !uid) ||
      new Set(uids).size !== uids.length) throw new Error("Invalid dashboard inventory");
  const previous = await state();
  if (previous?.windowId === sender.tab.windowId) {
    const existing = await chrome.tabs.query({ windowId: previous.windowId });
    const obsolete = previous.tabs.filter(tab => tab.id !== sender.tab.id &&
      existing.some(actual => actual.id === tab.id)).map(tab => tab.id);
    if (obsolete.length) await chrome.tabs.remove(obsolete);
  }
  const bootstrapId = sender.tab.id;
  const current = {
    windowId: sender.tab.windowId, started: null, bootstrapId, tabs: [],
  };
  for (const uid of uids) {
    const tab = await chrome.tabs.create({ windowId: current.windowId, active: false, url: "about:blank" });
    current.tabs.push({ id: tab.id, uid });
  }
  await chrome.storage.session.set({ [key]: current });
  try {
    for (const tab of current.tabs) await warm(current, tab);
    if (!await ownedActive(current)) throw new Error("Kiosk window is no longer active");
    current.started = Date.now();
    delete current.bootstrapId;
    await chrome.storage.session.set({ [key]: current });
    await chrome.tabs.update(current.tabs[0].id, { active: true });
    await chrome.tabs.sendMessage(current.tabs[0].id, { type: "clock", state: current });
    await chrome.tabs.remove(bootstrapId);
  } catch (error) {
    if (await ownedActive(current)) {
      await delay(config.retryMilliseconds);
      if (await ownedActive(current)) {
        await chrome.tabs.update(bootstrapId, { active: true, url: config.bootstrapUrl });
      }
    }
    throw error;
  }
  return current;
}
async function handle(message, sender) {
  if (message.type === "start") return start(message, sender);
  const current = await state();
  if (!current?.started || !current.tabs.some(tab => tab.id === sender.tab.id)) return null;
  if (message.type === "state") return current;
  if (message.type === "advance" && message.started === current.started &&
      await ownedActive(current, sender.tab.id)) {
    const elapsed = Math.max(0, Date.now() - current.started) % 30000;
    const index = elapsed < 20000 ? 0 :
      1 + Math.min(current.tabs.length - 2, Math.floor((elapsed - 20000) * (current.tabs.length - 1) / 10000));
    await chrome.tabs.update(current.tabs[index].id, { active: true });
    await chrome.tabs.sendMessage(current.tabs[index].id, { type: "clock", state: current });
  }
  return current;
}
chrome.runtime.onMessage.addListener((message, sender, respond) => {
  if (sender.id !== chrome.runtime.id || !sender.tab || sender.frameId !== 0) return false;
  const result = pending.then(() => handle(message, sender));
  pending = result.catch(() => {});
  result.then(respond, error => respond({ error: error.message }));
  return true;
});
chrome.tabs.onActivated.addListener(async ({ tabId }) => {
  const current = await state();
  if (current?.started && current.tabs.some(tab => tab.id === tabId)) {
    chrome.tabs.sendMessage(tabId, { type: "clock", state: current }).catch(() => {});
  }
});
