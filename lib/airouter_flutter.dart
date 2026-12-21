/// airouter_flutter — multi-provider AI routing with automatic failover.
///
/// One client routes prompts to OpenAI, Claude, Gemini, Groq, Mistral,
/// OpenRouter, Ollama or any OpenAI-compatible endpoint, failing over
/// automatically when a provider rate-limits, errors out or disappears.
///
/// ```dart
/// final airouter = await createAirouter(
///   config: AirouterConfig(
///     providers: [
///       ProviderSpec.openai(priority: 0),
///       ProviderSpec.groq(priority: 1),
///       ProviderSpec.ollama(priority: 10),
///     ],
///   ),
/// );
///
/// final reply = await airouter.generate(
///   prompt: 'Explain failover in one sentence.',
/// );
/// ```
library;

export 'src/airouter.dart';
export 'src/config.dart';
export 'src/failover/engine.dart';
export 'src/failover/health.dart';
export 'src/models/events.dart';
export 'src/models/messages.dart';
export 'src/models/options.dart';
export 'src/models/provider_spec.dart';
export 'src/models/results.dart';
export 'src/models/usage.dart';
export 'src/platform/bootstrap.dart';
export 'src/platform/connectivity_monitor.dart';
export 'src/platform/flutter_key_vault.dart';
export 'src/platform/sqflite_stores.dart';
export 'src/providers/anthropic_adapter.dart';
export 'src/providers/gemini_adapter.dart';
export 'src/providers/ollama_adapter.dart';
export 'src/providers/openai_adapter.dart';
export 'src/providers/provider_adapter.dart';
export 'src/providers/provider_factory.dart';
export 'src/providers/sse.dart';
export 'src/providers/transport.dart';
export 'src/server/knowledge_client.dart';
export 'src/storage/connectivity.dart';
export 'src/storage/in_memory.dart';
export 'src/storage/key_vault.dart';
export 'src/storage/offline_queue.dart';
export 'src/storage/usage_store.dart';
export 'src/utils/errors.dart';
export 'src/utils/event_bus.dart';
export 'src/utils/logger.dart';
export 'src/utils/multipart.dart';
export 'src/utils/retry_after.dart';
export 'src/utils/wav.dart';
