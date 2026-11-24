#!/usr/bin/env python3
"""One bounded external HTTP observation and at most one durable notification retry."""
import argparse
from datetime import datetime, timezone
import fcntl
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit

SCHEMA = 1
CHAT_ID = re.compile(r"-?[0-9]{1,20}")


def quote(value):
    """Quote curl config without placing URLs containing credentials in argv."""
    if any(ord(c) < 32 for c in value):
        raise ValueError("control character in configuration")
    return '"' + value.replace('\\', '\\\\').replace('"', '\\"') + '"'


def https_url(value):
    parsed = urlsplit(value)
    if (parsed.scheme != "https" or not parsed.hostname or parsed.username
            or parsed.password or parsed.fragment or parsed.query or len(value) > 512):
        raise ValueError("an HTTPS URL without credentials/query/fragment is required")
    quote(value)
    return value


def request(url, timeout, ca_file, payload=None):
    # Disable curlrc and proxies: neither target probes nor notifications traverse Habibi.
    command = ["curl", "--disable", "--silent", "--proxy", "", "--globoff",
               "--proto", "=https", "--connect-timeout", str(timeout),
               "--max-time", str(timeout), "--max-filesize", "65536",
               "--write-out", "\n%{http_code}", "--config", "-"]
    config = "url = " + quote(url) + "\n"
    if ca_file:
        config += "cacert = " + quote(str(ca_file)) + "\n"
    if payload is None:
        command += ["--output", "/dev/null"]
    else:
        config += 'header = "Content-Type: application/json"\n'
        config += "data = " + quote(json.dumps(payload, ensure_ascii=False)) + "\n"
    # Never include curl stderr or an exception's URL in logs (Telegram token is in URL).
    env = {k: v for k, v in os.environ.items()
           if k in ("PATH", "SSL_CERT_FILE", "SSL_CERT_DIR", "CURL_CA_BUNDLE")}
    try:
        result = subprocess.run(command, input=config.encode(), stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, env=env, timeout=timeout + 2)
    except subprocess.TimeoutExpired:
        return None, b"", "timeout"
    if result.returncode:
        reason = {6: "dns", 7: "connect", 28: "timeout", 35: "tls", 51: "tls",
                  60: "tls", 77: "tls", 63: "response-too-large"}.get(
                      result.returncode, "transport")
        return None, b"", reason
    body, _, status = result.stdout.rpartition(b"\n")
    return int(status), body, "http-" + status.decode("ascii")


def new_state(target):
    return {"schema": SCHEMA, "target": target, "bad": 0, "good": 0,
            "active": False, "incident": None, "episodes": 0,
            "fire_delivered": False, "reason": "unknown", "observed": None}


def load_state(path, target, failures, recoveries):
    try:
        data = path.read_bytes()
    except FileNotFoundError:
        return new_state(target)
    if len(data) > 4096:
        raise ValueError("state exceeds bound")
    state = json.loads(data)
    if not isinstance(state, dict) or state.keys() != new_state(target).keys():
        raise ValueError("invalid state shape")
    if type(state["schema"]) is not int or state["schema"] != SCHEMA or state["target"] != target:
        raise ValueError("state schema/target mismatch; preserve state for operator review")
    for key in ("bad", "good", "episodes"):
        if type(state[key]) is not int or not 0 <= state[key] <= 1000000:
            raise ValueError("invalid state counter")
    for key in ("active", "fire_delivered"):
        if type(state[key]) is not bool:
            raise ValueError("invalid state flag")
    for key in ("reason", "incident", "observed"):
        if (state[key] is not None and
                (not isinstance(state[key], str) or len(state[key]) > 64)):
            raise ValueError("invalid state metadata")
    if state["incident"] is None and (state["active"] or state["fire_delivered"] or state["episodes"]):
        raise ValueError("inconsistent incident state")
    if state["incident"] is not None and not state["episodes"]:
        raise ValueError("incident has no episode")
    if (state["bad"] > failures or state["good"] > recoveries
            or (state["bad"] and state["good"])
            or (state["observed"] is not None and not state["bad"] and not state["good"])
            or (state["active"] and state["good"] >= recoveries)
            or (not state["active"] and state["bad"] >= failures)):
        raise ValueError("impossible failure/recovery transition state")
    if state["reason"] is None or (
            state["observed"] is None and state != new_state(target)):
        raise ValueError("missing observation metadata")
    return state


def save_state(path, state):
    fd, name = tempfile.mkstemp(prefix=".state-", dir=path.parent)
    try:
        with os.fdopen(fd, "w") as out:
            json.dump(state, out, ensure_ascii=False, sort_keys=True)
            out.write("\n")
            out.flush()
            os.fsync(out.fileno())
        os.replace(name, path)
        directory = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        if os.path.exists(name):
            os.unlink(name)


