import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'config.dart';
import 'failover/engine.dart';
import 'failover/health.dart';
import 'models/events.dart';
import 'models/messages.dart';
import 'models/options.dart';
import 'models/provider_spec.dart';
import 'models/results.dart';
import 'models/usage.dart';
import 'providers/provider_adapter.dart';
import 'providers/provider_factory.dart';
import 'providers/transport.dart';
import 'storage/connectivity.dart';
import 'storage/in_memory.dart';
import 'storage/key_vault.dart';
import 'storage/offline_queue.dart';
import 'storage/usage_store.dart';
import 'utils/errors.dart';
import 'utils/event_bus.dart';
import 'utils/logger.dart';

/// Runtime snapshot of one provider entry (drives status UIs).
class ProviderStatus {
  /// Provider id.
  final String id;

  /// Provider kind.
  final ProviderKind kind;

  /// API root.
  final String baseUrl;

  /// Model used when a request does not name one.
  final String defaultModel;

  /// Models this entry is allowed to serve.
  final List<String> models;

  /// Whether the provider may be tried right now.
  final bool available;

  /// Consecutive failures (0 = healthy).
  final int consecutiveFailures;

  /// Remaining cooldown, when cooling.
  final Duration? cooldownRemaining;

  /// Whether this provider can synthesize speech.
  final bool supportsSpeech;

  /// Whether this provider can transcribe audio.
  final bool supportsTranscription;

  /// Creates a status snapshot.
  const ProviderStatus({
    required this.id,
    required this.kind,
    required this.baseUrl,
    required this.defaultModel,
    required this.models,
    required this.available,
    required this.consecutiveFailures,
    required this.cooldownRemaining,
    required this.supportsSpeech,
    required this.supportsTranscription,
  });

  @override
  String toString() =>
      'ProviderStatus($id, ${kind.name}, available: $available)';
}

/// The `airouter_flutter` client: one object that routes prompts to a chain
/// of AI providers with automatic failover.
///
/// Synchronous constructor (in-memory storage — great for tests):
/// ```dart
/// final airouter = Airouter(
///   config: AirouterConfig(
///     providers: [
///       ProviderSpec.openai(priority: 0),
///       ProviderSpec.groq(priority: 1),
///       ProviderSpec.ollama(priority: 10),
///     ],
///   ),
/// );
/// ```
///
/// Production apps should use [createAirouter], which wires the secure key
/// vault, the SQLite usage store and the offline queue.
class Airouter {
  /// Configuration (providers, policy, tenant, timeouts).
  final AirouterConfig config;

  /// Logger used by the whole client.
  final AirouterLogger logger;

  final HttpTransport _transport;
  final KeyVault _keyVault;
  final UsageStore? _usageStore;
  final QueueStore? _queueStore;
  final ConnectivityMonitor _connectivity;
  final DateTime Function() _clock;

  late final List<ProviderAdapter> _adapters = buildAdapters(
    specs: config.providers,
    transport: _transport,
    keyVault: _keyVault,
  );

  late final AirouterEventBus _bus = AirouterEventBus();

  late final ProviderHealthTracker _health = ProviderHealthTracker(
    policy: config.failoverPolicy,
    clock: _clock,
  );

  late final FailoverEngine _engine = FailoverEngine(
    health: _health,
    bus: _bus,
    logger: logger,
  );

  late final OfflineQueue? _offlineQueue = _queueStore == null
      ? null
      : OfflineQueue(
          store: _queueStore,
          executor: _executeQueued,
          bus: _bus,
          logger: logger,
          tenantId: config.tenantId,
          clock: _clock,
        );

  StreamSubscription<bool>? _connectivitySub;

  /// Providers whose key was found before (saves reading the vault again).
  final Set<String> _withKey = <String>{};

