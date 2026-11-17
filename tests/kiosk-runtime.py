#!/usr/bin/env python3
"""Exercise packaged content scripts, real document navigation and pinned output math.

Only the extension's origin match is changed for the loopback HTTP fixture.
No Grafana DOM, synthetic DOM or production endpoint is used.
"""
import ctypes
import glob
import http.server
import json
import os
from pathlib import Path
import shutil
import runpy
import signal
import sys
import subprocess
import tempfile
import threading
import time
import urllib.parse
import urllib.request

import websocket


ROOT = Path(__file__).resolve().parent.parent
PRIMARY = "habibi-service-health"
OTHERS = ["habibi-containers", "traefik-traffic-domains", "habibi-errors-logs", "habibi-backup-capacity"]


class CDP:
    def __init__(self, url):
        self.socket = websocket.create_connection(url, timeout=15, suppress_origin=True)
        self.sequence = 0
        self.events = []

    def call(self, method, **params):
        self.sequence += 1
        self.socket.send(json.dumps({"id": self.sequence, "method": method, "params": params}))
        while True:
            msg = json.loads(self.socket.recv())
            if msg.get("id") == self.sequence:
                assert "error" not in msg, msg
                return msg.get("result", {})
            self.events.append(msg)

    def evaluate(self, expression):
        result = self.call("Runtime.evaluate", expression=expression, returnByValue=True)
        assert "exceptionDetails" not in result, result
        return result["result"].get("value")

    def advance(self, milliseconds):
        self.events.clear()
        self.call("Emulation.setVirtualTimePolicy", policy="pauseIfNetworkFetchesPending", budget=milliseconds)
        while not any(e.get("method") == "Emulation.virtualTimeBudgetExpired" for e in self.events):
            self.events.append(json.loads(self.socket.recv()))

