# Gitea Actions Composite Action Library (`gt-dev/actions`)

Centralized Single Source of Truth (SSoT) repository housing reusable, modular composite actions and container images for **Gitea Actions** pipelines across all private organization repositories.

---

## Architecture & Gitea Runner 6.0.0 Native Resolution

This repository leverages the **Gitea Runner 6.0.0 native `self:` action resolution engine**:

```yaml
- name: Setup Toolchains
  uses: self:gt-dev/actions/setup-toolchains@v1
  with:
    bun: "true"
    uv: "true"
```

### Key Operational Tenets:

1. **Zero External Network Egress**: The runner resolves actions directly against the local Gitea instance (`https://git.gt-web-dev.com`) over internal loopback (`172.16.12.100`), guaranteeing zero WAN bandwidth usage and physical SSD/RAM bus speeds.
2. **Zero URL Credentials**: No tokens, passwords, or personal access tokens (PATs) are embedded in action URLs. The runner authenticates automatically using its active job credentials.
3. **No Hardcoded Hostnames**: Workflows across repositories reference actions cleanly via `self:gt-dev/actions/<action>@<ref>`, preserving repository portability.
4. **Resilient Local Loopback TLS**: `setup-tls-ca@v1` (invoked automatically by `checkout`, `setup-toolchains`, `setup-cddm`, `upload-artifact`, and `download-artifact`) dynamically configures `NODE_EXTRA_CA_CERTS`, `SSL_CERT_FILE`, and `CURL_CA_BUNDLE` using internal Gitea CA certificates (`/etc/docker/certs.d/<host>/ca.crt`) and system CAs without disabling TLS verification.

---

## Available Actions

### 0. `checkout`

Zero-deprecation composite checkout action wrapping SHA-pinned `actions/checkout` (`v7.0.1`) with automatic internal loopback TLS CA trust (`setup-tls-ca@v1`), replacing `builtin:checkout` removed in Gitea Runner 6.0.0.

```yaml
- name: Checkout Repository
  uses: self:gt-dev/actions/checkout@v1
  with:
    fetch-depth: 1
```

**Outputs:**

- `ref`: Checked-out branch, tag, or SHA.
- `commit`: Resolved commit SHA.

### 1. `setup-toolchains`

Comprehensive workspace environment setup for Bun (exposing `${GITHUB_WORKSPACE}/node_modules/.bin` and workspace-aware `vp`/`vpx`/`vpr` shims on `PATH`), Python, `uv` (v10), and Rust (`rustc`, `cargo`, `rustup` stable/nightly, `sccache` compiler caching with shared `/var/cache/ci`) with automatic fast-path detection of pre-baked toolchains in enterprise container images (`runner-toolchains`, `playwright-runner`, `bun-node-alpine`), dynamic internal TLS CA trust (`NODE_EXTRA_CA_CERTS`, `SSL_CERT_FILE`, `CURL_CA_BUNDLE`), dependency caching (Bun, `uv`, Cargo), and optional `.next/cache` caching for Next.js projects.

```yaml
- name: Setup Toolchains
  uses: self:gt-dev/actions/setup-toolchains@v1
  with:
    bun: "true"
    bun-version: "latest"
    uv: "true"
    uv-version: "latest" # or pin specific uv version, defaults to pyproject.toml / latest
    python-version: "3.13"
    rust: "true"
    rust-toolchain: "stable" # or "nightly" / specific semver
    rust-components: "rustfmt,clippy"
    sccache: "true" # auto-wires /opt/hostedtoolcache/sccache/sccache + /var/cache/ci
    sccache-cache-size: "25G"
    cache: "true"
    nextjs-cache: "true" # optional: cache .next/cache across Next.js CI/E2E runs
    configure-tls-ca: "true"
```

**Outputs:**