  /// Creates a client. Storage is in-memory unless injected.
  Airouter({
    required this.config,
    HttpTransport? transport,
    KeyVault? keyVault,
    UsageStore? usageStore,
    QueueStore? queueStore,
    ConnectivityMonitor? connectivity,
    AirouterLogger? logger,
    DateTime Function()? clock,
  })  : logger = logger ?? const AirouterLogger(),
        _transport = transport ?? DioTransport(),
        _keyVault = keyVault ?? InMemoryKeyVault(tenantId: config.tenantId),
        _usageStore = usageStore,
        _queueStore = queueStore,
        _connectivity = connectivity ?? const AlwaysOnlineMonitor(),
        _clock = clock ?? DateTime.now {
    _validateConfig();
    if (config.enableOfflineQueue) {
      unawaited(_startQueue());
    }
  }

  // ---------------------------------------------------------------------------
  // Text generation
  // ---------------------------------------------------------------------------

  /// Generates a completion for a single [prompt].
  ///
  /// Routes to the highest-priority healthy provider that offers [model]
  /// (when given), failing over automatically on 429 / 5xx / network /
  /// timeout errors.
  Future<Generation> generate({
    required String prompt,
    String? model,
    GenerationOptions? options,
  }) =>
      chat(
          messages: <AiMessage>[AiMessage.user(prompt)],
          model: model,
          options: options);

  /// Streams a completion for a single [prompt], token by token.
  ///
  /// Failover happens silently before the first token; once tokens have
  /// been emitted, a mid-stream provider error surfaces as a stream error.
  Stream<AiStreamEvent> generateStream({
    required String prompt,
    String? model,
    GenerationOptions? options,
  }) =>
      chatStream(
        messages: <AiMessage>[AiMessage.user(prompt)],
        model: model,
        options: options,
      );

  /// Generates a completion for a full conversation.
  ///
  /// ```dart
  /// final reply = await airouter.chat(messages: [
  ///   AiMessage.system('You are a terse assistant.'),
  ///   AiMessage.user('Hi!'),
  /// ]);
  /// ```
  Future<Generation> chat({
    required List<AiMessage> messages,
    String? model,
    GenerationOptions? options,
  }) async {
    final effectiveOptions = _effective(options);
    final stopwatch = Stopwatch()..start();

    final candidates = await _candidates(
      model: model,
      failover: effectiveOptions.failoverEnabled,
      whenOffline: 'device is offline; enable '
          'AirouterConfig.enableOfflineQueue and use enqueue() to park the '
          'prompt instead',
    );

    var attempts = 0;
    ProviderAdapter? lastAdapter;

    try {
      final generation = await _engine.run(
        candidates: candidates,
        attempt: (adapter) async {
          attempts++;
          lastAdapter = adapter;
          final result = await adapter.complete(
            TextCompletionRequest(
              messages: messages,
              model: model ?? adapter.defaultModel,
              options: effectiveOptions,
            ),
          );
          if (_isEmptyAnswer(result.text, result.finishReason)) {
            throw _emptyAnswer(adapter);
          }
          return (adapter, result);
        },
      );

      final (adapter, result) = generation;
      final resolvedModel = model ?? adapter.defaultModel;
      final usage = result.usage ?? const TokenUsage.empty();
      final latency = stopwatch.elapsed;

      await _recordUsage(
        providerId: adapter.id,
        model: resolvedModel,
        success: true,
        usage: usage,
        latency: latency,
        attempts: attempts,
      );
      return Generation(
        text: result.text,
        providerId: adapter.id,
        model: resolvedModel,
        usage: usage,
        latency: latency,
        finishReason: result.finishReason,
        providerAttempts: attempts,
      );
    } on AirouterException catch (error) {
      await _recordUsage(
        providerId: lastAdapter?.id ?? 'unknown',
        model: model ?? lastAdapter?.defaultModel ?? 'unknown',
        success: false,
        usage: const TokenUsage.empty(),
        latency: stopwatch.elapsed,
        attempts: attempts,
        errorCode: error.runtimeType.toString(),
      );
      rethrow;
    }
  }

