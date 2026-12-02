/// How the failover engine should treat a given failure.
enum FailureKind {
  /// Transient trouble (429, 5xx, network, timeout): count the failure and
  /// try the next provider.
  transient,

  /// The provider itself is misconfigured or unusable (401/403): count the
  /// failure and try the next provider.
  providerFatal,

  /// The request is broken regardless of provider: rethrow immediately.
  fatalRequest,
}

/// Base class of every error thrown by `airouter_flutter`.
///
/// Raw transport errors (`DioException` and friends) never leak out of the
/// package; they are translated into one of the typed subclasses below and
/// attached as [cause] for debugging.
class AirouterException implements Exception {
  /// Human-readable description.
  final String message;

  /// Id of the provider that raised the error, when known.
  final String? providerId;

  /// The original error/exception, for debugging.
  final Object? cause;

  /// Creates an exception.
  const AirouterException(this.message, {this.providerId, this.cause});

  @override
  String toString() {
    final p = providerId == null ? '' : ' (provider: $providerId)';
    return '$runtimeType: $message$p';
  }
}

/// No provider could serve the request: none configured, none healthy, or
/// none offering the requested model.
class NoProviderAvailableException extends AirouterException {
  /// Remaining cooldown per unavailable provider.
  final Map<String, Duration> cooldowns;

  /// Creates the exception.
  const NoProviderAvailableException(super.message,
      {this.cooldowns = const {}});
}

/// Every provider in the chain was tried and failed.
class AllProvidersFailedException extends AirouterException {
  /// One entry per provider attempt, in order.
  final List<AirouterException> failures;

  /// Creates the exception.
  const AllProvidersFailedException(super.message, {required this.failures});

  @override
  String toString() =>
      'AllProvidersFailedException: $message (${failures.length} attempts)';
}

/// The provider rejected the credentials (401/403).
class ProviderAuthException extends AirouterException {
  /// HTTP status code.
  final int? statusCode;

  /// Creates the exception.
  const ProviderAuthException(
    super.message, {
    this.statusCode,
    super.providerId,
    super.cause,
  });
}

/// The provider is rate limiting or over quota (429).
class RateLimitedException extends AirouterException {
  /// Server-advised backoff, parsed from `Retry-After` when present.
  final Duration? retryAfter;

  /// Creates the exception.
  const RateLimitedException(
    super.message, {
    this.retryAfter,
    super.providerId,
    super.cause,
  });
}

/// The provider failed on its side (5xx, overloaded, malformed stream).
class ProviderServerException extends AirouterException {
  /// HTTP status code, when a response was received.
  final int? statusCode;

  /// Creates the exception.
  const ProviderServerException(
    super.message, {
    this.statusCode,
    super.providerId,
    super.cause,
  });
}

/// The provider could not be reached (DNS, connection refused, TLS...).
class AirouterNetworkException extends AirouterException {
  /// Creates the exception.
  const AirouterNetworkException(super.message,
      {super.providerId, super.cause});
}

/// The provider did not answer in time.
class AirouterTimeoutException extends AirouterException {
  /// Creates the exception.
  const AirouterTimeoutException(super.message,
      {super.providerId, super.cause});
}

/// The provider rejected the request payload (4xx other than 401/403/429).
class BadRequestException extends AirouterException {
  /// HTTP status code.
  final int? statusCode;

  /// Raw response body, kept for support workflows.
  final String? responseBody;

  /// Creates the exception.
  const BadRequestException(
    super.message, {
    this.statusCode,
    this.responseBody,
    super.providerId,
    super.cause,
  });
}

/// The requested capability has no healthy provider (e.g. TTS with only
/// Ollama configured, or `enqueue` without a queue store).
class UnsupportedCapabilityException extends AirouterException {
  /// Creates the exception.
  const UnsupportedCapabilityException(super.message);
}

/// The device is offline and the offline queue is not enabled.
class OfflineException extends AirouterException {
  /// Creates the exception.
  const OfflineException(super.message);
}

/// `generateJson` received output that is not valid JSON.
class JsonParsingException extends AirouterException {
  /// The raw model output that failed to parse.
  final String raw;

  /// Creates the exception.
  const JsonParsingException(super.message, {required this.raw, super.cause});
}

/// Classifies [error] for the failover engine.
FailureKind classifyFailure(AirouterException error) {
  if (error is ProviderAuthException) return FailureKind.providerFatal;
  if (error is BadRequestException) return FailureKind.providerFatal;
  if (error is RateLimitedException) return FailureKind.transient;
  if (error is ProviderServerException) return FailureKind.transient;
  if (error is AirouterNetworkException) return FailureKind.transient;
  if (error is AirouterTimeoutException) return FailureKind.transient;
  if (error is OfflineException) return FailureKind.fatalRequest;
  if (error is UnsupportedCapabilityException) {
    return FailureKind.fatalRequest;
  }
  if (error is NoProviderAvailableException) return FailureKind.fatalRequest;
  if (error is AllProvidersFailedException) return FailureKind.fatalRequest;
  if (error is JsonParsingException) return FailureKind.fatalRequest;
  return FailureKind.transient;
}
