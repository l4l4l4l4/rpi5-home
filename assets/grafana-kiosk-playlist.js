/* Grafana has one playlist-wide interval. Keep its dashboard inventory, but
 * rotate complete cached tabs: 20s Habibi, then 10s shared by all other items.
 * A foreground document owns each absolute deadline, not an MV3 worker timer.
 */
(() => {
  "use strict";
  const config = kioskPlaylistConfig;
  let timer;

  function clock(state) {
    clearTimeout(timer);
    if (!state?.started || document.visibilityState !== "visible") return;
    const now = Date.now();
    const elapsed = Math.max(0, now - state.started);
    const cycle = Math.floor(elapsed / 30000);
    const position = elapsed - cycle * 30000;
    const others = state.tabs.length - 1;
    const index = position < 20000 ? 0 :
      1 + Math.min(others - 1, Math.floor((position - 20000) * others / 10000));
    const uid = decodeURIComponent(location.pathname.split("/")[2] || "");
    if (uid !== state.tabs[index].uid) {
      chrome.runtime.sendMessage({ type: "advance", started: state.started }).then(result => {
        if (result?.error) console.error("Grafana kiosk rotation unavailable", result.error);
      });
      return;
    }
    // Round only the absolute boundary, preserving the 10s total for thirds.
    const end = position < 20000 ? 20000 : 20000 + 10000 * index / others;
    const deadline = Math.ceil(state.started + cycle * 30000 + end);
    timer = setTimeout(() => clock(state), Math.max(1, deadline - now));
  }

  chrome.runtime.onMessage.addListener((message, _sender, respond) => {
    if (message.type === "paint") {
      requestAnimationFrame(() => requestAnimationFrame(() => respond(true)));
      return true;
    }
    if (message.type === "clock") clock(message.state);
    return false;
  });

  async function start() {
    try {
      const response = await fetch(
        `/apis/playlist.grafana.app/v0alpha1/namespaces/default/playlists/${encodeURIComponent(config.playlistUid)}`,
        { signal: AbortSignal.timeout(5000) });
      if (!response.ok) throw new Error(`Playlist HTTP ${response.status}`);
      const playlist = await response.json();
      const items = playlist.spec.items;
      if (!Array.isArray(items) || items.length < 2 ||
          items.some(item => item.type !== "dashboard_by_uid" || typeof item.value !== "string" || !item.value)) {
        throw new Error("Kiosk requires the server playlist's explicit dashboard UIDs");
      }
      const primary = items.find(item => item.value === config.primaryUid);
      if (!primary) throw new Error("Habibi monitoring is missing from the playlist");
      const result = await chrome.runtime.sendMessage({ type: "start", uids: [
        primary.value, ...items.filter(item => item !== primary).map(item => item.value),
      ] });
      if (result?.error) throw new Error(result.error);
    } catch (error) {
      console.error("Grafana kiosk playlist unavailable", error);
      const html = document.documentElement || document.appendChild(document.createElement("html"));
      const body = document.createElement("body");
      body.textContent = "Monitoring playlist temporarily unavailable. Retrying automatically.";
      html.replaceChildren(body);
      setTimeout(() => location.replace(config.bootstrapUrl), config.retryMilliseconds);
    }
  }

  const params = new URLSearchParams(location.search);
  if (location.pathname.startsWith("/d/") && params.has("kiosk")) {
    document.addEventListener("visibilitychange", () => {
      clearTimeout(timer);
      if (document.visibilityState === "visible") {
        chrome.runtime.sendMessage({ type: "state" }).then(state => clock(state));
      }
    });
    if (params.get("habibi-playlist") === config.playlistUid) start();
    else chrome.runtime.sendMessage({ type: "state" }).then(state => clock(state));
  }
})();
