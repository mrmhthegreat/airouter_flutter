import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../storage/key_vault.dart';

/// Production [KeyVault]: OS keychain/keystore **plus** AES-256-GCM
/// envelope encryption.
///
/// Two independent layers protect API keys:
/// 1. `flutter_secure_storage` stores data in Keychain (iOS/macOS) and
///    encrypted Keystore/EncryptedSharedPreferences (Android);
/// 2. every key is additionally sealed with AES-256-GCM under a random
///    32-byte device master key that itself lives in the secure storage.
///
/// The master key lives in the same storage, so the second layer helps when
/// a single entry leaks, not against someone who can read all of it. A key
/// that cannot be decrypted (for example after a backup was restored on
/// another device) counts as missing.
class FlutterSecureKeyVault implements KeyVault {
  final FlutterSecureStorage _storage;

  /// Tenant namespace applied to every storage slot.
  final String tenantId;

  final AesGcm _cipher = AesGcm.with256bits();

  /// Creates a vault.
  FlutterSecureKeyVault({
    this.tenantId = 'default',
    FlutterSecureStorage? storage,
  }) : _storage = storage ?? const FlutterSecureStorage();

  String get _masterSlot => 'airouter:master:$tenantId';

  String _slot(String providerId) => 'airouter:key:$tenantId:$providerId';

  Future<List<int>>? _master;

  // Read or created once: two keys saved at the same moment on first use must
  // not each create a master key, or the first one could not be read again.
  Future<List<int>> _masterKey() async {
    final pending = _master ??= _loadMasterKey();
    try {
      return await pending;
    } on Object {
      _master = null;
      rethrow;
    }
  }

  Future<List<int>> _loadMasterKey() async {
    final encoded = await _storage.read(key: _masterSlot);
    if (encoded != null) {
      try {
        final key = base64Decode(encoded);
        if (key.length == 32) return key;
      } on FormatException {
        // Corrupt master key: regenerate below.
      }
    }
    final random = Random.secure();
    final key = List<int>.generate(32, (_) => random.nextInt(256));
    await _storage.write(key: _masterSlot, value: base64Encode(key));
    return key;
  }

  Future<String> _encrypt(String apiKey) async {
    final box = await _cipher.encrypt(
      utf8.encode(apiKey),
      secretKey: SecretKey(await _masterKey()),
    );
    return [
      base64Encode(box.nonce),
      base64Encode(box.cipherText),
      base64Encode(box.mac.bytes),
    ].join('.');
  }

  Future<String> _decrypt(String stored) async {
    final parts = stored.split('.');
    if (parts.length != 3) {
      throw StateError('corrupt key entry (expected 3 segments)');
    }
    final clear = await _cipher.decrypt(
      SecretBox(
        base64Decode(parts[1]),
        nonce: base64Decode(parts[0]),
        mac: Mac(base64Decode(parts[2])),
      ),
      secretKey: SecretKey(await _masterKey()),
    );
    return utf8.decode(clear);
  }

  @override
  Future<void> saveApiKey({
    required String providerId,
    required String apiKey,
  }) async {
    await _storage.write(
      key: _slot(providerId),
      value: await _encrypt(apiKey),
    );
  }

  @override
  Future<String?> readApiKey({required String providerId}) async {
    final stored = await _storage.read(key: _slot(providerId));
    if (stored == null) return null;
    try {
      return await _decrypt(stored);
    } on Object {
      // Not readable with this device's master key, for example after a
      // backup was restored on another phone. The user has to enter it again.
      return null;
    }
  }

  @override
  Future<void> deleteApiKey({required String providerId}) =>
      _storage.delete(key: _slot(providerId));

  @override
  Future<Map<String, String>> readAllApiKeys() async {
    final all = await _storage.readAll();
    final prefix = 'airouter:key:$tenantId:';
    final out = <String, String>{};
    for (final entry in all.entries) {
      if (!entry.key.startsWith(prefix)) continue;
      try {
        out[entry.key.substring(prefix.length)] = await _decrypt(entry.value);
      } on Object {
        // Skip corrupt entries (e.g. master key rotated).
      }
    }
    return out;
  }
}
