import 'dart:typed_data';

/// Puts a WAV header in front of raw 16-bit mono PCM samples.
///
/// Gemini returns speech without a container, which audio players cannot
/// open. Data that already starts with a WAV header is returned unchanged.
Uint8List wavFromPcm(Uint8List pcm, {int sampleRate = 24000}) {
  if (pcm.length >= 4 && String.fromCharCodes(pcm, 0, 4) == 'RIFF') {
    return pcm;
  }
  const headerSize = 44;
  final out = Uint8List(headerSize + pcm.length);
  final header = ByteData.sublistView(out, 0, headerSize);

  void ascii(int offset, String text) {
    for (var i = 0; i < text.length; i++) {
      out[offset + i] = text.codeUnitAt(i);
    }
  }

  ascii(0, 'RIFF');
  header.setUint32(4, 36 + pcm.length, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  header.setUint32(16, 16, Endian.little); // size of the fmt chunk
  header.setUint16(20, 1, Endian.little); // PCM
  header.setUint16(22, 1, Endian.little); // mono
  header.setUint32(24, sampleRate, Endian.little);
  header.setUint32(28, sampleRate * 2, Endian.little); // bytes per second
  header.setUint16(32, 2, Endian.little); // bytes per sample
  header.setUint16(34, 16, Endian.little); // bits per sample
  ascii(36, 'data');
  header.setUint32(40, pcm.length, Endian.little);
  out.setRange(headerSize, out.length, pcm);
  return out;
}
