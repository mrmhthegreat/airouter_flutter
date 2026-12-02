/// A role played by a message in a chat conversation.
enum AiRole {
  /// Instructions that shape assistant behavior (provider-specific routing).
  system,

  /// Input from the application user.
  user,

  /// Output produced by an AI model.
  assistant,
}

/// A single chat message, normalized across all providers.
///
/// `airouter_flutter` uses one message shape for every provider; each adapter
/// translates it into the provider's wire format (for example, Anthropic
/// receives `system` messages as a top-level field, Gemini as
/// `systemInstruction`).
class AiMessage {
  /// The role of the author of this message.
  final AiRole role;

  /// The text content of this message.
  final String content;

  /// Creates a message with an explicit [role] and [content].
  const AiMessage({required this.role, required this.content});

  /// Creates a system message that steers model behavior.
  const AiMessage.system(String content)
      : this(role: AiRole.system, content: content);

  /// Creates a message written by the user.
  const AiMessage.user(String content)
      : this(role: AiRole.user, content: content);

  /// Creates a message written by the assistant.
  const AiMessage.assistant(String content)
      : this(role: AiRole.assistant, content: content);

  /// Serializes this message, e.g. for the offline queue.
  Map<String, dynamic> toMap() =>
      <String, dynamic>{'role': role.name, 'content': content};

  /// Deserializes a message produced by [toMap].
  factory AiMessage.fromMap(Map<String, dynamic> map) => AiMessage(
        role: AiRole.values.firstWhere(
          (r) => r.name == map['role'],
          orElse: () => AiRole.user,
        ),
        content: (map['content'] ?? '') as String,
      );

  @override
  bool operator ==(Object other) =>
      other is AiMessage && other.role == role && other.content == content;

  @override
  int get hashCode => Object.hash(role, content);

  @override
  String toString() => 'AiMessage(${role.name}: $content)';
}
