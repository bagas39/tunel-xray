# UB Reverse Portal (Xray + Caddy)

Reverse tunnel setup using Xray-core (`VLESS + WebSocket + TLS`, portal/bridge mode) behind Caddy on Render. Lets external devices reach `*.ub.ac.id` services through an Ubuntu host on the internal network without port forwarding or a public IP.

## Architecture

```text
+-----------------------+   WSS (CLIENT_UUID)   +----------------------------------+
| External Client       | --------------------> | Render Container (Caddy + Xray)  |
| Split: *.ub.ac.id     |                       | :$PORT -> /health (200 ok)       |
+-----------------------+                       |        -> $WS_PATH (Xray :10001) |
                                                |   bridge -> portal register      |
+-----------------------+   WSS (BRIDGE_UUID)   |   client -> portal forward       |
| UB Network Host       | --------------------> |   other  -> blackhole            |
| Bridge + Internal DNS |                       +----------------------------------+
+-----------------------+
```

- Render terminates TLS at the edge and forwards HTTP/WebSocket traffic to Caddy on `$PORT`.
- Caddy serves `GET /health` (`200 ok`) and proxies `$WS_PATH` to Xray on `127.0.0.1:10001`.
- The `bridge` user can only register `REVERSE_DOMAIN`, and `client` traffic only enters the portal. Everything else is dropped to `blackhole`.
- On the UB host, `xray-bridge-heartbeat.timer` (5-10 min random) pings `/health` to avoid free-tier spin-down, and `xray-bridge-reconnect.timer` (30-60 min random) restarts the WSS session.

## Files

| Path | Role |
| --- | --- |
| `Dockerfile`, `entrypoint.sh`, `render.yaml` | Render container (`xray` binary copied into `caddy:2-alpine`) |
| `host/.env.example`, `host/setup.sh`, `host/uninstall.sh` | Ubuntu bridge installer and systemd units |
| `client/client-config.json` | Split-routing template for `v2rayN` / `v2rayNG` (`fakedns` for `domain:ub.ac.id` + DoH) |
| `client/generate-configs.ps1` | Generates UUIDs, `host/.env`, `client/client-local.json`, and a `vless://` URI |

## Setup

### 1. Generate local credentials

Run from the repo root on Windows:

```powershell
.\client\generate-configs.ps1 -RenderDomain "[your-domain]"
```

Writes `host/.env` and `client/client-local.json` (gitignored) and prints the Render env vars and `vless://` URI.

### 2. Deploy on Render

1. Push the repo to GitHub.
2. Create a Blueprint or Docker Web Service on Render. `render.yaml` sets `region: singapore`, `plan: free`, `healthCheckPath: /health`, `WS_PATH: /ws`, and `REVERSE_DOMAIN: reverse.bridge.internal`.
3. Add `BRIDGE_UUID` and `CLIENT_UUID` from step 1 in Render's environment settings.
4. Check `/health` once deployed:

```bash
curl https://[your-domain]/health
```

### 3. Install the bridge on the UB Ubuntu host

Copy `host/.env` to the Ubuntu host on the internal network (or copy `host/.env.example` to `host/.env` and fill in `RENDER_DOMAIN` and `BRIDGE_UUID`), then run:

```bash
sudo bash host/setup.sh
```

To uninstall:

```bash
sudo bash host/uninstall.sh
# pass --purge-xray to also delete /usr/local/bin/xray and /usr/local/share/xray
```

### 4. Configure the client

Import `client/client-local.json` as a custom Xray config in `v2rayN` (Windows) or `v2rayNG` (Android). Only `domain:ub.ac.id` uses the portal; other traffic goes direct.

To route a private UB subnet as well, pass `-TargetCidr "[your-subnet-cidr]"` to `generate-configs.ps1` or append it to the `ip` rule in `client/client-local.json`.

## Verification

On the Ubuntu host:

```bash
sudo systemctl status xray-bridge.service
sudo systemctl list-timers 'xray-bridge*'
sudo journalctl -u xray-bridge -n 30 --no-pager
```

From Windows with the client running:

```powershell
curl.exe --proxy socks5h://127.0.0.1:10808 -I https://[target-subdomain].ub.ac.id
```

## Disclaimer

This project is for educational purposes and networking lab study only. Use it only on networks and hosts you own or have permission to access.
