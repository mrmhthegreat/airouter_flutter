# Automatic failover

One provider having a bad day should never take your app down.

## The mental model

```
            request
               │
               ▼
   ┌───────────────────────┐
   │ order providers       │  priority asc, then declaration order
   │ skip cooling ones     │  circuit breaker (half-open after cooldown)
   │ skip those w/o a key  │  the prompt is never sent there
   │ match the model       │  spec.models (empty = any model)
   └───────────┬───────────┘
               ▼
   ┌───────────────────────┐   transient (429/5xx/network/timeout)
   │ attempt provider #1   │────────────────────────┐
   └───────────┬───────────┘                        │
       success │        provider-fatal (401/403)    │
               ▼        └──────────► count failure ─┤
          respond                              count failure, cooldown
                                                    │
                                                    ▼
                                        attempt provider #2 …
                                                    │
                                    exhausted? AllProvidersFailedException
```

## Failure classification

| Situation | Class | What happens |
| --- | --- | --- |
| `429 Too Many Requests` | `RateLimitedException` | count failure, failover |
| `5xx`, overloaded, incomplete stream, empty answer | `ProviderServerException` | count failure, failover |
| DNS, connection refused, TLS | `AirouterNetworkException` | count failure, failover |
| Timeout (connect/receive) | `AirouterTimeoutException` | count failure, failover |
| `401 / 403` bad key | `ProviderAuthException` | count failure, failover |
| Other `4xx` (bad model, prompt...) | `BadRequestException` | count failure, failover* |
| Device offline | `OfflineException` | rethrow immediately, unless a provider runs on the device |
| No JSON / no capability | `JsonParsingException` etc. | rethrow immediately |

\* A `400 model not found` on one provider usually means the model exists on
the next, so 4xx failovers by default. Disable per-request or per-policy if
you prefer to surface such errors (`failoverOnBadResponse: false`).

Raw transport errors (`DioException`, socket errors) never escape the
package — everything is translated into the typed hierarchy above, with the
original error kept as `.cause` for debugging.

## The three-tier cooldown

Consecutive failures are counted per provider:

- **Below the threshold** (default 3): soft failures — the provider stays in
  rotation, but the current request moves on.
- **Threshold reached**: the provider cools down for tier 0 — **5 seconds**.
- **Failure during the half-open trial** (after cooldown expiry): tier 1 —
  **30 seconds**.
- **Next escalation**: tier 2 — **2 minutes**, which repeats forever until a
  request succeeds and fully resets the provider.

A `429` with a `Retry-After` header is simpler: the provider is left alone for
exactly that long, from the first failure on. Saving a new key with
`saveApiKey` ends any pause.

```dart
final airouter = await createAirouter(
  config: AirouterConfig(
    providers: [...],
    failoverPolicy: FailoverPolicy(
      failureThreshold: 2,                       // strike out sooner
      cooldownTiers: [
        Duration(seconds: 10),
        Duration(minutes: 1),
        Duration(minutes: 10),
      ],
      maxAttempts: 2,                            // try at most 2 providers
    ),
  ),
);
```

## Observing the router

`airouter.events` is a broadcast stream of typed, sealed events:

```dart
airouter.events.listen((event) {
  switch (event) {
    case FailoverEvent():
      log('${event.fromProviderId} -> ${event.toProviderId} '
          '(${event.reason}, attempt ${event.attempt})');
    case ProviderFailedEvent():
      log('${event.providerId} failed: ${event.error.message} '
          'cooldown ${event.cooldown}');
    case ProviderRecoveredEvent():
      log('${event.providerId} is back');
    case RequestCompletedEvent():
      metrics.record(event.providerId, event.model, event.latency,
          success: event.success, tokens: event.usage.totalTokens);
    case QueueJobEvent():
      log('offline job #${event.jobId}: ${event.outcome}');
  }
});
```

`ProviderStatus providerStatus()` gives a synchronous snapshot for UIs:

```dart
for (final status in airouter.providerStatus()) {
  print('${status.id}: ${status.available ? "ready" : "cooling"}');
}
```

## Pinning and disabling

- Pin a request to the primary provider: `GenerationOptions(failoverEnabled: false)`.
- Pin a model: `airouter.generate(prompt: ..., model: 'openai/gpt-oss-120b')`
  — the router only considers providers that offer that model.

## Streaming specifics

`generateStream` / `chatStream` fail over exactly like non-streaming requests
**until the first token arrives**. After that, restarting on another provider
would glue two half-answers together, so a mid-stream provider error is
surfaced to your code (as a stream error) instead. The next request will
already avoid the broken provider thanks to the cooldown.

## What is NOT retried automatically

- Request-fatal errors (offline device, invalid JSON output, missing
  capability) — no provider can fix those, they rethrow immediately.
- Content-policy refusals — reported via `Generation.finishReason`
  (`content_filter`), not treated as a provider failure.
