import 'dart:typed_data';

import 'package:airouter_flutter/airouter_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('parseRetryAfter', () {
    final now = DateTime.utc(2026, 12, 22, 10);

    test('reads seconds', () {
      expect(parseRetryAfter('7'), const Duration(seconds: 7));
      expect(parseRetryAfter(' 1.5 '), const Duration(milliseconds: 1500));
      expect(parseRetryAfter('999999999'), const Duration(days: 1));
    });

    test('reads an HTTP date', () {
      expect(
        parseRetryAfter('Tue, 22 Dec 2026 10:00:30 GMT', now: now),
        const Duration(seconds: 30),
      );
      expect(
        parseRetryAfter('Tue, 22 Dec 2026 09:00:00 GMT', now: now),
        Duration.zero,
      );
    });

    test('ignores what it cannot read', () {
      expect(parseRetryAfter(null), isNull);
      expect(parseRetryAfter('soon'), isNull);
      expect(parseRetryAfter('-3'), isNull);
      expect(parseRetryAfter('Tue, 22 Foo 2026 10:00:30 GMT'), isNull);
    });
  });

  group('wavFromPcm', () {
    test('adds a header that describes the samples', () {
      final wav = wavFromPcm(
        Uint8List.fromList(<int>[1, 2, 3, 4]),
        sampleRate: 16000,
      );
      final header = ByteData.sublistView(wav);
      expect(wav, hasLength(48));
      expect(String.fromCharCodes(wav, 0, 4), 'RIFF');
      expect(String.fromCharCodes(wav, 8, 12), 'WAVE');
      expect(header.getUint32(24, Endian.little), 16000);
      expect(header.getUint32(40, Endian.little), 4);
      expect(wav.sublist(44), <int>[1, 2, 3, 4]);
    });

    test('leaves a WAV file alone', () {
      final wav = wavFromPcm(Uint8List(2));
      expect(wavFromPcm(wav), same(wav));
    });
  });

  test('buildMultipartBody keeps names inside their header', () {
    final body = buildMultipartBody(
      const <String, String>{},
      <MimePart>[
        MimePart(
          name: 'file',
          filename: 'a"\r\nX-Evil: 1.mp3',
          contentType: 'audio/mpeg',
          bytes: Uint8List(0),
        ),
      ],
    );
    expect(
      String.fromCharCodes(body),
      contains('filename="a___X-Evil: 1.mp3"'),
    );
  });
}
