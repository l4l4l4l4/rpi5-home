import argparse
import asyncio
import contextlib
import http.client
import http.cookiejar
from html.parser import HTMLParser
import json
import os
from pathlib import Path
import signal
import socket
import time
import urllib.parse
import urllib.request


class OutagePolicy:
    def __init__(self, latch, failure_seconds, recovery_seconds):
        self.latch = latch
        self.failure_seconds = failure_seconds
        self.recovery_seconds = recovery_seconds
        self.failed_since = None
        self.healthy_since = None
        self.last_sample = None

    def observe(self, healthy, now):
        # A suspended process has no evidence about the missing interval.
        if self.last_sample is not None and now - self.last_sample > 5:
            self.failed_since = self.healthy_since = None
        self.last_sample = now
        if healthy:
            self.failed_since = None
            if self.healthy_since is None:
                self.healthy_since = now
            if now - self.healthy_since >= self.recovery_seconds and self.latch.exists():
                self.latch.unlink()
                print("Stable internet recovery; reboot protection rearmed", flush=True)
            return False
        self.healthy_since = None
        if self.failed_since is None:
            self.failed_since = now
        return now - self.failed_since >= self.failure_seconds and not self.latch.exists()

    def mark_attempt(self):
        # Persist before sending: a lost HTTP response must never cause a retry.
        fd = os.open(self.latch, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        try:
            os.write(fd, b"Reboot attempted; waiting for stable internet recovery\n")
            os.fsync(fd)
        finally:
            os.close(fd)
        directory = os.open(self.latch.parent, os.O_DIRECTORY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)


class RestartForm(HTMLParser):
    def __init__(self):
        super().__init__()
        self.inside = False
        self.fields = {}
        self.found = False

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if tag == "form":
            self.inside = (
                attrs.get("action") == "/goform/ad_restart_gateway"
                and attrs.get("method", "").lower() == "post"
            )
            self.found |= self.inside
        if tag == "input" and self.inside and attrs.get("name"):
            self.fields[attrs["name"]] = attrs.get("value", "")

    def handle_endtag(self, tag):
        if tag == "form":
            self.inside = False


class SameOriginRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, request, response, code, message, headers, url):
        original = urllib.parse.urlsplit(request.full_url)
        target = urllib.parse.urlsplit(url)
        if (original.scheme, original.netloc) != (target.scheme, target.netloc):
            raise ValueError("Router redirected to another origin")
        return super().redirect_request(request, response, code, message, headers, url)


class Router:
    def __init__(self, url, username, password):
        parsed = urllib.parse.urlsplit(url)
        if parsed.scheme not in ("http", "https") or not parsed.hostname or parsed.username or parsed.password:
            raise ValueError("ROUTER_URL must be an HTTP(S) origin without credentials")
        if parsed.path not in ("", "/") or parsed.query or parsed.fragment:
            raise ValueError("ROUTER_URL must not include a path, query or fragment")
        self.url = url.rstrip("/")
        self.login_fields = {
            "username_login": username,
            "password_login": password,
            "language_selector": "en",
        }
        self.client = urllib.request.build_opener(
            urllib.request.ProxyHandler({}),
            SameOriginRedirect(),
            urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()),
        )

    def request(self, path, fields=None):
        data = None if fields is None else urllib.parse.urlencode(fields).encode()
        request = urllib.request.Request(self.url + path, data=data, headers={
            "Referer": self.url + "/ad_restart_gateway.html",
        })
        with self.client.open(request, timeout=5) as response:
            return response.read(1024 * 1024).decode("utf-8")

    def prepare(self):
        self.request("/goform/logon", self.login_fields)
        parser = RestartForm()
        parser.feed(self.request("/ad_restart_gateway.html"))
        if (not parser.found or not parser.fields.get("csrftoken")
                or parser.fields.get("tch_devicerestart") != "0x00"):
            raise ValueError("Expected CGA2121 reboot form not found; refusing reboot")
        # Never copy other form controls (in particular factory-reset controls).
        return {key: parser.fields[key] for key in ("csrftoken", "tch_devicerestart")}

    def reboot(self, fields):
        self.request("/goform/ad_restart_gateway", fields)