def observe(state, healthy, reason, failures, recoveries):
    now = datetime.now(timezone.utc).isoformat(timespec="seconds")
    state["reason"], state["observed"] = reason, now
    if healthy:
        state["bad"] = 0
        state["good"] = min(state["good"] + 1, recoveries)
        if state["good"] >= recoveries:
            state["active"] = False
    else:
        state["good"] = 0
        state["bad"] = min(state["bad"] + 1, failures)
        if state["bad"] >= failures and not state["active"]:
            state["active"] = True
            state["episodes"] = min(state["episodes"] + 1, 1000000)
            if state["incident"] is None:
                state["incident"] = now


REASONS = {"dns": "🔎 DNS не резолвится", "connect": "🔌 нет соединения",
           "timeout": "⏳ таймаут", "tls": "🔒 ошибка TLS",
           "response-too-large": "📦 слишком большой ответ", "transport": "⚠️ сетевая ошибка"}


def describe(reason):
    if reason.startswith("http-"):
        return "💥 HTTP " + reason[5:]
    return REASONS.get(reason, "⚠️ " + reason)


def hhmm(iso):
    return datetime.fromisoformat(iso).strftime("%H:%M UTC")


def minutes(start, end):
    seconds = (datetime.fromisoformat(end) - datetime.fromisoformat(start)).total_seconds()
    return max(1, round(seconds / 60))


def notification(state, recoveries, probe):
    if state["incident"] is None:
        return None, None
    host = urlsplit(state["target"]).hostname
    source = f"📡 внешняя проба: {probe}"
    if not state["fire_delivered"]:
        text = (f"🚨 {host} недоступен\n{source}\n"
                f"{describe(state['reason'])} · с {hhmm(state['incident'])}"
                f" · эпизодов: {state['episodes']}")
        return "firing", text
    # A single good sample during an active incident must not announce recovery.
    if not state["active"] and state["good"] >= recoveries:
        text = (f"✅ {host} снова доступен\n{source}\n"
                f"⏱ простой ~{minutes(state['incident'], state['observed'])} мин"
                f" · эпизодов: {state['episodes']}")
        return "recovery", text
    return None, None


def token_from_runtime():
    credentials = os.environ.get("CREDENTIALS_DIRECTORY")
    if credentials:
        with (Path(credentials) / "telegram_bot_token").open() as source:
            token = source.read(256).strip()
    else:
        token = os.environ.get("TELEGRAM_BOT_TOKEN", "").strip()
    if not re.fullmatch(r"[0-9]+:[A-Za-z0-9_-]{8,180}", token):
        raise ValueError("missing/invalid protected telegram_bot_token credential")
    return token


def run(args):
    os.umask(0o077)
    token = token_from_runtime()
    args.state_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    path = args.state_dir / "state.json"
    with (args.state_dir / "observer.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        state = load_state(path, args.target, args.failures, args.recoveries)
        status, _, reason = request(args.target, args.timeout, args.ca_file)
        observe(state, status == 200, reason, args.failures, args.recoveries)
        save_state(path, state)  # Outage and pending delivery survive process/power loss.
        kind, text = notification(state, args.recoveries, args.probe_name)
        delivery = "none"
        if kind:
            url = args.api_base.rstrip("/") + "/bot" + token + "/sendMessage"
            status, body, send_reason = request(url, args.timeout, args.ca_file,
                                                {"chat_id": args.chat_id, "text": text})
            try:
                response = json.loads(body)
                accepted = (status == 200 and isinstance(response, dict)
                            and response.get("ok") is True
                            and isinstance(response.get("result"), dict)
                            and type(response["result"].get("message_id")) is int)
            except (ValueError, UnicodeError):
                accepted = False
            if accepted:
                if kind == "firing":
                    state["fire_delivered"] = True
                else:
                    state["incident"] = None
                    state["episodes"] = 0
                    state["fire_delivered"] = False
                save_state(path, state)
                delivery = kind + "-accepted"
            else:
                delivery = kind + "-pending:" + send_reason
        print(json.dumps({"probe": reason, "active": state["active"],
                          "delivery": delivery, "observed": state["observed"]}))
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", type=https_url, default="https://lalala.ing/")
    parser.add_argument("--state-dir", type=Path, default=Path("/var/lib/habibi-observer"))
    parser.add_argument("--timeout", type=int, default=5)
    parser.add_argument("--failures", type=int, default=3)
    parser.add_argument("--recoveries", type=int, default=2)
    parser.add_argument("--api-base", type=https_url, default="https://api.telegram.org")
    parser.add_argument("--ca-file", type=Path)
    parser.add_argument("--chat-id", required=True,
                        help="Telegram chat for notifications (monitoring group), e.g. -100123...")
    parser.add_argument("--probe-name", default=socket.gethostname(),
                        help="Where the probe runs; shown in messages")
    args = parser.parse_args()
    if not 1 <= args.timeout <= 10 or not 1 <= args.failures <= 20 or not 1 <= args.recoveries <= 20:
        parser.error("timeout must be 1..10 and streak thresholds 1..20")
    if not CHAT_ID.fullmatch(args.chat_id):
        parser.error("chat-id must be a numeric Telegram chat id")
    try:
        return run(args)
    except (OSError, ValueError, TypeError, KeyError):
        # State contents, transport URLs and credentials must never be printed.
        print("observer failed: protected credential, state, lock or runtime error; no state reset", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