def compositor_smoke(exit_code=None):
    output_state = runpy.run_path(str(ROOT / "tests/kiosk-output.py"))["output_state"]
    with tempfile.TemporaryDirectory(prefix="kiosk-compositor-") as directory:
        ready = Path(directory) / "primary-ready.json"
        terminated = Path(directory) / "primary-term"
        finish = Path(directory) / "primary-exit"
        primary = """
import json, os, signal, sys, time
from pathlib import Path
def stop(signum, frame):
    Path(sys.argv[2]).write_text(str(signum))
    sys.exit(0)
signal.signal(signal.SIGTERM, stop)
ready = Path(sys.argv[1])
temporary = ready.with_suffix(".tmp")
temporary.write_text(json.dumps({
    "pid": os.getpid(), "parent": os.getppid(), "group": os.getpgrp(),
}))
temporary.replace(ready)
while True:
    if Path(sys.argv[3]).exists():
        sys.exit(int(Path(sys.argv[3]).read_text()))
    time.sleep(0.05)
"""
        environment = os.environ | {
            "XDG_RUNTIME_DIR": directory,
            "WLR_BACKENDS": "headless",
            "WLR_RENDERER": "pixman",
            "WLR_HEADLESS_OUTPUTS": "1",
            "WLR_LIBINPUT_NO_DEVICES": "1",
        }
        environment.pop("WAYLAND_DISPLAY", None)
        environment.pop("DISPLAY", None)
        with (Path(directory) / "cage.log").open("w") as log:
            cage = subprocess.Popen([
                os.environ["KIOSK_CAGE"], "--", sys.executable,
                "-c", primary, str(ready), str(terminated), str(finish),
            ], env=environment, stdout=log, stderr=log, start_new_session=True)
            try:
                deadline = time.monotonic() + 15
                path = Path(directory) / "wayland-0"
                while not path.exists() or not ready.exists():
                    assert cage.poll() is None, (Path(directory) / "cage.log").read_text()
                    assert time.monotonic() < deadline, "Headless Cage output did not appear"
                    time.sleep(0.05)
                outputs = output_state(str(path))
                assert len(outputs) == 1, outputs
                output = outputs[0]
                width, height, _ = output["mode"]
                assert width > height, output
                assert output["transform"] == 1, output
                assert output["scale"] == 1, output
                assert output["logicalSize"] == [height, width], output
                print("Real patched Cage/wlroots headless output:", json.dumps(output))
                child = json.loads(ready.read_text())
                assert child["parent"] == cage.pid, child
                assert child["group"] == cage.pid, child
                started = time.monotonic()
                if exit_code is None:
                    # Signal ONLY Cage, as on the Pi after PAM moves processes
                    # outside cage-tty1.service's cgroup. Group TERM masks the bug.
                    cage.terminate()
                else:
                    finish.write_text(str(exit_code))
                try:
                    result = cage.wait(timeout=19)
                except subprocess.TimeoutExpired:
                    raise AssertionError(
                        "Cage lifecycle hung: primary TERM received="
                        + str(terminated.exists())
                    ) from None
                elapsed = time.monotonic() - started
                assert result == (0 if exit_code is None else exit_code), result
                assert elapsed < 20, elapsed
                if exit_code is None:
                    assert terminated.read_text() == str(signal.SIGTERM)
                else:
                    assert not terminated.exists(), "Natural exit was replaced by TERM"
                assert not Path(f"/proc/{child['pid']}").exists(), child
                try:
                    os.killpg(cage.pid, 0)
                except ProcessLookupError:
                    pass
                else:
                    raise AssertionError("Cage-only shutdown left an orphan in its process group")
                if exit_code is None:
                    print(f"Real Cage-only SIGTERM: primary received TERM/exited0, "
                          f"Cage exited0 in {elapsed:.3f}s, no SIGKILL or orphan")
                else:
                    print(f"Real Cage natural primary exit: Cage preserved exit{exit_code} "
                          f"in {elapsed:.3f}s, no TERM or orphan")
            finally:
                # Failure containment only, never the successful lifecycle path.
                # Preserve process-group cleanup even if Cage has already exited.
                try:
                    os.killpg(cage.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                try:
                    cage.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    os.killpg(cage.pid, signal.SIGKILL)
                    cage.wait()
                try:
                    os.killpg(cage.pid, 0)
                except ProcessLookupError:
                    pass
                else:
                    raise AssertionError("Isolated Cage fixture process group survived cleanup")



def output_math():
    class Box(ctypes.Structure):
        _fields_ = [(name, ctypes.c_int) for name in ("x", "y", "width", "height")]

    library = ctypes.CDLL(glob.glob(os.environ["KIOSK_WLROOTS_LIB"] + "/libwlroots-*.so")[0])
    library.wlr_output_transform_invert.argtypes = [ctypes.c_int]
    library.wlr_output_transform_invert.restype = ctypes.c_int
    library.wlr_box_transform.argtypes = [ctypes.POINTER(Box), ctypes.POINTER(Box), ctypes.c_int, ctypes.c_int, ctypes.c_int]
    # Cage's scene renderer maps logical coordinates through the INVERSE output
    # transform, not through the nominal counter-clockwise enum a second time.
    inverse = library.wlr_output_transform_invert(1)  # wlr-randr --transform 90
    for x, y in ((0, 0), (767, 0), (0, 1359), (767, 1359)):
        native = Box()
        library.wlr_box_transform(ctypes.byref(native), ctypes.byref(Box(x, y, 1, 1)), inverse, 768, 1360)
        # The physical television is clockwise 90 degrees: native (x,y) is
        # seen at (767-y,x). Each portrait corner must land back on itself.
        assert (767 - native.y, native.x) == (x, y), (x, y, native.x, native.y)
    print("Pinned wlroots: transform90 + physical clockwise90 preserves all portrait corners (768x1360)")


def browser_smoke(extension, others):
    requests = []
    items = [PRIMARY, *others]

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            requests.append(self.path)
            if self.path.startswith("/apis/playlist.grafana.app/"):
                body = json.dumps({"spec": {"interval": "60s", "items": [
                    {"type": "dashboard_by_uid", "value": uid} for uid in items
                ]}}).encode()
                content_type = "application/json"
            else:
                uid = self.path.split("?")[0].removeprefix("/d/")
                # The browser must finish a real slow request before displaying
                # its result. A fresh document cannot fit in a secondary slot.
                body = ("""<!doctype html><title>Dashboard fixture</title>
                    <body><h1>Loading</h1><script>
                    const uid = %s;
                    if (location.pathname.startsWith('/d/')) {
                      // Grafana canonicalizes the route without reloading the document.
                      history.replaceState(null, '', '/d/' + encodeURIComponent(uid) +
                        '/fixture-title?kiosk&orgId=1&from=now-6h&to=now');
                    }
                    window.kioskVisibleSince = performance.timeOrigin + performance.now();
                    document.addEventListener('visibilitychange', event => {
                      if (document.visibilityState === 'visible') {
                        window.kioskVisibleSince = performance.timeOrigin + event.timeStamp;
                      }
                    });
                    fetch('/api/ds/query', {method: 'POST', body: uid})
                      .then(response => response.json())
                      .then(data => {
                        document.querySelector('h1').textContent = uid + ':' + data.value;
                        document.body.dataset.rendered = uid;
                      });
                    </script></body>""" % json.dumps(uid)).encode()
                content_type = "text/html"
            self.send_response(200)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_POST(self):
            self.rfile.read(int(self.headers.get("Content-Length", "0")))
            time.sleep(3)
            body = b'{"value":42}'
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *_):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    origin = f"http://127.0.0.1:{server.server_port}"
    with tempfile.TemporaryDirectory(prefix="kiosk-runtime-") as directory:
        directory = Path(directory)
        fixture_extension = directory / "extension"
        shutil.copytree(extension, fixture_extension)
        manifest = json.loads((fixture_extension / "manifest.json").read_text())
        for script in manifest["content_scripts"]:
            script["matches"] = ["http://127.0.0.1/*"]
        manifest["host_permissions"] = ["http://127.0.0.1/*"]
        (fixture_extension / "manifest.json").chmod(0o600)
        (fixture_extension / "manifest.json").write_text(json.dumps(manifest))
        bootstrap_url = origin + "/d/" + PRIMARY + "?kiosk&habibi-playlist=habibi-tv"
        fixture_config = fixture_extension / "playlist-config.js"
        fixture_config.chmod(0o600)
        fixture_config.write_text("const kioskPlaylistConfig = " + json.dumps({
            "origin": origin, "playlistUid": "habibi-tv", "primaryUid": PRIMARY,
            "bootstrapUrl": bootstrap_url,
            "retryMilliseconds": 1000,
        }) + ";")
        profile = directory / "profile"
        with (directory / "chromium.log").open("w") as log:
            browser = subprocess.Popen([
                os.environ["KIOSK_CHROMIUM"], "--headless=new", "--disable-gpu",
                "--no-first-run", "--no-default-browser-check", "--remote-debugging-port=0",
                f"--user-data-dir={profile}", f"--disable-extensions-except={fixture_extension}",
                f"--load-extension={fixture_extension}",
                bootstrap_url,
            ], stdout=log, stderr=log, start_new_session=True)
            cdp = None
            clients = {}
            try:
                deadline = time.monotonic() + 20
                port_file = profile / "DevToolsActivePort"
                while not port_file.exists():
                    assert browser.poll() is None, (directory / "chromium.log").read_text()
                    assert time.monotonic() < deadline, "Chromium debugging endpoint did not appear"
                    time.sleep(0.05)
                port = int(port_file.read_text().splitlines()[0])

                def targets():
                    with urllib.request.urlopen(f"http://127.0.0.1:{port}/json/list") as response:
                        return json.load(response)

                def client(target):
                    if target["id"] not in clients:
                        clients[target["id"]] = CDP(target["webSocketDebuggerUrl"])
                    return clients[target["id"]]

                # Accept only a fully painted active dashboard. URL changes on
                # their own cannot pass this consumer-visible assertion.
                deadline = time.monotonic() + 50
                surfaces = {}
                bootstraps = set()
                while True:
                    for target in targets():
                        if (target["id"] in bootstraps or target["type"] != "page"
                                or not target["url"].startswith(origin + "/d/")):
                            continue
                        page = client(target)
                        state = page.evaluate(
                            "({uid:document.body?.dataset.rendered,visible:document.visibilityState,"
                            "origin:performance.timeOrigin,path:location.pathname,search:location.search,"
                            "bootstrap:performance.getEntriesByType('navigation')"
                            ".some(n=>n.name.includes('habibi-playlist='))})")
                        if state["bootstrap"]:
                            # Navigation timing retains the original URL after
                            # canonicalization; this temporary document will close.
                            bootstraps.add(target["id"])
                            continue
                        if state.get("uid") in items:
                            surfaces[state["uid"]] = (target, state["origin"])
                    if len(surfaces) == len(items):
                        primary = client(surfaces[PRIMARY][0])
                        if primary.evaluate("document.visibilityState") == "visible":
                            break
                    assert time.monotonic() < deadline, (
                        "Slow dashboards never became painted reusable surfaces", sorted(surfaces), requests)
                    time.sleep(0.05)

                cdp = client(surfaces[PRIMARY][0])
                observed = []
                first_cycle = None
                stop_worker = True
                deadline = time.monotonic() + 65
                unstable_since = None
                while True:
                    visible = []
                    for uid, (target, document_origin) in surfaces.items():
                        page = client(target)
                        state = page.evaluate(
                            "({uid:document.body?.dataset.rendered,visible:document.visibilityState,"
                            "origin:performance.timeOrigin,path:location.pathname,search:location.search,"
                            "visibleSince:window.kioskVisibleSince})")
                        assert state["uid"] == uid and state["origin"] == document_origin, state
                        assert state["path"].split("/")[1:3] == ["d", uid], state
                        assert urllib.parse.parse_qs(state["search"].removeprefix("?"), keep_blank_values=True).get("kiosk") == [""], state
                        if state["visible"] == "visible":
                            visible.append((uid, state["visibleSince"] / 1000))
                    now = time.monotonic()
                    # Activation can occur between sequential CDP replies:
                    # that mixed snapshot can count either zero or two tabs.
                    # A stable painted owner must reappear within 100ms.
                    if len(visible) != 1:
                        if unstable_since is None:
                            unstable_since = now
                        assert now - unstable_since < 0.1, (visible, observed)
                        continue
                    unstable_since = None
                    if not observed or observed[-1][0] != visible[0][0]:
                        observed.append(visible[0])
                        if len(observed) == 1:
                            first_cycle = visible[0][1]
                    if stop_worker and len(observed) == 2:
                        # Real MV3 worker suspension must not lose ownership or
                        # reset the clock midway through the short slots.
                        cdp.call("ServiceWorker.enable")
                        cdp.call("ServiceWorker.stopAllWorkers")
                        stop_worker = False
                    if len(observed) == 2 * len(items) + 1:
                        break
                    assert now < deadline, ("Playlist stopped after worker suspension", observed)
                    time.sleep(0.025)
                assert [uid for uid, _ in observed] == items * 2 + [PRIMARY], observed
                for index in range(1, len(observed)):
                    previous = observed[index - 1]
                    expected = 20 if previous[0] == PRIMARY else 10 / len(others)
                    elapsed = observed[index][1] - previous[1]
                    # Measure the browser's visibility events, not the end of
                    # sequential CDP polling, which can sample a slot late.
                    assert abs(elapsed - expected) < 0.35, (previous[0], elapsed, expected)
                assert abs(observed[-1][1] - first_cycle - 60) < 0.35, observed
                assert not any(p.startswith("/playlists/play/") for p in requests), requests
                # An unrelated dashboard must neither rotate nor be stolen by
                # timers from the now-hidden owned kiosk surfaces.
                manual = cdp.call("Target.createTarget", url=origin + "/d/manual?kiosk")
                target = next(t for t in targets() if t["id"] == manual["targetId"])
                page = client(target)
                cdp.call("Target.activateTarget", targetId=target["id"])
                time.sleep(3)
                manual_state = page.evaluate("[location.pathname,document.visibilityState]")
                assert manual_state[0].split("/")[1:3] == ["d", "manual"] and manual_state[1] == "visible", manual_state
                print(f"Real Chromium: two painted cached cycles,20s + {len(others)}×"
                      f"{10/len(others):.6f}s, worker suspension survived, unrelated tab retained")
            finally:
                for page in clients.values():
                    page.socket.close()
                # Own every profile writer, not only Chromium's parent process:
                # children can outlive it briefly and race TemporaryDirectory.
                try:
                    os.killpg(browser.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                try:
                    browser.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    os.killpg(browser.pid, signal.SIGKILL)
                    browser.wait()
                deadline = time.monotonic() + 10
                while True:
                    try:
                        os.killpg(browser.pid, 0)
                    except ProcessLookupError:
                        break
                    if time.monotonic() >= deadline:
                        os.killpg(browser.pid, signal.SIGKILL)
                        raise AssertionError("Chromium fixture process group survived cleanup")
                    time.sleep(0.05)
    server.shutdown()
    server.server_close()


if __name__ == "__main__":
    output_math()
    compositor_smoke()
    compositor_smoke(exit_code=17)
    artifact = Path(os.environ["KIOSK_EXTENSION"])
    browser_smoke(artifact, OTHERS)
    # Non-dividing cardinality catches per-item10s and rounded-total drift.
    browser_smoke(artifact, [*OTHERS[:2], "additional-dashboard"])
