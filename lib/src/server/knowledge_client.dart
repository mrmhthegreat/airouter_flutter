import 'dart:convert';
import 'dart:typed_data';

import '../providers/provider_adapter.dart';
import '../providers/sse.dart';
import '../providers/transport.dart';
import '../utils/errors.dart';
import '../utils/multipart.dart';
import '../utils/url.dart';

/// What happened to a file, text or page added to a knowledge base.
class KnowledgeAdded {
  /// Name of the file or address.
  final String file;

  /// Number of searchable pieces it was cut into.
  final int chunks;

  /// Whether the same content was there already.
  final bool skipped;

  /// A remark of the server, for example that only keyword search is possible.
  final String? note;

  /// Why it was not added; `null` when it was.
  final String? error;

  /// Creates a result.
  const KnowledgeAdded({
    required this.file,
    this.chunks = 0,
    this.skipped = false,
    this.note,
    this.error,
  });

  /// Whether the content is in the knowledge base now.
  bool get isOk => error == null;

  factory KnowledgeAdded._fromJson(Map<String, dynamic> json) => KnowledgeAdded(
        file: _string(json['file']) ?? '',
        chunks: _int(json['chunks']),
        skipped: json['skipped'] == true,
        note: _string(json['note']),
        error: _string(json['error']),
      );

  @override
  String toString() => 'KnowledgeAdded($file, chunks: $chunks, error: $error)';
}

/// A passage that an answer is based on.
class KnowledgeSource {
  /// The number used in the answer, as `[1]`.
  final int number;

  /// File the passage comes from.
  final String file;

  /// Page in a PDF, when known.
  final int? page;

  /// Heading above the passage, when known.
  final String? section;

  /// The passage itself.
  final String text;

  /// Whether the answer refers to it.
  final bool cited;

  /// Creates a source.
  const KnowledgeSource({
    required this.number,
    required this.file,
    required this.text,
    this.page,
    this.section,
    this.cited = false,
  });

  factory KnowledgeSource._fromJson(Map<String, dynamic> json) {
    final page = _int(json['page']);
    return KnowledgeSource(
      number: _int(json['n']),
      file: _string(json['file']) ?? '',
      text: _string(json['text']) ?? '',
      page: page == 0 ? null : page,
      section: _string(json['section']),
      cited: json['cited'] == true,
    );
  }

  @override
  String toString() => 'KnowledgeSource([$number] $file)';
}

/// An answer from a knowledge base.
class KnowledgeAnswer {
  /// The answer, with `[1]`-style references to [sources].
  final String text;

  /// The passages that were given to the model.
  final List<KnowledgeSource> sources;

  /// `false` when nothing was found and no model was asked.
  final bool grounded;

  /// Result of the check that `verify: true` asks for, else `null`.
  final bool? verified;

  /// Why the server searched by words only, when it did.
  final String? degraded;

  /// Creates an answer.
  const KnowledgeAnswer({
    required this.text,
    this.sources = const <KnowledgeSource>[],
    this.grounded = false,
    this.verified,
    this.degraded,
  });

  /// The sources that the answer refers to.
  List<KnowledgeSource> get citedSources =>
      sources.where((source) => source.cited).toList();

  factory KnowledgeAnswer._fromJson(Map<String, dynamic> json) {
    final verified = json['verified'];
    return KnowledgeAnswer(
      text: _string(json['answer']) ?? '',
      sources: <KnowledgeSource>[
        for (final source in _maps(json['citations']))
          KnowledgeSource._fromJson(source),
      ],
      grounded: json['grounded'] == true,
      verified:
          verified is Map<String, dynamic> ? verified['passed'] == true : null,
      degraded: _string(json['degraded']),
    );
  }

  @override
  String toString() =>
      'KnowledgeAnswer(${text.length} chars, ${sources.length} sources)';
}

/// Events of [KnowledgeClient.askStream].
sealed class KnowledgeEvent {
  const KnowledgeEvent();
}

/// The next piece of the answer.
final class KnowledgeTextEvent extends KnowledgeEvent {
  /// The text to append.
  final String text;

  /// Creates a text event.
  const KnowledgeTextEvent(this.text);
}

