import argparse
import asyncio
import importlib.util
from pathlib import Path
import tempfile
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
import threading
import urllib.parse
from unittest.mock import AsyncMock, patch

spec = importlib.util.spec_from_file_location(
    "watchdog", Path(__file__).resolve().parents[1] / "assets/router-watchdog.py"
)
watchdog = importlib.util.module_from_spec(spec)
spec.loader.exec_module(watchdog)


class OutagePolicyTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.latch = Path(self.temp.name) / "reboot-pending"
        self.policy = watchdog.OutagePolicy(self.latch, 5, 30)

    def test_only_continuous_total_failure_triggers(self):
        for now in range(5):
            self.assertFalse(self.policy.observe(False, now))
        self.assertFalse(self.policy.observe(True, 4.5))
        for now in range(5, 10):
            self.assertFalse(self.policy.observe(False, now))
        self.assertTrue(self.policy.observe(False, 10))

    def test_reboot_latch_survives_process_restart_and_brief_recovery(self):
        self.policy.mark_attempt()
        restarted = watchdog.OutagePolicy(self.latch, 5, 30)
        self.assertFalse(restarted.observe(False, 0))
        self.assertFalse(restarted.observe(False, 1000))
        restarted.observe(True, 1001)
        restarted.observe(False, 1002)
        self.assertTrue(self.latch.exists())
        for now in range(1100, 1130):
            restarted.observe(True, now)
        self.assertTrue(self.latch.exists())
        restarted.observe(True, 1130)
        self.assertFalse(self.latch.exists())
        for now in range(1131, 1136):
            self.assertFalse(restarted.observe(False, now))
        self.assertTrue(restarted.observe(False, 1136))

    def test_observation_gap_does_not_count_as_confirmed_failure(self):
        self.policy.observe(False, 0)
        self.assertFalse(self.policy.observe(False, 90))
        for now in range(91, 95):
            self.assertFalse(self.policy.observe(False, now))
        self.assertTrue(self.policy.observe(False, 95))


class RouterProtocolTest(unittest.TestCase):
    def setUp(self):
        self.posts = []
        self.csrf = "fixture-token"
        self.redirect = None
        owner = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def do_POST(self):
                fields = urllib.parse.parse_qs(
                    self.rfile.read(int(self.headers["Content-Length"])).decode(),
                    keep_blank_values=True,
                )
                owner.posts.append((self.path, fields))
                if self.path == "/goform/logon":
                    self.send_response(302)
                    self.send_header("Set-Cookie", "sec=fixture-session; Path=/")
                    self.send_header("Location", "/basicUX.html")
                elif (self.path == "/goform/ad_restart_gateway"
                      and fields == {"csrftoken": ["fixture-token"], "tch_devicerestart": ["0x00"]}
                      and self.headers.get("Cookie") == "sec=fixture-session"):
                    self.send_response(200)
                else:
                    self.send_response(403)
                self.end_headers()

            def do_GET(self):
                if owner.redirect and self.path == "/ad_restart_gateway.html":
                    self.send_response(302)
                    self.send_header("Location", owner.redirect)
                    self.end_headers()
                    return
                self.send_response(200)
                self.end_headers()
                if self.path == "/ad_restart_gateway.html" and self.headers.get("Cookie") == "sec=fixture-session":
                    self.wfile.write((
                        '<form method="POST" action="/goform/ad_restart_gateway">'
                        f'<input name="csrftoken" value="{owner.csrf}">'
                        '<input name="tch_devicerestart" value="0x00">'
                        '<input name="factory_reset" value="1"></form>'
                    ).encode())

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.router = watchdog.Router(f"http://127.0.0.1:{self.server.server_port}", "", "")

    def test_authenticated_csrf_reboot_never_submits_factory_reset(self):
        fields = self.router.prepare()
        self.assertEqual(len(self.posts), 1)  # Preflight must not restart anything.
        self.router.reboot(fields)
        self.assertEqual(self.posts[-1], (
            "/goform/ad_restart_gateway",
            {"csrftoken": ["fixture-token"], "tch_devicerestart": ["0x00"]},
        ))

    def test_missing_csrf_refuses_reboot(self):
        self.csrf = ""
        with self.assertRaises(ValueError):
            self.router.prepare()
        self.assertEqual([path for path, _ in self.posts], ["/goform/logon"])

    def test_cross_origin_redirect_is_rejected_before_following(self):
        self.redirect = "http://127.0.0.1:1/not-the-router"
        with self.assertRaisesRegex(ValueError, "another origin"):
            self.router.prepare()


class ProbeDecisionTest(unittest.IsolatedAsyncioTestCase):
    async def result(self, ping, tcp, dns):
        async def external_command(executable, *args):
            return dns if executable == "getent" else ping
        with patch.dict(os.environ, {"PING": "ping", "GETENT": "getent", "DNS_NAME": "example.com"}):
            with patch.object(watchdog, "command", side_effect=external_command):
                with patch.object(watchdog, "tcp_probe", AsyncMock(return_value=tcp)):
                    return await watchdog.probes(["1.1.1.1", "8.8.8.8", "9.9.9.9"])

    async def test_blocked_icmp_or_broken_dns_is_not_total_outage(self):
        self.assertTrue((await self.result(False, True, False))["internet"])
        self.assertTrue((await self.result(True, False, False))["internet"])

    async def test_cached_dns_does_not_disprove_total_outage(self):
        self.assertFalse((await self.result(False, False, True))["internet"])

    async def test_recovery_during_router_login_cancels_reboot(self):
        fixture = RouterProtocolTest("test_missing_csrf_refuses_reboot")
        fixture.setUp()
        self.addCleanup(fixture.doCleanups)
        with tempfile.TemporaryDirectory() as state:
            policy = watchdog.OutagePolicy(Path(state) / "reboot-pending", 5, 30)
            policy.failed_since = watchdog.time.monotonic() - 6
            policy.last_sample = watchdog.time.monotonic()
            environment = {
                "ROUTER_URL": fixture.router.url, "ROUTER_USERNAME": "", "ROUTER_PASSWORD": "",
                "PROBE_ADDRESSES": "1.1.1.1 8.8.8.8 9.9.9.9",
                "FAILURE_SECONDS": "5", "RECOVERY_SECONDS": "30", "STATE_DIRECTORY": state,
            }
            rounds = [
                {"internet": False, "dns": False},
                {"internet": True, "dns": True},
                asyncio.CancelledError(),
            ]
            with patch.dict(os.environ, environment):
                with patch.object(watchdog, "OutagePolicy", return_value=policy):
                    with patch.object(watchdog, "probes", AsyncMock(side_effect=rounds)):
                        with self.assertRaises(asyncio.CancelledError):
                            await watchdog.run(argparse.Namespace(check_router=False, probe=False))
            self.assertFalse(policy.latch.exists())
            self.assertEqual([path for path, _ in fixture.posts], ["/goform/logon"])


if __name__ == "__main__":
    unittest.main()