- `bun-version`: Resolved Bun version active in `PATH` (from pre-installed binary or `oven-sh/setup-bun`).
- `bun-skipped`: `"true"` when `oven-sh/setup-bun` was skipped via pre-baked container fast-path.
- `vp-path`: Resolved path to active Vite+ (`vp`) binary or workspace-aware shim on `PATH`.
- `uv-version`: Resolved Astral `uv` version active in `PATH`.
- `uv-skipped`: `"true"` when `astral-sh/setup-uv` was skipped via pre-baked container fast-path.
- `python-version`: Resolved Python version active in `PATH`.
- `python-skipped`: `"true"` when `actions/setup-python` was skipped via pre-baked container fast-path.
- `rust-version`: Resolved `rustc` version active in `PATH`.
- `rust-skipped`: `"true"` when `rustup` installation was skipped via pre-baked container fast-path.
- `sccache-enabled`: `"true"` when `sccache` compiler caching (`RUSTC_WRAPPER`, `CARGO_INCREMENTAL=0`) is active.
- `sccache-path`: Resolved path to the active `sccache` binary.
- `sccache-dir`: Resolved `SCCACHE_DIR` cache directory (`/var/cache/ci/sccache` when mounted).
- `xwin-cache-dir`: Resolved `XWIN_CACHE_DIR` cache directory (`/var/cache/ci/xwin` when mounted).
- `prebaked-container`: `"true"` when running inside a pre-baked enterprise container image.

### 2. `gitleaks-scan`

Cryptographically pinned Gitleaks secret scanner.

```yaml
- name: Scan Secrets
  uses: self:gt-dev/actions/gitleaks-scan@v1
  with:
    version: "8.30.1"
    redact: "true"
    source: "."
```

### 3. `setup-cddm`

Latest-by-default (or pinned) binary installer and cryptographic verifier for CDDM (Code Duplication Detection & Metrics) CLI with elevation support, internal CA trust, and automatic `SHA256SUMS.txt` verification.

```yaml
- name: Setup CDDM
  uses: self:gt-dev/actions/setup-cddm@v1
  with:
    version: "latest" # default: resolves latest release dynamically; or pin e.g. "v4.16.7"
    destination: "/usr/local/bin"
```

- **Always-Latest Default & Pinning Support**: Defaults to `"latest"` by querying `${GITHUB_SERVER_URL}/api/v1/repos/<owner>/cddm/releases?limit=15` (skipping incomplete releases whose binary/checksum assets are still building and refusing silent version downgrades on API failures), while still accepting explicit semver tags (`v4.16.7` or `4.16.7`).
- **Default Authentication for `REQUIRE_SIGNIN_VIEW=true`**: Defaults `inputs.token` to `${{ github.token }}` (with `GITEA_TOKEN`/`GITHUB_TOKEN` env fallback) and transmits it strictly via `curl -K` config headers so consumer workflows work out of the box without boilerplate `token:` inputs.
- **Zero-Hardcoded Endpoint & Cryptographic SHA-256 Verification**: Derives the download base URL dynamically from `${GITHUB_SERVER_URL}`, validates against the pinned SSoT digest (`v4.16.7`) or release `SHA256SUMS.txt` automatically, and blocks all-zero placeholder checksums.
- **Smart Upgrade & Idempotency Check**: Fast-paths when the target version is already active in `PATH`, and automatically upgrades if an older CDDM binary is pre-installed.
- **Outputs**: Exposes `version`, `tag`, and `cached`.

### 4. `setup-playwright`

Playwright browser binaries and operating system dependency installer with automated caching and container detection.

```yaml
- name: Setup Playwright
  uses: self:gt-dev/actions/setup-playwright@v1
  with:
    cache: "true"
    install-deps: "true"
    browser: "chromium"
    only-shell: "true"
```

