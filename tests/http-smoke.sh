#!/usr/bin/env bash
set -euo pipefail

# Match the existing services/blackbox private Grafana ingress contract.
for url in https://lalala.ing/ https://monitor.lalala.ing/api/health https://monitor.lalala.ing/api/playlists/habibi-tv; do
    status=$(curl --resolve monitor.lalala.ing:443:100.80.108.131 --proto '=https' \
        --connect-timeout 3 --max-time 8 --fail --silent --show-error \
        --output /dev/null --write-out '%{http_code}' "$url")
    if [[ "$status" != 200 ]]; then
        printf 'FAIL HTTP %s %s\n' "$status" "$url" >&2
        exit 1
    fi
    printf 'PASS HTTP %s %s\n' "$status" "$url"
done
