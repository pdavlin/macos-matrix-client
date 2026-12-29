#!/usr/bin/env bash
# Build round-ingest, copy it to davlin-matrix, install it, and restart the
# service. The first install (user, database, env file, unit) is in
# ../README.md. This script does not touch the env file or nginx.
#
# The files go to a new private directory (mktemp -d, mode 0700) on the box,
# not to fixed names in the shared /tmp, so no other local user can replace
# them between the copy and the sudo install.
set -euo pipefail

host="${ROUND_INGEST_HOST:-davlin-matrix.exe.xyz}"
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." >/dev/null 2>&1 && pwd)"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT

cd "$here"
go vet ./...
go test ./...
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -o "$out/round-ingest" .
# The exe.dev SSH gateway drops long transfers: send the binary compressed.
gzip -9 "$out/round-ingest"
cp round-ingest.service "$out/"

ssh_opts=(-o BatchMode=yes -o ConnectTimeout=20)
remote="$(ssh "${ssh_opts[@]}" "$host" 'mktemp -d')"
case "$remote" in
    /tmp/tmp.*) ;;
    *) echo "error: unexpected remote temp directory: $remote" >&2; exit 1 ;;
esac
scp "${ssh_opts[@]}" "$out/round-ingest.gz" "$out/round-ingest.service" "$host:$remote/"
ssh "${ssh_opts[@]}" "$host" "set -e
d='$remote'
trap 'rm -rf \"\$d\"' EXIT
gunzip \"\$d/round-ingest.gz\"
sudo -n install -m 0755 \"\$d/round-ingest\" /usr/local/bin/round-ingest
sudo -n install -m 0644 \"\$d/round-ingest.service\" /etc/systemd/system/round-ingest.service
sudo -n systemctl daemon-reload
sudo -n systemctl restart round-ingest
sleep 2
systemctl is-active round-ingest
curl -sf http://127.0.0.1:8090/round/v1/health"