- **Container Detection with Revision Probe**: Automatically discovers pre-baked browser revisions in `/ms-playwright` and skips downloads entirely. If a container lacks the required browser revision, it issues a notice and performs a targeted download.
- **Complete Runtime OS Dependency Probe**: Probes all 16 Linux OS shared libraries required by headless Chromium via bulk `dpkg -s`. Skips `apt-get` entirely when pre-installed.
- **Automated Dpkg I/O Acceleration (`force-unsafe-io`)**: Automatically configures `/etc/dpkg/dpkg.cfg.d/force-unsafe-io` before provisioning, eliminating `fsync()` synchronous flush stalls across copy-on-write filesystems (ZFS / overlayfs) and delivering 5x-10x faster package extraction.
- **Intelligent Package.json Version Discovery**: Probes `@playwright/test` from `package.json` before cache key generation to prevent fallback invalidations.
- **Root & Non-Root Runner Compatibility**: Dynamically resolves privilege escalation (`$SUDO`) to function seamlessly in both root containers and standard non-root runner environments.
- **Version-Keyed Caching**: Caches binaries keyed by resolved `@playwright/test` version rather than entire lockfiles, eliminating invalidation churn from unrelated dependencies.

### 5. `docker-login`

Secure, zero-warning composite action for authenticating with private or public container registries without hardcoded defaults or plaintext credential warnings. Defaults `registry` to the host parsed from `${GITHUB_SERVER_URL}`.

```yaml
- name: Log in to Private Registry
  uses: self:gt-dev/actions/docker-login@v1
  with:
    username: ${{ github.repository_owner }}
    password: ${{ secrets.REGISTRY_TOKEN }}
```

### 6. `download-artifact`

Zero-deprecation composite action for retrieving build artifacts across workflow jobs with automated internal loopback TLS trust.

```yaml
- name: Download Prebuilt Binaries
  uses: self:gt-dev/actions/download-artifact@v1
  with:
    name: prebuilt-binaries
    path: target/release
```

**Outputs:**

- `download-path`: Path where the artifact was downloaded.

### 7. `upload-artifact`

Zero-deprecation composite action for uploading pipeline artifacts with automated retention and internal loopback TLS trust.

```yaml
- name: Upload Release Binaries
  uses: self:gt-dev/actions/upload-artifact@v1
  with:
    name: prebuilt-binaries
    path: target/release/*
```

**Outputs:**

- `artifact-id`: Unique numeric identifier of the uploaded artifact.
- `artifact-url`: Direct URL to download the uploaded artifact.
- `artifact-digest`: SHA256 digest of the uploaded artifact bundle.

### 8. `docker-build-push`

Security-hardened, BuildKit-cached Docker build and push composite action targeting native DinD runners. Enforces default DinD builder usage (`allow-custom-builder: "false"`), disables noisy Buildx summary uploads (`DOCKER_BUILD_SUMMARY=false`, `DOCKER_BUILD_RECORD_UPLOAD=false`), injects `BUILDKIT_INLINE_CACHE=1` and external cache presets (`inline`, `gha`, `registry`, `local`), automatically detects Buildx `Cache export` capability (downgrading unsupported `--cache-to` modes such as `registry`, `gha`, or `local` to inline cache with a diagnostic warning on native `docker` drivers without containerd image store, omitting unsupported `type=gha` `--cache-from` imports, and adding the pushed image tag as an inline fallback), attaches `org.opencontainers.image.*` labels, exposes runner internal CA certificates as BuildKit secret `id=internal_ca` when present, and optionally handles registry login/logout (`push: "true"`).

```yaml
- name: Build & Push Image
  uses: self:gt-dev/actions/docker-build-push@v1
  with:
    context: .
    file: Dockerfile
    tags: |
      git.gt-web-dev.com/gt-dev/my-app:sha-${{ github.sha }}
      git.gt-web-dev.com/gt-dev/my-app:latest
    push: "true"
    cache-mode: registry
    cache-ref: git.gt-web-dev.com/gt-dev/my-app:buildcache
    password: ${{ secrets.REGISTRY_TOKEN }}
```

**Outputs:**

- `imageid`: Built image ID.
- `digest`: Built image manifest digest.
- `metadata`: Build result metadata JSON.