  /// Streams a completion for a full conversation.
  Stream<AiStreamEvent> chatStream({
    required List<AiMessage> messages,
    String? model,
    GenerationOptions? options,
  }) async* {
    final effectiveOptions = _effective(options);
    final stopwatch = Stopwatch()..start();

    var candidates = await _candidates(
      model: model,
      failover: effectiveOptions.failoverEnabled,
      whenOffline: 'device is offline; streaming requires connectivity',
    );

    final attemptBudget = config.failoverPolicy.maxAttempts < candidates.length
        ? config.failoverPolicy.maxAttempts
        : candidates.length;
    candidates = candidates.take(attemptBudget).toList();

    final failures = <AirouterException>[];
    var attempts = 0;

    for (var i = 0; i < candidates.length; i++) {
      final adapter = candidates[i];
      attempts++;
      final resolvedModel = model ?? adapter.defaultModel;
      var emittedDelta = false;

      try {
        await for (final piece in adapter.streamComplete(
          TextCompletionRequest(
            messages: messages,
            model: resolvedModel,
            options: effectiveOptions,
          ),
        )) {
          if (piece is ProviderTextPiece) {
            emittedDelta = true;
            yield AiDeltaEvent(piece.text);
          } else if (piece is ProviderDonePiece) {
            if (!emittedDelta && _isEmptyAnswer('', piece.finishReason)) {
              throw _emptyAnswer(adapter);
            }
            _engine.recordSuccess(adapter.id);
            final usage = piece.usage ?? const TokenUsage.empty();
            await _recordUsage(
              providerId: adapter.id,
              model: resolvedModel,
              success: true,
              usage: usage,
              latency: stopwatch.elapsed,
              attempts: attempts,
            );
            yield AiDoneEvent(
              usage: piece.usage,
              finishReason: piece.finishReason,
              providerId: adapter.id,
              model: resolvedModel,
              attempts: attempts,
            );
            return;
          }
        }
        // The adapter contract guarantees a DonePiece; reaching this point
        // without one is still treated as success (defensive).
        _engine.recordSuccess(adapter.id);
        await _recordUsage(
          providerId: adapter.id,
          model: resolvedModel,
          success: true,
          usage: const TokenUsage.empty(),
          latency: stopwatch.elapsed,
          attempts: attempts,
        );
        yield AiDoneEvent(
          providerId: adapter.id,
          model: resolvedModel,
          attempts: attempts,
        );
        return;
      } on AirouterException catch (error) {
        final fatal = _engine.isRequestFatal(error);
        if (!fatal) {
          _engine.recordFailure(adapter.id, error);
          failures.add(error);
        }
        await _recordUsage(
          providerId: adapter.id,
          model: resolvedModel,
          success: false,
          usage: const TokenUsage.empty(),
          latency: stopwatch.elapsed,
          attempts: attempts,
          errorCode: error.runtimeType.toString(),
        );

        if (fatal || emittedDelta) rethrow;
        if (i + 1 >= candidates.length) break;
        _bus.add(
          FailoverEvent(
            fromProviderId: adapter.id,
            toProviderId: candidates[i + 1].id,
            reason: error.message,
            attempt: attempts,
          ),
        );
      }
    }

    throw AllProvidersFailedException(
      'all $attempts provider attempts failed',
      failures: failures,
    );
  }

  /// Generates strict JSON for [prompt] and decodes it into a map.
  ///
  /// Sends a JSON-mode hint to providers that support one
  /// (`response_format: json_object`, `responseMimeType: application/json`,
  /// Ollama `format: json`), strips markdown fences, and extracts the JSON
  /// object even when the model adds prose around it.
  Future<Map<String, dynamic>> generateJson({
    required String prompt,
    String? model,
    GenerationOptions? options,
  }) async {
    final generation = await chat(
      messages: <AiMessage>[
        const AiMessage.system(
          'Respond with a single valid JSON object and nothing else.',
        ),
        AiMessage.user(prompt),
      ],
      model: model,
      options: (options ?? const GenerationOptions()).copyWith(
        jsonResponse: true,
      ),
    );
    return _parseJsonObject(generation.text);
  }

  // ---------------------------------------------------------------------------
  // Audio
  // ---------------------------------------------------------------------------

