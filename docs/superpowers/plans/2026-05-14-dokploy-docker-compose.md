# Dokploy Docker Compose Packaging Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Package `vikunja-mcp` as a Docker Compose application deployable on Dokploy, reachable at `https://your-domain.example.com`.

**Architecture:** A multi-stage Dockerfile compiles the TypeScript inside Docker and ships only `build/` plus production dependencies on a slim `node:22-alpine` runtime image, running as a non-root user. A single-service `docker-compose.yml` builds that image, joins the external `dokploy-network` so Dokploy's Traefik proxy can route to it, and exposes container port `3000` without publishing host ports. The domain and TLS are configured in the Dokploy Domains UI (not in the compose file).

**Tech Stack:** Docker (multi-stage build), Docker Compose, Node.js 22 (alpine), Dokploy, Traefik (managed by Dokploy).

---

## Context for the implementer

- The app is an Express server. Entry point is `build/index.js`, started with `node build/index.js`.
- `package.json` scripts: `build` = `tsc`, `start` = `node build/index.js`. `typescript` is a devDependency.
- The server reads config from environment variables. `src/index.ts` exits immediately with a non-zero code if `VIKUNJA_URL` or `VIKUNJA_TOKEN` are unset — but it does **not** validate that they are correct, so the server will start and answer `/health` even with placeholder values. This is what makes local runtime verification possible without real credentials.
- Endpoints: `GET /health` returns `{"status":"ok","server":"vikunja-mcp","version":"1.2.1"}`. `/mcp` is guarded by middleware that returns `401` when `MCP_AUTH_TOKEN` is set and no matching `?token=` is provided.
- The app binds to `0.0.0.0` on `PORT` (default `3000`).
- No lockfile is committed (`.gitignore` excludes `*-lock.json`), so the Dockerfile uses `npm install`, not `npm ci`.
- Platform for running these commands is Windows with PowerShell; `curl.exe` and `docker` are assumed available. If Docker is not installed locally, Tasks 1–2 verification cannot run locally — note that and let Dokploy perform the build, but do not skip writing the files.

## File Structure

Files created by this plan (all at repo root unless noted):

- `Dockerfile` — multi-stage build: stage `build` compiles TS, stage `runtime` ships the result.
- `.dockerignore` — keeps the build context small and prevents shipping local state/secrets.
- `docker-compose.yml` — single `vikunja-mcp` service for Dokploy.
- `DEPLOY-DOKPLOY.md` — deployment walkthrough.
- `README.md` — modified: add one line pointing at the new Dokploy guide.

---

## Task 1: Dockerfile and .dockerignore

**Files:**
- Create: `Dockerfile`
- Create: `.dockerignore`

- [ ] **Step 1: Create `.dockerignore`**

Create `.dockerignore` at the repo root with exactly this content:

```
# Rebuilt inside the image — never copy from host
node_modules
build

# Local environment & secrets
.env
.env.*

# VCS & editor state
.git
.gitignore
.idea

# Sourcemaps and docs not needed at runtime
*.js.map
docs
*.md
```

- [ ] **Step 2: Create `Dockerfile`**

Create `Dockerfile` at the repo root with exactly this content:

```dockerfile
# syntax=docker/dockerfile:1

# ── Stage 1: build ──────────────────────────────────────────────────────
# Install all dependencies (including devDependencies) and compile
# the TypeScript sources in src/ down to build/.
FROM node:22-alpine AS build

WORKDIR /app

COPY package.json ./
RUN npm install

COPY tsconfig.json ./
COPY src/ ./src/
RUN npm run build

# ── Stage 2: runtime ────────────────────────────────────────────────────
# Ship only production dependencies plus the compiled build/ output.
FROM node:22-alpine AS runtime

ENV NODE_ENV=production
WORKDIR /app

COPY package.json ./
RUN npm install --omit=dev && npm cache clean --force

COPY --from=build /app/build ./build

# Run as the unprivileged user that ships with the node image.
USER node

EXPOSE 3000

CMD ["node", "build/index.js"]
```

- [ ] **Step 3: Build the image to verify it compiles**

Run: `docker build -t vikunja-mcp:test .`

Expected: the build completes successfully and ends with a line like `=> => naming to docker.io/library/vikunja-mcp:test`. The `npm run build` step in stage 1 must succeed (no `tsc` errors). If Docker is not installed locally, record that and move on — Dokploy will build the image.

- [ ] **Step 4: Verify the runtime image starts and serves /health**

Run:

```
docker run -d --name vikunja-mcp-verify -e VIKUNJA_URL=https://example.com -e VIKUNJA_TOKEN=dummy -e MCP_AUTH_TOKEN=verifytoken -p 3000:3000 vikunja-mcp:test
curl.exe --retry 5 --retry-delay 1 --retry-connrefused -s http://localhost:3000/health
```

Expected: `{"status":"ok","server":"vikunja-mcp","version":"1.2.1"}`

- [ ] **Step 5: Verify the /mcp auth guard rejects requests without a token**

Run: `curl.exe -s -o NUL -w "%{http_code}" http://localhost:3000/mcp`

Expected: `401` (the auth middleware runs before the route handler, so an unauthorized request never reaches the `405` GET handler).

- [ ] **Step 6: Stop and remove the verification container**

Run: `docker rm -f vikunja-mcp-verify`

Expected: prints the container name. (If Docker is unavailable and Steps 3–5 were skipped, skip this step too.)

- [ ] **Step 7: Commit**

```
git add Dockerfile .dockerignore
git commit -m "build: add multi-stage Dockerfile and .dockerignore"
```

---

## Task 2: docker-compose.yml

**Files:**
- Create: `docker-compose.yml`

- [ ] **Step 1: Create `docker-compose.yml`**

Create `docker-compose.yml` at the repo root with exactly this content:

```yaml
services:
  vikunja-mcp:
    build:
      context: .
      dockerfile: Dockerfile
    restart: unless-stopped
    environment:
      # Required — set these in the Dokploy Environment UI.
      VIKUNJA_URL: ${VIKUNJA_URL}
      VIKUNJA_TOKEN: ${VIKUNJA_TOKEN}
      MCP_AUTH_TOKEN: ${MCP_AUTH_TOKEN:?set MCP_AUTH_TOKEN in the Dokploy Environment UI}
      # Pinned to match the exposed port and healthcheck below.
      PORT: 3000
      # Optional calendar integration — leave empty if unused.
      CALENDAR_ICS_URLS: ${CALENDAR_ICS_URLS:-}
      CALENDAR_ICS_FILES: ${CALENDAR_ICS_FILES:-}
    expose:
      - "3000"
    healthcheck:
      test: ["CMD", "wget", "-qO-", "http://127.0.0.1:3000/health"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 10s
    networks:
      - dokploy-network

# Dokploy creates this network on install. Traefik uses it to route
# traffic to the container. It is declared external so Compose joins
# the existing network instead of creating a new one.
networks:
  dokploy-network:
    external: true
```

> The healthcheck targets `127.0.0.1`, not `localhost`. On `node:22-alpine`
> (musl libc + BusyBox `wget`), `localhost` can resolve to `::1` first, but the
> app binds IPv4-only `0.0.0.0` (`src/index.ts`) — so `localhost` makes the
> healthcheck fail with connection refused. `127.0.0.1` is host-independent and
> correct.

> `MCP_AUTH_TOKEN` uses the `${VAR:?message}` form, not a plain `${VAR}`. The
> project owner decided the token is required; the app itself treats an empty
> token as "auth disabled", so a plain `${VAR}` would let a forgotten token
> silently expose `/mcp`. `:?` makes `docker compose` fail loudly instead.
> `VIKUNJA_URL`/`VIKUNJA_TOKEN` need no `:?` — the app already exits on startup
> if they are unset, which surfaces visibly as an unhealthy container.

- [ ] **Step 2: Verify the compose file parses**

Run: `docker compose config`

Expected with no `.env` present: Compose **errors** (non-zero exit) with `required variable MCP_AUTH_TOKEN is missing a value: set MCP_AUTH_TOKEN in the Dokploy Environment UI` — this is the intended `:?` enforcement, not a problem. To see a successful parse, create the temporary `.env` from Step 3 first, then re-run; warnings about other unset variables are harmless, but there must be no YAML or schema **errors**.

- [ ] **Step 3: Verify Compose can build and run the service end-to-end**

Create a temporary `.env` file at the repo root (it is gitignored, so it will not be committed) with placeholder values:

```
VIKUNJA_URL=https://example.com
VIKUNJA_TOKEN=dummy
MCP_AUTH_TOKEN=verifytoken
```

Then run:

```
docker compose up -d --build
curl.exe --retry 5 --retry-delay 1 --retry-connrefused -s http://localhost:3000/health
```

Expected: `{"status":"ok","server":"vikunja-mcp","version":"1.2.1"}`