---

### 9. `setup-tls-ca`

Reusable internal loopback TLS trust action that inspects `${GITHUB_SERVER_URL}`, combines `/etc/docker/certs.d/<host>/ca.crt` with the system CA bundle in a secure temporary file, and exports `NODE_EXTRA_CA_CERTS`, `SSL_CERT_FILE`, and `CURL_CA_BUNDLE` to `$GITHUB_ENV`.

```yaml
- name: Configure Internal TLS CA Trust
  uses: self:gt-dev/actions/setup-tls-ca@v1
```

**Outputs:**

- `ca-bundle-path`: Resolved CA certificate bundle path exported to TLS environment variables.

---

### 10. `publish-release`

Security-hardened composite action for whitelisted Gitea release publishing (`.tar.gz`, `.zip`, `.deb`, `.rpm`, `.AppImage`, `.exe`, `.msi`, `.dmg`, `.pkg`, `.whl`, `.cdx.json`, `SHA256SUMS.txt`, and checksum attestation files) with atomic draft staging (`draft: true` -> asset uploads -> `PATCH draft: false` once complete), `SHA256SUMS.txt` verification (blocking `0{64}` placeholder hashes), HTTP reachability checks, fail-closed private-repository isolation (`source-private` auto-detected via Gitea API so `private=true` repos cannot dispatch manifests or binary URLs into non-private `homebrew-tap`, `scoop-bucket`, `winget-pkgs`, or public GitHub mirror targets), automated multi-app/multi-binary package manager dispatch using per-repo SSH deploy keys with automatic fallback to HTTPS token transport (`GIT_CONFIG_COUNT=1` extraHeader) when SSH port `30009` is unreachable on loopback runners, and opt-in GitHub Release & verified asset mirroring (`mirror-github: "true"`) using `GH_MIRROR_TOKEN` (with `GITHUB_MIRROR_TOKEN` fallback).

```yaml
- name: Publish Release & Dispatch Package Manifests
  uses: self:gt-dev/actions/publish-release@v1
  with:
    tag: ${{ github.ref_name }}
    app: cddm
    binary-name: cddm
    extra-binaries: "cddm-mcp,cddm-lsp"
    artifacts-dir: dist-release
    source-private: "auto" # fail-closed: blocks public dispatch for private repos
    allow-public-dispatch: "false"
    homebrew-completions: "true"
    dispatch-homebrew: "true"
    dispatch-scoop: "true"
    scoop-autoupdate: "true"
    dispatch-winget: "true"
    mirror-github: "true" # optional: mirror verified assets to GitHub push mirror
    # github-mirror-repo: "GrigorTonikyan/cddm" # optional override (auto-discovers from Gitea push_mirrors)
    # github-mirror-body-file: "RELEASE_NOTES.md" # optional custom GitHub release notes
  env:
    GITEA_TOKEN: ${{ secrets.RELEASE_BOT_TOKEN }}
    GH_MIRROR_TOKEN: ${{ secrets.GH_MIRROR_TOKEN }} # Gitea forbids GITHUB_* secret names; GITHUB_MIRROR_TOKEN also supported as env fallback
    HOMEBREW_TAP_DEPLOY_KEY: ${{ secrets.HOMEBREW_TAP_DEPLOY_KEY }}
    SCOOP_BUCKET_DEPLOY_KEY: ${{ secrets.SCOOP_BUCKET_DEPLOY_KEY }}
    WINGET_DEPLOY_KEY: ${{ secrets.WINGET_DEPLOY_KEY }}
```

**Outputs:**

