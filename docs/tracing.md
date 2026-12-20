# End-to-end request tracing

One **correlation id** follows a request from the browser through every backend and into every log line.

| Hop | Where the id comes from / goes | Code |
|---|---|---|
| Browser -> HTTP | `fetch` wrapper adds `X-Correlation-ID: web-xxxxxxxx` to calls to our own origins | `fitz-net-website/src/utils/tracing.js` |
| Browser -> GamerBell WS | `?correlationId=` query param (browsers can't set WS headers) | `WebSocketButton.jsx` |
| Browser -> API STOMP | `X-Correlation-ID` CONNECT header, kept in the session for later frames | `liveBoardService.js`, `LiveBoardChannelInterceptor` |
| HTTP server | reuses inbound `X-Correlation-ID` / `X-Request-ID` or generates one, echoes both on the response | `RequestTracingFilter` (api, Fitz-Bot), `LoggingFilter` (GamerBell) |
| gRPC server | same, via `x-correlation-id` / `x-request-id` metadata; echoed in response headers | `GrpcTracingInterceptor` (api, GamerBell, Fitz-Bot) |
| GamerBell WS | handshake header or `correlationId` query param, else the session id | `ButtonWebSocketHandler` |

- MDC keys: `correlationId`, `requestId`, `transport` (`http`, `grpc`, `stomp`, `websocket`).
- Logs: GamerBell's JSON logs include the keys; api and Fitz-Bot print `[trace_id] [correlationId]` in the console/file pattern.
- Inbound ids must match `[A-Za-z0-9._:-]{1,64}`; anything else is replaced so a caller cannot forge log lines.
- CORS exposes `X-Request-ID` / `X-Correlation-ID` so the browser can read them.
- The ESP32 bell sends no id; GamerBell falls back to the WebSocket session id for it.
- The Marine Park relay (`marine-park-relay`, .NET, Marine-Park repo) logs JSON with the room's join code as the `correlationId` scope, so one game's whole life greps by its code. Client addresses are never logged.

To follow a request: grab the `X-Correlation-ID` response header in the browser devtools and grep it in each service's logs.
When adding an endpoint or transport, keep the id in the MDC for the whole call and add a test.

## Trace waterfalls in Grafana

`fitz-net-api` (HTTP, gRPC, repository and MongoDB calls) and GamerBell (HTTP, gRPC and GitHub calls) record spans and send them to Tempo, so Grafana can draw where a request spent its time. The browser doesn't send spans: a trace starts when the request reaches the service.

```
fitz-net-api, gamerbell (OpenTelemetry Java agent) --OTLP/HTTP :4318--> tempo <--:3200-- grafana
```

- The agent is in both images, off by default. `OTEL_JAVAAGENT_ENABLED=true` and the other `OTEL_*` variables in `docker-compose.yml` turn it on. `OTEL_SERVICE_NAME` must equal the container name, because the trace-to-logs link uses it as the Loki `container` label.
- Tempo (`observability/tempo/config.yml`) keeps traces for 7 days. It has no auth, so its ports stay unpublished.
- Grafana's `loki` and `tempo` data sources are provisioned from `observability/grafana/provisioning/datasources/`. They're read-only in the UI.
- Query values in MongoDB spans are masked, and request bodies and auth headers aren't recorded. URL paths and query strings are, so never put secrets in them.
- Spring gRPC's health check runs every few seconds. GamerBell keeps it out of Tempo with `OTEL_INSTRUMENTATION_SPRING_SCHEDULING_ENABLED=false`. Don't set that on `fitz-net-api`: its check also queries MongoDB, and those calls would become separate traces. Use `kind = server` in searches to hide them.
- The agent records the JVM's command line on every trace. Pass secrets as environment variables, never as arguments, or set `OTEL_RESOURCE_DISABLED_KEYS=process.command_args,process.command_line` as Fitz-Bot's deploy does.
- Fitz-Bot can send spans too, but it runs on the Raspberry Pi, which can't reach Tempo. Its tracing stays off until there is a private route to port 4318 and the `OTEL_EXPORTER_OTLP_ENDPOINT` repository variable is set (see the Fitz-Bot README). Don't publish 4318 to the internet: it has no auth.
- GamerBell WebSocket messages (button presses) have no spans, only the `/ws` handshake does. Follow a press by `correlationId` in Loki.
- If Tempo is down, requests are unaffected. The service logs `Failed to export` errors and those spans are dropped.

### Finding a trace

In **Explore**:

- **From a log line:** find the request in Loki, open the line and click **View trace**.
- **From a correlation id:** pick `tempo`, choose **TraceQL** and run the query below. New traces take up to about 30 seconds to be searchable.

```
{span."http.response.header.x-correlation-id" = "web-1a2b3c4d"}
```

- **Slow requests**, without Prometheus scrapes and health checks:

```
{resource.service.name = "fitz-net-api" && kind = server && span.url.path !~ "/actuator.*" && duration > 500ms}
```

In a trace, open a span and click **Related logs** for its log lines. gRPC spans don't carry the correlation id, so start from the log line for those.

### Rollout

The live compose files have drifted from this repo ([resource-limits.md](resource-limits.md)), so copy the pieces across rather than overwriting the files.

1. **Observability stack** (`/home/deploy/observability`): copy `tempo/` and `grafana/`, then add the `tempo` service, the `tempo-data` volume and Grafana's provisioning mount. Run `docker compose up -d tempo grafana`.
2. **Images:** release and deploy `fitz-net-api` and GamerBell. Nothing is traced yet.
3. **Settings** (`/opt/fitznet/compose.yml`): add each service's `OTEL_*` variables and the API's new `mem_limit`, then run `docker compose up -d --no-deps <service>` for one service at a time.

To turn tracing off, set `OTEL_JAVAAGENT_ENABLED` to `"false"` and recreate the container.

### Fitz-Bot on the Raspberry Pi

Fitz-Bot runs on the Pi (`192.168.1.220`), outside Docker, so it can't reach Tempo over the `fitznet` network. Tempo publishes 4318 on the VM's LAN address for it, and only there. 3200 stays unpublished.

- The bot's deploy turns tracing on when the Fitz-Bot repository variable `OTEL_EXPORTER_OTLP_ENDPOINT` is set (it's `http://192.168.1.59:4318`), then redeploy. Spans arrive as `resource.service.name = "fitz-bot"`.
- Since v0.31.0, HTTP and gRPC requests to the bot are traced, with the correlation id in `span."http.response.header.x-correlation-id"`. Discord interactions such as `/whitelist` aren't yet.
- On the VM the port comes from `/home/deploy/observability/docker-compose.override.yml`, because the live compose has drifted. The folder belongs to `deploy`, so write the file with `sudo tee`:

  ```yaml
  services:
    tempo:
      ports:
        - "192.168.1.59:4318:4318"
  ```

  Then run `docker compose up -d tempo` (it should say the container was recreated). `docker port tempo` should print `4318/tcp -> 192.168.1.59:4318`.
- Check it from the Pi. This prints `200`:

  ```bash
  curl -s -o /dev/null -w '%{http_code}\n' -X POST -H 'Content-Type: application/json' -d '{}' http://192.168.1.59:4318/v1/traces
  ```

- 4318 has no auth. Anything on the home network can send spans to it, and so can OpenVPN AI-node clients, which get a route to `192.168.1.59`. Nothing can read traces through it. Docker-published ports skip `ufw`, so `ufw` rules for the Pi don't narrow this (a `DOCKER-USER` iptables rule would). Never forward 4318 on the router.
