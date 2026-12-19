# Fitz-Net AI gateway contracts

[Gateway #95](https://github.com/mattlol85/Fitz-Net/issues/95) starts with a separate
Java 21 WebFlux service in the sibling repository `fitz-net-ai`. These draft
JSON Schema 2020-12 contracts describe internal messages. Schema IDs are
identifiers. Validate against the checked-in files offline. Breaking changes
require a new version directory.

Run `pwsh -File scripts/test-ai-contracts.ps1` from the hub root with
PowerShell 7.4+ to check valid messages and examples that must be rejected.

* [Inference](v1/inference.schema.json) covers the initial text request after
  authentication. Keep one request ID and absolute deadline across attempts.
  The client picks an alias. Only the scheduler chooses a physical model.
  Reserve `fitz-agent` until tool support is verified.
* [Credential validation](v1/credential-validation.schema.json) covers the
  request and both response variants. The API authenticates the gateway
  independently of the user's bearer key, which travels in a protected header.
  Validate each new request. An allow response authorizes this request and
  reports quota remaining **after** admission. Limit dispatch to the returned
  pools. An empty list permits none. The API excludes community pools unless
  the user opted in. Fail closed on timeout, malformed replies or denial.
* [Inventory](v1/inventory.schema.json) is a full worker snapshot derived from
  the API's enrolled node and effective heartbeat status, enriched by runtime
  discovery. Keep the existing installer payload unchanged. Omitted telemetry
  means unknown. Never infer free capacity, tool or image support from missing
  data. Replace the model list on refresh and recheck freshness at dispatch.
* [Routing events](v1/routing-event.schema.json) carry full snapshots for the
  authorized request owner outside the chat stream. Apply only increasing
  sequence numbers per request. Replace all active machine/model pairs on each
  update and clear them on termination, including errors and cancellation.
  Keep prompts, credentials and worker addresses out of events and logs.

Public ingress remains disabled until key validation, quotas and private
worker routing are in place.