/// The last event: the whole answer with its sources.
///
/// With `verify: true` show [KnowledgeAnswer.text] of this event: it is
/// the replacement when the streamed answer did not pass the check.
final class KnowledgeDoneEvent extends KnowledgeEvent {
  /// The finished answer.
  final KnowledgeAnswer answer;

  /// Creates a done event.
  const KnowledgeDoneEvent(this.answer);
}

/// Knowledge bases (RAG) of an airouter server, the Go or the Python one.
///
/// Reading files, computing vectors and searching them is work for a server,
/// not for a phone. This client adds documents to a knowledge base there and
/// asks questions; the answers cite the passages they are based on.
///
/// ```dart
/// final docs = KnowledgeClient(
///   serverUrl: 'https://ai.example.com',
///   apiKey: 'air_...', // tenant key
/// );
/// await docs.create(id: 'handbook', name: 'Handbook');
/// await docs.addText(kb: 'handbook', name: 'leave.md', text: leaveRules);
/// final answer = await docs.ask(kb: 'handbook', question: 'How much leave?');
/// print(answer.text);
/// ```
class KnowledgeClient {
  /// Address of the server, e.g. `https://ai.example.com`.
  final String serverUrl;

  /// Tenant key (`air_...`).
  final String apiKey;

  final HttpTransport _transport;

  static const String _providerId = 'airouter-server';
  static const Duration _answerTimeout = Duration(minutes: 3);
  static const Duration _uploadTimeout = Duration(minutes: 5);

  /// Creates a client. [transport] is only needed in tests.
  KnowledgeClient({
    required String serverUrl,
    required this.apiKey,
    HttpTransport? transport,
  })  : serverUrl = withoutTrailingSlash(serverUrl),
        _transport = transport ?? DioTransport();

  /// Creates the knowledge base [id]. Does nothing when it exists already.
  Future<void> create({required String id, required String name}) async {
    final response = await _post(
      '/v1/knowledge',
      <String, dynamic>{'id': id, 'name': name},
    );
    if (response.statusCode == 409) return;
    _check(response);
  }

  /// Adds a piece of text under [name], e.g. `notes.md`.
  ///
  /// [labels] can be used to filter questions later.
  Future<KnowledgeAdded> addText({
    required String kb,
    required String name,
    required String text,
    Map<String, String> labels = const <String, String>{},
  }) async {
    final response = await _post(
      _documents(kb),
      <String, dynamic>{
        'name': name,
        'text': text,
        if (labels.isNotEmpty) 'meta': labels,
      },
      timeout: _uploadTimeout,
    );
    return _added(response, name);
  }

  /// Adds a web page. The server downloads it.
  Future<KnowledgeAdded> addUrl({
    required String kb,
    required String url,
    Map<String, String> labels = const <String, String>{},
  }) async {
    final response = await _post(
      _documents(kb),
      <String, dynamic>{'url': url, if (labels.isNotEmpty) 'meta': labels},
      timeout: _uploadTimeout,
    );
    return _added(response, url);
  }

  /// Adds a file: PDF, Word (`.docx`), HTML, Markdown or text, up to 20 MB.
  Future<KnowledgeAdded> addFile({
    required String kb,
    required String filename,
    required Uint8List bytes,
    Map<String, String> labels = const <String, String>{},
  }) async {
    final response = await _transport.post(
      Uri.parse('$serverUrl${_documents(kb)}'),
      headers: _headers,
      byteBody: buildMultipartBody(
        <String, String>{if (labels.isNotEmpty) 'meta': jsonEncode(labels)},
        <MimePart>[
          MimePart(
            name: 'files',
            filename: filename,
            contentType: 'application/octet-stream',
            bytes: bytes,
          ),
        ],
      ),
      contentType: 'multipart/form-data; boundary=$kAirouterMultipartBoundary',
      receiveTimeout: _uploadTimeout,
    );
    return _added(response, filename);
  }

