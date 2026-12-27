# Next.js 16+ Production Container & CI/CD Reference Template

Canonical reference configuration eliminating ZFS + `overlay2` (`metacopy: false`) build bottlenecks, TLS bypasses, and redundant CI checks.

## Files Included

- [`Dockerfile`](./Dockerfile): Single unified `builder` stage (`# syntax=docker/dockerfile:1`) with BuildKit cache mounts for Bun (`/root/.bun/install/cache`) and Next.js (`/app/.next/cache`), optional internal CA secret mount (`--mount=type=secret,id=internal_ca,required=false`), `COPY --link`, and non-root `nextjs:nodejs` runtime.
- [`.dockerignore`](./.dockerignore): Excludes VCS, CI, docs, tests, scripts, local caches, and `.env*` secrets from the Docker build context.
- [`next.config.ts`](./next.config.ts): Configures `output: "standalone"` and `experimental.turbopackFileSystemCacheForBuild: true`.
- [`.cddmrules.toml`](./.cddmrules.toml): Canonical CDDM architectural rules enforcing `<= 500` line (~2500 token) modularity, zero-emoji hygiene, banned legacy tooling, TLS bypass prevention, and layer isolation.
- [`.gitea/workflows/ci.yaml`](./.gitea/workflows/ci.yaml): PR validation workflow using `pull_request` + `workflow_dispatch`, shallow `fetch-depth: 1`, `self:gt-dev/actions/setup-toolchains@v1` (with `nextjs-cache: "true"`), `self:gt-dev/actions/setup-cddm@v1` (always resolving latest `cddm` for `cddm rules check --enforce-policies` and `cddm scan --no-ignore-tests --no-ignore-mocks --detect-type4 true --enforce-policies`), `self:gt-dev/actions/verify-issue-checklists@v1` (enforcing linked Gitea issue acceptance criteria checklist completion), `playwright-runner:v1.66.1`, and `self:gt-dev/actions/docker-build-push@v1`.
- [`.gitea/workflows/deploy.yaml`](./.gitea/workflows/deploy.yaml): Main branch CD workflow pushing immutable version/SHA tags with `cache-mode: registry` (and automatic native DinD inline cache fallback) via `self:gt-dev/actions/docker-build-push@v1`.

## Using Pre-Baked `bun-node-alpine` & `node-alpine-runner` Images

Once `.gitea/workflows/publish-alpine-images.yaml` publishes `bun-node-alpine` and `node-alpine-runner` to your Gitea container registry, replace the `builder` and `runner` base stages in `Dockerfile` with their published `@sha256:` manifest digests to eliminate `apk add` and Bun extraction entirely:

```dockerfile
FROM git.gt-web-dev.com/gt-dev/bun-node-alpine:26-1.5@sha256:<PUBLISHED_DIGEST> AS builder
...
FROM git.gt-web-dev.com/gt-dev/node-alpine-runner:26@sha256:<PUBLISHED_DIGEST> AS runner
```

On `vite-plus >= 1.12.0`, `vp check` runs natively on `x86-64-v2` glibc runners via `self:gt-dev/actions/setup-toolchains@v1`. Legacy repositories on `vite-plus <= 1.11.x` can use `self:gt-dev/actions/vp-check@v1` (automatic `SIGILL` fallback) or `git.gt-web-dev.com/gt-dev/bun-node-alpine-ci:latest`.
