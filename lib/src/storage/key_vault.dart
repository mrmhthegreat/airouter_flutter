/// API-key storage contract.
///
/// Production apps use `FlutterSecureKeyVault` (OS keychain/keystore +
/// AES-256-GCM envelope encryption). Tests and CLIs use
/// `InMemoryKeyVault`. Implement this to plug your own secret manager.
abstract class KeyVault {
  /// Persists [apiKey] for [providerId].
  Future<void> saveApiKey({required String providerId, required String apiKey});

  /// Reads the API key for [providerId], or `null` when absent.
  Future<String?> readApiKey({required String providerId});

  /// Deletes the API key for [providerId].
  Future<void> deleteApiKey({required String providerId});

  /// Reads all stored keys, keyed by provider id.
  Future<Map<String, String>> readAllApiKeys();
}