- `release-id`: Numeric ID of the published Gitea release.
- `release-url`: HTML URL of the published Gitea release.
- `checksums-path`: Resolved path to verified `SHA256SUMS.txt`.
- `uploaded-assets`: Newline-separated list of uploaded binary asset filenames.
- `dispatched-targets`: Comma-separated list of dispatched package manager targets (`homebrew`, `scoop`, `winget`).
- `binaries`: Comma-separated list of resolved executable names written to package manifests.
- `github-release-id`: Numeric ID of the mirrored GitHub release (empty when `mirror-github` is disabled).
- `github-release-url`: HTML URL of the mirrored GitHub release (empty when `mirror-github` is disabled).
- `github-mirror-repo`: Resolved GitHub `owner/repo` slug targeted for release mirroring.
- When `mirror-github` is enabled, non-2xx `push_mirrors-sync` HTTP responses are logged with status/snippet, and lagging tag propagation falls back to creating `refs/tags/<tag>` via GitHub Git Data API (`POST /git/refs`) + `target_commitish` when the commit already exists on GitHub.

### 11. `setup-registries`

Configures private Gitea package registries cleanly across `uv` (`UV_INDEX_URL`, `UV_EXTRA_INDEX_URL`, `UV_PUBLISH_URL`), `npm`/`bun` (`NPM_CONFIG_REGISTRY`, scoped `@gt-dev:registry`, internal `cafile` with zero `strict-ssl=false`, `.bunfig.toml`), and `cargo` sparse index (`CARGO_HOME`-aware `config.toml` and `credentials.toml` created under `umask 077` with `[registry] global-credential-providers = ["cargo:token"]`, `credential-provider = "cargo:token"`, and exported `CARGO_REGISTRY_GLOBAL_CREDENTIAL_PROVIDERS`, `CARGO_REGISTRIES_<NAME>_INDEX`, `CARGO_REGISTRIES_<NAME>_CREDENTIAL_PROVIDER`, `CARGO_HTTP_CAINFO`, and `CARGO_NET_GIT_FETCH_WITH_CLI`) with TLS CA trust and zero credentials written to git-tracked workspace files or echoed to logs.

```yaml
- name: Configure Private Gitea Registries
  uses: self:gt-dev/actions/setup-registries@v1
  with:
    owner: "gt-dev"
    pypi: "true"
    npm: "true"
    cargo: "true"
    token: ${{ secrets.RELEASE_BOT_TOKEN }}
```

**Outputs:**

- `pypi-index-url`: Resolved Gitea PyPI simple index URL.
- `pypi-publish-url`: Resolved Gitea PyPI upload/publish endpoint URL.
- `npm-registry-url`: Resolved Gitea NPM registry URL.
- `cargo-registry-url`: Resolved Gitea Cargo sparse index URL.

### 12. `resolve-release-version`

Reads the workspace SemVer version from `pyproject.toml`, `Cargo.toml`, or `package.json`, validates tag consistency, and checks Gitea release state for idempotent atomic releases on `push: branches: [main]`, `push: tags: ["v*"]`, and `workflow_dispatch`.

```yaml
- name: Resolve Release Version Gate
  id: gate
  uses: self:gt-dev/actions/resolve-release-version@v1
  with:
    tag: ${{ inputs.tag }}
    token: ${{ secrets.RELEASE_BOT_TOKEN || secrets.GITHUB_TOKEN }}
```

**Outputs:**

- `should-release`: `'true'` when a new version or draft needs publishing, `'false'` when already published.
- `version`: Resolved SemVer string (without prefix).
- `tag`: Resolved release tag (e.g. `v1.2.0`).
- `reason`: Outcome (`new_version`, `already_released`, `resume_draft`, `explicit_tag`, `workflow_dispatch`, `allow_existing`).
- `version-file`: Manifest file path used.

### 13. `verify-issue-checklists`

Fail-closed PR merge quality gate action that extracts linked Gitea closing issue IDs (`Fixes`/`Closes`/`Resolves #<id>` from PR title, body, and commits, plus `<type>/<id>-<slug>` branch names, ignoring cross-repo `owner/repo#<id>` and non-closing refs), queries Gitea issues with header-based token auth (`curl -K`) and internal TLS CA trust (`setup-tls-ca@v1`), parses Markdown task lists outside fenced code blocks, and fails with actionable diagnostics if any linked issue retains unchecked `- [ ]` acceptance criteria or lacks a linked issue. Skips cleanly on `workflow_dispatch` runs without PR/issue context.