Note: `docker compose up` will report a warning that `dokploy-network` is missing if you are not on a Dokploy host. If that happens, create it once with `docker network create dokploy-network` and re-run. This network exists by default on a real Dokploy install.

- [ ] **Step 4: Verify the container healthcheck reports healthy**

Run: `docker compose ps`

Expected: the `vikunja-mcp` service shows status `Up` and `(healthy)` (allow up to ~40s for the healthcheck to flip from `health: starting`).

- [ ] **Step 5: Tear down and remove the temporary `.env`**

Run:

```
docker compose down
Remove-Item .env
```

Expected: the service is stopped and removed; `.env` no longer exists. Confirm with `git status` that no untracked `.env` remains.

- [ ] **Step 6: Commit**

```
git add docker-compose.yml
git commit -m "build: add docker-compose.yml for Dokploy deployment"
```

---

## Task 3: Deployment guide and README pointer

**Files:**
- Create: `DEPLOY-DOKPLOY.md`
- Modify: `README.md` (the line referencing `DEPLOY-UBERSPACE.md`, around line 61)

- [ ] **Step 1: Create `DEPLOY-DOKPLOY.md`**

Create `DEPLOY-DOKPLOY.md` at the repo root with exactly this content:

````markdown
# Deploying vikunja-mcp on Dokploy

