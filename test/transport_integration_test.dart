import 'dart:convert';
import 'dart:io';

import 'package:airouter_flutter/airouter_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late HttpServer server;
  late DioTransport transport;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    transport = DioTransport();
  });

  tearDown(() async {
    transport.close();
    await server.close(force: true);
  });

  Uri url(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');

  group('DioTransport.post', () {
    test('round-trips JSON bodies, status, headers and body', () async {
      server.listen((request) async {
        expect(request.method, 'POST');
        expect(request.headers.value('authorization'), 'Bearer k');
        final body = jsonDecode(await utf8.decoder.bind(request).join())
            as Map<String, dynamic>;
        request.response.statusCode = 200;
        request.response.headers.set('content-type', 'application/json');
        request.response.headers.set('X-Custom', 'abc');
        request.response.write(jsonEncode({'echo': body['hello']}));
        await request.response.close();
      });

      final response = await transport.post(
        url('/v1/chat/completions'),
        headers: const <String, String>{'authorization': 'Bearer k'},
        jsonBody: const <String, dynamic>{'hello': 'world'},
      );

      expect(response.statusCode, 200);
      expect(response.isOk, isTrue);
      expect(response.headers['x-custom'], 'abc');
      expect(response.headers['content-type'], contains('json'));
      expect((response.json as Map<String, dynamic>)['echo'], 'world');
      expect(response.text, contains('world'));
    });

    test('delivers non-2xx statuses without throwing', () async {
      server.listen((request) async {
        request.response.statusCode = 429;
        request.response.headers.set('retry-after', '5');
        request.response.write('{"error":{"message":"slow down"}}');
        await request.response.close();
      });

      final response = await transport.post(
        url('/v1/chat/completions'),
        jsonBody: const <String, dynamic>{},
      );

      expect(response.isOk, isFalse);
      expect(response.statusCode, 429);
      expect(response.headers['retry-after'], '5');
      expect(
        () => throwTransportError(response, providerId: 'p'),
        throwsA(
          isA<RateLimitedException>().having(
              (e) => e.retryAfter, 'retryAfter', const Duration(seconds: 5)),
        ),
      );
    });

    test('byte bodies are sent verbatim', () async {
      final received = <int>[];
      server.listen((request) async {
        received.addAll(await request.fold<List<int>>(
          <int>[],
          (previous, chunk) => previous..addAll(chunk),
        ));
        request.response.statusCode = 200;
        await request.response.close();
      });

      final payload = buildMultipartBody(
        const <String, String>{'model': 'whisper-1'},
        const <MimePart>[],
      );
      final response = await transport.post(
        url('/v1/audio/transcriptions'),
        byteBody: payload,
        contentType:
            'multipart/form-data; boundary=$kAirouterMultipartBoundary',
      );

      expect(response.isOk, isTrue);
      expect(utf8.decode(received), utf8.decode(payload));
    });

    test('connection failures translate to AirouterNetworkException', () async {
      // Reserve a port, then close it so nothing is listening.
      final sink = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final deadPort = sink.port;
      await sink.close();

      await expectLater(
        transport.post(
          Uri.parse('http://127.0.0.1:$deadPort/x'),
          jsonBody: const <String, dynamic>{},
        ),
        throwsA(isA<AirouterNetworkException>()),
      );
    });
  });

  group('DioTransport.postStream', () {
    test('streams chunked bodies as they arrive', () async {
      server.listen((request) async {
        request.response.statusCode = 200;
        request.response.headers.contentType =
            ContentType.parse('text/event-stream');
        request.response.write('data: a\n\n');
        await request.response.flush();
        request.response.write('data: b\n\n');
        await request.response.flush();
        await request.response.close();
      });

      final stream = await transport.postStream(
        url('/v1/chat/completions'),
        jsonBody: const <String, dynamic>{'stream': true},
      );

      expect(stream.isOk, isTrue);
      expect(stream.headers['content-type'], contains('text/event-stream'));

      // The SSE layer sits directly on top of this transport: consume the
      // single-subscription stream exactly once.
      final events = await sseEvents(stream.bytes).toList();
      expect(events.map((e) => e.data), <String>['a', 'b']);
    });

    test('non-2xx stream statuses are drained into typed errors', () async {
      server.listen((request) async {
        request.response.statusCode = 401;
        request.response.write('{"error":{"message":"nope"}}');
        await request.response.close();
      });

      final stream = await transport.postStream(
        url('/v1/chat/completions'),
        jsonBody: const <String, dynamic>{},
      );
      expect(stream.isOk, isFalse);

      final drained = await drainStream(stream);
      expect(drained.statusCode, 401);
      expect(
        () => throwTransportError(drained, providerId: 'p'),
        throwsA(isA<ProviderAuthException>()),
      );
    });
  });
}
