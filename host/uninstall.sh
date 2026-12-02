#!/usr/bin/env bash
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "run as root: sudo bash host/uninstall.sh" >&2
  exit 1
fi

PURGE_XRAY=false
if [ "${1:-}" = "--purge-xray" ]; then
  PURGE_XRAY=true
fi

systemctl stop xray-bridge.service xray-bridge-heartbeat.timer xray-bridge-heartbeat.service xray-bridge-reconnect.timer xray-bridge-reconnect.service 2>/dev/null || true
systemctl disable xray-bridge.service xray-bridge-heartbeat.timer xray-bridge-reconnect.timer 2>/dev/null || true

rm -f /etc/systemd/system/xray-bridge.service
rm -f /etc/systemd/system/xray-bridge-heartbeat.service
rm -f /etc/systemd/system/xray-bridge-heartbeat.timer
rm -f /etc/systemd/system/xray-bridge-reconnect.service
rm -f /etc/systemd/system/xray-bridge-reconnect.timer
rm -rf /etc/xray-bridge

systemctl daemon-reload

if [ "$PURGE_XRAY" = true ]; then
  rm -f /usr/local/bin/xray
  rm -rf /usr/local/share/xray
  echo "removed /usr/local/bin/xray and /usr/local/share/xray"
fi

echo "removed xray-bridge units and /etc/xray-bridge"