This guide gets the MCP server running at `https://your-domain.example.com`
as a Docker Compose application on [Dokploy](https://dokploy.com), so you can
add it as a custom connector in Claude.ai.

The repository already contains everything Dokploy needs:

```
vikunja-mcp/
├── Dockerfile           # multi-stage build (compiles TypeScript, ships build/)
├── .dockerignore
└── docker-compose.yml   # single vikunja-mcp service, joins dokploy-network
```

## 1. Point DNS at your Dokploy server

Add a DNS record for the subdomain so it resolves to the Dokploy host:

```
your-domain.example.com.  A  <your-dokploy-server-ip>
```

Dokploy provisions the TLS certificate automatically via Let's Encrypt once
the domain is configured (step 4).

## 2. Create the Compose application

1. In Dokploy, open (or create) a project and choose **Create Service →
   Compose**.
2. Set the source to this Git repository and the branch you deploy from.
3. Leave the Compose file path as the default `docker-compose.yml`.

## 3. Set environment variables

Open the **Environment** tab of the service and add:

| Variable | Value |
|---|---|
| `VIKUNJA_URL` | Base URL of your Vikunja instance, no trailing slash |
| `VIKUNJA_TOKEN` | API token from Vikunja → Settings → API Tokens (read/write on tasks, projects, labels) |
| `MCP_AUTH_TOKEN` | A strong shared secret — generate with `openssl rand -hex 32` |

Optional calendar integration:

| Variable | Value |
|---|---|
| `CALENDAR_ICS_URLS` | Comma-separated webcal/https iCal subscription URLs |
| `CALENDAR_ICS_FILES` | Comma-separated local `.ics` paths — see the caveat below |

Dokploy writes these to a `.env` file next to the compose file, which Docker
Compose interpolates into the `${VAR}` references in `docker-compose.yml`.

> **Calendar caveat:** `CALENDAR_ICS_FILES` points at paths inside the
> container. To use local files you would need to mount a volume into the
> service — the default compose file does not. `CALENDAR_ICS_URLS` (webcal /
> https subscriptions) needs no volume and is the recommended option.

## 4. Add the domain

Open the **Domains** tab and add a domain:

- **Host:** `your-domain.example.com`
- **Service:** `vikunja-mcp`
- **Container Port:** `3000`
- **Path:** `/`
- **HTTPS:** enabled, certificate provider **Let's Encrypt**

Dokploy injects the corresponding Traefik labels — they are intentionally
**not** baked into `docker-compose.yml`.

## 5. Deploy

Click **Deploy**. Dokploy clones the repo, builds the image from the
`Dockerfile`, and starts the service on the `dokploy-network`.

> The compose file references `dokploy-network` as an external network. It is
> created automatically on every Dokploy install. In the unlikely case it is
> missing, create it once on the host with
> `docker network create dokploy-network`.

## 6. Verify

```bash
curl https://your-domain.example.com/health
# Should return something like: {"status":"ok","server":"vikunja-mcp","version":"..."}
```

In the Dokploy UI the service should show as **healthy** (the compose file
defines a healthcheck against `/health`).

## 7. Connect in Claude.ai

1. Go to **Settings → Connectors** in Claude.ai.
2. Click **Add custom connector**.
3. Enter the URL with your `MCP_AUTH_TOKEN` as the `token` query parameter:
   ```
   https://your-domain.example.com/mcp?token=<your-MCP_AUTH_TOKEN>
   ```
4. Name it something like "Vikunja" and click **Add**.

Enable it in a chat and try: _"Show me my overdue tasks in Vikunja"_.

## Updating

When you push new code, click **Redeploy** in Dokploy. It rebuilds the image
from the updated `Dockerfile` and restarts the service.

## Troubleshooting

**Deploy fails: `required variable MCP_AUTH_TOKEN is missing a value`** →
You have not set `MCP_AUTH_TOKEN` in the Environment tab. The compose file
requires it so the `/mcp` endpoint is never exposed without authentication.
Generate one with `openssl rand -hex 32`, add it, and redeploy.

**Deploy fails during `npm run build`** → A TypeScript error in `src/`. Build
locally with `docker build -t vikunja-mcp:test .` to see the full output.

**Domain returns 502 / 404** → Check that the **Service** in the Domains tab is
`vikunja-mcp` and the **Container Port** is `3000`, and that the service is
running and healthy in the Dokploy UI.

**`curl /health` works but Claude can't connect** → Check `MCP_AUTH_TOKEN` is
set in the Environment tab and that the `?token=` value in the connector URL
matches it exactly. A mismatch returns `401`.

**"Vikunja API error 401"** → `VIKUNJA_TOKEN` is wrong or expired. Create a new
token in Vikunja, update the Environment tab, and redeploy.
````

- [ ] **Step 2: Add a pointer to the new guide in `README.md`**

In `README.md`, find this line (around line 61):

```markdown
See [DEPLOY-UBERSPACE.md](./DEPLOY-UBERSPACE.md) for a full deployment
walkthrough on Uberspace.
```

Replace it with:

```markdown
See [DEPLOY-UBERSPACE.md](./DEPLOY-UBERSPACE.md) for a full deployment
walkthrough on Uberspace, or [DEPLOY-DOKPLOY.md](./DEPLOY-DOKPLOY.md) to
deploy with Docker Compose on Dokploy.
```

- [ ] **Step 3: Verify the README change**

Run: `git diff README.md`

Expected: exactly the one paragraph above is changed — the `DEPLOY-UBERSPACE.md` reference is preserved and the `DEPLOY-DOKPLOY.md` reference is added. No other lines changed.

- [ ] **Step 4: Commit**

```
git add DEPLOY-DOKPLOY.md README.md
git commit -m "docs: add Dokploy deployment guide"
```

---

## Self-Review

**1. Spec coverage:**
- Multi-stage Dockerfile, build from source, non-root → Task 1.
- `.dockerignore` excluding node_modules/build/.git/.idea/.env/sourcemaps → Task 1, Step 1.
- `docker-compose.yml`: `build: .`, `restart: unless-stopped`, `${VAR}` env, `/health` healthcheck, `expose: 3000`, no host ports, external `dokploy-network`, no `container_name` → Task 2, Step 1.
- `DEPLOY-DOKPLOY.md` walkthrough (create Compose app, set env, add domain in Domains UI, deploy, connect in Claude.ai) → Task 3, Step 1.
- Domain via Dokploy Domains UI, not in compose → Task 2 compose file has no Traefik labels; Task 3 guide step 4 covers the UI.
- `MCP_AUTH_TOKEN` required → present in compose `environment` without a default, documented as required in the guide, and verified in Task 1 Step 5.
- Calendar caveat (local files need a volume) → documented in Task 3 guide.
- Config set in Dokploy Environment UI, nothing secret committed → Task 3 guide step 3; temporary `.env` used for local verification is gitignored and removed in Task 2 Step 5.
- Out of scope (no lockfile, no volumes, no `src/` changes) → respected; Dockerfile uses `npm install`, no volumes added, no `src/` edits.

**2. Placeholder scan:** No TBD/TODO/"add error handling"/"similar to Task N". All file contents are given in full.

**3. Type/name consistency:** Service name `vikunja-mcp` is used consistently across `docker-compose.yml`, the `DEPLOY-DOKPLOY.md` Domains step, and verification commands. Port `3000` is consistent across the Dockerfile `EXPOSE`, compose `PORT`/`expose`/`healthcheck`, the Domains step, and all `curl`/`/health` checks. Network name `dokploy-network` is consistent between the compose `networks` block and the guide.
