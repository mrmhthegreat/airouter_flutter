import '../models/provider_spec.dart';
import '../storage/key_vault.dart';
import 'anthropic_adapter.dart';
import 'gemini_adapter.dart';
import 'ollama_adapter.dart';
import 'openai_adapter.dart';
import 'provider_adapter.dart';
import 'transport.dart';

/// Builds the adapter chain from the configured [ProviderSpec]s.
///
/// Called by [Airouter]; call it directly when wiring a custom client.
List<ProviderAdapter> buildAdapters({
  required List<ProviderSpec> specs,
  required HttpTransport transport,
  KeyVault? keyVault,
}) =>
    [
      for (final spec in specs)
        switch (spec.kind) {
          ProviderKind.openai ||
          ProviderKind.openaiCompatible ||
          ProviderKind.groq ||
          ProviderKind.mistral ||
          ProviderKind.openrouter ||
          ProviderKind.deepseek =>
            OpenAiAdapter(spec: spec, transport: transport, keyVault: keyVault),
          ProviderKind.anthropic => AnthropicAdapter(
              spec: spec, transport: transport, keyVault: keyVault),
          ProviderKind.gemini =>
            GeminiAdapter(spec: spec, transport: transport, keyVault: keyVault),
          ProviderKind.ollama =>
            OllamaAdapter(spec: spec, transport: transport, keyVault: keyVault),
        },
    ];
