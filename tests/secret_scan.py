#!/usr/bin/env python3
import os
import pathlib
import re
import subprocess
import sys

root = pathlib.Path(os.environ.get("REPOSITORY_ROOT", subprocess.check_output(
    ["git", "rev-parse", "--show-toplevel"], text=True
).strip()))
listing = subprocess.check_output(
    ["git", "-C", str(root), "ls-files", "--cached", "--others", "--exclude-standard"],
    text=True,
)
files = [line for line in listing.splitlines() if line]
# Only these exact runtime lookups are allowed as token assignments. Literal
# values (including future edits to the checker) retain the conservative gate.
observer_token_lookups = {
    "source.read(256).strip()",
    'os.environ.get("TELEGRAM_BOT_TOKEN", "").strip()',
    "token_from_runtime()",
}
assignment = re.compile(r"(?i)\b(psk|password|passwd|token|cookie|auth[_-]?key)\s*[:=]\s*(\S+)")
opaque = [
    re.compile(r"(?i)Authoriz" + r"ation:\s*(?:Bearer|Basic)\s+[A-Za-z0-9+/=_-]{8,}"),
    re.compile(r"tskey-(?:auth|api|client)-[A-Za-z0-9_-]+"),
    re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----"),
]
credential_query = re.compile(r"(?i)[?&](token|password|passwd|cookie|auth(key)?|api[_-]?key)=")
for rel in files:
    path = root / rel
    try:
        text = path.read_text()
    except UnicodeDecodeError:
        continue
    for lineno, line in enumerate(text.splitlines(), 1):
        if rel == "modules/grafana-kiosk.nix" and credential_query.search(line):
            print(f"{rel}:{lineno}: credential-bearing query parameter detected", file=sys.stderr)
            raise SystemExit(1)
        match = assignment.search(line)
        if match:
            if (rel == "assets/habibi-observer/observer.py"
                    and line.strip() in {
                        "token = " + expression for expression in observer_token_lookups
                    }):
                continue
            if (rel.startswith("esphome/") and path.suffix in {".yaml", ".yml"}
                    and re.fullmatch(
                        r"\s*(?:psk|password|passwd|token|cookie|auth[_-]?key)"
                        r"\s*:\s*!secret\s+[A-Za-z_][A-Za-z0-9_]*\s*(?:#.*)?",
                        line, re.IGNORECASE)):
                continue
            value = match.group(2).strip("'\"`)")
            if value and not value.startswith(("$", "<", "runtime", "/run/")):
                print(f"{rel}:{lineno}: secret-like assignment detected", file=sys.stderr)
                raise SystemExit(1)
        if any(pattern.search(line) for pattern in opaque):
            print(f"{rel}:{lineno}: secret-like content detected", file=sys.stderr)
            raise SystemExit(1)
print(f"fallback secret scan passed ({len(files)} files)")
