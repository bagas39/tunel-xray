#!/bin/sh
set -eu

PORT="${PORT:-10000}"
WS_PATH="${WS_PATH:-/ws}"
REVERSE_DOMAIN="${REVERSE_DOMAIN:-reverse.bridge.internal}"
LOG_LEVEL="${LOG_LEVEL:-warning}"
BRIDGE_UUID="${BRIDGE_UUID:-}"
CLIENT_UUID="${CLIENT_UUID:-}"

is_uuid() {
  printf '%s\n' "$1" | grep -Eq '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
}

if [ -z "$BRIDGE_UUID" ] || ! is_uuid "$BRIDGE_UUID"; then
  echo "invalid BRIDGE_UUID" >&2
  exit 1
fi

if [ -z "$CLIENT_UUID" ] || ! is_uuid "$CLIENT_UUID"; then
  echo "invalid CLIENT_UUID" >&2
  exit 1
fi

BRIDGE_UUID_LOWER=$(printf '%s' "$BRIDGE_UUID" | tr '[:upper:]' '[:lower:]')
CLIENT_UUID_LOWER=$(printf '%s' "$CLIENT_UUID" | tr '[:upper:]' '[:lower:]')
if [ "$BRIDGE_UUID_LOWER" = "$CLIENT_UUID_LOWER" ]; then
  echo "BRIDGE_UUID and CLIENT_UUID must differ" >&2
  exit 1
fi

if ! printf '%s\n' "$WS_PATH" | grep -Eq '^/[a-zA-Z0-9/_-]+$'; then
  echo "invalid WS_PATH: $WS_PATH" >&2
  exit 1
fi

if ! printf '%s\n' "$PORT" | grep -Eq '^[0-9]+$'; then
  echo "invalid PORT: $PORT" >&2
  exit 1
fi

if ! printf '%s\n' "$REVERSE_DOMAIN" | grep -Eq '^[a-zA-Z0-9.-]+$'; then
  echo "invalid REVERSE_DOMAIN: $REVERSE_DOMAIN" >&2
  exit 1
fi

case "$LOG_LEVEL" in
  debug|info|warning|error|none) ;;
  *)
    echo "invalid LOG_LEVEL: $LOG_LEVEL" >&2
    exit 1
    ;;
esac

mkdir -p /tmp/caddy/data /tmp/caddy/config

# Render terminates TLS at edge and forwards plain HTTP/WS to $PORT
cat > /tmp/Caddyfile <<EOF
{
	auto_https off
	admin off
}

:${PORT} {
	handle /health {
		respond "ok" 200
	}
	handle ${WS_PATH} {
		reverse_proxy 127.0.0.1:10001
	}
	handle {
		respond "Not Found" 404
	}
}
EOF

# unmatched traffic goes to blackhole
cat > /tmp/xray-portal.json <<EOF
{
  "log": {
    "loglevel": "${LOG_LEVEL}"
  },
  "inbounds": [
    {
      "tag": "vless-ws-in",
      "listen": "127.0.0.1",
      "port": 10001,
      "protocol": "vless",
      "settings": {
        "clients": [
          {
            "id": "${BRIDGE_UUID}",
            "email": "bridge"
          },
          {
            "id": "${CLIENT_UUID}",
            "email": "client"
          }
        ],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "ws",
        "security": "none",
        "wsSettings": {
          "path": "${WS_PATH}",
          "heartbeatPeriod": 25
        }
      }
    }
  ],
  "outbounds": [
    {
      "tag": "block",
      "protocol": "blackhole",
      "settings": {}
    }
  ],
  "reverse": {
    "portals": [
      {
        "tag": "portal",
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
          "vless-ws-in"
        ],
        "user": [
          "bridge"
        ],
        "domain": [
          "full:${REVERSE_DOMAIN}"
        ],
        "outboundTag": "portal"
      },
      {
        "type": "field",
        "inboundTag": [
          "vless-ws-in"
        ],
        "user": [
          "bridge"
        ],
        "outboundTag": "block"
      },
      {
        "type": "field",
        "inboundTag": [
          "vless-ws-in"
        ],
        "user": [
          "client"
        ],
        "domain": [
          "full:${REVERSE_DOMAIN}"
        ],
        "outboundTag": "block"
      },
      {
        "type": "field",
        "inboundTag": [
          "vless-ws-in"
        ],
        "user": [
          "client"
        ],
        "outboundTag": "portal"
      }
    ]
  }
}
EOF

/usr/local/bin/xray run -test -c /tmp/xray-portal.json
caddy validate --config /tmp/Caddyfile --adapter caddyfile

XRAY_PID=""
CADDY_PID=""

cleanup() {
  trap - TERM INT
  if [ -n "$CADDY_PID" ]; then
    kill "$CADDY_PID" 2>/dev/null || true
  fi
  if [ -n "$XRAY_PID" ]; then
    kill "$XRAY_PID" 2>/dev/null || true
  fi
  wait 2>/dev/null || true
}

trap 'cleanup; exit 0' TERM INT

/usr/local/bin/xray run -c /tmp/xray-portal.json &
XRAY_PID=$!

caddy run --config /tmp/Caddyfile --adapter caddyfile &
CADDY_PID=$!

# exit container if either process dies
while kill -0 "$XRAY_PID" 2>/dev/null && kill -0 "$CADDY_PID" 2>/dev/null; do
  sleep 2
done

echo "xray or caddy exited" >&2
cleanup
exit 1