```yaml
- name: Verify Linked Issue Acceptance Criteria Checklists
  uses: self:gt-dev/actions/verify-issue-checklists@v1
```

**Outputs:**

- `verified-issues`: Comma-separated ascending list of verified issue numbers.
- `unchecked-count`: Total number of unchecked acceptance criteria items across linked issues.
- `skipped`: Whether verification was skipped (e.g. `workflow_dispatch` without PR or issue context).

### 14. `vp-check`

Musl-aware Vite+ (`vp`) runner composite action that runs native-first (`mode: auto`, running natively on `x86-64-v2` glibc for `vite-plus >= 1.12.0` with `oxfmt >= 0.84.0`/`oxlint >= 1.99.0` as well as Alpine/musl and `x86-64-v3+` glibc) and automatically falls back to `bun-node-alpine-ci` (`docker-musl`) with an isolated `node_modules` volume only on legacy `oxc-project/oxc#30164` `SIGILL`/exit 132 crashes (or when `mode: musl` is explicitly requested).

```yaml
- name: Verify Formatting, Linting & Types
  uses: self:gt-dev/actions/vp-check@v1
  with:
    command: "check" # mode: auto | musl | native
```

**Outputs:** `execution-mode` (`native-musl`, `native-glibc`, `docker-musl`), `libc`, `cpu-has-bmi2`, and `image-used`.

---

## Container Images

### `runner-toolchains` Container Image

Unified pre-cached enterprise toolchain container image (`git.gt-web-dev.com/gt-dev/runner-toolchains:latest`) built on Ubuntu 24.04 Noble (`@sha256:` pinned) with Bun (`1.5.0`), Rust (`stable` and `nightly` with `rustfmt` and `clippy`), Mozilla `sccache` (`v0.23.0`), Astral `uv` (`0.14.0`), Python 3.13, Node.js LTS, Playwright browsers (`/ms-playwright`), C/C++/OpenSSL build dependencies (`build-essential`, `pkg-config`, `libssl-dev`, `patchelf`), and `/etc/dpkg/dpkg.cfg.d/force-unsafe-io` pre-installed. Paired with `setup-toolchains@v1` fast-path detection, this reduces per-job toolchain setup latency to near-zero.

- **Registry Image Tags**:
  - `git.gt-web-dev.com/gt-dev/runner-toolchains:latest`
  - `git.gt-web-dev.com/gt-dev/runner-toolchains:v1.4.0`
  - `git.gt-web-dev.com/gt-dev/runner-toolchains:1.4.0`
- **SSoT Versioning**: Version and pinned digests are centrally declared in `containers/runner-toolchains/VERSIONS` and published via `.gitea/workflows/publish-runner-toolchains.yaml`.

```yaml
jobs:
  build-and-test:
    runs-on: ubuntu-latest
    container:
      image: git.gt-web-dev.com/gt-dev/runner-toolchains:latest
    steps:
      - uses: self:gt-dev/actions/checkout@v1
      - uses: self:gt-dev/actions/setup-toolchains@v1
        with:
          bun: "true"
          uv: "true"
          rust: "true"
          rust-toolchain: "nightly"
```

### `playwright-runner` Container Image

Dedicated enterprise Single Source of Truth container image built on Ubuntu 24.04 Noble with Playwright browsers, Node.js LTS, Bun, and `/etc/dpkg/dpkg.cfg.d/force-unsafe-io` pre-baked in `/ms-playwright`. Completely eliminates runtime `apt-get` package downloads, browser installs, and disk sync stalls in CI.

- **Registry Image Tags**:
  - `git.gt-web-dev.com/gt-dev/playwright-runner:v1.66.1` (Recommended: exact Playwright version pinning)
  - `git.gt-web-dev.com/gt-dev/playwright-runner:1.66.1`
  - `git.gt-web-dev.com/gt-dev/playwright-runner:latest`