  /// Synthesizes speech from [text] via the first speech-capable provider.
  ///
  /// A [voice] of OpenAI (the default) becomes the default voice of the
  /// provider that answers. Gemini and Groq always return WAV, whatever
  /// [format] says: read [SpeechResult.format] before you name a file.
  Future<SpeechResult> speak({
    required String text,
    String voice = 'alloy',
    SpeechFormat format = SpeechFormat.mp3,
    String? model,
    String? instructions,
  }) async {
    if (!_adapters.any(adapterSpeaks)) {
      throw const UnsupportedCapabilityException(
        'no configured provider supports text-to-speech',
      );
    }
    final candidates = await _candidates(
      filter: adapterSpeaks,
      whenOffline: 'device is offline; speech requires connectivity',
    );
    return _engine.run(
      candidates: candidates,
      attempt: (adapter) async => (adapter as SpeechCapable).speak(
        SpeechRequest(
          text: text,
          voice: voice,
          format: format,
          model: model,
          instructions: instructions,
        ),
      ),
    );
  }

  /// Transcribes [audio] bytes into text via the first capable provider.
  Future<Transcription> transcribe({
    required Uint8List audio,
    required String filename,
    String? model,
    String? language,
    String? prompt,
  }) async {
    if (!_adapters.any(adapterTranscribes)) {
      throw const UnsupportedCapabilityException(
        'no configured provider supports transcription',
      );
    }
    final candidates = await _candidates(
      filter: adapterTranscribes,
      whenOffline: 'device is offline; transcription requires connectivity',
    );
    return _engine.run(
      candidates: candidates,
      attempt: (adapter) async => (adapter as TranscriptionCapable).transcribe(
        TranscriptionRequest(
          audio: audio,
          filename: filename,
          model: model,
          language: language,
          prompt: prompt,
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Observability & control
  // ---------------------------------------------------------------------------

  /// Live routing events: failovers, provider failures/recoveries,
  /// request completions and offline-queue jobs.
  Stream<AirouterEvent> get events => _bus.stream;

  /// Snapshots every provider's routing health (for status UIs).
  List<ProviderStatus> providerStatus() => <ProviderStatus>[
        for (final adapter in _adapters)
          ProviderStatus(
            id: adapter.id,
            kind: adapter.spec.kind,
            baseUrl: adapter.spec.baseUrl,
            defaultModel: adapter.defaultModel,
            models: adapter.spec.models,
            available: _engine.health.isAvailable(adapter.id),
            consecutiveFailures:
                _engine.health.consecutiveFailuresOf(adapter.id),
            cooldownRemaining: _engine.health.cooldownRemainingOf(adapter.id),
            supportsSpeech: adapterSpeaks(adapter),
            supportsTranscription: adapterTranscribes(adapter),
          ),
      ];

  /// Aggregated usage of the current tenant.
  Future<UsageSummary> usageSummary({
    DateTime? since,
    String? providerId,
  }) async {
    final store = _usageStore;
    if (store == null) return const UsageSummary.empty();
    return UsageSummary.summarize(
      await store.query(
        since: since,
        providerId: providerId,
        tenantId: config.tenantId,
      ),
    );
  }

  /// Raw usage records of the current tenant, newest first.
  Future<List<UsageRecord>> usageRecords({
    DateTime? since,
    String? providerId,
    int? limit,
  }) async =>
      _usageStore?.query(
        since: since,
        providerId: providerId,
        tenantId: config.tenantId,
        limit: limit,
      ) ??
      const <UsageRecord>[];

  /// Deletes usage records older than [before].
  Future<void> purgeUsageBefore(DateTime before) async {
    await _usageStore?.purge(before: before);
  }

  // ---------------------------------------------------------------------------
  // API-key management (delegates to the KeyVault)
  // ---------------------------------------------------------------------------

  /// Stores an API key for a provider securely.
  ///
  /// Spaces and line breaks around a pasted key are removed, and a provider
  /// that was paused because of its old key is tried again.
  Future<void> saveApiKey({
    required String providerId,
    required String apiKey,
  }) async {
    await _keyVault.saveApiKey(providerId: providerId, apiKey: apiKey.trim());
    _health.clear(providerId);
  }

  /// Reads a provider's stored API key, or `null`.
  Future<String?> readApiKey({required String providerId}) =>
      _keyVault.readApiKey(providerId: providerId);

  /// Deletes a provider's stored API key.
  Future<void> deleteApiKey({required String providerId}) {
    _withKey.remove(providerId);
    return _keyVault.deleteApiKey(providerId: providerId);
  }

  /// Reads all stored API keys, keyed by provider id.
  Future<Map<String, String>> storedApiKeys() => _keyVault.readAllApiKeys();

  // ---------------------------------------------------------------------------
  // Offline queue
  // ---------------------------------------------------------------------------

  /// Parks a prompt for later execution (requires an enabled queue).
  ///
  /// Returns the job id. Jobs run when connectivity returns and when the app
  /// starts; call [flushQueue] to run them now. The answer arrives on [events]
  /// as [QueueJobEvent.result].
  Future<int> enqueue({
    required String prompt,
    String? model,
    GenerationOptions? options,
  }) async {
    final queue = _offlineQueue;
    if (queue == null) {
      throw const UnsupportedCapabilityException(
        'offline queue is disabled: construct via createAirouter() (or inject '
        'a QueueStore) and set AirouterConfig.enableOfflineQueue = true',
      );
    }
    return queue.enqueue(
      prompt: prompt,
      tenantId: config.tenantId,
      model: model,
      options: options,
    );
  }

  /// Jobs waiting in the queue, oldest first.
  Future<List<QueuedRequest>> pendingRequests() async =>
      await _offlineQueue?.pending() ?? const <QueuedRequest>[];

  /// Executes pending queue jobs now (also happens automatically when
  /// connectivity returns).
  Future<void> flushQueue() async {
    await _offlineQueue?.flush();
  }

  // ---------------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------------

  /// Cancels in-flight requests, closes the event bus and the stores.
  Future<void> dispose() async {
    await _connectivitySub?.cancel();
    _connectivitySub = null;
    await _bus.close();
    _transport.close();
    await _usageStore?.close();
    await _queueStore?.close();
  }

  // ---------------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------------

  void _validateConfig() {
    if (config.providers.isEmpty) {
      throw ArgumentError.value(
        config.providers,
        'config.providers',
        'at least one ProviderSpec is required',
      );
    }
    final ids = <String>{};
    for (final spec in config.providers) {
      if (!ids.add(spec.id)) {
        throw ArgumentError.value(
          config.providers,
          'config.providers',
          'duplicate provider id "${spec.id}"',
        );
      }
    }
  }

  Future<void> _startQueue() async {
    final queue = _offlineQueue;
    if (queue == null) return;
    _connectivitySub = _connectivity.onConnectivityChanged.listen((online) {
      if (online) unawaited(queue.flush());
    });
    if (await _connectivity.isOnline) {
      unawaited(queue.flush());
    }
  }

  GenerationOptions _effective(GenerationOptions? options) {
    final base = options ?? const GenerationOptions();
    if (base.timeout != null) return base;
    return base.copyWith(timeout: config.requestTimeout);
  }

  /// The providers to try for one request, best first.
  ///
  /// Throws when there is none: offline, no API key, all paused, or nobody
  /// serves [model].
  Future<List<ProviderAdapter>> _candidates({
    required String whenOffline,
    bool Function(ProviderAdapter adapter)? filter,
    String? model,
    bool failover = true,
  }) async {
    final suitable = <ProviderAdapter>[
      for (final adapter in _adapters)
        if ((filter == null || filter(adapter)) &&
            (model == null || adapter.supportsModel(model)))
          adapter,
    ];

    // A server on this device still answers without a network.
    if (!await _connectivity.isOnline) {
      suitable.removeWhere((adapter) => !adapter.spec.isLocal);
      if (suitable.isEmpty) throw OfflineException(whenOffline);
    }

    final withoutKey = <String>[];
    for (final adapter in suitable) {
      if (await _lacksKey(adapter.spec)) withoutKey.add(adapter.id);
    }
    if (suitable.isNotEmpty && withoutKey.length == suitable.length) {
      throw NoProviderAvailableException(
        'no API key is stored for ${withoutKey.join(', ')}; '
        'call saveApiKey() first',
      );
    }

    final ordered = _engine.orderCandidates(
      suitable,
      filter: (adapter) => !withoutKey.contains(adapter.id),
    );
    if (ordered.isEmpty) {
      throw _engine.noProviderException(suitable, model: model);
    }
    return failover ? ordered : ordered.take(1).toList();
  }

  /// Whether [spec] is a cloud provider without a key: a request would send
  /// the prompt only to be refused.
  Future<bool> _lacksKey(ProviderSpec spec) async {
    if (!spec.requiresApiKey || _withKey.contains(spec.id)) return false;
    if (!_cloudHosts.contains(Uri.tryParse(spec.baseUrl)?.host)) return false;
    final headers = spec.headers.keys.map((name) => name.toLowerCase());
    if (headers.any(_authHeaders.contains)) return false;
    final key = await resolveApiKey(spec, _keyVault);
    if (key == null || key.isEmpty) return true;
    _withKey.add(spec.id);
    return false;
  }

  static const Set<String> _cloudHosts = <String>{
    'api.anthropic.com',
    'api.deepseek.com',
    'api.groq.com',
    'api.mistral.ai',
    'api.openai.com',
    'generativelanguage.googleapis.com',
    'openrouter.ai',
  };

  static const Set<String> _authHeaders = <String>{
    'authorization',
    'x-api-key',
    'x-goog-api-key',
  };

  /// Whether a finished answer has no text for no good reason. Some free
  /// models do that under load; another provider can do better.
  static bool _isEmptyAnswer(String text, String? finishReason) =>
      text.trim().isEmpty && (finishReason == null || finishReason == 'stop');

  static ProviderServerException _emptyAnswer(ProviderAdapter adapter) =>
      ProviderServerException(
        'the model returned an empty answer',
        providerId: adapter.id,
      );

  Future<Generation> _executeQueued(QueuedRequest job) => chat(
        messages: <AiMessage>[AiMessage.user(job.prompt)],
        model: job.model,
        options:
            GenerationOptions.fromMap(job.options ?? const <String, dynamic>{}),
      );

  Future<void> _recordUsage({
    required String providerId,
    required String model,
    required bool success,
    required TokenUsage usage,
    required Duration latency,
    required int attempts,
    String? errorCode,
  }) async {
    _bus.add(
      RequestCompletedEvent(
        providerId: providerId,
        model: model,
        success: success,
        usage: usage,
        latency: latency,
        attempts: attempts,
      ),
    );
    if (!config.trackUsage || _usageStore == null) return;
    try {
      await _usageStore.add(
        UsageRecord(
          at: _clock(),
          tenantId: config.tenantId,
          providerId: providerId,
          model: model,
          promptTokens: usage.promptTokens,
          completionTokens: usage.completionTokens,
          totalTokens: usage.totalTokens,
          latency: latency,
          success: success,
          errorCode: errorCode,
          attempts: attempts,
        ),
      );
    } on Object catch (error) {
      logger.warning('failed to persist usage record: $error');
    }
  }

  Map<String, dynamic> _parseJsonObject(String raw) {
    var text = raw.trim();
    if (text.startsWith('```')) {
      final firstNewline = text.indexOf('\n');
      if (firstNewline != -1) {
        text = text.substring(firstNewline + 1);
        if (text.endsWith('```')) {
          text = text.substring(0, text.length - 3);
        }
        text = text.trim();
      }
    }
    final start = text.indexOf('{');
    final end = text.lastIndexOf('}');
    if (start == -1 || end == -1 || end < start) {
      throw JsonParsingException('response contains no JSON object', raw: raw);
    }
    try {
      final decoded = jsonDecode(text.substring(start, end + 1));
      if (decoded is Map<String, dynamic>) return decoded;
      throw JsonParsingException('response is not a JSON object', raw: raw);
    } on FormatException catch (error) {
      throw JsonParsingException(
        'response is not valid JSON: ${error.message}',
        raw: raw,
        cause: error,
      );
    }
  }
}