  /// Answers [question] from the documents of [kb].
  ///
  /// * [verify]: the server checks that the answer cites a source and that
  ///   every number in it is in the cited sources;
  /// * [filter]: only use files that have these labels;
  /// * [conversationId]: earlier questions with the same id are understood
  ///   as context ("and for part-time staff?").
  Future<KnowledgeAnswer> ask({
    required String kb,
    required String question,
    bool verify = false,
    Map<String, String> filter = const <String, String>{},
    String? conversationId,
    String? instructions,
  }) async {
    final response = await _post(
      '/v1/rag/query',
      _question(kb, question, verify, filter, conversationId, instructions),
      timeout: _answerTimeout,
    );
    return KnowledgeAnswer._fromJson(_check(response));
  }

  /// Like [ask], but passes the answer on while the model writes it.
  Stream<KnowledgeEvent> askStream({
    required String kb,
    required String question,
    bool verify = false,
    Map<String, String> filter = const <String, String>{},
    String? conversationId,
    String? instructions,
  }) async* {
    final stream = await _transport.postStream(
      Uri.parse('$serverUrl/v1/rag/query'),
      headers: _headers,
      jsonBody: <String, dynamic>{
        ..._question(
          kb,
          question,
          verify,
          filter,
          conversationId,
          instructions,
        ),
        'stream': true,
      },
      receiveTimeout: _answerTimeout,
    );
    if (!stream.isOk) {
      throwTransportError(await drainStream(stream), providerId: _providerId);
    }

    try {
      await for (final event in sseEvents(stream.bytes)) {
        final data = _decode(event.data);
        switch (event.event) {
          case 'token':
            final text = _string(data['text']);
            if (text != null) yield KnowledgeTextEvent(text);
          case 'done':
            yield KnowledgeDoneEvent(KnowledgeAnswer._fromJson(data));
            return;
          case 'error':
            throw ProviderServerException(
              extractApiErrorMessage(data) ?? 'the answer was interrupted',
              providerId: _providerId,
            );
        }
      }
    } on Object catch (error) {
      throw translateStreamError(error);
    }
    throw const ProviderServerException(
      'incomplete stream (the connection ended early)',
      providerId: _providerId,
    );
  }

  /// Cancels requests in progress.
  void close() => _transport.close();

  Map<String, String> get _headers =>
      <String, String>{'authorization': 'Bearer $apiKey'};

  static String _documents(String kb) =>
      '/v1/knowledge/${Uri.encodeComponent(kb)}/documents';

  static Map<String, dynamic> _question(
    String kb,
    String question,
    bool verify,
    Map<String, String> filter,
    String? conversationId,
    String? instructions,
  ) =>
      <String, dynamic>{
        'kb': kb,
        'question': question,
        if (verify) 'verify': true,
        if (filter.isNotEmpty) 'filter': filter,
        if (conversationId != null) 'conversation_id': conversationId,
        if (instructions != null) 'instructions': instructions,
      };

  Future<TransportResponse> _post(
    String path,
    Map<String, dynamic> body, {
    Duration timeout = const Duration(seconds: 30),
  }) =>
      _transport.post(
        Uri.parse('$serverUrl$path'),
        headers: _headers,
        jsonBody: body,
        receiveTimeout: timeout,
      );

  static Map<String, dynamic> _check(TransportResponse response) {
    if (!response.isOk) {
      throwTransportError(response, providerId: _providerId);
    }
    return _decode(response.text);
  }

  static KnowledgeAdded _added(TransportResponse response, String name) {
    final results = _maps(_check(response)['results']);
    if (results.isEmpty) return KnowledgeAdded(file: name);
    return KnowledgeAdded._fromJson(results.first);
  }
}

Map<String, dynamic> _decode(String text) {
  try {
    final decoded = jsonDecode(text);
    if (decoded is Map<String, dynamic>) return decoded;
  } on FormatException {
    // Reported below.
  }
  throw const ProviderServerException(
    'the server sent an answer that is not JSON; is the address right?',
    providerId: KnowledgeClient._providerId,
  );
}

List<Map<String, dynamic>> _maps(dynamic value) => value is List
    ? value.whereType<Map<String, dynamic>>().toList()
    : const <Map<String, dynamic>>[];

String? _string(dynamic value) =>
    value is String && value.isNotEmpty ? value : null;

int _int(dynamic value) => value is num ? value.toInt() : 0;
