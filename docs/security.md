# Security: how API keys are protected

`airouter_flutter` treats provider keys as the most sensitive data in your
app. The default vault stacks **two independent encryption layers**.

## Layer 1 — OS secure storage

`flutter_secure_storage` stores entries in:

- **iOS / macOS**: the Keychain (hardware-backed on modern devices).
- **Android**: EncryptedSharedPreferences / Keystore.

## Layer 2 — AES-256-GCM envelope encryption

Before a key ever reaches secure storage, `FlutterSecureKeyVault` seals it:

1. On first use, a random 32-byte **device master key** is generated
   (`Random.secure()`) and stored in its own secure-storage slot
   (`airouter:master:<tenant>`).
2. Each API key is encrypted with **AES-256-GCM** under that master key.
3. The stored value is `base64(nonce) . base64(cipherText) . base64(mac)`.

```
OS keychain  ──►  airouter:master:t1   = base64(32 random bytes)
OS keychain  ──►  airouter:key:t1:openai = base64(nonce).base64(ct).base64(mac)
```

The second layer helps when single entries leak. The master key lives in the
same storage, so it does not protect against someone who can read all of it, for
example on a rooted device.

A stored key that cannot be decrypted (after a backup was restored on another
phone, say) counts as missing, so the user can enter it again.

GCM is **authenticated** encryption: tampering with a stored value fails the
MAC check instead of silently returning a corrupted key.

## Multi-tenancy

Every slot is namespaced by `AirouterConfig.tenantId` (default `default`).
Two tenants in one app never see each other's keys:

```dart
final tenantA = await createAirouter(
  config: AirouterConfig(providers: [...], tenantId: 'team-a'),
);
```

## Key lifecycle

```dart
await airouter.saveApiKey(providerId: 'openai', apiKey: 'sk-...');
final key = await airouter.readApiKey(providerId: 'openai'); // decrypted on demand
await airouter.deleteApiKey(providerId: 'openai');
final all = await airouter.storedApiKeys();
```

Keys are resolved **per request** (`spec.apiKey ?? vault.readApiKey(...)`),
so updates take effect immediately without rebuilding the client. Keys are
never logged; logs carry provider ids, statuses and error messages only.

## Choosing not to store keys

- **Do not ship your own provider key inside an app.** It can be extracted from
  every copy, wherever it is stored. Let users enter their own key, or keep the
  keys on a server: see [server.md](server.md).
- Inline keys (`ProviderSpec.openai(apiKey: ...)`) skip the vault — fine for
  prototypes, CI and examples; avoid in shipped apps.
- Bring your own secret manager by implementing `KeyVault` (three methods +
  read-all) and injecting it into the `Airouter` constructor.

## Usage data privacy

Usage records contain **no prompt or completion text** — only provider id,
model, token counts, latency, success flag and error code. The offline queue
is the one place prompts persist (by design, until executed); it lives in
your app's private SQLite database and jobs are deleted on success
(dropped after 3 failed attempts or 24 hours).

## Threat model summary

| Threat | Mitigation |
| --- | --- |
| Key leak via storage dump | AES-256-GCM envelope + master key slot |
| Key tampering | GCM MAC verification on every read |
| Keys in logs | Never logged; per-request resolution only |
| Cross-tenant access | Tenant namespacing of all slots |
| Prompt retention | Usage store is content-free; queue is private + self-cleaning |

Not in scope: protecting keys from the app process itself (any code with
vault access can read them — that is true of any embedded SDK).
