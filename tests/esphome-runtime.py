import asyncio
import os
from pathlib import Path
import shlex
import socket
import subprocess
import sys
import tempfile
import time

import aiohttp


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


async def check(command):
    port, build_port = free_port(), free_port()
    while build_port == port:
        build_port = free_port()
    with tempfile.TemporaryDirectory() as state, tempfile.TemporaryFile() as logs:
        args = shlex.split(command)
        args = [
            "--host=127.0.0.1" if arg.startswith("--host=") else
            f"--port={port}" if arg.startswith("--port=") else
            "--remote-build-host=127.0.0.1" if arg.startswith("--remote-build-host=") else
            f"--remote-build-port={build_port}" if arg.startswith("--remote-build-port=") else
            state if arg == "/var/lib/esphome" else arg
            for arg in args
        ]
        env = {key: value for key, value in os.environ.items()
               if key not in {"ESPHOME_USERNAME", "ESPHOME_PASSWORD", "USERNAME", "PASSWORD"}}
        env.update(HOME=state, PLATFORMIO_CORE_DIR=f"{state}/.platformio",
                   USERNAME="admin", PASSWORD="local-regression-password")
        process = subprocess.Popen(args, env=env, stdout=logs, stderr=logs)
        try:
            async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=2)) as client:
                deadline = time.monotonic() + 30
                while True:
                    if process.poll() is not None:
                        raise AssertionError(f"Dashboard exited with {process.returncode}")
                    try:
                        async with client.get(f"http://127.0.0.1:{port}/") as response:
                            assert response.status == 200, response.status
                            assert "<html" in (await response.text()).lower()
                        break
                    except (aiohttp.ClientConnectionError, TimeoutError):
                        if time.monotonic() >= deadline:
                            raise AssertionError("Dashboard did not become ready")
                        await asyncio.sleep(0.1)
                async with client.ws_connect(f"http://127.0.0.1:{port}/ws") as ws:
                    info = await ws.receive_json(timeout=5)
                    assert info["requires_auth"] is True, info
                    await ws.send_json({"message_id": "bad-login", "command": "auth/login",
                                        "args": {"username": "admin", "password": "incorrect"}})
                    rejected = await ws.receive_json(timeout=5)
                    assert rejected["message_id"] == "bad-login", rejected
                    assert rejected["error_code"] == "not_authenticated", rejected
                    await ws.send_json({"message_id": "good-login", "command": "auth/login",
                                        "args": {"username": "admin", "password": env["PASSWORD"]}})
                    accepted = await ws.receive_json(timeout=5)
                    assert accepted["message_id"] == "good-login", accepted
                    assert accepted["result"]["token"], "Login did not create a session"
            print("Dashboard ready; anonymous access gated; bad password rejected; existing credentials accepted")
        except BaseException:
            logs.seek(0)
            sys.stderr.write(logs.read().decode(errors="replace"))
            raise
        finally:
            if process.poll() is None:
                process.terminate()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()


asyncio.run(check(Path(sys.argv[1]).read_text()))
