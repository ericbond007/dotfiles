#!/usr/bin/env bash
# sudo ~/.local/share/ci-queue/install.sh : copies the root-run pieces of ci-queue from this
# directory to /usr/local/lib/ci-queue and its units to /etc/systemd/system. Runner hosts only.
# It enables nothing; the plan (or the wiki's steps) enables the timer.
set -euo pipefail
[[ $EUID == 0 ]] || { echo "run with sudo" >&2; exit 2; }
h=$(hostname -s); [[ $h == flattop || $h == serpentii ]] || { echo "not a runner host" >&2; exit 2; }
src=$(cd "$(dirname "$0")" && pwd); dst=/usr/local/lib/ci-queue
install -d -m 0755 "$dst" /var/lib/ci-queue
install -d -m 0700 /var/lib/ci-queue/secrets
install -m 0644 "$src/lib.sh" "$dst/lib.sh"
for f in ciq doctor start-check; do install -m 0755 "$src/$f" "$dst/$f"; done
for f in ci-queue-reconcile.service ci-queue-reconcile.timer; do install -m 0644 "$src/$f" "/etc/systemd/system/$f"; done
if [[ $h == serpentii ]]; then      # the metric writer runs on serp only
  install -m 0755 "$src/metrics" "$dst/metrics"
  for f in ci-queue-metrics.service ci-queue-metrics.timer; do install -m 0644 "$src/$f" "/etc/systemd/system/$f"; done
fi
systemctl daemon-reload
echo "installed: $(cd "$dst" && sha256sum lib.sh ciq doctor start-check $([[ -e metrics ]] && echo metrics) | cut -c1-12,65- | tr '\n' ' ')"
