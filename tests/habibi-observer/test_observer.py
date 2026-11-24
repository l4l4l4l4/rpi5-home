#!/usr/bin/env python3
"""Loopback-only TLS/HTTP fixture. Never uses production credentials or endpoints."""
import http.server
import json
import os
from pathlib import Path
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import unittest

ROOT = Path(__file__).resolve().parents[2] / "assets" / "habibi-observer"


class Fixture(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def handle(self):
        try:
            super().handle()
        except (BrokenPipeError, ConnectionResetError):
            # Deliberate TLS trust/hostname failures close the fixture connection.
            pass

    def do_GET(self):
        self.server.probes += 1
        if self.server.target_stall:
            threading.Event().wait(2)
            return
        self.send_response(self.server.target_status)
        self.send_header("Content-Length", "7")
        self.end_headers()
        self.wfile.write(b"fixture")

    def do_POST(self):
        raw = self.rfile.read(int(self.headers["Content-Length"]))
        if self.path == "/dns-query":
            # Real curl DoH requests contain one uncompressed question and no
            # answers. Echo it with QR/RD/RA and NXDOMAIN; no upstream resolver.
            self.server.dns_queries.append(raw)
            body = raw[:2] + b"\x81\x83" + raw[4:]
            self.send_response(200)
            self.send_header("Content-Type", "application/dns-message")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        payload = json.loads(raw)
        self.server.attempts.append(payload)
        if self.server.notify_mode == "disconnect":
            self.connection.shutdown(socket.SHUT_RDWR)
            self.connection.close()
            return
        status = 503 if self.server.notify_mode == "http-error" else 200
        accepted = self.server.notify_mode == "ok"
        if accepted:
            self.server.accepted.append(payload)
        body = (b"not-json" if self.server.notify_mode == "malformed" else
                json.dumps({"ok": accepted, "result": {"message_id": 1}}).encode())
        self.send_response(status)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class ObserverFixture(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix="habibi-external-fixture-")
        cls.cert = Path(cls.temp.name) / "cert.pem"
        key = Path(cls.temp.name) / "key.pem"
        subprocess.run([
            "openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
            "-subj", "/CN=127.0.0.1", "-addext", "subjectAltName=IP:127.0.0.1",
            "-keyout", str(key), "-out", str(cls.cert),
        ], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        cls.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Fixture)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(cls.cert, key)
        cls.server.socket = context.wrap_socket(cls.server.socket, server_side=True)
        cls.base = f"https://127.0.0.1:{cls.server.server_port}"
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join()
        cls.temp.cleanup()

    def setUp(self):
        self.state_temp = tempfile.TemporaryDirectory(dir=self.temp.name)
        self.state_dir = Path(self.state_temp.name)
        self.credentials = self.state_dir / "credentials"
        self.credentials.mkdir()
        (self.credentials / "telegram_bot_token").write_text("000000:fixture-only")
        self.server.target_status = 200
        self.server.target_stall = False
        self.server.notify_mode = "ok"
        self.server.attempts = []
        self.server.accepted = []
        self.server.probes = 0
        self.server.dns_queries = []

    def tearDown(self):
        self.state_temp.cleanup()

    def tick(self, target=None, ca=True, expect=0, curl_path=None):
        command = [sys.executable, str(ROOT / "observer.py"),
                   "--state-dir", str(self.state_dir), "--target", target or self.base,
                   "--api-base", self.base, "--timeout", "1",
                   "--chat-id", "-1003949963191", "--probe-name", "rpi5-home",
                   "--failures", "2", "--recoveries", "2"]
        if ca:
            command += ["--ca-file", str(self.cert)]
        env = {"PATH": curl_path or os.environ["PATH"],
               "CREDENTIALS_DIRECTORY": str(self.credentials)}
        result = subprocess.run(command, env=env, capture_output=True, text=True, timeout=8)
        self.assertEqual(result.returncode, expect, result.stdout + result.stderr)
        self.assertNotIn("000000:fixture-only", result.stdout + result.stderr)
        return result

    def state(self):
        return json.loads((self.state_dir / "state.json").read_text())

    def target_down(self):
        self.server.target_status = 503
        self.tick()
        self.tick()

    def recover(self):
        self.server.target_status = 200
        self.tick()
        self.tick()

    def test_consecutive_failures_reboot_and_recovery(self):
        self.tick()
        self.assertEqual(self.server.accepted, [])
        self.server.target_status = 503
        self.tick()
        self.assertEqual(self.server.accepted, [])
        self.assertEqual(self.state()["bad"], 1)
        self.tick()  # fresh process reads previous failure from durable state
        self.assertEqual(len(self.server.accepted), 1)
        self.assertTrue(self.state()["fire_delivered"])
        self.tick()
        self.assertEqual(len(self.server.accepted), 1)
        self.server.target_status = 200
        self.tick()
        self.assertTrue(self.state()["active"])
        self.tick()
        self.assertEqual(len(self.server.accepted), 2)
        self.assertIn("снова доступен", self.server.accepted[-1]["text"])
        self.assertEqual(self.server.accepted[-1]["chat_id"], "-1003949963191")
        self.assertIn("rpi5-home", self.server.accepted[-1]["text"])
        self.assertIsNone(self.state()["incident"])
        self.assertEqual((self.state_dir / "state.json").stat().st_mode & 0o777, 0o600)

    def test_failed_transport_retries_without_claiming_delivery(self):
        self.server.notify_mode = "disconnect"
        self.target_down()
        self.assertFalse(self.state()["fire_delivered"])
        self.assertEqual(self.server.accepted, [])
        self.tick()
        self.assertEqual(len(self.server.attempts), 2)
        self.assertFalse(self.state()["fire_delivered"])
        self.server.notify_mode = "ok"
        self.tick()
        self.assertEqual(len(self.server.accepted), 1)
        self.assertTrue(self.state()["fire_delivered"])
        self.server.notify_mode = "http-error"
        self.recover()
        self.assertIsNotNone(self.state()["incident"])
        self.server.notify_mode = "ok"
        self.tick()
        self.assertEqual(len(self.server.accepted), 2)
        self.assertIsNone(self.state()["incident"])

    def test_pending_recovery_requires_fresh_success_streak_after_blip(self):
        self.target_down()
        self.server.notify_mode = "disconnect"
        self.recover()
        self.server.target_status = 503
        self.tick()
        self.server.notify_mode = "ok"
        self.server.target_status = 200
        self.tick()
        self.assertEqual(len(self.server.accepted), 1)
        self.tick()
        self.assertEqual(len(self.server.accepted), 2)

    def test_api_rejection_and_invalid_response_retry(self):
        self.server.notify_mode = "reject"
        self.target_down()
        for mode in ("malformed", "http-error"):
            self.server.notify_mode = mode
            self.tick()
            self.assertFalse(self.state()["fire_delivered"])
        self.server.notify_mode = "ok"
        self.tick()
        self.assertTrue(self.state()["fire_delivered"])

    def test_recovered_before_delivery_retains_outage_then_recovery(self):
        self.server.notify_mode = "disconnect"
        self.target_down()
        self.recover()
        self.assertFalse(self.state()["fire_delivered"])
        self.server.notify_mode = "ok"
        self.tick()
        self.assertIn("недоступен", self.server.accepted[-1]["text"])
        self.tick()
        self.assertIn("снова доступен", self.server.accepted[-1]["text"])

    def test_flaps_are_bounded_while_notification_is_unavailable(self):
        self.server.notify_mode = "disconnect"
        for _ in range(4):
            self.target_down()
            self.recover()
        self.assertEqual(self.state()["episodes"], 4)
        self.assertLess((self.state_dir / "state.json").stat().st_size, 2048)
        self.server.notify_mode = "ok"
        self.tick()
        self.tick()
        self.assertEqual(len(self.server.accepted), 2)
        self.assertIn("4", self.server.accepted[0]["text"])

    def test_success_resets_failure_streak(self):
        self.server.target_status = 503
        self.tick()
        self.server.target_status = 200
        self.tick()
        self.server.target_status = 503
        self.tick()
        self.assertEqual(self.server.accepted, [])
        self.assertEqual(self.state()["bad"], 1)

    def test_target_connection_loss_is_unavailable(self):
        with socket.socket() as stopped_target:
            stopped_target.bind(("127.0.0.1", 0))
            target = f"https://127.0.0.1:{stopped_target.getsockname()[1]}/"
            self.tick(target)
            self.assertEqual(self.state()["reason"], "connect")
            self.tick(target)
            self.assertEqual(len(self.server.accepted), 1)

    def test_target_timeout_is_bounded(self):
        self.server.target_stall = True
        self.tick()
        self.assertEqual(self.state()["reason"], "timeout")
        self.tick()
        self.assertEqual(len(self.server.accepted), 1)

    def test_dns_failure_is_unavailable(self):
        # Force real curl's resolver through trusted loopback DoH instead of
        # depending on the runner's public resolver to answer .invalid promptly.
        hostname = "habibi-observer-fixture.invalid"
        target = f"https://{hostname}/"
        real_curl = shutil.which("curl")
        self.assertIsNotNone(real_curl)
        wrapper_dir = self.state_dir / "curl-resolver"
        wrapper_dir.mkdir()
        wrapper = wrapper_dir / "curl"
        wrapper.write_text(
            f"#!{sys.executable}\n"
            "import os\nimport sys\n"
            f"os.execv({real_curl!r}, [{real_curl!r}, *sys.argv[1:], "
            f"'--doh-url', {self.base + '/dns-query'!r}])\n"
        )
        wrapper.chmod(0o700)
        fixture_path = str(wrapper_dir) + os.pathsep + os.environ["PATH"]
        self.tick(target, curl_path=fixture_path)
        self.assertEqual(self.state()["reason"], "dns")
        self.tick(target, curl_path=fixture_path)
        self.assertEqual(self.state()["reason"], "dns")
        question = b"".join(bytes([len(label)]) + label.encode()
                            for label in hostname.split(".")) + b"\0"
        self.assertGreaterEqual(len(self.server.dns_queries), 2)
        self.assertTrue(all(query[4:6] == b"\0\1" and query[12:-4] == question
                            for query in self.server.dns_queries))
        self.assertEqual(self.server.probes, 0)
        self.assertEqual(len(self.server.accepted), 1)

    def test_tls_hostname_failure_is_unavailable(self):
        target = self.base.replace("127.0.0.1", "localhost")
        self.tick(target)
        self.assertEqual(self.state()["reason"], "tls")
        self.tick(target)
        self.assertEqual(len(self.server.accepted), 1)

    def test_untrusted_certificate_is_unavailable(self):
        self.tick(ca=False)
        self.assertEqual(self.state()["reason"], "tls")

    def test_redirect_is_not_healthy(self):
        self.server.target_status = 302
        self.tick()
        self.assertEqual(self.state()["reason"], "http-302")

    def test_corrupt_state_fails_without_reset_or_notification(self):
        path = self.state_dir / "state.json"
        path.write_text("{corrupt")
        self.tick(expect=2)
        self.assertEqual(path.read_text(), "{corrupt")
        self.assertEqual(self.server.attempts, [])

    def test_impossible_persisted_states_fail_before_any_request(self):
        self.tick()
        original = self.state()
        timestamp = original["observed"]
        incident = {
            **original, "active": True, "incident": timestamp,
            "episodes": 1, "fire_delivered": True, "bad": 2, "good": 0,
        }
        invalid = (
            {**incident, "bad": 3, "good": 1},  # exact reviewed corruption
            {**incident, "bad": 2, "good": 1},  # within counter bounds, both streaks set
            {**incident, "episodes": 0},
            {**incident, "bad": 0, "good": 2},  # active despite complete recovery
            {**incident, "active": False},  # inactive despite complete failure
            {**original, "good": 3},
            {**incident, "bad": 3},
            {**incident, "observed": None},
            {**original, "reason": None},
            {**original, "schema": True},
            {**incident, "bad": 0, "good": 0},
        )
        path = self.state_dir / "state.json"
        for state in invalid:
            with self.subTest(state=state):
                encoded = (json.dumps(state, sort_keys=True) + "\n").encode()
                path.write_bytes(encoded)
                self.tick(expect=2)
                self.assertEqual(path.read_bytes(), encoded)
                self.assertEqual(self.server.probes, 1)
                self.assertEqual(self.server.attempts, [])

    def test_state_cannot_silently_change_target(self):
        self.tick()
        self.tick(self.base + "/different", expect=2)
        self.assertEqual(self.server.attempts, [])

    def test_overlapping_invocation_cannot_duplicate_send(self):
        import fcntl
        with (self.state_dir / "observer.lock").open("w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.tick(expect=2)
        self.assertEqual(self.server.attempts, [])


if __name__ == "__main__":
    unittest.main(verbosity=2)
