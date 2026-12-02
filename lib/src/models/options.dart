/// Per-request generation settings, applied on top of the defaults declared
/// in [AiProviderSpec] and [AirouterConfig].
///
/// Example:
/// ```dart
/// final result = await airouter.generate(
///   prompt: 'Summarize this article',
///   options: GenerationOptions(temperature: 0.2, maxTokens: 512),
/// );
/// ```
class GenerationOptions {
  /// Sampling temperature; `null` leaves the provider default in place.
  final double? temperature;

  /// Maximum tokens the model may generate.
  final int? maxTokens;

  /// Nucleus (top-p) sampling parameter.
  final double? topP;

  /// Sequences that stop generation when produced.
  final List<String>? stopSequences;

  /// Deterministic sampling seed, where supported.
  final int? seed;

  /// Overall budget for one attempt against one provider.
  ///
  /// `null` falls back to [AirouterConfig.requestTimeout].
  final Duration? timeout;

  /// Whether automatic failover to other providers is enabled for this
  /// request. Defaults to `true`.
  final bool failoverEnabled;

  /// Whether the provider should be asked to emit strict JSON
  /// (used by `Airouter.generateJson`). Defaults to `false`.
  final bool jsonResponse;

  /// Extra body fields merged into the provider request payload.
  ///
  /// Useful for provider-specific knobs (for example
  /// `{'reasoning_effort': 'low'}` for OpenAI).
  final Map<String, dynamic>? providerExtras;

  /// Creates immutable generation options.
  const GenerationOptions({
    this.temperature,
    this.maxTokens,
    this.topP,
    this.stopSequences,
    this.seed,
    this.timeout,
    this.failoverEnabled = true,
    this.jsonResponse = false,
    this.providerExtras,
  });

  /// Returns a copy with the given fields replaced.
  GenerationOptions copyWith({
    double? temperature,
    int? maxTokens,
    double? topP,
    List<String>? stopSequences,
    int? seed,
    Duration? timeout,
    bool? failoverEnabled,
    bool? jsonResponse,
    Map<String, dynamic>? providerExtras,
  }) =>
      GenerationOptions(
        temperature: temperature ?? this.temperature,
        maxTokens: maxTokens ?? this.maxTokens,
        topP: topP ?? this.topP,
        stopSequences: stopSequences ?? this.stopSequences,
        seed: seed ?? this.seed,
        timeout: timeout ?? this.timeout,
        failoverEnabled: failoverEnabled ?? this.failoverEnabled,
        jsonResponse: jsonResponse ?? this.jsonResponse,
        providerExtras: providerExtras ?? this.providerExtras,
      );

  /// Serializes these options, e.g. for the offline queue.
  Map<String, dynamic> toMap() => <String, dynamic>{
        if (temperature != null) 'temperature': temperature,
        if (maxTokens != null) 'maxTokens': maxTokens,
        if (topP != null) 'topP': topP,
        if (stopSequences != null) 'stopSequences': stopSequences,
        if (seed != null) 'seed': seed,
        if (timeout != null) 'timeoutMs': timeout!.inMilliseconds,
        'failoverEnabled': failoverEnabled,
        'jsonResponse': jsonResponse,
        if (providerExtras != null) 'providerExtras': providerExtras,
      };

  /// Deserializes options produced by [toMap].
  factory GenerationOptions.fromMap(Map<String, dynamic> map) =>
      GenerationOptions(
        temperature: (map['temperature'] as num?)?.toDouble(),
        maxTokens: (map['maxTokens'] as num?)?.toInt(),
        topP: (map['topP'] as num?)?.toDouble(),
        stopSequences:
            (map['stopSequences'] as List?)?.map((e) => e as String).toList(),
        seed: (map['seed'] as num?)?.toInt(),
        timeout: (map['timeoutMs'] as num?) == null
            ? null
            : Duration(milliseconds: (map['timeoutMs']! as num).toInt()),
        failoverEnabled: (map['failoverEnabled'] as bool?) ?? true,
        jsonResponse: (map['jsonResponse'] as bool?) ?? false,
        providerExtras:
            (map['providerExtras'] as Map?)?.cast<String, dynamic>(),
      );

  @override
  String toString() => 'GenerationOptions(${toMap()})';
}
