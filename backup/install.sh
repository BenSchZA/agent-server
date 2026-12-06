#!/usr/bin/env bash
# Installs restic, agent-backup, and its daily timer. `make backup-setup` copies
# the files to /tmp on the server and runs this script there as root.
set -euo pipefail

version=0.19.1
case "$(dpkg --print-architecture)" in
  arm64) sha256=a5f64aaab53d51e311fa3829124c5b703f2d14cf187d8640b6be3b2b49376465 ;;
  amd64) sha256=f415415624dcc452f2a02b8c33641791a8c6d6d3b65bbb3543fcf9a25151585c ;;
  *) echo "Unsupported architecture" >&2; exit 1 ;;
esac
arch="$(dpkg --print-architecture)"

if [ "$(restic version 2>/dev/null | awk '{print $2}')" != "$version" ]; then
  curl -fsSL -o /tmp/restic.bz2 "https://github.com/restic/restic/releases/download/v${version}/restic_${version}_linux_${arch}.bz2"
  echo "${sha256}  /tmp/restic.bz2" | sha256sum -c -
  bunzip2 -f /tmp/restic.bz2
  install -m 0755 /tmp/restic /usr/local/bin/restic
  rm -f /tmp/restic
fi

install -m 0755 /tmp/agent-backup /usr/local/sbin/agent-backup
install -m 0644 /tmp/agent-backup.service /tmp/agent-backup.timer /etc/systemd/system/
install -m 0600 /tmp/backup.env /etc/agent-backup.env
install -d -m 0700 /var/cache/restic
rm -f /tmp/agent-backup /tmp/agent-backup.service /tmp/agent-backup.timer /tmp/backup.env

systemctl daemon-reload
systemctl enable --now agent-backup.timer

set -a
. /etc/agent-backup.env
set +a
export RESTIC_CACHE_DIR=/var/cache/restic
restic cat config >/dev/null 2>&1 || restic init
