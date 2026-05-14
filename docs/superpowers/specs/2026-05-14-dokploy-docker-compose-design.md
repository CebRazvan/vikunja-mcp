# Dokploy Docker Compose packaging — design

**Date:** 2026-05-14
**Status:** Approved

## Goal

Package `vikunja-mcp` so it can be deployed as a Docker Compose application in
Dokploy, reachable at `https://your-domain.example.com`.

## Context

`vikunja-mcp` is a Node.js (≥18) / Express MCP server:

- Compiles `src/*.ts` → `build/` via `tsc` (`npm run build`).
- Entry point `build/index.js`, started with `node build/index.js`.
- Listens on `PORT` (default `3000`) bound to `0.0.0.0`.
- HTTP endpoints: `/health` (JSON status) and `/mcp` (Streamable HTTP, stateless).
- `/mcp` auth: `?token=` query param compared against `MCP_AUTH_TOKEN`
  (timing-safe). When `MCP_AUTH_TOKEN` is unset the endpoint is open.
- All configuration is via environment variables.
- No lockfile is committed — `.gitignore` excludes `*-lock.json`.

## Decisions

- **Build strategy:** multi-stage Dockerfile that builds TypeScript from `src/`
  inside Docker. Chosen over reusing the committed `build/` dir (which drifts in
  git history) or building on host/CI.
- **Domain routing:** configured through the Dokploy **Domains UI**, not baked
  into the compose file. The compose file only needs the service attached to the
  external `dokploy-network` so Dokploy's Traefik can route to it.
- **MCP auth:** `MCP_AUTH_TOKEN` is required. The `/mcp` endpoint is publicly
  reachable once it has a domain, so the shared-secret token must be set.

## Architecture

One Compose service, `vikunja-mcp`:

- Built from a multi-stage Dockerfile in the repo root.
- Joined to the external `dokploy-network` so Dokploy's Traefik reverse proxy can
  reach it.
- No host ports published (avoids host port conflicts on the Dokploy node);
  `expose: 3000` documents the container port only.
- Domain `your-domain.example.com` is added in Dokploy's Domains UI, pointed at
  service `vikunja-mcp`, container port `3000`, HTTPS via Let's Encrypt. Dokploy
  injects the Traefik labels — they are not written into the compose file.

Request flow:

```
Claude.ai ──HTTPS──▶ Dokploy Traefik ──dokploy-network──▶ vikunja-mcp:3000
                     (TLS, your-domain.example.com)        (Express /mcp)
```

## Components / files to add

### 1. `Dockerfile` (multi-stage)

- **Stage 1 — build:** `node:22-alpine`. Copy `package.json`, run `npm install`,
  copy `src/` + `tsconfig.json`, run `npm run build` → produces `build/`.
- **Stage 2 — runtime:** `node:22-alpine`. Copy `package.json`, run
  `npm install --omit=dev`, copy `build/` from stage 1. Run as the non-root
  `node` user. `EXPOSE 3000`. `CMD ["node", "build/index.js"]`.

### 2. `.dockerignore`

Excludes `node_modules`, `build`, `.git`, `.idea`, `.env`, `*.js.map`, `docs`,
and other non-build inputs to keep the build context small and avoid leaking
local state.

### 3. `docker-compose.yml`

Single `vikunja-mcp` service:

- `build: .` (uses the Dockerfile above).
- `restart: unless-stopped`.
- Environment variables via `${VAR}` interpolation (see Config below).
- `expose: ["3000"]` — no `ports:` mapping.
- `healthcheck` running `wget -qO- http://localhost:3000/health` every 30s.
- `networks: [dokploy-network]` with `dokploy-network` declared as
  `external: true`.
- No `container_name` (Dokploy manages container naming).

### 4. `DEPLOY-DOKPLOY.md`

Short deployment walkthrough mirroring the existing `DEPLOY-UBERSPACE.md`:

1. Create a Compose application in Dokploy pointing at this repo.
2. Set environment variables in the Dokploy Environment UI.
3. Add `your-domain.example.com` in the Domains UI → service `vikunja-mcp`,
   port `3000`, HTTPS / Let's Encrypt.
4. Deploy.
5. Add the connector in Claude.ai:
   `https://your-domain.example.com/mcp?token=<MCP_AUTH_TOKEN>`.

## Configuration

| Variable | Required | Notes |
|---|---|---|
| `VIKUNJA_URL` | Yes | Base URL of the Vikunja instance, no trailing slash. |
| `VIKUNJA_TOKEN` | Yes | Vikunja API token. |
| `MCP_AUTH_TOKEN` | Yes | Shared secret protecting `/mcp`. Required by decision above. The compose file uses `${MCP_AUTH_TOKEN:?...}` so `docker compose` fails loudly if it is unset — the app treats an empty token as "auth disabled", so a plain `${VAR}` would silently expose `/mcp`. |
| `PORT` | No | Defaults to `3000`; the compose file pins `3000`. |
| `CALENDAR_ICS_URLS` | No | Comma-separated webcal/https iCal URLs. Works in-container as-is. |
| `CALENDAR_ICS_FILES` | No | Comma-separated local `.ics` paths. Would need a mounted volume to work in a container — documented as a caveat, no volume added by default. |

Values are set in the Dokploy Environment UI. Dokploy writes them to a `.env`
file beside the compose file, which `docker compose` interpolates into `${VAR}`
references. No secrets are committed to git. `.env.example` already documents
these variables.

## Error handling / ops

- **Healthcheck:** the compose `healthcheck` hits `/health`; Dokploy surfaces the
  resulting status. The check fails if Express is not listening.
- **Restart:** `restart: unless-stopped` recovers the container from crashes.
- **Missing required config:** `index.ts` already exits with a clear error if
  `VIKUNJA_URL` / `VIKUNJA_TOKEN` are absent; the container will then fail its
  healthcheck and Dokploy will show it as unhealthy. `MCP_AUTH_TOKEN` is guarded
  one level earlier — the `${MCP_AUTH_TOKEN:?...}` form makes `docker compose`
  fail before the container is even built, so a forgotten token can never
  silently leave `/mcp` unauthenticated.

## Testing / verification

- `docker build` succeeds and produces a runnable image.
- `docker compose config` parses without errors.
- Running the container locally with the required env vars: `GET /health`
  returns `{"status":"ok",...}` and a `POST /mcp?token=...` `initialize` request
  succeeds.
- In Dokploy: deploy succeeds, the domain serves HTTPS, and the connector loads
  in Claude.ai.

## Out of scope

- Committing a `package-lock.json` for fully pinned builds. The Dockerfile uses
  `npm install` to match the current repo policy. Can be a follow-up if desired.
- Mounting volumes for local `.ics` files — webcal/https URLs cover the common
  case; the volume caveat is documented only.
- Any change to application code in `src/`.
