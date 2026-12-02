#!/usr/bin/env bash
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "run as root: sudo bash host/setup.sh" >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${SCRIPT_DIR}/.env"

if [ ! -f "$ENV_FILE" ]; then
  echo "missing ${ENV_FILE} (copy .env.example first)" >&2
  exit 1
fi

# strip CRLF from Windows-edited .env
set -a
# shellcheck disable=SC1090
source <(sed 's/\r$//' "$ENV_FILE")
set +a

RENDER_DOMAIN="${RENDER_DOMAIN:-}"
BRIDGE_UUID="${BRIDGE_UUID:-}"
WS_PATH="${WS_PATH:-/ws}"
REVERSE_DOMAIN="${REVERSE_DOMAIN:-reverse.bridge.internal}"
HEARTBEAT_MIN_MIN="${HEARTBEAT_MIN_MIN:-5}"
HEARTBEAT_MAX_MIN="${HEARTBEAT_MAX_MIN:-10}"
RECONNECT_MIN_MIN="${RECONNECT_MIN_MIN:-30}"
RECONNECT_MAX_MIN="${RECONNECT_MAX_MIN:-60}"
LOG_LEVEL="${LOG_LEVEL:-warning}"

RENDER_DOMAIN="${RENDER_DOMAIN#https://}"
RENDER_DOMAIN="${RENDER_DOMAIN#http://}"
RENDER_DOMAIN="${RENDER_DOMAIN%%/*}"

if [ -z "$RENDER_DOMAIN" ] || [ "$RENDER_DOMAIN" = "[your-domain]" ] || ! [[ "$RENDER_DOMAIN" =~ ^[a-zA-Z0-9.-]+$ ]]; then
  echo "invalid RENDER_DOMAIN: ${RENDER_DOMAIN}" >&2
  exit 1
fi

if [ -z "$BRIDGE_UUID" ] || [ "$BRIDGE_UUID" = "[your-bridge-uuid]" ] || ! [[ "$BRIDGE_UUID" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
  echo "invalid BRIDGE_UUID" >&2
  exit 1
fi

if ! [[ "$WS_PATH" =~ ^/[a-zA-Z0-9/_-]+$ ]]; then
  echo "invalid WS_PATH: ${WS_PATH}" >&2
  exit 1
fi

if ! [[ "$REVERSE_DOMAIN" =~ ^[a-zA-Z0-9.-]+$ ]]; then
  echo "invalid REVERSE_DOMAIN: ${REVERSE_DOMAIN}" >&2
  exit 1
fi

if ! [[ "$HEARTBEAT_MIN_MIN" =~ ^[0-9]+$ ]] || ! [[ "$HEARTBEAT_MAX_MIN" =~ ^[0-9]+$ ]] \
  || [ "$HEARTBEAT_MIN_MIN" -lt 1 ] || [ "$HEARTBEAT_MAX_MIN" -gt 14 ] \
  || [ "$HEARTBEAT_MIN_MIN" -gt "$HEARTBEAT_MAX_MIN" ]; then
  echo "HEARTBEAT_MIN_MIN/MAX must be 1..14 (min <= max)" >&2
  exit 1
fi

if ! [[ "$RECONNECT_MIN_MIN" =~ ^[0-9]+$ ]] || ! [[ "$RECONNECT_MAX_MIN" =~ ^[0-9]+$ ]] \
  || [ "$RECONNECT_MIN_MIN" -lt 5 ] || [ "$RECONNECT_MAX_MIN" -gt 1440 ] \
  || [ "$RECONNECT_MIN_MIN" -gt "$RECONNECT_MAX_MIN" ]; then
  echo "RECONNECT_MIN_MIN/MAX must be 5..1440 (min <= max)" >&2
  exit 1
fi

HEARTBEAT_RANDOM_SPAN=$((HEARTBEAT_MAX_MIN - HEARTBEAT_MIN_MIN))
RECONNECT_RANDOM_SPAN=$((RECONNECT_MAX_MIN - RECONNECT_MIN_MIN))

case "$LOG_LEVEL" in
  debug|info|warning|error|none) ;;
  *)
    echo "invalid LOG_LEVEL: ${LOG_LEVEL}" >&2
    exit 1
    ;;
esac

missing_pkgs=()
command -v curl >/dev/null 2>&1 || missing_pkgs+=(curl)
command -v unzip >/dev/null 2>&1 || missing_pkgs+=(unzip)
if [ ! -d /etc/ssl/certs ] || [ -z "$(ls -A /etc/ssl/certs 2>/dev/null || true)" ]; then
  missing_pkgs+=(ca-certificates)
fi

if [ "${#missing_pkgs[@]}" -gt 0 ]; then
  if command -v apt-get >/dev/null 2>&1; then
    echo "installing: ${missing_pkgs[*]}"
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing_pkgs[@]}"
  else
    echo "missing tools (no apt-get): ${missing_pkgs[*]}" >&2
    exit 1
  fi
fi

