# Handoff: deploy `fitz-net-ai` (`ai.fitznet.org`)

**For:** the operator on the Proxmox Docker VM (`docker-host`). The live main
stack is `/opt/fitznet/compose.yml` (root-owned, drifted from this repo), and
the observability stack is `/home/deploy/observability/`.

Related: [Fitz-Net#95](https://github.com/mattlol85/Fitz-Net/issues/95),
[Fitz-Net#99](https://github.com/mattlol85/Fitz-Net/issues/99),
[Fitz-Net#65](https://github.com/mattlol85/Fitz-Net/issues/65),
[cloudflare-tunnel.md](cloudflare-tunnel.md),
[resource-limits.md](resource-limits.md).

## Architecture

```
Client (VS Code / curl) ──https──▶ Cloudflare edge ──tunnel──▶ cloudflared ──http──▶ caddy:80 ──▶ fitz-net-ai:8080
                                                                                                      │
                                              fitz-net-api:8080 ◀──(X-Fitz-Service-Token)────────────┤
                                              prometheus:9090   ──scrape──▶ fitz-net-ai:8081/actuator/prometheus
                                              AI workers:11434  ◀──(OpenVPN subnet via host route)───┘
```

- **Public port:** `8080` behind Caddy only (never publish host `ports:`).
  Caddy blocks `/actuator*` and `/internal*` with `404` as defense-in-depth.
- **Management port:** `8081` (`MANAGEMENT_SERVER_PORT=8081`), internal Docker
  networks only. Never route `8081` through Caddy.
- **Ollama ports:** `11434` stays private on worker machines over the OpenVPN
  subnet (`scripts/proxmox/configure-ai-node-vpn-route.sh`).

## Hard rules

- **Never replace `/opt/fitznet/compose.yml`** with the repo file. Make a
  targeted edit with a backup (`sudo cp compose.yml compose.yml.bak-$(date +%F-%H%M)`).
- **Keep public access disabled until key validation is live.** Do not start
  `--profile ai` or add the Cloudflare tunnel route until every gate check below
  passes.
- **Never print anything from `.env`** or pass secrets on JVM command lines
  (OpenTelemetry captures command-line args; see [tracing.md](tracing.md)).
- **No prompt content, credentials, or worker IP addresses** in Prometheus
  labels, Grafana panels, or routing events ([docs/ai/README.md](ai/README.md)).

## Gate checklist (required before enabling public ingress)

- [ ] `fitz-net-api` image with PR #95 (`codex/inference-keys`, scoped key
      issue/revoke + `X-Fitz-Service-Token` validation) is deployed.
- [ ] `mattlol85/fitz-net-ai:latest` is published on Docker Hub and pulls cleanly.
- [ ] `FITZ_AI_SERVICE_TOKEN` (generated with `openssl rand -hex 32`) is set in
      `/opt/fitznet/.env` (`chmod 600 .env`) and wired to both `fitz-net-api`
      and `fitz-net-ai`.
- [ ] OpenVPN host route to AI worker nodes is active and verified from the VM
      (`configure-ai-node-vpn-route.sh`).
- [ ] Unauthenticated and revoked-key requests return `401`/`403` locally before
      adding the Cloudflare public hostname.

## Timeout alignment ([Fitz-Net#65](https://github.com/mattlol85/Fitz-Net/issues/65))

| Layer | Setting | Value | Notes |
| --- | --- | --- | --- |
| Gateway overall deadline | `FITZ_AI_TIMEOUT` | `10m` | Bounds slow cold model loads and long generations |
| Worker model keep-alive | `FITZ_AI_OLLAMA_KEEP_ALIVE` | `10m` | Matches `fitz-net-api` chat keep-alive target |
| Caddy upstream read | `transport.read_timeout` | `10m` | Aligned with `FITZ_AI_TIMEOUT` |
| Caddy SSE buffering | `flush_interval` | `-1` | Unbuffered token streaming |
| Caddy reload grace | `stream_close_delay` | `15m` | Keeps streams alive across unrelated container deploys |
| Cloudflare origin idle | Tunnel / proxy default | **`100s`** | Free/Pro edge times out if **zero bytes** arrive for 100s |

> **Important (Cloudflare 100s idle limit):** Slow cold model loads that emit no
> response headers/bytes for >100s can hit Cloudflare error `524`. Mitigate by
> keeping active models warm or streaming SSE heartbeats/comments before 100s
> when cold loads exceed that window. Verify slow startup behavior explicitly
> during rollout.

## Cloudflare dashboard setup

In Zero Trust → Networks → Tunnels → `fitznet-proxmox`:

1. **Add public hostname** (before the 404 catch-all):
   - Subdomain `ai`, domain `fitznet.org`, path empty.
   - Service type **HTTP**, URL **`caddy:80`** (leave HTTP Host Header blank).
   - Creates proxied `CNAME ai` → `<tunnel-id>.cfargotunnel.com`.
2. **Configuration Rule** (Rules → Configuration Rules):
   - When *Hostname equals `ai.fitznet.org`*, set Browser Integrity Check
     **Off** and Security Level **Essentially Off**.
   - VS Code Copilot and `curl` are non-browser clients; JS challenges break
     streaming API calls. Keep Bot Fight Mode off on the Free plan.

## One-time VM setup

### 1. Install the deploy script

From a `Fitz-Net` checkout on the dev machine:

```bash
scp scripts/proxmox/deploy-fitz-net-ai.sh proxmoxvm:/tmp/
ssh -t proxmoxvm "sudo install -m 755 /tmp/deploy-fitz-net-ai.sh /opt/fitznet/scripts/ && rm /tmp/deploy-fitz-net-ai.sh"
```

### 2. Update `/opt/fitznet/.env` and `/opt/fitznet/compose.yml`

1. Add `FITZ_AI_*` variables from `.env.example` to `/opt/fitznet/.env`
   (`FITZ_AI_SERVICE_TOKEN` from `openssl rand -hex 32`). Keep `FITZ_AI_GATEWAY_ENABLED=false`
   until website chat migration (`fitz-net-api#93`) is ready.
2. Back up `/opt/fitznet/compose.yml` and apply the targeted edits from repo
   `docker-compose.yml`:
   - `FITZ_AI_*` env vars on `fitz-net-api`
   - `fitz-net-ai` service block (with `profiles: ["ai"]`)
   - `ai_scores_data:` under `volumes:`
3. Note on `/data` permissions: `fitz-net-ai` runs as UID `10001:10001`. If you
   enable `FITZ_AI_BENCHMARKS=true` and persist `/data/scores.json`, ensure the
   volume directory is writable by UID `10001` (if Docker initializes it as
   `root`, run `docker run --rm -v fitznet_ai_scores_data:/data alpine chown 10001:10001 /data` once).
4. Validate and start `fitz-net-api` first (with `FITZ_AI_SERVICE_TOKEN`), then
   start `fitz-net-ai`:

```bash
cd /opt/fitznet
docker compose config -q
docker compose up -d --no-deps fitz-net-api
docker compose --profile ai up -d fitz-net-ai
```

### 3. Update observability stack (`/home/deploy/observability/`)

1. Back up `prometheus/prometheus.yml`, `grafana/provisioning/datasources/datasources.yml`,
   and `docker-compose.yml`.
2. Add the `fitz-net-ai` scrape job from repo `observability/prometheus/prometheus.yml`
   targeting `fitz-net-ai:8081` at `/actuator/prometheus`.
3. Add the `prometheus` datasource from repo `datasources.yml` (preserve any
   existing `loki` / `tempo` settings).
4. Copy `observability/grafana/provisioning/dashboards/` and add the read-only
   bind mount `./grafana/provisioning/dashboards:/etc/grafana/provisioning/dashboards:ro`
   to `grafana`.
5. Apply:

```bash
docker kill -s HUP prometheus
cd /home/deploy/observability && docker compose config -q && docker compose up -d grafana
```

Note on Grafana latency panels: the dashboard queries `rate(_sum)/rate(_count)`
and `_max` on `fitz_ai_first_token_seconds` and `fitz_ai_queue_delay_seconds`,
which work with default Micrometer timers. To add `p50/p95/p99`
`histogram_quantile(...)` panels later, enable percentile histograms for
`fitz.ai.first.token` and `fitz.ai.queue.delay` in `fitz-net-ai`.

## Verification

### Local (before adding Cloudflare hostname)

```bash
# 1. Container health & memory cap
docker inspect fitz-net-ai --format '{{.State.Health.Status}} {{.HostConfig.Memory}}'
# expect: healthy 536870912

# 2. Private management/actuator endpoints blocked via Caddy (expect 404)
curl -si -H 'Host: ai.fitznet.org' http://127.0.0.1/actuator/health | head -1
curl -si -H 'Host: ai.fitznet.org' http://127.0.0.1/actuator/prometheus | head -1
curl -si -H 'Host: ai.fitznet.org' http://127.0.0.1/internal/ai/inventory | head -1

# 3. Unauthenticated request rejected (expect 401)
curl -si -H 'Host: ai.fitznet.org' http://127.0.0.1/v1/models | head -1

# 4. Private metrics reachable over Docker network / container loopback
docker exec fitz-net-ai curl -fsS http://127.0.0.1:8081/actuator/prometheus | grep '^fitz_ai_' | head -20

# 5. Prometheus target up
curl -s 'http://127.0.0.1:9090/api/v1/targets?state=active' | grep -o '"job":"fitz-net-ai"[^}]*"health":"[a-z]*"'
# expect: ..."health":"up"
```

### Public (after Cloudflare hostname is live)

```bash
# 1. HTTPS unauthenticated & revoked key must fail (401/403)
curl -si https://ai.fitznet.org/v1/models | head -1
curl -si -H "Authorization: Bearer <revoked-key>" https://ai.fitznet.org/v1/models | head -1

# 2. HTTPS management endpoints blocked (404)
curl -si https://ai.fitznet.org/actuator/health | head -1
curl -si https://ai.fitznet.org/actuator/prometheus | head -1
curl -si https://ai.fitznet.org/internal/ai/inventory | head -1

# 3. HTTPS SSE streaming (tokens arrive incrementally, not buffered until end)
curl -N --no-buffer -sS -X POST https://ai.fitznet.org/v1/chat/completions \
  -H "Authorization: Bearer <valid-key>" \
  -H "Content-Type: application/json" \
  -d '{"model":"fitz-auto","stream":true,"messages":[{"role":"user","content":"Count from 1 to 10 slowly."}]}'

# 4. Slow model startup (cold model): observe TTFT in Grafana and confirm no 524/502

# 5. Cancellation: start a long stream with `timeout 3 curl -N ...`, then verify
#    fitz_ai_requests_total{outcome="cancelled"} increments and
#    fitz_ai_worker_active_jobs returns to 0.

# 6. Worker Ollama privacy: confirm worker :11434 is unreachable from outside VPN.
```

In Grafana (`https://logs.fitznet.org` → folder **Fitz-Net** → **Fitz-Net AI Gateway**),
confirm TTFT, queue delay, request outcomes/errors, available workers by pool,
and active jobs populate with no prompt content or secret labels.

## Redeploy (normal path)

```bash
/opt/fitznet/scripts/deploy-fitz-net-ai.sh            # latest
/opt/fitznet/scripts/deploy-fitz-net-ai.sh sha-1a2b3c4
```

## Rollback

### Roll back to a previous image

```bash
/opt/fitznet/scripts/deploy-fitz-net-ai.sh sha-<previous>
```

### Disable public ingress immediately

1. If website chat was migrated (`fitz-net-api#93`), set
   `FITZ_AI_GATEWAY_ENABLED=false` in `/opt/fitznet/.env` and run
   `docker compose up -d --no-deps fitz-net-api` (conversation history in Mongo
   is preserved).
2. Stop and remove the gateway container:
   ```bash
   cd /opt/fitznet
   docker compose --profile ai stop fitz-net-ai && docker compose --profile ai rm -f fitz-net-ai
   sudo cp compose.yml.bak-<timestamp> compose.yml
   docker compose config -q
   ```
   Caddy drops the `ai.fitznet.org` site automatically once the container stops.
3. Optional: remove the `ai.fitznet.org` route in Cloudflare Zero Trust, remove
   the `fitz-net-ai` scrape job from `/home/deploy/observability/prometheus/prometheus.yml`,
   and run `docker kill -s HUP prometheus`.
