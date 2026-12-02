# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-12-03

### Added

- Initial public release of `airouter_flutter` — the Flutter/Dart sibling of
  the [airouter](https://github.com/mrmhthegreat/airouter) Go package.
- Multi-provider prompt routing with automatic failover:
  - 3-tier escalating cooldown (5s / 30s / 2m by default, fully configurable).
  - Transient error classification (429 / 5xx / network / timeout) vs
    provider-fatal errors (401 / 403) vs request-fatal errors.
  - Observable event stream: `ProviderFailedEvent`, `ProviderRecoveredEvent`,
    `FailoverEvent`, `RequestCompletedEvent`, `QueueJobEvent`.
- Built-in provider adapters:
  - OpenAI (chat, streaming, JSON mode, TTS, STT).
  - Any OpenAI-compatible endpoint (Groq, Mistral, OpenRouter, DeepSeek,
    vLLM, llama.cpp, custom gateways).
  - Anthropic Claude (chat + streaming, system prompts).
  - Google Gemini (chat + streaming, JSON schema mode).
  - Ollama (local models, NDJSON streaming, JSON mode).
- Idiomatic client API: `generate`, `generateStream`, `chat`, `chatStream`,
  `generateJson`, `speak`, `transcribe`.
- Secure API-key vault: `flutter_secure_storage` + AES-256-GCM envelope
  encryption with a per-tenant device master key.
- Usage analytics on SQLite (sqflite): per-provider / per-model token counts,
  latency, success rate, multi-tenant.
- Offline queue: enqueue prompts while offline, auto-flush when connectivity
  returns (connectivity_plus).
- Bring-your-own `HttpTransport`, `KeyVault`, `UsageStore`, `QueueStore` and
    `ProviderAdapter` for full testability.
- Example Flutter chat app with failover banner, provider settings, usage
  report and text-to-speech playback.
