# Usage analytics and the offline queue

## Usage tracking

Every request — success or failure — writes one row to the SQLite usage
store (`sqflite`, database `airouter_usage.db`):

| Field | Meaning |
| --- | --- |
| `at` | completion timestamp |
| `tenant` | `AirouterConfig.tenantId` |
| `provider`, `model` | who actually served (or last attempted) the request |
| `prompt_tokens`, `completion_tokens`, `total_tokens` | provider-reported usage |
| `latency_ms` | wall-clock time including failover attempts |
| `success` | final outcome |
| `error_code` | exception class name for failures |
| `attempts` | providers tried |

No prompt or completion text is ever stored.

### Reading it

```dart
final summary = await airouter.usageSummary();               // aggregated
final rows = await airouter.usageRecords(limit: 100);        // raw, newest first
await airouter.purgeUsageBefore(DateTime.now().subtract(const Duration(days: 90)));
```

`UsageSummary` carries totals, mean latency, per-provider aggregates
(requests, failures, failure rate, tokens, avg latency) and per-model
aggregates:

```dart
for (final provider in summary.byProvider.values) {
  print('${provider.providerId}: ${provider.requests} requests, '
        '${(provider.failureRate * 100).toStringAsFixed(1)}% failed, '
        '${provider.totalTokens} tokens');
}
```

Toggle with `AirouterConfig(trackUsage: false)`. Multi-tenant apps only ever
see their own tenant's rows.

### Cost estimation

The package intentionally ships **no price table** — prices change faster
than packages. With token counts per model in hand, feed them your own
price list:

```dart
const pricePerToken = {'model-a': 0.15 / 1e6, 'model-b': 0.0};
var cost = 0.0;
summary.byModel.forEach((model, usage) {
  cost += (pricePerToken[model] ?? 0) * usage.totalTokens;
});
```

## The offline queue

When the device is offline and no provider runs on the device itself,
`generate` throws `OfflineException` by design
(fail fast, decide in the UI). To park prompts instead:

```dart
final airouter = await createAirouter(
  config: AirouterConfig(
    providers: [...],
    enableOfflineQueue: true,          // wires the SQLite queue store
  ),
);

// Offline (or anytime) — returns a job id.
final jobId = await airouter.enqueue(prompt: 'Summarize this article later');

// Inspect and drain manually if you like.
print(await airouter.pendingRequests());
await airouter.flushQueue();

// The answers arrive as events.
airouter.events.listen((event) {
  if (event is QueueJobEvent && event.result != null) {
    show(event.jobId, event.result!.text);
  }
});
```

Behavior:

- **Auto-flush** on connectivity regain (`connectivity_plus`), plus an
  initial flush at startup.
- Jobs execute **FIFO** through the normal routing + failover pipeline.
- Two flushes at the same time never run a job twice.
- Losing the connection again, or having no provider available, does not count
  as an attempt.
- A failing job stays queued with `attempts + 1`, up to 3 attempts
  (`OfflineQueue.maxAttemptsPerJob`).
- Jobs older than 24 hours are dropped (`jobTtl`).
- Outcomes are observable: `airouter.events` → `QueueJobEvent`
  (`completed`, `retryScheduled`, `dropped`).

Streaming and audio requests are never queued — only one-shot prompts (the
semantics of replaying a half-delivered stream are not worth the surprise).

## Bringing your own storage

Both stores are plain interfaces; inject replacements for tests, CLI apps or
different databases:

```dart
final airouter = Airouter(
  config: config,
  usageStore: MyPostgresUsageStore(),
  queueStore: MyRedisQueueStore(),
  keyVault: InMemoryKeyVault(),   // or your own KeyVault
  connectivity: AlwaysOnlineMonitor(),
);
```

`InMemoryKeyVault`, `InMemoryUsageStore` and `InMemoryQueueStore` ship with
the package exactly for this purpose.
