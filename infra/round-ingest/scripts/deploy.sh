#!/usr/bin/env bash
# Build round-ingest, copy it to davlin-matrix, install it, and restart the
# service. The first install (user, database, env file, unit) is in
# ../README.md. This script does not touch the env file or nginx.
set -euo pipefail

host="${ROUND_INGEST_HOST:-davlin-matrix.exe.xyz}"
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." >/dev/null 2>&1 && pwd)"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

cd "$here"
go test ./...
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -o "$out/round-ingest" .

ssh_opts=(-o BatchMode=yes -o ConnectTimeout=20)
scp "${ssh_opts[@]}" "$out/round-ingest" round-ingest.service "$host:/tmp/"
ssh "${ssh_opts[@]}" "$host" 'set -e
sudo -n install -m 0755 /tmp/round-ingest /usr/local/bin/round-ingest
sudo -n install -m 0644 /tmp/round-ingest.service /etc/systemd/system/round-ingest.service
rm -f /tmp/round-ingest /tmp/round-ingest.service
sudo -n systemctl daemon-reload
sudo -n systemctl restart round-ingest
sleep 2
systemctl is-active round-ingest
curl -sf http://127.0.0.1:8090/round/v1/health'
