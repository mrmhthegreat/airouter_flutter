// Computes line coverage of a source tree from an LCOV .info file.
//
// `flutter test --coverage` writes coverage/lcov.info in LCOV format, which the
// `coverage` package's `format_coverage` cannot read (it expects the VM's JSON
// coverage format, not LCOV). This script parses LCOV directly instead.
//
// Usage:
//   dart run tool/check_coverage.dart --lcov=coverage/lcov.info --report-on=lib --threshold=80
//
// Exits 0 when coverage of <report-on>/ is at least <threshold> percent, else 1.
import 'dart:io';

void main(List<String> args) {
  String lcovPath = 'coverage/lcov.info';
  String reportOn = 'lib';
  int threshold = 80;
  for (final arg in args) {
    if (arg.startsWith('--lcov=')) {
      lcovPath = arg.substring('--lcov='.length);
    } else if (arg.startsWith('--report-on=')) {
      reportOn = arg.substring('--report-on='.length);
    } else if (arg.startsWith('--threshold=')) {
      threshold =
          int.tryParse(arg.substring('--threshold='.length)) ?? threshold;
    } else if (arg == '--help' || arg == '-h') {
      stdout.writeln(
        'Usage: dart run tool/check_coverage.dart '
        '[--lcov=coverage/lcov.info] [--report-on=lib] [--threshold=80]',
      );
      exit(0);
    }
  }

  final lcov = File(lcovPath);
  if (!lcov.existsSync()) {
    stderr.writeln('coverage file not found: $lcovPath');
    stderr.writeln('Run `flutter test --coverage` first.');
    exit(1);
  }

  // Match a source file under <report-on>/ whether the SF line is relative
  // ("SF:lib/...") or absolute ("SF:/home/.../lib/...").
  final reportSegment = '/$reportOn/';
  bool inScope(String sfPath) =>
      sfPath.startsWith('$reportOn/') || sfPath.contains(reportSegment);

  var total = 0, hit = 0;
  var inRecord = false;
  for (final line in lcov.readAsLinesSync()) {
    if (line.startsWith('SF:')) {
      inRecord = inScope(line.substring(3));
    } else if (line == 'end_of_record') {
      inRecord = false;
    } else if (inRecord && line.startsWith('DA:')) {
      // DA:<line>,<hits>[,<checksum>]
      final parts = line.substring(3).split(',');
      if (parts.length >= 2) {
        final hits = int.tryParse(parts[1]);
        if (hits != null) {
          total++;
          if (hits > 0) {
            hit++;
          }
        }
      }
    }
  }

  if (total == 0) {
    stderr.writeln('No DA records found under $reportOn/ in $lcovPath.');
    exit(1);
  }

  final pct = hit / total * 100;
  stdout.writeln(
      '$reportOn/ line coverage: $hit/$total = ${pct.toStringAsFixed(1)}%');
  if (pct < threshold) {
    stderr.writeln('::error::$reportOn/ coverage ${pct.toStringAsFixed(1)}% '
        'fell below the $threshold% threshold.');
    exit(1);
  }
  exit(0);
}
