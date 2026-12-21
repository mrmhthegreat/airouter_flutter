# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.2.0] - 2026-12-22

### Changed

- **Default models.** Groq, Anthropic and DeepSeek had shut down the old
  defaults, and OpenAI ends `gpt-4o-mini` on 14 January 2027. New defaults:
  `gpt-6-luna`, `openai/gpt-oss-120b` (Groq), `claude-sonnet-5-6`,
  `deepseek-v4-flash`, `gemini-3.5-flash-lite`, and `gpt-transcribe` for
  transcription with OpenAI. Pass `models:` to keep a model of your own.
- Cloud providers without an API key are skipped. Before, the prompt was sent
  and refused, and the provider was counted as failing.
- `ProviderSpec.requiresApiKey` is `false` for `openaiCompatible`.

### Added

- `ProviderSpec.airouterServer` and `KnowledgeClient`: use an airouter server, so
  that no provider key is in the app, and get answers with sources from your
  own documents. See `docs/server.md`.
- Speech with Gemini and Groq, transcription with Groq.
- `QueueJobEvent.result`: the answer of a queued prompt.
- `ProviderSpec.isLocal`, `parseRetryAfter`, `wavFromPcm`, `kOpenAiVoices`.

### Fixed

- Queued prompts could run twice when a connection event arrived during a
  flush, and their answers were lost.
- Going offline during a flush used up the attempts of the waiting prompts.
  Prompts and the pending list of other tenants are left alone.
- A model on the device itself (Ollama) was refused while offline.
- `Retry-After` is followed, also as a date. It was read but ignored.
- A stream that broke off was reported as a finished answer (OpenAI-compatible
  and Gemini). Empty answers go to the next provider.
- Streams ignored `failoverOnBadResponse` and `failoverOnRateLimit`.
- Two keys saved at the same moment on first use could make one unreadable. A
  key that cannot be decrypted counts as missing instead of breaking requests.
- `speak` and `transcribe` were sent to providers without audio, which then
  counted as failing for chat too. They also check the connection now.
- `temperature` and `top_p` are not sent to OpenAI's reasoning models.
- Gemini: thoughts are not part of the answer, and refused prompts have the
  finish reason `content_filter`.
- Spaces around a pasted API key are removed, and a new key ends a pause.
- File names with quotes or line breaks in uploads.
- Example app: the Save button for keys stayed disabled; the chat remembers what
  was said.
- README: examples with `const` did not compile.

## [0.1.0] - 2026-12-03

### Added

- Initial public release of `airouter_flutter`.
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
