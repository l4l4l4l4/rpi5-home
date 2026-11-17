#!/usr/bin/env bash
set -euo pipefail
root=${REPOSITORY_ROOT:-$(git rev-parse --show-toplevel)}
REPOSITORY_ROOT="$root" python3 "$root/tests/secret_scan.py"