- **SSoT Versioning**: Version is centrally declared in `containers/playwright/PLAYWRIGHT_VERSION` and enforced during image builds and workflow validation.

```yaml
jobs:
  frontend-quality:
    runs-on: ubuntu-latest
    container:
      image: git.gt-web-dev.com/gt-dev/playwright-runner:v1.66.1
    steps:
      - uses: self:gt-dev/actions/checkout@v1
      - run: bun test:e2e
```

### `bun-node-alpine`, `bun-node-alpine-ci` & `node-alpine-runner` Container Images

Unified pre-baked Alpine Linux builder (`bun-node-alpine`), musl CI runner (`bun-node-alpine-ci` with `bash`, `git`, `curl`, `jq`, `openssh-client`, `tar`, `zstd`, Node.js LTS, and Bun for `x86-64-v2` jobs), and minimal production runtime (`node-alpine-runner`) images built from immutable `@sha256:` pinned upstream digests (`containers/bun-node-alpine/VERSIONS`). Eliminates multi-stage `COPY --from` cross-base `node_modules` stalls on ZFS/`overlay2` (`metacopy=off`) filesystems, configures `libc6-compat`, trusts internal CAs when supplied via BuildKit secret `id=internal_ca`, and runs production workloads under non-root `nextjs:nodejs` (`1001:1001`).

- **Registry Image Tags (`bun-node-alpine` builder & `bun-node-alpine-ci` CI runner)**:
  - `git.gt-web-dev.com/gt-dev/bun-node-alpine:26-1.5` / `24-1.5` / `latest`
  - `git.gt-web-dev.com/gt-dev/bun-node-alpine-ci:26-1.5` / `24-1.5` / `26.15.1-1.5.0` / `latest`
- **Registry Image Tags (`node-alpine-runner` production runtime)**:
  - `git.gt-web-dev.com/gt-dev/node-alpine-runner:26` / `24`
  - `git.gt-web-dev.com/gt-dev/node-alpine-runner:26.15.1` / `24.24.0`
  - `git.gt-web-dev.com/gt-dev/node-alpine-runner:latest` (Node 26 Active LTS)
- **SSoT Versioning**: Base versions and `@sha256:` digests are declared in `containers/bun-node-alpine/VERSIONS` and published automatically via `.gitea/workflows/publish-alpine-images.yaml`. Use `container: image: git.gt-web-dev.com/gt-dev/bun-node-alpine-ci:latest` directly on `ubuntu-latest` jobs or `self:gt-dev/actions/vp-check@v1` for musl-aware Vite+ checks.

---

## Canonical Reference Templates

The `examples/nextjs/` directory provides copy-ready Next.js + Bun SSoT reference configurations:

- [`examples/nextjs/Dockerfile`](examples/nextjs/Dockerfile): Single unified `bun-node-alpine` builder (`--mount=type=cache`, `NEXT_TELEMETRY_DISABLED=1`, `output: "standalone"`) paired with `node-alpine-runner`.
- [`examples/nextjs/.dockerignore`](examples/nextjs/.dockerignore): Baseline exclusions preventing `.git`, `.next`, `node_modules`, and `.env*` bloat in Docker build contexts.
- [`examples/nextjs/next.config.ts`](examples/nextjs/next.config.ts): Production configuration (`output: "standalone"`, `poweredByHeader: false`, `reactStrictMode: true`, and `experimental.turbopackFileSystemCacheForBuild: true`).
- [`examples/nextjs/.cddmrules.toml`](examples/nextjs/.cddmrules.toml): Canonical CDDM architectural rules enforcing `<= 500` line (~2500 token) modularity, zero-emoji hygiene, banned legacy tooling, TLS bypass prevention, and layer isolation.
- [`examples/nextjs/.gitea/workflows/ci.yaml`](examples/nextjs/.gitea/workflows/ci.yaml) & [`deploy.yaml`](examples/nextjs/.gitea/workflows/deploy.yaml): Example `pull_request` validation (with `.next/cache` caching, `setup-cddm@v1` latest resolution, `cddm rules check --enforce-policies`, and `cddm scan --no-ignore-tests --no-ignore-mocks --detect-type4 true --enforce-policies`) and `main` DinD `docker-build-push@v1` build/push workflows (`cache-mode: registry` with automatic native DinD inline fallback).

