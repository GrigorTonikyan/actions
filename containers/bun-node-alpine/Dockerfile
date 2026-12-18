# syntax=docker/dockerfile:1
# Enterprise Alpine Application Builder & Runtime Base Images
# Targets:
# - runner:    Minimal Node.js LTS Alpine runtime (libc6-compat, CA trust, non-root nextjs:nodejs 1001:1001)
# - builder:   Unified Node.js LTS + pinned Bun Alpine image (eliminates cross-stage node_modules copy on ZFS/overlay2)
# - ci-runner: Pre-baked Alpine/musl CI runner image (bash, git, curl, jq, openssh, tar, zstd, Node LTS, Bun)

ARG NODE_IMAGE=node:26-alpine@sha256:5f34ae846dc28d3666d2929d94301a3cf79ca946c36f467525ee869dfb171e33
ARG BUN_IMAGE=oven/bun:1.4.5-alpine@sha256:da816670775f4c2b4e990b6b1847cf5540dcdc721a42033dd331ce7a88ba6a3b

FROM ${BUN_IMAGE} AS bun-source

FROM ${NODE_IMAGE} AS node-base

WORKDIR /app

RUN --mount=type=secret,id=internal_ca,required=false \
    apk add --no-cache libc6-compat ca-certificates && \
    if [ -s /run/secrets/internal_ca ]; then \
      cp /run/secrets/internal_ca /usr/local/share/ca-certificates/gt-internal-ca.crt && \
      update-ca-certificates; \
    fi

ENV SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt \
    NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt \
    CURL_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt

FROM node-base AS runner

RUN addgroup --system --gid 1001 nodejs && \
    adduser --system --uid 1001 --ingroup nodejs nextjs && \
    mkdir -p /app/.next && \
    chown -R nextjs:nodejs /app

ENV NODE_ENV=production \
    NEXT_TELEMETRY_DISABLED=1 \
    PORT=3000 \
    HOSTNAME="0.0.0.0"

LABEL org.opencontainers.image.title="Node Alpine Production Runner" \
      org.opencontainers.image.description="Pre-baked Node.js Alpine production runner with libc6-compat, CA trust, and nextjs:nodejs user" \
      org.opencontainers.image.vendor="gt-dev" \
      org.opencontainers.image.source="https://git.gt-web-dev.com/gt-dev/actions"

FROM node-base AS builder

COPY --from=bun-source /usr/local/bin/bun /usr/local/bin/bun

RUN ln -sf /usr/local/bin/bun /usr/local/bin/bunx && \
    chmod 0755 /usr/local/bin/bun && \
    node --version && \
    bun --version

LABEL org.opencontainers.image.title="Bun + Node Alpine Unified Builder" \
      org.opencontainers.image.description="Pre-baked Node.js LTS + Bun Alpine image with libc6-compat and internal CA trust" \
      org.opencontainers.image.vendor="gt-dev" \
      org.opencontainers.image.source="https://git.gt-web-dev.com/gt-dev/actions"

FROM builder AS ci-runner

ARG NODE_VERSION=26.15.1
ARG BUN_VERSION=1.4.5

RUN apk add --no-cache bash coreutils curl git gzip jq openssh-client tar zstd && \
    printf 'GT_PREBAKED_CONTAINER=1\nGT_ALPINE_CI=1\nNODE_VERSION=%s\nBUN_VERSION=%s\n' \
      "${NODE_VERSION}" "${BUN_VERSION}" > /etc/gt-bun-node-alpine-ci && \
    chmod 0644 /etc/gt-bun-node-alpine-ci && \
    bash --version && \
    git --version && \
    curl --version && \
    jq --version && \
    node --version && \
    bun --version

ENV CI=true \
    GT_PREBAKED_CONTAINER=1 \
    GT_ALPINE_CI=1

LABEL org.opencontainers.image.title="Bun + Node Alpine CI Runner" \
      org.opencontainers.image.description="Pre-baked musl/Alpine CI runner image with Node.js LTS, Bun, bash, git, curl, and jq" \
      org.opencontainers.image.vendor="gt-dev" \
      org.opencontainers.image.source="https://git.gt-web-dev.com/gt-dev/actions"

WORKDIR /workspace
CMD ["/bin/bash"]
