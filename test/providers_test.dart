import 'dart:convert';
import 'dart:typed_data';

import 'package:airouter_flutter/airouter_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

TextCompletionRequest requestOf({
  List<AiMessage> messages = const <AiMessage>[AiMessage.user('hi')],
  String model = 'gpt-4o-mini',
  GenerationOptions options = const GenerationOptions(),
}) =>
    TextCompletionRequest(messages: messages, model: model, options: options);

void main() {
  group('OpenAiAdapter', () {
    test('complete parses choices and usage', () async {
      final transport = ScriptedTransport();
      final adapter = OpenAiAdapter(
        spec: ProviderSpec.openai(apiKey: 'sk-test'),
        transport: transport,
      );
      transport.enqueueResponse(
        jsonResponse(<String, dynamic>{
          'choices': <dynamic>[
            <String, dynamic>{
              'message': <String, dynamic>{
                'role': 'assistant',
                'content': 'Hello!',
              },
              'finish_reason': 'stop',
            },
          ],
          'usage': <String, dynamic>{
            'prompt_tokens': 10,
            'completion_tokens': 5,
            'total_tokens': 15,
          },
        }),
      );

      final result = await adapter.complete(requestOf());

      expect(result.text, 'Hello!');
      expect(result.usage!.totalTokens, 15);
      expect(result.finishReason, 'stop');

      final recorded = transport.requests.single;
      expect(
        recorded.url.toString(),
        'https://api.openai.com/v1/chat/completions',
      );
      expect(recorded.headers['authorization'], 'Bearer sk-test');
      expect(recorded.jsonBody!['model'], 'gpt-4o-mini');
      expect(recorded.jsonBody!['messages'], hasLength(1));
    });

    test('official OpenAI uses max_completion_tokens, compatibles max_tokens',
        () async {
      final transport = ScriptedTransport();
      final official = OpenAiAdapter(
        spec: ProviderSpec.openai(apiKey: 'k'),
        transport: transport,
      );
      transport.enqueueResponse(
        jsonResponse(<String, dynamic>{
          'choices': <dynamic>[
            <String, dynamic>{
              'message': <String, dynamic>{'content': 'x'}
            },
          ],
        }),
      );
      await official.complete(
        requestOf(options: const GenerationOptions(maxTokens: 64)),
      );
      expect(
        transport.requests.single.jsonBody!
            .containsKey('max_completion_tokens'),
        isTrue,
      );

      final compatibleTransport = ScriptedTransport();
      final groq = OpenAiAdapter(
        spec: ProviderSpec.groq(apiKey: 'k'),
        transport: compatibleTransport,
      );
      compatibleTransport.enqueueResponse(
        jsonResponse(<String, dynamic>{
          'choices': <dynamic>[
            <String, dynamic>{
              'message': <String, dynamic>{'content': 'x'}
            },
          ],
        }),
      );
      await groq.complete(
        requestOf(
          model: 'llama-3.3-70b-versatile',
          options: const GenerationOptions(maxTokens: 64),
        ),
      );
      final body = compatibleTransport.requests.single.jsonBody!;
      expect(body.containsKey('max_tokens'), isTrue);
      expect(body.containsKey('max_completion_tokens'), isFalse);
    });

    test('json mode sets response_format', () async {
      final transport = ScriptedTransport();
      final adapter = OpenAiAdapter(
        spec: ProviderSpec.openai(apiKey: 'k'),
        transport: transport,
      );
      transport.enqueueResponse(
        jsonResponse(<String, dynamic>{
          'choices': <dynamic>[
            <String, dynamic>{
              'message': <String, dynamic>{'content': '{}'}
            },
          ],
        }),
      );
      await adapter.complete(
        requestOf(options: const GenerationOptions(jsonResponse: true)),
      );
      expect(
        transport.requests.single.jsonBody!['response_format'],
        <String, dynamic>{'type': 'json_object'},
      );
    });

    test('resolves the API key from the vault when not inline', () async {
      final transport = ScriptedTransport();
      final vault = InMemoryKeyVault();
      await vault.saveApiKey(providerId: 'openai', apiKey: 'vault-key');
      final adapter = OpenAiAdapter(
        spec: ProviderSpec.openai(),
        transport: transport,
        keyVault: vault,
      );
      transport.enqueueResponse(
        jsonResponse(<String, dynamic>{
          'choices': <dynamic>[
            <String, dynamic>{
              'message': <String, dynamic>{'content': 'x'}
            },
          ],
        }),
      );

      await adapter.complete(requestOf());
      expect(
        transport.requests.single.headers['authorization'],
        'Bearer vault-key',
      );
    });

    test('omits the auth header when no key is available (local gateways)',
        () async {
      final transport = ScriptedTransport();
      final adapter = OpenAiAdapter(
        spec: ProviderSpec.openaiCompatible(id: 'local', baseUrl: 'http://x'),
        transport: transport,
      );
      transport.enqueueResponse(
        jsonResponse(<String, dynamic>{
          'choices': <dynamic>[
            <String, dynamic>{
              'message': <String, dynamic>{'content': 'x'}
            },
          ],
        }),
      );

      await adapter.complete(requestOf());
      expect(transport.requests.single.headers['authorization'], isNull);
    });

    test('maps 401 to ProviderAuthException', () async {
      final transport = ScriptedTransport();
      final adapter = OpenAiAdapter(
        spec: ProviderSpec.openai(apiKey: 'bad'),
        transport: transport,
      );
      transport.enqueueResponse(
        jsonResponse(
          <String, dynamic>{
            'error': <String, dynamic>{'message': 'Incorrect API key'},
          },
          status: 401,
        ),
      );

      await expectLater(
        adapter.complete(requestOf()),
        throwsA(
          isA<ProviderAuthException>()
              .having((e) => e.message, 'message', 'Incorrect API key'),
        ),
      );
    });

    test('streams SSE deltas and final usage', () async {
      final transport = ScriptedTransport();
      final adapter = OpenAiAdapter(
        spec: ProviderSpec.openai(apiKey: 'k'),
        transport: transport,
      );
      transport.enqueueStream(
        sseStream(<String>[
          'data: {"choices":[{"delta":{"role":"assistant"}}]}\n\n',
          'data: {"choices":[{"delta":{"content":"He"}}]}\n\n',
          'data: {"choices":[{"delta":{"content":"llo"}}]}\n\n',
          'data: {"choices":[{"delta":{},"finish_reason":"stop"}],'
              '"usage":{"prompt_tokens":3,"completion_tokens":2,"total_tokens":5}}\n\n',
          'data: [DONE]\n\n',
        ]),
      );

      final pieces = await adapter.streamComplete(requestOf()).toList();

      final text =
          pieces.whereType<ProviderTextPiece>().map((p) => p.text).join();
      expect(text, 'Hello');

      final done = pieces.whereType<ProviderDonePiece>().single;
      expect(done.usage!.totalTokens, 5);
      expect(done.finishReason, 'stop');

      final recorded = transport.requests.single;
      expect(recorded.streaming, isTrue);
      expect(recorded.jsonBody!['stream'], isTrue);
      expect(recorded.jsonBody!['stream_options'], isNotNull);
    });

    test('an empty stream is a provider failure', () async {
      final transport = ScriptedTransport();
      final adapter = OpenAiAdapter(
        spec: ProviderSpec.openai(apiKey: 'k'),
        transport: transport,
      );
      transport.enqueueStreamBytes(const Stream<List<int>>.empty());

      await expectLater(
        adapter.streamComplete(requestOf()).toList(),
        throwsA(isA<ProviderServerException>()),
      );
    });

    test('speak returns the audio bytes', () async {
      final transport = ScriptedTransport();
      final adapter = OpenAiAdapter(
        spec: ProviderSpec.openai(apiKey: 'k'),
        transport: transport,
      );
      transport.enqueueResponse(
        TransportResponse(
          statusCode: 200,
          headers: const <String, String>{'content-type': 'audio/mpeg'},
          body: Uint8List.fromList(<int>[1, 2, 3]),
        ),
      );

      final result = await adapter.speak(
        const SpeechRequest(text: 'Hello', voice: 'echo'),
      );

      expect(result.audio, <int>[1, 2, 3]);
      expect(result.contentType, 'audio/mpeg');
      expect(result.voice, 'echo');
      expect(
        transport.requests.single.url.toString(),
        'https://api.openai.com/v1/audio/speech',
      );
      expect(transport.requests.single.jsonBody!['input'], 'Hello');
    });

    test('transcribe posts multipart and parses the text', () async {
      final transport = ScriptedTransport();
      final adapter = OpenAiAdapter(
        spec: ProviderSpec.openai(apiKey: 'k'),
        transport: transport,
      );
      transport.enqueueResponse(
        jsonResponse(<String, dynamic>{'text': 'hello world'}),
      );

      final result = await adapter.transcribe(
        TranscriptionRequest(
          audio: Uint8List.fromList(<int>[9, 9]),
          filename: 'a.mp3',
          language: 'en',
        ),
      );

      expect(result.text, 'hello world');
      final recorded = transport.requests.single;
      expect(
        recorded.url.toString(),
        'https://api.openai.com/v1/audio/transcriptions',
      );
      expect(recorded.byteBody, isNotNull);
      expect(recorded.contentType, contains('multipart/form-data'));
      final bodyText = utf8.decode(recorded.byteBody!);
      expect(bodyText, contains('name="model"'));
      expect(bodyText, contains('filename="a.mp3"'));
      expect(bodyText, contains('name="languages[]"'));
    });
  });

  group('AnthropicAdapter', () {
    test('complete extracts system, merges turns and parses usage', () async {
      final transport = ScriptedTransport();
      final adapter = AnthropicAdapter(
        spec: ProviderSpec.anthropic(apiKey: 'ant-key'),
        transport: transport,
      );
      transport.enqueueResponse(
        jsonResponse(<String, dynamic>{
          'content': <dynamic>[
            <String, dynamic>{'type': 'text', 'text': 'Hello '},
            <String, dynamic>{'type': 'text', 'text': 'world'},
          ],
          'stop_reason': 'end_turn',
          'usage': <String, dynamic>{'input_tokens': 9, 'output_tokens': 2},
        }),
      );

      final result = await adapter.complete(
        requestOf(
          messages: const <AiMessage>[
            AiMessage.system('Be terse.'),
            AiMessage.user('u1'),
            AiMessage.assistant('a1'),
            AiMessage.assistant('a2'),
          ],
          model: 'claude-sonnet-4-20250514',
        ),
      );

      expect(result.text, 'Hello world');
      expect(result.usage!.promptTokens, 9);
      expect(result.usage!.completionTokens, 2);
      expect(result.usage!.totalTokens, 11);
      expect(result.finishReason, 'stop');

      final recorded = transport.requests.single;
      expect(
        recorded.url.toString(),
        'https://api.anthropic.com/v1/messages',
      );
      expect(recorded.headers['x-api-key'], 'ant-key');
      expect(recorded.headers['anthropic-version'], '2023-06-01');
      final body = recorded.jsonBody!;
      expect(body['system'], 'Be terse.');
      expect(body['max_tokens'], 1024);
      expect(body['model'], 'claude-sonnet-4-20250514');
      expect(
        body['messages'],
        <dynamic>[
          <String, dynamic>{'role': 'user', 'content': 'u1'},
          <String, dynamic>{'role': 'assistant', 'content': 'a1\n\na2'},
        ],
      );
    });

    test('streams deltas and finishes on message_stop', () async {
      final transport = ScriptedTransport();
      final adapter = AnthropicAdapter(
        spec: ProviderSpec.anthropic(apiKey: 'k'),
        transport: transport,
      );
      transport.enqueueStream(
        sseStream(<String>[
          'event: message_start\ndata: '
              '{"type":"message_start","message":{"usage":{"input_tokens":25}}}\n\n',
          'event: content_block_delta\ndata: '
              '{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hel"}}\n\n',
          'event: content_block_delta\ndata: '
              '{"type":"content_block_delta","delta":{"type":"text_delta","text":"lo"}}\n\n',
          'event: message_delta\ndata: '
              '{"type":"message_delta","delta":{"stop_reason":"end_turn"},'
              '"usage":{"output_tokens":4}}\n\n',
          'event: message_stop\ndata: {"type":"message_stop"}\n\n',
        ]),
      );

      final pieces = await adapter.streamComplete(requestOf()).toList();

      final text =
          pieces.whereType<ProviderTextPiece>().map((p) => p.text).join();
      expect(text, 'Hello');
      final done = pieces.whereType<ProviderDonePiece>().single;
      expect(done.usage!.promptTokens, 25);
      expect(done.usage!.completionTokens, 4);
      expect(done.usage!.totalTokens, 29);
      expect(done.finishReason, 'stop');
    });

    test('error events surface as ProviderServerException', () async {
      final transport = ScriptedTransport();
      final adapter = AnthropicAdapter(
        spec: ProviderSpec.anthropic(apiKey: 'k'),
        transport: transport,
      );
      transport.enqueueStream(
        sseStream(<String>[
          'event: error\ndata: '
              '{"type":"error","error":{"type":"overloaded_error",'
              '"message":"Overloaded"}}\n\n',
        ]),
      );

      await expectLater(
        adapter.streamComplete(requestOf()).toList(),
        throwsA(
          isA<ProviderServerException>()
              .having((e) => e.message, 'message', 'Overloaded'),
        ),
      );
    });
  });

  group('GeminiAdapter', () {
    test('complete builds contents, systemInstruction and parses usage',
        () async {
      final transport = ScriptedTransport();
      final adapter = GeminiAdapter(
        spec: ProviderSpec.gemini(apiKey: 'gem-key'),
        transport: transport,
      );
      transport.enqueueResponse(
        jsonResponse(<String, dynamic>{
          'candidates': <dynamic>[
            <String, dynamic>{
              'content': <String, dynamic>{
                'role': 'model',
                'parts': <dynamic>[
                  <String, dynamic>{'text': 'Hi'},
                ],
              },
              'finishReason': 'STOP',
            },
          ],
          'usageMetadata': <String, dynamic>{
            'promptTokenCount': 4,
            'candidatesTokenCount': 1,
            'totalTokenCount': 5,
          },
        }),
      );

      final result = await adapter.complete(
        requestOf(
          messages: const <AiMessage>[
            AiMessage.system('Be nice.'),
            AiMessage.user('hi'),
          ],
          model: 'gemini-2.5-flash',
          options:
              const GenerationOptions(temperature: 0.4, jsonResponse: true),
        ),
      );

      expect(result.text, 'Hi');
      expect(result.usage!.totalTokens, 5);
      expect(result.finishReason, 'stop');

      final recorded = transport.requests.single;
      expect(
        recorded.url.toString(),
        'https://generativelanguage.googleapis.com/v1beta/models/'
        'gemini-2.5-flash:generateContent',
      );
      expect(recorded.headers['x-goog-api-key'], 'gem-key');
      final body = recorded.jsonBody!;
      expect(
        body['contents'],
        <dynamic>[
          <String, dynamic>{
            'role': 'user',
            'parts': <dynamic>[
              <String, dynamic>{'text': 'hi'},
            ],
          },
        ],
      );
      expect(
        (body['systemInstruction'] as Map<String, dynamic>)['parts'],
        <dynamic>[
          <String, dynamic>{'text': 'Be nice.'},
        ],
      );
      final generationConfig = body['generationConfig'] as Map<String, dynamic>;
      expect(generationConfig['temperature'], 0.4);
      expect(generationConfig['responseMimeType'], 'application/json');
    });

    test('streams via alt=sse and captures the trailing usage', () async {
      final transport = ScriptedTransport();
      final adapter = GeminiAdapter(
        spec: ProviderSpec.gemini(apiKey: 'k'),
        transport: transport,
      );
      transport.enqueueStream(
        sseStream(<String>[
          'data: {"candidates":[{"content":{"parts":[{"text":"Hel"}]}}]}\n\n',
          'data: {"candidates":[{"content":{"parts":[{"text":"lo"}]},'
              '"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":6,'
              '"candidatesTokenCount":2,"totalTokenCount":8}}\n\n',
        ]),
      );

      final pieces = await adapter.streamComplete(requestOf()).toList();

      final text =
          pieces.whereType<ProviderTextPiece>().map((p) => p.text).join();
      expect(text, 'Hello');
      final done = pieces.whereType<ProviderDonePiece>().single;
      expect(done.usage!.totalTokens, 8);
      expect(done.finishReason, 'stop');

      expect(
        transport.requests.single.url.toString(),
        contains(':streamGenerateContent?alt=sse'),
      );
    });
  });

  group('OllamaAdapter', () {
    test('complete posts to /api/chat without auth and parses usage', () async {
      final transport = ScriptedTransport();
      final adapter = OllamaAdapter(
        spec: ProviderSpec.ollama(),
        transport: transport,
      );
      transport.enqueueResponse(
        jsonResponse(<String, dynamic>{
          'message': <String, dynamic>{
            'role': 'assistant',
            'content': 'Hi',
          },
          'done': true,
          'done_reason': 'stop',
          'prompt_eval_count': 4,
          'eval_count': 2,
        }),
      );

      final result = await adapter.complete(
        requestOf(
          model: 'llama3.2',
          options:
              const GenerationOptions(jsonResponse: true, temperature: 0.7),
        ),
      );

      expect(result.text, 'Hi');
      expect(result.usage!.promptTokens, 4);
      expect(result.usage!.totalTokens, 6);
      expect(result.finishReason, 'stop');

      final recorded = transport.requests.single;
      expect(recorded.url.toString(), 'http://127.0.0.1:11434/api/chat');
      expect(recorded.headers.containsKey('authorization'), isFalse);
      final body = recorded.jsonBody!;
      expect(body['model'], 'llama3.2');
      expect(body['format'], 'json');
      expect((body['options'] as Map<String, dynamic>)['temperature'], 0.7);
    });

    test('streams NDJSON lines and finishes on the done line', () async {
      final transport = ScriptedTransport();
      final adapter = OllamaAdapter(
        spec: ProviderSpec.ollama(),
        transport: transport,
      );
      transport.enqueueStreamBytes(
        Stream<List<int>>.fromIterable(<List<int>>[
          utf8.encode('{"message":{"role":"assistant","content":"Hel"}}\n'),
          utf8.encode('{"message":{"role":"assistant","content":"lo"}}\n'),
          utf8.encode(
              '{"message":{"role":"assistant","content":""},"done":true,'
              '"prompt_eval_count":7,"eval_count":3,"done_reason":"stop"}\n'),
        ]),
      );

      final pieces = await adapter
          .streamComplete(
            requestOf(model: 'llama3.2'),
          )
          .toList();

      final text =
          pieces.whereType<ProviderTextPiece>().map((p) => p.text).join();
      expect(text, 'Hello');
      final done = pieces.whereType<ProviderDonePiece>().single;
      expect(done.usage!.totalTokens, 10);
      expect(done.finishReason, 'stop');
    });
  });

  group('buildMultipartBody', () {
    test('produces a well-formed multipart payload', () {
      final body = buildMultipartBody(
        <String, String>{'model': 'whisper-1'},
        <MimePart>[
          MimePart(
            name: 'file',
            filename: 'a.mp3',
            contentType: 'application/octet-stream',
            bytes: Uint8List.fromList(<int>[1, 2, 3]),
          ),
        ],
      );

      final text = utf8.decode(body);
      expect(text, contains('--$kAirouterMultipartBoundary\r\n'));
      expect(text, contains('Content-Disposition: form-data; name="model"'));
      expect(text, contains('whisper-1'));
      expect(
        text,
        contains('Content-Disposition: form-data; name="file"; '
            'filename="a.mp3"'),
      );
      expect(text, contains('Content-Type: application/octet-stream'));
      expect(
        text.endsWith('--$kAirouterMultipartBoundary--\r\n'),
        isTrue,
      );
    });
  });

  group('buildAdapters', () {
    test('maps kinds to adapters with capabilities', () {
      final transport = ScriptedTransport();
      final adapters = buildAdapters(
        specs: <ProviderSpec>[
          ProviderSpec.openai(),
          ProviderSpec.groq(),
          ProviderSpec.anthropic(),
          ProviderSpec.gemini(),
          ProviderSpec.ollama(),
        ],
        transport: transport,
      );

      expect(adapters, hasLength(5));
      expect(adapters[0], isA<SpeechCapable>());
      expect(adapters[0], isA<TranscriptionCapable>());
      expect(adapters[2], isA<AnthropicAdapter>());
      expect(adapters[3], isA<GeminiAdapter>());
      expect(adapters[4], isA<OllamaAdapter>());
      expect(adapters[4], isNot(isA<SpeechCapable>()));
    });
  });
}