---

## Quality Gates & Validation

Every pull request and manual dispatch undergoes automated validation via `.gitea/workflows/validate.yaml`:

1. **Gitleaks Secret Scan**: Enforces zero credentials or tokens in repository code.
2. **Action Manifest, Container & Workflow Validation** (`scripts/validate-actions.sh` + modular `scripts/lib/*.sh`, `scripts/test-setup-cddm.sh`, `scripts/test-setup-registries.sh`, `scripts/test-setup-toolchains.sh`, `scripts/test-docker-build-push.sh`, `scripts/test-publish-release.sh`, `scripts/test-publish-release-mirror.sh`, `scripts/test-publish-release-atomic.sh`, `scripts/test-publish-release-transport.sh`, `scripts/test-resolve-release-version.sh`, `scripts/test-verify-issue-checklists.sh`, and `scripts/test-vp-check.sh`): Verifies required keys, 40-character commit-SHA pinned third-party actions, zero hardcoded internal hostnames in composite manifests, `setup-cddm` always-latest default, `github.token` default, and `SHA256SUMS.txt` verification, `setup-registries` `cargo:token` credential-provider configuration, `@sha256:` pinned container digests, `.dockerignore` coverage, zero `CWE-78` template injection in `run:` blocks, YAML block scalar & heredoc indentation integrity, zero-warning/pure-ASCII compliance, `<= 500` line modularity ceilings across scripts/workflows, non-redundant workflow triggers, and executes all unit test suites, plus live `smoke-vp` and `smoke-registries` CI jobs.
3. **CDDM Policy & Duplication Gate** (`self:gt-dev/actions/setup-cddm@v1` / `./setup-cddm` + `.cddmrules.toml`): Dynamically installs the latest `gt-dev/cddm` release and runs `cddm rules check --rules .cddmrules.toml --enforce-policies` and `cddm scan --no-ignore-tests --no-ignore-mocks --detect-type4 true --enforce-policies`.
4. **PR Quality & Merge Gate**: Required status check blocking merges until all checks pass.

---

## Zero-Warning & Deprecation Policy

In accordance with enterprise development standards, this repository enforces a strict **Zero-Warning and Zero-Suppression Policy**:

- Environment variables that silence warnings (such as `NODE_NO_WARNINGS="1"` or `NODE_OPTIONS="--no-deprecation"`) are strictly banned across all actions.
- All third-party upstream actions are pinned to immutable 40-character commit SHAs running current Node 24 primitives (`actions/checkout@v7.0.1`, `actions/setup-python@v7.1.0`, `astral-sh/setup-uv@v10.4.2`, `oven-sh/setup-bun@v2.2.0`, `docker/login-action@v4.8.0`, `docker/build-push-action@v7.4.0`), while cache and artifact primitives (`actions/cache@v4.3.0`, `actions/upload-artifact@v4.6.2`, `actions/download-artifact@v4.3.0`) intentionally remain SHA-pinned on `@v4.x` for Gitea Actions v1 API compatibility alongside native verified binaries.

---

## Release & Versioning Policy

- Changes to action definitions are tagged with semantic versions (`v1.0.0`, `v1.14.0`) and major aliases (`v1`).
- Workflows reference the major release tag `@v1` to receive non-breaking improvements automatically.
- Both `refs/tags/v1` and `refs/heads/v1` are synchronized upon release to ensure deterministic Gitea runner resolution.
