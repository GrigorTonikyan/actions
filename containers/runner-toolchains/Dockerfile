# syntax=docker/dockerfile:1
# Enterprise Pre-Cached CI/CD Toolchain Runner Image (runner-toolchains)
# Provides:
# - Ubuntu 24.04 LTS (Noble) + Playwright v1.65.1 browsers (/ms-playwright) & OS deps
# - Node.js LTS & npm
# - Pinned Bun runtime (/opt/bun/bin/bun -> /usr/local/bin/bun)
# - Pinned Astral uv + pre-installed Python 3.13 (/opt/uv & /opt/uv-python)
# - Rustup + Cargo + Rustc with pre-baked stable & nightly toolchains (rustfmt, clippy)
# - Pinned Mozilla sccache static binary (/opt/sccache/sccache -> /usr/local/bin/sccache)
# - Dpkg force-unsafe-io & internal CA trust pre-configured

ARG PLAYWRIGHT_VERSION=1.65.1
ARG PLAYWRIGHT_IMAGE_DIGEST=sha256:1507cbfc550a63a6b7396791ca4f00df17beb56342d2447b3f106c306f525579
ARG PLAYWRIGHT_BASE_IMAGE=mcr.microsoft.com/playwright:v1.65.1-noble@sha256:1507cbfc550a63a6b7396791ca4f00df17beb56342d2447b3f106c306f525579
FROM ${PLAYWRIGHT_BASE_IMAGE}

ARG RUNNER_TOOLCHAINS_VERSION=1.2.0
ARG PLAYWRIGHT_VERSION=1.65.1
ARG BUN_VERSION=1.4.4
ARG UV_VERSION=0.13.8
ARG PYTHON_VERSION=3.13
ARG RUST_DEFAULT_TOOLCHAIN=stable
ARG RUST_NIGHTLY_TOOLCHAIN=nightly
ARG SCCACHE_VERSION=0.21.0
ARG SCCACHE_SHA256_X64=178e37c0b0d48f8f95f72b6ea9e1f2c1327be93822dc98de36d25c851dc65c80
ARG SCCACHE_SHA256_ARM64=3665b29aa28a6bf40eb13cbc559a0597822d3cf6c868015de1dacd8372266918

ENV DEBIAN_FRONTEND=noninteractive \
    NEEDRESTART_MODE=a \
    CI=true \
    GT_PREBAKED_CONTAINER=1 \
    PLAYWRIGHT_BROWSERS_PATH=/ms-playwright \
    PLAYWRIGHT_VERSION=${PLAYWRIGHT_VERSION} \
    BUN_INSTALL=/opt/bun \
    UV_INSTALL_DIR=/opt/uv \
    UV_PYTHON_INSTALL_DIR=/opt/uv-python \
    RUSTUP_HOME=/opt/rust/rustup \
    CARGO_HOME=/opt/rust/cargo \
    PATH="/opt/rust/cargo/bin:/opt/uv:/opt/bun/bin:${PATH}"

