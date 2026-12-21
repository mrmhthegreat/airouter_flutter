import 'dart:convert';
import 'dart:typed_data';

/// One file part of a `multipart/form-data` body.
class MimePart {
  /// Form field name of the file part (e.g. `file`).
  final String name;

  /// Suggested filename (e.g. `recording.mp3`).
  final String filename;

  /// MIME type of [bytes].
  final String contentType;

  /// Raw file bytes.
  final Uint8List bytes;

  /// Creates a file part.
  const MimePart({
    required this.name,
    required this.filename,
    required this.contentType,
    required this.bytes,
  });
}

/// Default multipart boundary used by [buildMultipartBody].
const String kAirouterMultipartBoundary = '----airouterflutter-boundary';

/// Builds a `multipart/form-data` body by hand (pure Dart, no SDK lock-in).
///
/// Returns the body bytes; also set the request `Content-Type` header to
/// `multipart/form-data; boundary=$kAirouterMultipartBoundary`.
Uint8List buildMultipartBody(
  Map<String, String> fields,
  List<MimePart> files, {
  String boundary = kAirouterMultipartBoundary,
}) {
  final out = <int>[];

  void addString(String s) => out.addAll(utf8.encode(s));

  // A quote or a line break in a name would end the header early.
  String clean(String s) => s.replaceAll(RegExp(r'[\r\n"]'), '_');

  for (final entry in fields.entries) {
    addString('--$boundary\r\n'
        'Content-Disposition: form-data; name="${clean(entry.key)}"\r\n'
        '\r\n'
        '${entry.value}\r\n');
  }
  for (final file in files) {
    addString('--$boundary\r\n'
        'Content-Disposition: form-data; name="${clean(file.name)}"; '
        'filename="${clean(file.filename)}"\r\n'
        'Content-Type: ${file.contentType}\r\n'
        '\r\n');
    out.addAll(file.bytes);
    addString('\r\n');
  }
  addString('--$boundary--\r\n');

  return Uint8List.fromList(out);
}