async def command(*args):
    process = await asyncio.create_subprocess_exec(
        *args, stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.DEVNULL,
    )
    try:
        return await asyncio.wait_for(process.wait(), 0.9) == 0
    except asyncio.TimeoutError:
        return False
    finally:
        if process.returncode is None:
            with contextlib.suppress(ProcessLookupError):
                process.kill()
            await process.wait()


async def tcp_probe(address):
    try:
        _, writer = await asyncio.wait_for(asyncio.open_connection(address, 443), 0.8)
        writer.close()
        await writer.wait_closed()
        return True
    except (OSError, asyncio.TimeoutError):
        return False


async def probes(addresses):
    results = await asyncio.gather(*(
        command(os.environ["PING"], "-n", "-c", "1", "-W", "1", address)
        for address in addresses
    ), *(tcp_probe(address) for address in addresses),
        command(os.environ["GETENT"], "ahostsv4", os.environ["DNS_NAME"]))
    count = len(addresses)
    return {
        "icmp": dict(zip(addresses, results[:count])),
        "tcp443": dict(zip(addresses, results[count:2 * count])),
        "dns": results[-1],
        "internet": any(results[:2 * count]),
    }


async def run(args):
    router = Router(os.environ["ROUTER_URL"], os.environ["ROUTER_USERNAME"], os.environ["ROUTER_PASSWORD"])
    if args.check_router:
        await asyncio.to_thread(router.prepare)
        print("CGA2121 login and CSRF reboot form verified; no reboot sent", flush=True)
        return
    addresses = os.environ["PROBE_ADDRESSES"].split()
    if len(set(addresses)) < 3:
        raise ValueError("At least three distinct numeric probe addresses required")
    for address in addresses:
        socket.inet_pton(socket.AF_INET, address)
    if args.probe:
        print(json.dumps(await probes(addresses)), flush=True)
        return
    failure = float(os.environ["FAILURE_SECONDS"])
    recovery = float(os.environ["RECOVERY_SECONDS"])
    if failure < 5 or recovery < 30:
        raise ValueError("Minimum outage/recovery confirmation is 5/30 seconds")
    policy = OutagePolicy(Path(os.environ["STATE_DIRECTORY"]) / "reboot-pending", failure, recovery)
    stop = asyncio.Event()
    for sig in (signal.SIGTERM, signal.SIGINT):
        asyncio.get_running_loop().add_signal_handler(sig, stop.set)
    print("Router watchdog started; one reboot attempt per confirmed outage", flush=True)
    previous = None
    retry_after = 0
    while not stop.is_set():
        started = time.monotonic()
        result = await probes(addresses)
        now = time.monotonic()
        status = (result["internet"], result["dns"])
        if status != previous:
            print(json.dumps(result), flush=True)
            previous = status
        if policy.observe(result["internet"], now) and now >= retry_after:
            try:
                fields = await asyncio.to_thread(router.prepare)
            except (OSError, ValueError, http.client.HTTPException) as error:
                print(f"Router preflight failed ({type(error).__name__}); no reboot sent", flush=True)
                retry_after = now + 60
            else:
                fresh = await probes(addresses)
                if not policy.observe(fresh["internet"], time.monotonic()):
                    print("Outage no longer confirmed after router preflight; reboot cancelled", flush=True)
                    continue
                if stop.is_set():
                    break
                policy.mark_attempt()
                print("Confirmed outage; sending one router reboot request", flush=True)
                try:
                    await asyncio.to_thread(router.reboot, fields)
                except (OSError, ValueError, http.client.HTTPException) as error:
                    print(f"Reboot response uncertain ({type(error).__name__}); retries inhibited", flush=True)
                else:
                    print("Reboot request completed; waiting for stable internet recovery", flush=True)
        with contextlib.suppress(asyncio.TimeoutError):
            await asyncio.wait_for(stop.wait(), max(0.01, 1 - (time.monotonic() - started)))
    print("Router watchdog stopped", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check-router", action="store_true", help="Verify login/form without rebooting")
    mode.add_argument("--probe", action="store_true", help="Print one probe round without rebooting")
    asyncio.run(run(parser.parse_args()))