RUN --mount=type=secret,id=internal_ca,required=false \
    --mount=type=cache,id=toolchains-apt-cache,target=/var/cache/apt,sharing=locked \
    echo "force-unsafe-io" > /etc/dpkg/dpkg.cfg.d/force-unsafe-io && \
    apt-get update -qq && \
    apt-get install -y --no-install-recommends \
      build-essential \
      pkg-config \
      libssl-dev \
      curl \
      ca-certificates \
      unzip \
      zip \
      xz-utils \
      jq \
      git \
      patchelf \
      python3 \
      python3-venv && \
    if [ -s /run/secrets/internal_ca ]; then \
      cp /run/secrets/internal_ca /usr/local/share/ca-certificates/gt-internal-ca.crt && \
      update-ca-certificates; \
    fi && \
    mkdir -p /opt/bun /opt/uv /opt/uv-python /opt/rust/rustup /opt/rust/cargo && \
    curl -fsSL https://bun.sh/install | BUN_INSTALL=/opt/bun bash -s "bun-v${BUN_VERSION}" && \
    ln -sf /opt/bun/bin/bun /usr/local/bin/bun && \
    ln -sf /opt/bun/bin/bun /usr/local/bin/bunx && \
    curl -LsSf "https://astral.sh/uv/${UV_VERSION}/install.sh" | env UV_INSTALL_DIR=/opt/uv INSTALLER_NO_MODIFY_PATH=1 sh && \
    ln -sf /opt/uv/uv /usr/local/bin/uv && \
    ln -sf /opt/uv/uvx /usr/local/bin/uvx && \
    /opt/uv/uv python install "${PYTHON_VERSION}" && \
    PY_BIN="$(/opt/uv/uv python find "${PYTHON_VERSION}")" && \
    ln -sf "${PY_BIN}" /usr/local/bin/python3 && \
    ln -sf "${PY_BIN}" /usr/local/bin/python && \
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y \
      --no-modify-path \
      --profile minimal \
      --default-toolchain "${RUST_DEFAULT_TOOLCHAIN}" \
      --component rustfmt,clippy && \
    /opt/rust/cargo/bin/rustup toolchain install "${RUST_NIGHTLY_TOOLCHAIN}" --profile minimal --component rustfmt,clippy && \
    /opt/rust/cargo/bin/rustup default "${RUST_DEFAULT_TOOLCHAIN}" && \
    for bin in /opt/rust/cargo/bin/*; do \
      ln -sf "$bin" "/usr/local/bin/$(basename "$bin")"; \
    done && \
    ARCH="$(uname -m)" && \
    case "$ARCH" in \
      x86_64|amd64) SCCACHE_ARCH="x86_64-unknown-linux-musl"; SCCACHE_SHA256="${SCCACHE_SHA256_X64}" ;; \
      aarch64|arm64) SCCACHE_ARCH="aarch64-unknown-linux-musl"; SCCACHE_SHA256="${SCCACHE_SHA256_ARM64}" ;; \
      *) echo "Unsupported architecture for sccache: ${ARCH}" >&2; exit 1 ;; \
    esac && \
    mkdir -p /opt/sccache && \
    curl -fsSL -o /tmp/sccache.tar.gz "https://github.com/mozilla/sccache/releases/download/v${SCCACHE_VERSION}/sccache-v${SCCACHE_VERSION}-${SCCACHE_ARCH}.tar.gz" && \
    echo "${SCCACHE_SHA256}  /tmp/sccache.tar.gz" | sha256sum -c - && \
    tar -xzf /tmp/sccache.tar.gz -C /tmp && \
    install -m 0755 "/tmp/sccache-v${SCCACHE_VERSION}-${SCCACHE_ARCH}/sccache" /opt/sccache/sccache && \
    ln -sf /opt/sccache/sccache /usr/local/bin/sccache && \
    rm -rf /tmp/sccache.tar.gz "/tmp/sccache-v${SCCACHE_VERSION}-${SCCACHE_ARCH}" && \
    printf 'GT_PREBAKED_CONTAINER=1\nRUNNER_TOOLCHAINS_VERSION=%s\nPLAYWRIGHT_VERSION=%s\nBUN_VERSION=%s\nUV_VERSION=%s\nPYTHON_VERSION=%s\nRUST_DEFAULT_TOOLCHAIN=%s\nRUST_NIGHTLY_TOOLCHAIN=%s\nSCCACHE_VERSION=%s\n' \
      "${RUNNER_TOOLCHAINS_VERSION}" "${PLAYWRIGHT_VERSION}" "${BUN_VERSION}" "${UV_VERSION}" "${PYTHON_VERSION}" "${RUST_DEFAULT_TOOLCHAIN}" "${RUST_NIGHTLY_TOOLCHAIN}" "${SCCACHE_VERSION}" \
      > /etc/gt-runner-toolchains && \
    chmod 0644 /etc/gt-runner-toolchains && \
    chmod -R a+rX /opt/bun /opt/uv /opt/uv-python /opt/rust /opt/sccache && \
    chmod -R 777 /ms-playwright && \
    apt-get clean && \
    rm -rf /var/lib/apt/lists/* /tmp/*

ENV SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt \
    NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt \
    CURL_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt

RUN bun --version && \
    node --version && \
    uv --version && \
    python3 --version && \
    rustc --version && \
    cargo --version && \
    rustup toolchain list && \
    sccache --version

LABEL org.opencontainers.image.title="Enterprise CI Toolchain Runner" \
      org.opencontainers.image.description="Pre-baked Bun, Rust (stable/nightly), uv, Python, Node.js, and Playwright CI runner image" \
      org.opencontainers.image.version="${RUNNER_TOOLCHAINS_VERSION}" \
      org.opencontainers.image.vendor="gt-dev" \
      org.opencontainers.image.source="https://git.gt-web-dev.com/gt-dev/actions"

WORKDIR /workspace
CMD ["/bin/bash"]
