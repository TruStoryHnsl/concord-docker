# syntax=docker/dockerfile:1

# ── Web frontend build ─────────────────────────────────────────────────
FROM node:26-alpine AS web-build
WORKDIR /app
COPY client/package.json client/package-lock.json ./
RUN npm ci
COPY client/ .
RUN npm run build

# ── Caddy build (with cloudflare-dns plugin) ───────────────────────────
FROM caddy:2-builder-alpine AS caddy-build
RUN xcaddy build --with github.com/caddy-dns/cloudflare

# ── Prebuilt upstream binary stages ────────────────────────────────────
# tuwunel: statically-linked ELF at /usr/bin/tuwunel — COPY-portable.
FROM ghcr.io/matrix-construct/tuwunel:main AS tuwunel-src

# livekit-server: static Go binary at /livekit-server — COPY-portable.
FROM livekit/livekit-server:v1.9 AS livekit-src

FROM debian:bookworm-slim

ARG S6_OVERLAY_VERSION=3.2.0.2
ARG TARGETARCH

RUN apt-get update && apt-get install -y --no-install-recommends \
      xz-utils ca-certificates curl && rm -rf /var/lib/apt/lists/*

# s6-overlay arch mapping: amd64->x86_64, arm64->aarch64
RUN case "${TARGETARCH}" in \
      amd64) S6_ARCH=x86_64 ;; \
      arm64) S6_ARCH=aarch64 ;; \
      *) echo "unsupported arch ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    cd /tmp; \
    ADD_URL=https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}; \
    curl -fsSL "${ADD_URL}/s6-overlay-noarch.tar.xz"  -o noarch.tar.xz; \
    curl -fsSL "${ADD_URL}/s6-overlay-${S6_ARCH}.tar.xz" -o arch.tar.xz; \
    tar -C / -Jxpf noarch.tar.xz; \
    tar -C / -Jxpf arch.tar.xz; \
    rm -f noarch.tar.xz arch.tar.xz

# tuwunel Matrix homeserver (statically linked)
COPY --from=tuwunel-src /usr/bin/tuwunel /usr/local/bin/tuwunel

# Caddy (custom build w/ cloudflare-dns) + built React frontend
COPY --from=caddy-build /usr/bin/caddy /usr/local/bin/caddy
COPY --from=web-build /app/dist /srv/html

# livekit SFU (static Go binary)
COPY --from=livekit-src /livekit-server /usr/local/bin/livekit-server

COPY infra/single/rootfs/ /

RUN apt-get update && apt-get install -y --no-install-recommends bash sed coreutils \
    && rm -rf /var/lib/apt/lists/* \
    && chmod +x /usr/local/bin/render-config.sh \
    && find /etc/s6-overlay/s6-rc.d -name run -o -name up | xargs -r chmod +x

# ── concord-api (FastAPI) ──────────────────────────────────────────────
RUN apt-get update && apt-get install -y --no-install-recommends \
      python3 python3-pip python3-venv && rm -rf /var/lib/apt/lists/*
COPY server/requirements.txt /app/server/requirements.txt
RUN python3 -m venv /opt/venv \
    && /opt/venv/bin/pip install --no-cache-dir -r /app/server/requirements.txt
# Reticulum runtime — unconditional (the image provides rns; it is never
# bundled into binaries). Pinned to the validated version (engine
# live-validated rns 1.4.2).
ARG CONCORD_RNS_VERSION=1.4.2
RUN /opt/venv/bin/pip install --no-cache-dir "rns==${CONCORD_RNS_VERSION}" \
    && /opt/venv/bin/rnsd --version
COPY server/ /app/server/

# ── coturn TURN relay (+ iproute2 for ss, procps for pkill in smoke) ───
RUN apt-get update && apt-get install -y --no-install-recommends coturn iproute2 procps \
    && rm -rf /var/lib/apt/lists/*

# ── sslh SNI mux (env-gated at runtime by CONCORD_PUBLIC_INGRESS) ──────
RUN apt-get update && apt-get install -y --no-install-recommends sslh \
    && rm -rf /var/lib/apt/lists/*

ENV PATH="/command:${PATH}" \
    S6_KEEP_ENV=1 \
    S6_BEHAVIOUR_IF_STAGE2_FAILS=2 \
    S6_CMD_WAIT_FOR_SERVICES_MAXTIME=0

# Version stamp, surfaced by concord-api at /api/instance/update/status so the
# in-app updater can show "current vs available". CI passes --build-arg
# CONCORD_VERSION=<tag> CONCORD_BUILD_DIGEST=<sha>; a bare local build is "dev".
ARG CONCORD_VERSION=dev
ARG CONCORD_BUILD_DIGEST=
ENV CONCORD_VERSION=${CONCORD_VERSION} \
    CONCORD_BUILD_DIGEST=${CONCORD_BUILD_DIGEST}

LABEL org.opencontainers.image.title="Concord" \
      org.opencontainers.image.description="Self-hosted Matrix chat platform — single-container build" \
      org.opencontainers.image.source="https://github.com/TruStoryHnsl/concord-docker" \
      org.opencontainers.image.version="${CONCORD_VERSION}" \
      org.opencontainers.image.licenses="LicenseRef-Concord"

HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=5 \
  CMD curl -fsS http://127.0.0.1:8000/api/health >/dev/null 2>&1 || exit 1

ENTRYPOINT ["/init"]
