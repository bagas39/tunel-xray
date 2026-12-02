FROM ghcr.io/xtls/xray-core:latest AS xray

FROM caddy:2-alpine

COPY --from=xray /usr/local/bin/xray /usr/local/bin/xray
COPY --from=xray /usr/local/share/xray /usr/local/share/xray

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN sed -i 's/\r$//' /usr/local/bin/entrypoint.sh && chmod +x /usr/local/bin/entrypoint.sh

ENV PORT=10000 \
    WS_PATH=/ws \
    REVERSE_DOMAIN=reverse.bridge.internal \
    LOG_LEVEL=warning \
    XDG_DATA_HOME=/tmp/caddy/data \
    XDG_CONFIG_HOME=/tmp/caddy/config

EXPOSE 10000

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