if [ ! -x /usr/local/bin/xray ]; then
  ARCH="$(uname -m)"
  case "$ARCH" in
    x86_64|amd64)
      XRAY_ZIP="Xray-linux-64.zip"
      ;;
    aarch64|arm64)
      XRAY_ZIP="Xray-linux-arm64-v8a.zip"
      ;;
    *)
      echo "unsupported arch: ${ARCH}" >&2
      exit 1
      ;;
  esac

  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT

  echo "downloading ${XRAY_ZIP}"
  curl -fsSL "https://github.com/XTLS/Xray-core/releases/latest/download/${XRAY_ZIP}" -o "${TMP_DIR}/${XRAY_ZIP}"
  unzip -qo "${TMP_DIR}/${XRAY_ZIP}" -d "${TMP_DIR}/xray"

  install -m 755 "${TMP_DIR}/xray/xray" /usr/local/bin/xray
  mkdir -p /usr/local/share/xray
  for dat_file in "${TMP_DIR}"/xray/*.dat; do
    if [ -f "$dat_file" ]; then
      install -m 644 "$dat_file" /usr/local/share/xray/
    fi
  done

  rm -rf "$TMP_DIR"
  trap - EXIT
  echo "installed /usr/local/bin/xray"
else
  echo "xray already present"
fi

if ! id -u xray-bridge >/dev/null 2>&1; then
  useradd --system --no-create-home --shell /usr/sbin/nologin xray-bridge
  echo "created user xray-bridge"
fi

mkdir -p /etc/xray-bridge
chown root:xray-bridge /etc/xray-bridge
chmod 750 /etc/xray-bridge

cat > /etc/xray-bridge/bridge.json <<EOF
{
  "log": {
    "loglevel": "${LOG_LEVEL}"
  },
  "outbounds": [
    {
      "tag": "to-portal",
      "protocol": "vless",
      "settings": {
        "vnext": [
          {
            "address": "${RENDER_DOMAIN}",
            "port": 443,
            "users": [
              {
                "id": "${BRIDGE_UUID}",
                "encryption": "none"
              }
            ]
          }
        ]
      },
      "streamSettings": {
        "network": "ws",
        "security": "tls",
        "tlsSettings": {
          "serverName": "${RENDER_DOMAIN}",
          "allowInsecure": false
        },
        "wsSettings": {
          "path": "${WS_PATH}",
          "host": "${RENDER_DOMAIN}",
          "heartbeatPeriod": 25
        }
      }
    },
    {
      "tag": "direct",
      "protocol": "freedom",
      "settings": {
        "domainStrategy": "AsIs"
      }
    }
  ],
  "reverse": {
    "bridges": [
      {
        "tag": "bridge",
        "domain": "${REVERSE_DOMAIN}"
      }
    ]
  },
  "routing": {
    "domainStrategy": "AsIs",
    "rules": [
      {
        "type": "field",
        "inboundTag": [
          "bridge"
        ],
        "domain": [
          "full:${REVERSE_DOMAIN}"
        ],
        "outboundTag": "to-portal"
      },
      {
        "type": "field",
        "inboundTag": [
          "bridge"
        ],
        "outboundTag": "direct"
      }
    ]
  }
}
EOF

chown xray-bridge:xray-bridge /etc/xray-bridge/bridge.json
chmod 600 /etc/xray-bridge/bridge.json

/usr/local/bin/xray run -test -c /etc/xray-bridge/bridge.json

CURL_BIN="$(command -v curl)"
SYSTEMCTL_BIN="$(command -v systemctl)"

cat > /etc/systemd/system/xray-bridge.service <<EOF
[Unit]
Description=Xray reverse bridge
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=xray-bridge
Group=xray-bridge
ExecStart=/usr/local/bin/xray run -c /etc/xray-bridge/bridge.json
Restart=always
RestartSec=5
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
EOF

cat > /etc/systemd/system/xray-bridge-heartbeat.service <<EOF
[Unit]
Description=Xray bridge health check
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
User=xray-bridge
Group=xray-bridge
ExecStart=${CURL_BIN} -fsS --max-time 15 https://${RENDER_DOMAIN}/health
NoNewPrivileges=true
EOF

cat > /etc/systemd/system/xray-bridge-heartbeat.timer <<EOF
[Unit]
Description=Xray bridge health check timer

[Timer]
OnActiveSec=1min
OnUnitActiveSec=${HEARTBEAT_MIN_MIN}min
RandomizedDelaySec=${HEARTBEAT_RANDOM_SPAN}min
FixedRandomDelay=false
AccuracySec=15s
Persistent=true

[Install]
WantedBy=timers.target
EOF

cat > /etc/systemd/system/xray-bridge-reconnect.service <<EOF
[Unit]
Description=Xray bridge reconnect
After=network-online.target

[Service]
Type=oneshot
ExecStart=${SYSTEMCTL_BIN} restart xray-bridge.service
EOF

cat > /etc/systemd/system/xray-bridge-reconnect.timer <<EOF
[Unit]
Description=Xray bridge reconnect timer

[Timer]
# OnActiveSec avoids firing right away after boot
OnActiveSec=${RECONNECT_MIN_MIN}min
OnUnitActiveSec=${RECONNECT_MIN_MIN}min
RandomizedDelaySec=${RECONNECT_RANDOM_SPAN}min
FixedRandomDelay=false
AccuracySec=30s
Persistent=false

[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable xray-bridge.service xray-bridge-heartbeat.timer xray-bridge-reconnect.timer
systemctl restart xray-bridge.service xray-bridge-heartbeat.timer xray-bridge-reconnect.timer

if "$CURL_BIN" -fsS --max-time 15 "https://${RENDER_DOMAIN}/health" >/dev/null; then
  echo "health: ok (https://${RENDER_DOMAIN}/health)"
else
  echo "health: unreachable (https://${RENDER_DOMAIN}/health)" >&2
fi

echo "done"
echo "  sudo systemctl status xray-bridge.service"
echo "  sudo systemctl list-timers 'xray-bridge*'"
echo "  sudo journalctl -u xray-bridge -n 30 --no-pager"
