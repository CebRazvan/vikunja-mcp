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
